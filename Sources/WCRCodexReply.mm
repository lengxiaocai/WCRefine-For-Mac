#import "WCRCodexReply.h"
#import "WCRAutoReceive.h"
#import "WCRRecallNotify.h"
#import "WCRPatchProfiles.h"
#import <AppKit/AppKit.h>
#include <arpa/inet.h>
#include <atomic>
#include <unistd.h>

namespace {
std::atomic<uint64_t> active{0};
uint64_t serial;
NSString *account, *targetID;

NSArray<NSString *> *pairing;
NSMutableSet<NSNumber *> *seen;
time_t started;
time_t manualUntil;
unsigned pending;


dispatch_queue_t Worker() {
    static dispatch_queue_t queue = dispatch_queue_create("wcr.codex", DISPATCH_QUEUE_SERIAL);
    return queue;
}

// Verify the helper before sending any message. Never accept a target from it.
NSString *Request(NSArray<NSString *> *key, id body, uint64_t generation) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return nil;
    struct Close { int fd; ~Close() { close(fd); } } guard{fd};
    timeval timeout{70, 0};
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    addr.sin_port = htons(key[0].intValue);
    if (connect(fd, (sockaddr *)&addr, sizeof(addr))) return nil;
    char proof[33];
    if (recv(fd, proof, sizeof(proof), MSG_WAITALL) != sizeof(proof) ||
        memcmp(proof, key[1].UTF8String, 32) || proof[32] != '\n') return nil;
    NSData *json = [NSJSONSerialization dataWithJSONObject:body options:NSJSONWritingFragmentsAllowed error:nil];
    if (!json || active.load() != generation) return nil;
    NSMutableData *data = [[key[2] stringByAppendingString:@"\n"] dataUsingEncoding:NSUTF8StringEncoding].mutableCopy;
    [data appendData:json];
    [data appendBytes:"\n" length:1];
    if (send(fd, data.bytes, data.length, 0) != (ssize_t)data.length) return nil;
    char reply[1201];
    ssize_t n = recv(fd, reply, sizeof(reply), MSG_WAITALL);
    if (n <= 0 || n > 1200 || memchr(reply, 0, n)) return nil;
    return [[NSString alloc] initWithBytes:reply length:n encoding:NSUTF8StringEncoding];
}

NSString *Text(const std::string &value) {
    if (value.find('\0') != std::string::npos) return nil;
    return [[NSString alloc] initWithBytes:value.data() length:value.size() encoding:NSUTF8StringEncoding];
}
}

uint64_t WCRCodexGeneration() { return active.load(); }

void WCRCodexStop() {
    active.store(0);
    account = targetID = nil;
    pairing = nil;
    seen = nil;
    pending = 0;
}

static void Status(NSString *title, NSString *detail) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = title;
    alert.informativeText = detail;
    [alert runModal];
}

