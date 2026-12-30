#import "WCRConsole.h"
#import "WCRRecallNotify.h"
#import <CommonCrypto/CommonHMAC.h>
#include <arpa/inet.h>
#include <fcntl.h>
#include <libproc.h>
#include <unistd.h>
#include <vector>

namespace {
// Bind to the session DB actually open in this process. In particular, don't
// infer the account from the most recently modified directory after a switch.
NSString *OpenAccount() {
    int bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nullptr, 0);
    if (bytes <= 0) return nil;
    std::vector<proc_fdinfo> fds(bytes / sizeof(proc_fdinfo) + 64);
    int capacity = (int)(fds.size() * sizeof(proc_fdinfo));
    bytes = proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, fds.data(), capacity);
    if (bytes <= 0 || bytes >= capacity) return nil;
    NSString *owner = nil;
    for (size_t i = 0; i < bytes / sizeof(proc_fdinfo); ++i) {
        if (fds[i].proc_fdtype != PROX_FDTYPE_VNODE) continue;
        char path[MAXPATHLEN];
        if (fcntl(fds[i].proc_fd, F_GETPATH, path) || !strstr(path, "/xwechat_files/")) continue;
        NSString *file = [NSString stringWithUTF8String:path];
        if (![file hasSuffix:@"/db_storage/session/session.db"]) continue;
        NSArray *parts = file.pathComponents;
        if (parts.count < 5 || ![parts[parts.count-5] isEqual:@"xwechat_files"]) continue;
        NSString *folder = parts[parts.count-4];
        NSRange suffix = [folder rangeOfString:@"_[a-fA-F0-9]{4,}$" options:NSRegularExpressionSearch];
        NSString *uid = suffix.location == NSNotFound ? folder : [folder substringToIndex:suffix.location];
        if (!uid.length || (owner && ![owner isEqual:uid])) return nil;
        owner = uid;
    }
    return owner;
}

enum : uint8_t { Read = 1, Send = 2, Delete = 4, Pending = 255 };

bool PositiveID(NSNumber *value) {
    return [value isKindOfClass:NSNumber.class] &&
        CFGetTypeID((__bridge CFTypeRef)value) == CFNumberGetTypeID() &&
        !CFNumberIsFloatType((__bridge CFNumberRef)value) &&
        value.longLongValue > 0;
}

uint8_t Perform(NSDictionary *request, NSString *owner, NSDate *deadline, void (^finish)(uint8_t)) {
    if (!owner.length || ![owner isEqual:request[@"account"]]) return 0;
    NSString *action = request[@"action"], *session = request[@"session"];
    if ([action isEqual:@"status"]) {
        bool images = WCRConsoleImagesReady(), text = WCRConsoleTextReady();
        return (WCRConsoleSessionsReady() ? Read | Delete : 0) |
               (text ? Send : 0) | (images ? WCRImageOriginal : 0) |
               (text && images ? WCRMediaSubmitted : 0);
    }
    if ([action isEqual:@"relaycheck"]) {
        NSString *marker = request[@"text"];
        if (![session isKindOfClass:NSString.class] || ![marker isKindOfClass:NSString.class] ||
            ![[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[A-Za-z0-9_-]{5,128}@weclaw"]
                 evaluateWithObject:session] ||
            ![[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"WCR-[0-9a-f]{32}"]
                 evaluateWithObject:marker]) return 0;
        return WCRConsoleSubmitText(session, marker);
    }
    if (![session isKindOfClass:NSString.class] || [session isEqual:owner] ||
        [session isEqual:@"filehelper"] ||
        ![[NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"[A-Za-z0-9_-]{5,128}|[0-9]{1,24}@chatroom"]
            evaluateWithObject:session]) return 0;
    if ([action isEqual:@"read"]) return WCRConsoleMarkRead(session) ? Read : 0;
    if ([action isEqual:@"deletechat"]) return WCRConsoleDeleteChat(session) ? Delete : 0;
    if ([action isEqual:@"loadimage"]) {
        NSNumber *serverID = request[@"serverID"];
        if (!PositiveID(serverID)) return 0;
        return WCRConsoleLoadImage(session, serverID.unsignedLongLongValue, ^{
            return deadline.timeIntervalSinceNow > 0 && [owner isEqual:OpenAccount()];
        }, finish) ? Pending : 0;
    }
    if ([action isEqual:@"forwardmedia"]) {
        NSString *source = request[@"source"];
        NSNumber *serverID = request[@"serverID"], *kind = request[@"kind"];
        if (!PositiveID(serverID) || !PositiveID(kind) ||
            (kind.longLongValue != 3 && kind.longLongValue != 43 && kind.longLongValue != 49) ||
            ![source isKindOfClass:NSString.class] ||
            (![source isEqual:@"filehelper"] && ![[NSPredicate predicateWithFormat:@"SELF MATCHES %@",
                @"[A-Za-z0-9_-]{5,128}@weclaw"] evaluateWithObject:source])) return 0;
        return WCRConsoleForwardMedia(source, serverID.unsignedLongLongValue, kind.unsignedIntValue, session, ^{
            return deadline.timeIntervalSinceNow > 0 && [owner isEqual:OpenAccount()];
        }, finish) ? Pending : 0;
    }
    if ([action isEqual:@"send"]) {
        NSString *body = request[@"text"];
        if (![body isKindOfClass:NSString.class] ||
            ![body stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet].length ||
            [body lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 4000 ||
            [body rangeOfString:@"\0"].location != NSNotFound) return 0;
        return WCRConsoleSubmitText(session, body);
    }
    return 0;
}

// One command per connection. Prove server identity before receiving any
// account or message data. Bind the request to a fresh server nonce.
void Serve(int fd, NSData *key) {
    timeval timeout{2, 0};
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    uint8_t challenge[65] = {}, reply[64];
    if (recv(fd, challenge + 1, 32, MSG_WAITALL) != 32) return;
    arc4random_buf(reply, 32);
    memcpy(challenge + 33, reply, 32);
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, challenge, sizeof(challenge), reply + 32);
    if (send(fd, reply, sizeof(reply), 0) != sizeof(reply)) return;
    uint32_t length;
    if (recv(fd, &length, 4, MSG_WAITALL) != 4) return;
    length = ntohl(length);
    if (!length || length > 32768) return;
    NSMutableData *data = [NSMutableData dataWithLength:33 + length];
    auto *bytes = (uint8_t *)data.mutableBytes;
    bytes[0] = 1;
    memcpy(bytes + 1, reply, 32);
    uint8_t tag[32], expected[32];
    if (recv(fd, tag, 32, MSG_WAITALL) != 32 ||
        recv(fd, bytes + 33, length, MSG_WAITALL) != length) return;
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, bytes, data.length, expected);
    if (timingsafe_bcmp(tag, expected, 32)) return;
    NSDictionary *request = [NSJSONSerialization JSONObjectWithData:
        [data subdataWithRange:NSMakeRange(33, length)] options:0 error:nil];
    if (![request isKindOfClass:NSDictionary.class]) return;
    __block uint8_t result = 0, imageResult = 0;
    dispatch_semaphore_t ready = dispatch_semaphore_create(0);
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    dispatch_sync(dispatch_get_main_queue(), ^{
        @try {
            try {
                if (deadline.timeIntervalSinceNow > 0) {
                    result = Perform(request, OpenAccount(), deadline, ^(uint8_t code) {
                        imageResult = code;
                        dispatch_semaphore_signal(ready);
                    });
                }
            } catch (...) { result = 0; }
        } @catch (NSException *) { result = 0; }
    });
    // Only the socket worker waits. The lookup callback needs the main queue.
    if (result == Pending) {
        if (dispatch_semaphore_wait(ready, dispatch_time(DISPATCH_TIME_NOW, 2500 * NSEC_PER_MSEC))) return;
        result = imageResult;
    }
    send(fd, &result, 1, 0);
}