bool WCRCodexConfigure() {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"客户自动回复";
    alert.informativeText = @"运行本机「启动客户助手.command」，粘贴配对码。仅处理指定会话的新文字，对话和筛选后的日志线索将交给 Codex 分析。请确认已获参与者同意。";
    NSSecureTextField *field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0,0,390,26)];
    alert.accessoryView = field;
    alert.window.initialFirstResponder = field;
    [alert addButtonWithTitle:@"核对会话"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return false;
    NSString *code = [field.stringValue stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    NSString *pattern = @"(?:[A-Za-z0-9_-]{5,128}|[0-9]+@chatroom):[0-9]{1,5}:[a-f0-9]{32}:[a-f0-9]{32}";
    if (![[NSPredicate predicateWithFormat:@"SELF MATCHES %@",pattern] evaluateWithObject:code]) {
        Status(@"配对码无效", @"请复制完整的一行。");
        return false;
    }
    NSArray *parts = [code componentsSeparatedByString:@":"];
    NSString *owner = WCRCurrentReplyAccount();
    NSError *error = nil;
    auto profile = WCRCurrentProcessProfile(&error);
    if (!owner.length || [owner isEqual:parts[0]] || [parts[0] isEqual:@"filehelper"] ||
        [parts[1] intValue] < 1 || [parts[1] intValue] > 65535 ||
        !profile || !profile->messageCreateTimeSecOffset || !profile->messageContentOffset ||
        !WCRRecallNotifyPrepare(&error)) {
        Status(@"无法开启",error.localizedDescription ?: @"请检查登录状态、目标会话和微信版本。");
        return false;
    }
    NSAlert *confirm = [NSAlert new];
    confirm.messageText = @"允许直接发送客户回复？";
    confirm.informativeText = [NSString stringWithFormat:@"当前账号 %@\n唯一目标 %@\n群内无需触发词。关闭微信或点击菜单中的停止按钮即结束本次授权。",owner,parts[0]];
    [confirm addButtonWithTitle:@"开启自动回复"];
    [confirm addButtonWithTitle:@"取消"];
    if ([confirm runModal] != NSAlertFirstButtonReturn || ![owner isEqual:WCRCurrentReplyAccount()]) return false;
    account = owner;
    targetID = parts[0];
    pairing = [parts subarrayWithRange:NSMakeRange(1,3)];
    seen = [NSMutableSet set];
    started = time(nullptr);
    manualUntil = 0;
    active.store(++serial);
    return true;
}

void WCRCodexObserve(uint64_t generation, uint32_t type, uint64_t messageID, uint32_t created,
                     const std::string &from, const std::string &to,
                     const std::string &sender, const std::string &content) {
    if (!generation || type != 1 || !messageID || !created || content.empty()) return;
    @autoreleasepool {
        NSString *src = Text(from), *dst = Text(to), *member = Text(sender), *text = Text(content);
        dispatch_async(dispatch_get_main_queue(), ^{
            time_t now = time(nullptr);
            if (active.load() != generation || created <= started || created > now+5 ||
                now-created > 60 || pending >= 64 || [seen containsObject:@(messageID)]) return;
            BOOL outgoing = [src isEqual:account] && [dst isEqual:targetID];
            if (!outgoing && (![src isEqual:targetID] || ![dst isEqual:account])) return;
            if (![WCRCurrentReplyAccount() isEqual:account]) return;
            NSString *body = text;
            BOOL group = [targetID hasSuffix:@"@chatroom"];
            if (group && !outgoing) {
                if (!member.length || [member isEqual:account]) return;
                NSString *header = [member stringByAppendingString:@":\n"];
                if ([body hasPrefix:header]) body = [body substringFromIndex:header.length];
            }
            if (!body.length || [body hasPrefix:@"[AI]"]) return;
            if (outgoing) manualUntil = now + 900;
            if (!outgoing && now < manualUntil) return;
            if (seen.count >= 512) [seen removeAllObjects];
            [seen addObject:@(messageID)];
            ++pending;
            NSArray *key = pairing;
            NSString *owner = account, *target = targetID;
            NSDictionary *event = @{@"account":owner,@"session":target,@"id":@(messageID).stringValue,
                @"time":@(created),@"message":body,@"outgoing":@(outgoing),
                @"sender":outgoing ? owner : (group ? member : src)};
            dispatch_async(Worker(), ^{
                if (active.load() != generation) return;
                NSString *reply = Request(key,event,generation);
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (active.load() != generation) return;
                    --pending;
                    if (!outgoing && reply.length && time(nullptr)>=manualUntil && time(nullptr)-created <= 180 &&
                        [WCRCurrentReplyAccount() isEqual:owner] && [targetID isEqual:target]) {
                        if (!WCRRecallNotifySendTextToSession(target, [@"[AI] " stringByAppendingString:reply]))
                            NSLog(@"[WCRefine] 客户回复提交失败");
                    }
                });
            });
        });
    }
}

// Optional local one-shot diagnostic. Never forwards text or starts a reply.
namespace {
const time_t probeStart = time(nullptr);
std::atomic_bool probeDone{false};
NSString *ProbeRoom() {
    static NSString *room = []() -> NSString * {
        NSString *value = NSProcessInfo.processInfo.environment[@"WCR_PROBE_ROOM"];
        if (!value || ![[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[0-9]{1,24}@chatroom"] evaluateWithObject:value]) return nil;
        return value;
    }();
    return room;
}
}

bool WCRProbeActive() {
    return ProbeRoom() && !probeDone.load() && time(nullptr) < probeStart + 900;
}

void WCRProbeIncoming(const std::string &from, const std::string &sender,
                      const std::string &content, uint32_t created) {
    if (!WCRProbeActive() || created <= probeStart || created > time(nullptr)+5 ||
        from != ProbeRoom().UTF8String || sender.empty() || content.size() >= 4096) return;
    @autoreleasepool {
        NSString *member = Text(sender), *body = Text(content);
        if (!member.length || !body.length) return;
        NSString *prefix = [member stringByAppendingString:@":\n"];
        if ([body hasPrefix:prefix]) body = [body substringFromIndex:prefix.length];
        NSUInteger length = body.length;
        if (!length || probeDone.exchange(true)) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            NSString *file = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/WCRefine/group-probe.plist"];
            if (![@{@"created":@(created), @"utf16Length":@(length)} writeToFile:file atomically:YES])
                probeDone.store(false);
        });
    }
}

// Explicit launch opt-in. Each process has its own private, bounded snapshot.
namespace {
NSString *QueryRoom() {
    static NSString *room = []() -> NSString * {
        NSString *value = NSProcessInfo.processInfo.environment[@"WCR_QUERY_ROOM"];
        return value && [[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[0-9]{1,24}@chatroom"] evaluateWithObject:value] ? value : nil;
    }();
    return room;
}

void RecordQuery(NSString *owner, NSString *peer, NSString *body, BOOL outgoing,
                 uint64_t mid, uint32_t created, NSString *directory) {
    // Main queue owns account selection. File work is serialized off the hook.
    static NSString *boundOwner;
    if (!owner.length || ![peer isEqual:owner]) return;
    if (!boundOwner) boundOwner = [owner copy];
    if (![owner isEqual:boundOwner]) return;
    static dispatch_queue_t queue = dispatch_queue_create("wcr.query", DISPATCH_QUEUE_SERIAL);
    dispatch_async(queue, ^{
        static NSMutableDictionary *rows;
        if (!rows) rows = [NSMutableDictionary new];
        if (rows[@(mid)]) return;
        rows[@(mid)] = @{@"time":@(created), @"outgoing":@(outgoing), @"text":body};
        if (rows.count > 500) {
            NSNumber *oldest = [rows keysSortedByValueUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                return [a[@"time"] compare:b[@"time"]];
            }].firstObject;
            [rows removeObjectForKey:oldest];
        }
        NSFileManager *fm = NSFileManager.defaultManager;
        if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES
            attributes:@{NSFilePosixPermissions:@0700} error:nil]) return;
        NSString *path = [directory stringByAppendingPathComponent:
            [NSString stringWithFormat:@"%d.json",getpid()]];
        NSData *data = [NSJSONSerialization dataWithJSONObject:
            @{@"room":QueryRoom(), @"messages":rows.allValues} options:0 error:nil];
        if ([data writeToFile:path atomically:YES])
            [fm setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:path error:nil];
    });
}
}

bool WCRQueryEnabled() { return QueryRoom() != nil; }

void WCRQueryObserve(uint64_t mid, uint32_t created, const std::string &from,
                     const std::string &to, const std::string &sender, const std::string &content) {
    if (!WCRQueryEnabled() || !mid || !created || content.empty() || content.size() >= 4096) return;
    BOOL outgoing = to == QueryRoom().UTF8String;
    if (!outgoing && from != QueryRoom().UTF8String) return;
    @autoreleasepool {
        NSString *peer = Text(outgoing ? from : to);
        NSString *body = Text(content);
        if (!outgoing && !sender.empty()) {
            NSString *prefix = [Text(sender) stringByAppendingString:@":\n"];
            if (prefix && [body hasPrefix:prefix]) body = [body substringFromIndex:prefix.length];
        }
        if (!body.length || !peer.length) return;
        dispatch_async(dispatch_get_main_queue(), ^{
            RecordQuery(WCRCurrentReplyAccount(), peer, body, outgoing, mid, created,
                [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/WCRGroupQuery"]);
        });
    }
}