bool Publish(NSString *directory, int port, NSData *key) {
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm createDirectoryAtPath:directory withIntermediateDirectories:YES
            attributes:@{NSFilePosixPermissions:@0700} error:nil]) return false;
    NSDictionary *attr = [fm attributesOfItemAtPath:directory error:nil];
    if (![attr[NSFileType] isEqual:NSFileTypeDirectory] || [attr[NSFileOwnerAccountID] unsignedIntValue] != getuid()
        || ([attr[NSFilePosixPermissions] intValue] & 077)) return false;
    NSString *file = [directory stringByAppendingPathComponent:
        [NSString stringWithFormat:@"%d.json", getpid()]];
    NSData *data = [NSJSONSerialization dataWithJSONObject:
        @{@"port":@(port), @"key":[key base64EncodedStringWithOptions:0]} options:0 error:nil];
    return [data writeToFile:file atomically:YES] &&
        [fm setAttributes:@{NSFilePosixPermissions:@0600} ofItemAtPath:file error:nil];
}

dispatch_source_t Start(NSString *directory) {
    int listener = socket(AF_INET, SOCK_STREAM, 0);
    if (listener < 0) return nil;
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    socklen_t size = sizeof(address);
    uint8_t secret[32];
    arc4random_buf(secret, sizeof(secret));
    NSData *key = [NSData dataWithBytes:secret length:sizeof(secret)];
    if (bind(listener, (sockaddr *)&address, size) || getsockname(listener, (sockaddr *)&address, &size)
        || listen(listener, 8) || fcntl(listener, F_SETFD, FD_CLOEXEC)
        || fcntl(listener, F_SETFL, O_NONBLOCK) || !Publish(directory, ntohs(address.sin_port), key)) {
        close(listener);
        return nil;
    }
    auto queue = dispatch_queue_create("wcr.console", DISPATCH_QUEUE_SERIAL);
    auto source = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, listener, 0, queue);
    dispatch_source_set_event_handler(source, ^{
        @autoreleasepool {
            int fd = accept(listener, nullptr, nullptr);
            if (fd < 0) return;
            if (!fcntl(fd, F_SETFL, 0) && !fcntl(fd, F_SETFD, FD_CLOEXEC)) Serve(fd, key);
            close(fd);
        }
    });
    dispatch_source_set_cancel_handler(source, ^{ close(listener); });
    dispatch_resume(source);
    return source;
}
}

void WCRConsoleStart() {
    static dispatch_source_t bridge;
    if (bridge || [NSUserDefaults.standardUserDefaults boolForKey:@"WCRConsoleDisabled"]) return;
    auto profile = WCRCurrentProcessProfile(nil);
    if (!profile || strcmp(profile->buildVersion, "270692")) return;
    bridge = Start([NSHomeDirectory() stringByAppendingPathComponent:@"Library/Caches/WCRConsole"]);
}
