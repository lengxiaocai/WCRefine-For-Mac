#import "WCRGroupLeaveMonitor.h"
#import "WCRLibcppString.h"
#import "WCRRecallNotify.h"
#import "WCRContactName.h"
#import "WCROriginalID.h"

#import <Foundation/Foundation.h>
#import <os/log.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>

#include <algorithm>
#include <cctype>
#include <atomic>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <memory>
#include <mutex>
#include <string>
#include <vector>

// 退群监控以 WCRMessageCapture 的观察者身份复用收口 Hook（该 Hook 由消息
// 捕获模块独占安装，观察者在 Hook 未装前注册也安全）。观察者契约：同步、
// 快速、不得抛异常。本模块在观察者回调里自行做类型门控与防御性读取。
//
// 群系统事件经过同一收口时有三种形态：10000 是灰字提示（「张三退出了群聊」），
// 10002 是原始 sysmsg XML（delchatroommember / sysmsgtemplate），49 是部分群
// 机器人/群助手发出的退群通知 appmsg。只认前两种时，实测的「检测到 F 退出本群」
// 会直接被丢掉。官方那句留在原文里，监控模板接在后面。有且只有一个真实用户名时，
// {name} 写成和进群提示一样的 $token$，挂在 tmpl_type_profile / link_profile 上，
// 名字才是蓝字、点得开资料页。这是 1.0.5 的做法。多人塞进同一条链接、或成员表
// 为空，微信渲染时会去读空记录并闪退，所以这两种退回普通灰字。49 的卡片外壳
// 画不了资料链接，改成 10000 再套这份模板。已经是 10002 的 sysmsg 保持原类型，
// 只改 template，避免把 XML 收成纯文本后解析器抛异常。
// 同一人 10 分钟内的文字通知只发一次。文字通知本身仍是纯文本。
// 零宽哨兵避免同一条消息再套一层。
constexpr uint32_t kSystemTipType = 10000;
constexpr uint32_t kSystemCommandType = 10002;
constexpr uint32_t kAppMessageType = 49;
// fromUsr，与 WCROriginalID 同一套字段。部分 XML 落在这里
// 而不是正文；只在该字段以 '<' 开头时才当作退群载荷。
constexpr uint64_t kCalibratedFromOffset = 0x18;
// 群消息的成员 wxid。系统退群灰字正文经常只有昵称，用户名在这里。
constexpr uint64_t kActualSenderOffset = 0x48;
constexpr size_t kMaxContentBytes = 65536;
constexpr size_t kMaxScanBytes = 0x200;
constexpr char kChatroomSuffix[] = "@chatroom";
constexpr size_t kChatroomSuffixLength = 9;
constexpr char kImChatroomSuffix[] = "@im.chatroom";
constexpr size_t kImChatroomSuffixLength = 12;
// 同一次退群的灰字、XML、群助手卡片可能隔几分钟才到齐。按消息自己的时间去重。
constexpr double kLeaveDedupSeconds = 600.0;

NSString *const kTemplateDefaultsKey = @"WCRefineMacGroupLeaveTemplate";
constexpr size_t kMaxTemplateBytes = 1000;
// 与撤回提示同一枚零宽字符。已经改写过的正文带上它，第二次经过收口就跳过。
constexpr const char *kLeaveSentinel = "\xE2\x80\x8B";

@protocol WCRPrivateFriendBridgeLookup <NSObject>
+ (BOOL)shouldConcealUsername:(NSString *)username;
+ (BOOL)isSelectedUsername:(NSString *)username;
@end

static BOOL WCRConcealsPrivateFriend(NSString *username) {
    if (!username.length) return NO;
    Class<WCRPrivateFriendBridgeLookup> bridge = NSClassFromString(@"WCRPrivateFriendBridge");
    return bridge ? [bridge shouldConcealUsername:username] : NO;
}

namespace {

std::atomic_bool gEnabled(false);
uint64_t gTypeOffset = 0;
uint64_t gContentOffset = 0;
uint64_t gCreateTimeSecOffset = 0;
uint64_t gCreateTimeMsOffset = 0;
uint64_t gServerIDOffset = 0;
uint64_t gFinalizedOffset = 0;
uint64_t gExtOffset = 0;

os_log_t WCRLeaveLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.wcrefine.mac", "plugin");
    });
    return log;
}

NSError *WCRLeaveError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.GroupLeave"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"退群监控错误"}];
}

bool IsAddressRangeReadable(const void *address, size_t length) {
    if (!address || length == 0) return false;
    uintptr_t current = reinterpret_cast<uintptr_t>(address);
    uintptr_t end = current + length;
    if (end < current) return false;

    while (current < end) {
        mach_vm_address_t region = static_cast<mach_vm_address_t>(current);
        mach_vm_size_t regionSize = 0;
        vm_region_basic_info_data_64_t info = {};
        mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t objectName = MACH_PORT_NULL;
        kern_return_t result = mach_vm_region(mach_task_self(),
                                              &region,
                                              &regionSize,
                                              VM_REGION_BASIC_INFO_64,
                                              reinterpret_cast<vm_region_info_t>(&info),
                                              &infoCount,
                                              &objectName);
        if (objectName != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), objectName);
        if (result != KERN_SUCCESS || regionSize == 0 ||
            region > current || (info.protection & VM_PROT_READ) == 0) {
            return false;
        }
        uintptr_t next = static_cast<uintptr_t>(region + regionSize);
        if (next <= current) return false;
        current = next;
    }
    return true;
}

std::string Trim(std::string value) {
    const char *whitespace = " \t\r\n";
    size_t first = value.find_first_not_of(whitespace);
    if (first == std::string::npos) return "";
    size_t last = value.find_last_not_of(whitespace);
    return value.substr(first, last - first + 1);
}

std::string StripCDATA(std::string value) {
    size_t start = value.find("<![CDATA[");
    if (start != std::string::npos) {
        size_t end = value.find("]]>", start + 9);
        if (end != std::string::npos) {
            return value.substr(start + 9, end - start - 9);
        }
    }
    return value;
}

std::string DecodeXMLEntities(std::string value) {
    struct Entity { const char *encoded; const char *decoded; };
    static const Entity entities[] = {
        {"&quot;", "\""}, {"&apos;", "'"}, {"&lt;", "<"},
        {"&gt;", ">"}, {"&amp;", "&"},
    };
    for (const auto &entity : entities) {
        size_t position = 0;
        while ((position = value.find(entity.encoded, position)) != std::string::npos) {
            value.replace(position, strlen(entity.encoded), entity.decoded);
            position += strlen(entity.decoded);
        }
    }
    return value;
}

std::string TagValue(const std::string &xml, const std::string &tag) {
    std::string open = "<" + tag + ">";
    std::string close = "</" + tag + ">";
    size_t start = xml.find(open);
    if (start == std::string::npos) return "";
    start += open.size();
    size_t end = xml.find(close, start);
    if (end == std::string::npos) return "";
    std::string value = xml.substr(start, end - start);
    return DecodeXMLEntities(Trim(StripCDATA(value)));
}

std::string FirstTagValue(const std::string &xml, const std::vector<std::string> &tags) {
    for (const auto &tag : tags) {
        std::string value = TagValue(xml, tag);
        if (!value.empty()) return value;
    }
    return "";
}

void TagAllValues(const std::string &xml, const std::string &tag, std::vector<std::string> *out) {
    std::string open = "<" + tag + ">";
    std::string close = "</" + tag + ">";
    size_t cursor = 0;
    while (true) {
        size_t start = xml.find(open, cursor);
        if (start == std::string::npos) break;
        start += open.size();
        size_t end = xml.find(close, start);
        if (end == std::string::npos) break;
        std::string value = DecodeXMLEntities(Trim(StripCDATA(xml.substr(start, end - start))));
        if (!value.empty()) out->push_back(value);
        cursor = end + close.size();
    }
}

bool ReadLibcppStringAt(const void *object, std::string &out) {
    const auto *bytes = reinterpret_cast<const uint8_t *>(object);
    if (!IsAddressRangeReadable(bytes, 24)) return false;
    WCRLibcppStringView view = WCRInspectLibcppString(bytes);
    if (!view.valid || !view.data) return false;
    if (view.length == 0) {
        out.clear();
        return true;
    }
    if (view.length > kMaxContentBytes ||
        (view.isLong && !IsAddressRangeReadable(view.data, view.length))) {
        return false;
    }
    out.assign(view.data, view.length);
    return true;
}

bool EndsWithChatroom(const std::string &value) {
    if (value.size() > kChatroomSuffixLength &&
        value.compare(value.size() - kChatroomSuffixLength,
                      kChatroomSuffixLength, kChatroomSuffix) == 0) {
        return true;
    }
    return value.size() > kImChatroomSuffixLength &&
           value.compare(value.size() - kImChatroomSuffixLength,
                         kImChatroomSuffixLength, kImChatroomSuffix) == 0;
}

std::string FindChatroomIDInMessage(const void *message) {
    const auto *base = reinterpret_cast<const uint8_t *>(message);
    for (size_t offset = 0; offset < kMaxScanBytes; offset += 8) {
        std::string value;
        if (!ReadLibcppStringAt(base + offset, value)) continue;
        if (EndsWithChatroom(value)) return value;
    }
    return "";
}

#pragma mark - 事件解析

struct Member {
    std::string id;
    std::string name;
    // 只有 <member><username> 或正文里的 wxid_ 能做资料链接。
    // 群助手卡片的「账号」不是这个字段，写进 link_profile 会查到空记录。
    bool serverUser = false;
};

struct GroupLeaveEvent {
    std::string who;
    std::string whoID;
    std::string groupID;
    std::string kind;       // quit / kicked / unknown
    std::string timeText;
    double epoch = 0;
    std::vector<Member> members;
};

bool ContainsAny(const std::string &text, const char *const *markers, size_t count, size_t *positionOut) {
    for (size_t i = 0; i < count; ++i) {
        size_t position = text.find(markers[i]);
        if (position != std::string::npos) {
            if (positionOut) *positionOut = position;
            return true;
        }
    }
    return false;
}

const char *const kQuitMarkers[] = {"退出了群聊", "退出群聊", "left the group"};
const char *const kKickMarkers[] = {"移出了群聊", "被移出群聊", "移除了群聊", "移出群聊"};
const char *const kAppLeaveTitleMarkers[] = {
    "退出本群", "退出了本群", "退群人员", "退群成员", "退出了群聊", "移出了群聊", "退出群聊"
};
const char *const kAppLeaveDesMarkers[] = {"退群时间", "退出时间", "移出时间"};

bool LooksLikeAppMessageLeave(const std::string &content) {
    if (content.find("revokemsg") != std::string::npos) return false;
    if (content.find("<appmsg") == std::string::npos) return false;
    std::string title = TagValue(content, "title");
    if (ContainsAny(title, kAppLeaveTitleMarkers,
                    sizeof(kAppLeaveTitleMarkers) / sizeof(kAppLeaveTitleMarkers[0]), nullptr)) {
        return true;
    }
    std::string des = TagValue(content, "des");
    return ContainsAny(des, kAppLeaveDesMarkers,
                       sizeof(kAppLeaveDesMarkers) / sizeof(kAppLeaveDesMarkers[0]), nullptr);
}

bool LooksLikeGroupLeave(const std::string &content) {
    // 撤回 XML 会原样嵌回被撤回的文本。一句「退出了群聊」被撤回时不能记成退群。
    if (content.find("revokemsg") != std::string::npos) return false;
    if (content.find("delchatroommember") != std::string::npos) return true;
    if (LooksLikeAppMessageLeave(content)) return true;
    return ContainsAny(content, kQuitMarkers, sizeof(kQuitMarkers) / sizeof(kQuitMarkers[0]), nullptr) ||
           ContainsAny(content, kKickMarkers, sizeof(kKickMarkers) / sizeof(kKickMarkers[0]), nullptr);
}

bool HasMemberTable(const std::string &content) {
    return content.find("<member>") != std::string::npos ||
           content.find("<username>") != std::string::npos;
}

std::string GroupIDFromPayload(const std::string &content, void *message) {
    const char *tags[] = {"session", "roomname", "chatroomname", "fromusername"};
    for (const char *tag : tags) {
        std::string value = TagValue(content, tag);
        if (EndsWithChatroom(value)) return value;
    }
    return FindChatroomIDInMessage(message);
}

bool ConsumeWrapped(std::string &value, const char *open, const char *close) {
    size_t openLength = strlen(open);
    size_t closeLength = strlen(close);
    if (value.size() < openLength + closeLength) return false;
    if (value.compare(0, openLength, open) != 0) return false;
    if (value.compare(value.size() - closeLength, closeLength, close) != 0) return false;
    value = Trim(value.substr(openLength, value.size() - openLength - closeLength));
    return true;
}

std::string StripOuterQuotes(std::string value) {
    value = Trim(value);
    if (ConsumeWrapped(value, "\"", "\"") || ConsumeWrapped(value, "'", "'")) return value;
    if (ConsumeWrapped(value, "“", "”") || ConsumeWrapped(value, "「", "」") ||
        ConsumeWrapped(value, "『", "』")) {
        return value;
    }
    return value;
}

// 「你将张三移出了群聊」的前缀是整句，不是被移出的人。先拿掉操作者，再剥引号。
std::string StripOperatorPrefix(std::string name) {
    name = Trim(name);
    const char *prefixes[] = {"你将", "你把"};
    for (const char *prefix : prefixes) {
        size_t length = strlen(prefix);
        if (name.compare(0, length, prefix) == 0) {
            name = Trim(name.substr(length));
            break;
        }
    }
    return StripOuterQuotes(name);
}

std::string WxidFromText(const std::string &text) {
    size_t start = text.find("wxid_");
    if (start == std::string::npos) return "";
    size_t end = start;
    while (end < text.size()) {
        unsigned char c = text[end];
        if (!(isalnum(c) || c == '_' || c == '-')) break;
        end++;
    }
    return text.substr(start, end - start);
}

std::string DisplayNameForSelf(const std::string &who) {
    // “你退出了群聊 / 你被移出群聊 / You left …” 一律归为本人事件。
    if (who.rfind("你", 0) == 0 || who.rfind("You", 0) == 0 || who.rfind("you", 0) == 0) {
        return "我";
    }
    return who;
}

std::string PlainDisplayName(const std::string &content, size_t marker) {
    std::string prefix = content.substr(0, marker);
    size_t line = prefix.rfind('\n');
    if (line != std::string::npos) prefix = prefix.substr(line + 1);
    prefix = StripOuterQuotes(Trim(prefix));
    // 标记落在 XML / 模板（$username$）里时，前缀不是人名。
    if (prefix.empty() || prefix.size() > 80 ||
        prefix.find('<') != std::string::npos ||
        prefix.find('>') != std::string::npos ||
        prefix.find('$') != std::string::npos) {
        return "未知成员";
    }
    std::string who = DisplayNameForSelf(StripOperatorPrefix(prefix));
    return who.empty() ? std::string("未知成员") : who;
}

std::string StripNoticePunctuation(std::string value) {
    value = Trim(value);
    while (!value.empty()) {
        if (value.back() == '!' || value.back() == '.' || value.back() == ',' || value.back() == ':') {
            value.pop_back();
            value = Trim(value);
            continue;
        }
        if (value.size() >= 3) {
            std::string suffix = value.substr(value.size() - 3);
            if (suffix == "！" || suffix == "。" || suffix == "，" || suffix == "：") {
                value.resize(value.size() - 3);
                value = Trim(value);
                continue;
            }
        }
        break;
    }
    return StripOuterQuotes(value);
}

std::string NameFromAppMessageLeave(const std::string &content) {
    std::string title = TagValue(content, "title");
    if (title.empty()) return "";

    // 「退群人员：昵称」「退群成员: 昵称」
    for (const char *prefix : {"退群人员", "退群成员"}) {
        size_t start = title.find(prefix);
        if (start == std::string::npos) continue;
        size_t colon = title.find_first_of(":：", start + strlen(prefix));
        if (colon != std::string::npos) {
            return StripNoticePunctuation(title.substr(colon + 1));
        }
    }

    // 「检测到 F 退出本群！」以及「F 退出了群聊」等 appmsg 标题。
    const char *markers[] = {"退出本群", "退出了本群", "退出了群聊", "移出了群聊", "退出群聊"};
    for (const char *marker : markers) {
        size_t position = title.find(marker);
        if (position == std::string::npos) continue;
        std::string name = title.substr(0, position);
        size_t detected = name.find("检测到");
        if (detected != std::string::npos) name = name.substr(detected + strlen("检测到"));
        return StripNoticePunctuation(name);
    }
    return "";
}

std::string ValueAfterLabel(const std::string &text, const std::vector<std::string> &labels) {
    for (const auto &label : labels) {
        size_t position = text.find(label);
        if (position == std::string::npos) continue;
        position += label.size();
        while (position < text.size() &&
               (text[position] == ' ' || text[position] == '\t' || text[position] == '\r' ||
                text[position] == '\n')) {
            position++;
        }
        size_t end = text.find_first_of("\r\n", position);
        std::string value = text.substr(position,
                                        end == std::string::npos ? std::string::npos : end - position);
        value = StripNoticePunctuation(value);
        if (!value.empty()) return value;
    }
    return "";
}

std::string AccountFromAppMessageLeave(const std::string &content) {
    std::string des = TagValue(content, "des");
    return ValueAfterLabel(des, {"账号：", "账号:", "微信号：", "微信号:", "ID：", "ID:"});
}

// 自动样式仍是群名片优先于微信昵称。退群卡片曾把联系人显示名（Dollar Max）写成链文，
// 群昵称（92-二手良民-渝）落在 displayname 里。指定样式才走统一名称解析。
std::string PreferredMemberName(const std::string &block) {
    std::string card = FirstTagValue(block, {"displayname", "displayName", "groupnickname",
                                              "groupNickname"});
    std::string nick = FirstTagValue(block, {"nickname", "nickName"});
    std::string id = TagValue(block, "username");
    @autoreleasepool {
        NSString *who = id.empty() ? nil : [NSString stringWithUTF8String:id.c_str()];
        NSString *cardText = card.empty() ? nil : [NSString stringWithUTF8String:card.c_str()];
        NSString *nickText = nick.empty() ? nil : [NSString stringWithUTF8String:nick.c_str()];
        WCRContactNameRemember(who, nil, cardText, nickText, nil);
        if (WCRContactNameCurrentStyle() != WCRContactNameStyleAuto) {
            NSString *resolved = WCRContactNameResolve(who, cardText, nickText, nil);
            if (resolved.length > 0) {
                const char *raw = resolved.UTF8String;
                if (raw && raw[0]) return raw;
            }
        }
    }
    if (!card.empty()) return card;
    return nick;
}

void CollectMembers(const std::string &xml,
                    const std::string &groupID,
                    std::vector<Member> *out) {
    size_t cursor = 0;
    while (true) {
        size_t blockStart = xml.find("<member>", cursor);
        if (blockStart == std::string::npos) break;
        size_t blockEnd = xml.find("</member>", blockStart);
        if (blockEnd == std::string::npos) break;
        std::string block = xml.substr(blockStart, blockEnd - blockStart);
        cursor = blockEnd + 9;
        std::string id = FirstTagValue(block, {"username", "userName"});
        if (id.empty() || id == groupID || EndsWithChatroom(id)) continue;
        std::string name = PreferredMemberName(block);
        out->push_back({id, name.empty() ? id : name, true});
    }

    if (out->empty()) {
        std::vector<std::string> ids;
        TagAllValues(xml, "username", &ids);
        for (const auto &id : ids) {
            if (id == groupID || EndsWithChatroom(id)) continue;
            out->push_back({id, id, true});
        }
    }
}

std::string JoinWithSeparator(const std::vector<std::string> &values) {
    std::string joined;
    for (const auto &value : values) {
        if (!joined.empty()) joined += "、";
        joined += value;
    }
    return joined;
}

std::string FormatEpoch(double epoch) {
    time_t sec = static_cast<time_t>(epoch);
    struct tm localTm = {};
    if (!localtime_r(&sec, &localTm)) return "";
    char buf[32] = {};
    snprintf(buf, sizeof(buf), "%04d-%02d-%02d %02d:%02d:%02d",
             localTm.tm_year + 1900, localTm.tm_mon + 1, localTm.tm_mday,
             localTm.tm_hour, localTm.tm_min, localTm.tm_sec);
    return std::string(buf);
}

double EpochFromPayload(const std::string &content, void *message) {
    std::string rawTime = TagValue(content, "createtime");
    if (!rawTime.empty()) {
        double epoch = strtod(rawTime.c_str(), nullptr);
        if (epoch > 1000000000000.0) epoch /= 1000.0;
        if (epoch > 0) return epoch;
    }
    // XML 没有 createtime 时用聊天消息自己的秒（270135 在 +0x114）。
    // 偏移为 0 的构建不猜，退回当前时间。
    if (message && gCreateTimeSecOffset != 0) {
        const auto *base = reinterpret_cast<const uint8_t *>(message);
        uint32_t seconds = 0;
        if (IsAddressRangeReadable(base + gCreateTimeSecOffset, sizeof(seconds))) {
            memcpy(&seconds, base + gCreateTimeSecOffset, sizeof(seconds));
            if (seconds > 0) return seconds;
        }
    }
    return [[NSDate date] timeIntervalSince1970];
}

bool ParseGroupLeaveEvent(const std::string &content, void *message, GroupLeaveEvent *out) {
    if (!LooksLikeGroupLeave(content)) return false;
    bool appMessage = content.find("<appmsg") != std::string::npos;

    // 群 ID：XML 的 session/roomname，其次在消息对象上扫描 @chatroom。
    out->groupID = GroupIDFromPayload(content, message);

    size_t kickPosition = 0;
    size_t quitPosition = 0;
    bool kicked = ContainsAny(content, kKickMarkers, sizeof(kKickMarkers) / sizeof(kKickMarkers[0]), &kickPosition);
    bool quit = ContainsAny(content, kQuitMarkers, sizeof(kQuitMarkers) / sizeof(kQuitMarkers[0]), &quitPosition);
    if (appMessage) {
        out->kind = "quit";
        Member member;
        member.name = NameFromAppMessageLeave(content);
        member.id = AccountFromAppMessageLeave(content);
        // 卡片「账号」经常不是用户名。只有 wxid_/gh_ 才挂资料链，别名会查到空记录。
        member.serverUser = member.id.rfind("wxid_", 0) == 0 || member.id.rfind("gh_", 0) == 0;
        if (!member.name.empty() || !member.id.empty()) out->members.push_back(member);
    } else if (kicked) {
        out->kind = "kicked";
    } else if (quit) {
        out->kind = "quit";
    } else {
        out->kind = "unknown";
    }

    // 有成员表时用人名，避免把整段 sysmsgtemplate 当成「谁」。
    if (!appMessage && HasMemberTable(content)) {
        CollectMembers(content, out->groupID, &out->members);
    } else if (!appMessage && (kicked || quit)) {
        size_t marker = kicked && quit ? MIN(kickPosition, quitPosition) : (kicked ? kickPosition : quitPosition);
        Member member;
        member.name = PlainDisplayName(content, marker);
        member.id = WxidFromText(content);
        member.serverUser = member.id.rfind("wxid_", 0) == 0;
        out->members.push_back(member);
    }
    if (out->members.empty()) {
        out->who = "未知成员";
    } else {
        std::vector<std::string> ids;
        std::vector<std::string> names;
        ids.reserve(out->members.size());
        names.reserve(out->members.size());
        for (const auto &member : out->members) {
            if (!member.id.empty()) ids.push_back(member.id);
            names.push_back(member.name.empty() ? member.id : member.name);
        }
        out->whoID = JoinWithSeparator(ids);
        out->who = names.empty() ? std::string("未知成员") : JoinWithSeparator(names);
    }

    out->epoch = EpochFromPayload(content, message);
    out->timeText = FormatEpoch(out->epoch);
    return true;
}

NSString *OwnedUTF8(const std::string &value) {
    if (value.empty()) return @"";
    NSString *text = [[NSString alloc] initWithBytes:value.data()
                                              length:value.size()
                                            encoding:NSUTF8StringEncoding];
    return text ?: @"";
}

#pragma mark - 灰字通知

bool ContainsProfileLink(const std::string &text) {
    return text.find("tmpl_type_profile") != std::string::npos ||
           text.find("link_profile") != std::string::npos;
}

bool AlreadyRewritten(const std::string &text) {
    return text.find(kLeaveSentinel) != std::string::npos;
}

bool CanProfileLink(const Member &member) {
    // 成员表 <username>、正文里的 wxid_，或 +0x48 的 wxid_/gh_。
    // 群助手卡片的普通「账号」不是这个字段。
    if (!member.serverUser || member.id.size() < 4 || member.id.size() > 64) return false;
    if (EndsWithChatroom(member.id)) return false;
    for (unsigned char c : member.id) {
        if (!std::isalnum(c) && c != '_' && c != '-') return false;
    }
    return true;
}

bool MemberLinkable(const Member &member) {
    return !member.id.empty() && !EndsWithChatroom(member.id);
}

// 单次扫描替换，用户填进 {time} 的正文里如果再出现 {name} 不会被展开。
std::string RenderLeaveTemplate(const std::string &name,
                                const std::string &timeText,
                                const std::string &wxid,
                                const std::string &groupID,
                                bool appendSentinel) {
    @autoreleasepool {
        NSString *tpl = WCRGroupLeaveStoredTemplate();
        NSDictionary<NSString *, NSString *> *vars = @{
            @"name": OwnedUTF8(name),
            @"time": OwnedUTF8(timeText),
            @"wxid": OwnedUTF8(wxid),
            @"group": OwnedUTF8(groupID),
        };
        NSMutableString *out = [NSMutableString string];
        NSUInteger cursor = 0;
        while (cursor < tpl.length) {
            NSRange open = [tpl rangeOfString:@"{"
                                      options:0
                                        range:NSMakeRange(cursor, tpl.length - cursor)];
            if (open.location == NSNotFound) {
                [out appendString:[tpl substringFromIndex:cursor]];
                break;
            }
            if (open.location > cursor) {
                [out appendString:[tpl substringWithRange:
                    NSMakeRange(cursor, open.location - cursor)]];
            }
            NSRange close = [tpl rangeOfString:@"}"
                                       options:0
                                         range:NSMakeRange(NSMaxRange(open),
                                                           tpl.length - NSMaxRange(open))];
            if (close.location == NSNotFound) {
                [out appendString:[tpl substringFromIndex:open.location]];
                break;
            }
            NSString *key = [tpl substringWithRange:
                NSMakeRange(NSMaxRange(open), close.location - NSMaxRange(open))];
            NSString *value = vars[key];
            if (value) {
                [out appendString:value];
                cursor = NSMaxRange(close);
            } else {
                [out appendString:@"{"];
                cursor = NSMaxRange(open);
            }
        }
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        for (NSString *line in [out componentsSeparatedByString:@"\n"]) {
            if ([line stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceCharacterSet]].length == 0) {
                continue;
            }
            [lines addObject:line];
        }
        NSString *full = [lines componentsJoinedByString:@"\n"];
        if (appendSentinel) {
            NSString *sentinel = [NSString stringWithUTF8String:kLeaveSentinel] ?: @"";
            full = [full stringByAppendingString:sentinel];
        }
        NSUInteger length = [full lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        const char *bytes = full.UTF8String;
        if (!bytes || length == NSNotFound) return "";
        return std::string(bytes, length);
    }
}

// 微信把正文放进 JSON 时用严格 UTF-8，遇到坏字节会抛 type_error.316 且无人捕获。
bool ValidUTF8(const std::string &value) {
    const auto *bytes = reinterpret_cast<const unsigned char *>(value.data());
    size_t index = 0;
    while (index < value.size()) {
        unsigned char lead = bytes[index];
        size_t need = 1;
        uint32_t codepoint = lead;
        if (lead <= 0x7F) {
            index++;
            continue;
        } else if ((lead & 0xE0) == 0xC0 && lead >= 0xC2) {
            need = 2;
            codepoint = lead & 0x1F;
        } else if ((lead & 0xF0) == 0xE0) {
            need = 3;
            codepoint = lead & 0x0F;
        } else if ((lead & 0xF8) == 0xF0 && lead <= 0xF4) {
            need = 4;
            codepoint = lead & 0x07;
        } else {
            return false;
        }
        if (index + need > value.size()) return false;
        for (size_t extra = 1; extra < need; extra++) {
            unsigned char cont = bytes[index + extra];
            if ((cont & 0xC0) != 0x80) return false;
            codepoint = (codepoint << 6) | (cont & 0x3F);
        }
        if (need == 3 && (codepoint < 0x800 || (codepoint >= 0xD800 && codepoint <= 0xDFFF))) {
            return false;
        }
        if (need == 4 && (codepoint < 0x10000 || codepoint > 0x10FFFF)) return false;
        index += need;
    }
    return true;
}

std::string UTF8Safe(const std::string &value) {
    if (ValidUTF8(value)) return value;
    std::string out;
    out.reserve(value.size());
    size_t index = 0;
    const auto *bytes = reinterpret_cast<const unsigned char *>(value.data());
    while (index < value.size()) {
        size_t remain = value.size() - index;
        for (size_t length = std::min<size_t>(remain, 4); length > 0; length--) {
            std::string piece(reinterpret_cast<const char *>(bytes + index), length);
            if (ValidUTF8(piece) && (length == 1 || static_cast<unsigned char>(piece[0]) >= 0x80)) {
                out += piece;
                index += length;
                break;
            }
            if (length == 1) index++;
        }
    }
    return out;
}

std::string NormalizeLeaveName(std::string name);

std::string CutAtLeaveMarker(const std::string &text) {
    const char *markers[] = {
        "退出了群聊", "退出群聊", "left the group",
        "移出了群聊", "被移出群聊", "移除了群聊", "移出群聊",
    };
    size_t best = std::string::npos;
    size_t bestLength = 0;
    for (const char *marker : markers) {
        size_t position = text.find(marker);
        if (position == std::string::npos) continue;
        if (best != std::string::npos && position >= best) continue;
        best = position;
        bestLength = strlen(marker);
    }
    if (best == std::string::npos) return Trim(text);
    return Trim(text.substr(0, best + bestLength));
}

// 官方灰字。XML 取 template 里的那句，纯文本取到「退出/移出了群聊」为止，丢掉后面的 wxid。
std::string VisibleOfficialLine(const std::string &content) {
    std::string templ = TagValue(content, "template");
    if (!templ.empty()) return CutAtLeaveMarker(templ);
    if (content.find('<') != std::string::npos) return "";
    return CutAtLeaveMarker(content);
}

// 官方 template 里的 $kickoutname$ 换成显示名。灰字没有链接表，占位符会原样露出来。
std::string ReplaceDollarTokens(std::string text, const std::string &name) {
    if (name.empty() || name.find('$') != std::string::npos) return text;
    size_t pos = 0;
    while (pos < text.size()) {
        size_t open = text.find('$', pos);
        if (open == std::string::npos) break;
        size_t close = text.find('$', open + 1);
        if (close == std::string::npos || close == open + 1) break;
        bool ident = true;
        for (size_t i = open + 1; i < close; i++) {
            unsigned char c = static_cast<unsigned char>(text[i]);
            if (!std::isalnum(c) && c != '_') {
                ident = false;
                break;
            }
        }
        if (!ident) {
            pos = open + 1;
            continue;
        }
        text.replace(open, close - open + 1, name);
        pos = open + name.size();
    }
    return text;
}

bool ValidToken(const std::string &token) {
    if (token.empty() || token.size() > 32) return false;
    for (unsigned char c : token) {
        if (!std::isalnum(c) && c != '_') return false;
    }
    return true;
}

std::string EscapeCDATA(const std::string &value) {
    std::string out;
    out.reserve(value.size());
    size_t cursor = 0;
    while (true) {
        size_t pos = value.find("]]>", cursor);
        if (pos == std::string::npos) {
            out.append(value, cursor, std::string::npos);
            break;
        }
        out.append(value, cursor, pos - cursor);
        out += "]]]]><![CDATA[>";
        cursor = pos + 3;
    }
    return out;
}

std::string AttributeNear(const std::string &xml, size_t anchor, const char *key) {
    size_t begin = anchor > 180 ? anchor - 180 : 0;
    size_t end = std::min(xml.size(), anchor + 180);
    std::string slice = xml.substr(begin, end - begin);
    std::string pattern = std::string(key) + "=\"";
    size_t pos = slice.find(pattern);
    if (pos == std::string::npos) return "";
    pos += pattern.size();
    size_t quote = slice.find('"', pos);
    if (quote == std::string::npos) return "";
    return slice.substr(pos, quote - pos);
}

// 沿用官方链接的名字（kickoutname / adder）。自造 leaver 时，Mac 对不上成员，
// 蓝字会显示成 Link。没有现成名字就用 kickoutname，这是退群模板本来就认的。
std::string ProfileLinkToken(const std::string &xml) {
    size_t pos = 0;
    while ((pos = xml.find("link_profile", pos)) != std::string::npos) {
        std::string name = AttributeNear(xml, pos, "name");
        if (ValidToken(name)) return name;
        pos += 12;
    }
    pos = 0;
    while ((pos = xml.find('$', pos)) != std::string::npos) {
        size_t end = xml.find('$', pos + 1);
        if (end == std::string::npos || end - pos > 40) {
            pos++;
            continue;
        }
        std::string name = xml.substr(pos + 1, end - pos - 1);
        if (ValidToken(name)) return name;
        pos = end + 1;
    }
    return "";
}

bool SetTagCDATA(std::string *xml, const char *tag, const std::string &body) {
    std::string openPrefix = std::string("<") + tag;
    std::string close = std::string("</") + tag + ">";
    size_t open = xml->find(openPrefix);
    if (open == std::string::npos) return false;
    size_t after = open + openPrefix.size();
    if (after < xml->size()) {
        char next = (*xml)[after];
        if (next != '>' && next != ' ' && next != '\t' && next != '\n' && next != '\r' && next != '/') {
            return false;
        }
    }
    size_t gt = xml->find('>', open);
    if (gt == std::string::npos) return false;
    size_t end = xml->find(close, gt);
    if (end == std::string::npos) return false;
    xml->replace(gt + 1, end - (gt + 1), "<![CDATA[" + EscapeCDATA(body) + "]]>");
    return true;
}

bool ReplaceMatchingTag(std::string *xml, const char *tag, const std::string &body) {
    std::string openPrefix = std::string("<") + tag;
    std::string close = std::string("</") + tag + ">";
    size_t cursor = 0;
    while (cursor < xml->size()) {
        size_t open = xml->find(openPrefix, cursor);
        if (open == std::string::npos) return false;
        size_t after = open + openPrefix.size();
        if (after < xml->size()) {
            char next = (*xml)[after];
            if (next != '>' && next != ' ' && next != '\t' && next != '\n' && next != '\r' && next != '/') {
                cursor = after;
                continue;
            }
        }
        size_t gt = xml->find('>', open);
        if (gt == std::string::npos) return false;
        size_t end = xml->find(close, gt);
        if (end == std::string::npos) return false;
        std::string inner = xml->substr(gt + 1, end - (gt + 1));
        bool matches = inner.find('$') != std::string::npos || LooksLikeGroupLeave(inner);
        if (!matches) {
            cursor = end + close.size();
            continue;
        }
        xml->replace(gt + 1, end - (gt + 1), "<![CDATA[" + EscapeCDATA(body) + "]]>");
        return true;
    }
    return false;
}

void ApplyPreferredNicknames(std::string *xml) {
    std::string rebuilt;
    size_t last = 0;
    size_t cursor = 0;
    bool changed = false;
    while (true) {
        size_t blockStart = xml->find("<member>", cursor);
        if (blockStart == std::string::npos) break;
        size_t blockEnd = xml->find("</member>", blockStart);
        if (blockEnd == std::string::npos) break;
        std::string block = xml->substr(blockStart, blockEnd - blockStart);
        std::string preferred = PreferredMemberName(block);
        if (!preferred.empty()) {
            std::string updated = block;
            if (!SetTagCDATA(&updated, "nickname", preferred)) {
                updated += "<nickname><![CDATA[" + EscapeCDATA(preferred) + "]]></nickname>";
            }
            rebuilt.append(*xml, last, blockStart - last);
            rebuilt += updated;
            last = blockEnd;
            changed = true;
        }
        cursor = blockEnd + 9;
    }
    if (changed) {
        rebuilt.append(*xml, last, std::string::npos);
        *xml = rebuilt;
    }
}

std::string EscapeXMLText(const std::string &value) {
    std::string out;
    out.reserve(value.size());
    for (unsigned char c : value) {
        if (c == '&') out += "&amp;";
        else if (c == '<') out += "&lt;";
        else if (c == '>') out += "&gt;";
        else out.push_back(static_cast<char>(c));
    }
    return out;
}

std::string MemberListXML(const std::vector<Member> &members) {
    std::string xml;
    for (const auto &member : members) {
        if (!CanProfileLink(member)) continue;
        std::string id = UTF8Safe(member.id);
        std::string name = UTF8Safe(member.name.empty() ? member.id : member.name);
        if (id.empty() || name.empty()) continue;
        xml += "<member><username>" + EscapeXMLText(id) +
               "</username><nickname>" + EscapeXMLText(name) +
               "</nickname></member>";
        break;
    }
    return xml;
}

std::string BuildProfileSysmsg(const std::string &body,
                               const std::string &token,
                               const std::vector<Member> &members) {
    std::string list = MemberListXML(members);
    if (list.empty() || !ValidToken(token)) return "";
    return "<sysmsg type=\"sysmsgtemplate\"><sysmsgtemplate>"
           "<content_template type=\"tmpl_type_profile\">"
           "<template><![CDATA[" + EscapeCDATA(body) + "]]></template>"
           "<link_list><link name=\"" + token + "\" type=\"link_profile\"><memberlist>" +
           list +
           "</memberlist></link></link_list>"
           "</content_template></sysmsgtemplate></sysmsg>";
}

void InjectProfileLink(std::string *xml,
                       const std::string &token,
                       const std::vector<Member> &members) {
    if (xml->find("link_profile") != std::string::npos) return;
    std::string list = MemberListXML(members);
    if (list.empty() || !ValidToken(token)) return;
    std::string link = "<link name=\"" + token + "\" type=\"link_profile\"><memberlist>" +
                       list + "</memberlist></link>";
    size_t listEnd = xml->find("</link_list>");
    if (listEnd != std::string::npos) {
        xml->insert(listEnd, link);
        return;
    }
    std::string wrapped = "<link_list>" + link + "</link_list>";
    const char *anchors[] = {"</content_template>", "</sysmsgtemplate>", "</sysmsg>"};
    for (const char *anchor : anchors) {
        size_t pos = xml->find(anchor);
        if (pos != std::string::npos) {
            xml->insert(pos, wrapped);
            return;
        }
    }
    *xml += wrapped;
}

// 官方那句里的人名换成 $token$。已有同一个占位符就不动，蓝字还是原来那条链接。
std::string OfficialLineForLink(const std::string &content,
                                const std::string &token,
                                const std::string &displayName) {
    std::string official = VisibleOfficialLine(content);
    std::string placeholder = "$" + token + "$";
    if (official.find(placeholder) != std::string::npos) return official;
    size_t pos = 0;
    while (pos < official.size()) {
        size_t open = official.find('$', pos);
        if (open == std::string::npos) break;
        size_t close = official.find('$', open + 1);
        if (close == std::string::npos || close == open + 1) break;
        bool ident = true;
        for (size_t i = open + 1; i < close; i++) {
            unsigned char c = static_cast<unsigned char>(official[i]);
            if (!std::isalnum(c) && c != '_') {
                ident = false;
                break;
            }
        }
        if (!ident) {
            pos = open + 1;
            continue;
        }
        official.replace(open, close - open + 1, placeholder);
        pos = open + placeholder.size();
    }
    if (!displayName.empty() && official.find(placeholder) == std::string::npos) {
        size_t namePos = official.find(displayName);
        if (namePos != std::string::npos) {
            official.replace(namePos, displayName.size(), placeholder);
        }
    }
    return official;
}

std::string RenderedPayload(const std::string &content, const GroupLeaveEvent &event) {
    std::string name = UTF8Safe(event.who);
    // 认不出人就不改原文。官方系统灰字留着，避免空名字把整段吃掉。
    // NormalizeLeaveName 会去掉空格，只用来判断空名，显示仍保留「Dollar Max」。
    if (NormalizeLeaveName(name).empty()) return content;

    std::vector<Member> linked;
    for (const auto &member : event.members) {
        if (CanProfileLink(member)) linked.push_back(member);
    }
    // 一条资料链接只放一个人。多人或没有用户名时退回普通灰字。
    bool canLink = linked.size() == 1;
    std::string token;
    if (canLink) {
        token = ProfileLinkToken(content);
        if (!ValidToken(token)) token = "kickoutname";
    }
    std::string nameForTemplate = canLink ? ("$" + token + "$") : name;
    std::string monitor = RenderLeaveTemplate(nameForTemplate, event.timeText, event.whoID,
                                              event.groupID, true);
    if (monitor.empty() || ContainsProfileLink(monitor)) return content;

    std::string displayName = name;
    if (canLink && !linked[0].name.empty()) displayName = UTF8Safe(linked[0].name);
    std::string official = canLink ? OfficialLineForLink(content, token, displayName)
                                   : ReplaceDollarTokens(VisibleOfficialLine(content), name);
    std::string body = official.empty() ? monitor : official + "\n" + monitor;
    if (!canLink) return body;

    std::string built = BuildProfileSysmsg(body, token, linked);
    if (built.empty()) return body;

    bool existingLink = content.find("link_profile") != std::string::npos &&
                        content.find("<appmsg") == std::string::npos;
    if (!existingLink) return built;

    std::string xml = content;
    ApplyPreferredNicknames(&xml);
    bool replaced = ReplaceMatchingTag(&xml, "template", body);
    replaced = ReplaceMatchingTag(&xml, "text", body) || replaced;
    if (!replaced) return built;
    InjectProfileLink(&xml, token, linked);
    if (xml.find(kLeaveSentinel) == std::string::npos) xml += kLeaveSentinel;
    return xml;
}

struct LeaveSlot {
    void *address;
    std::string text;
};

void CollectLeaveSlots(const uint8_t *base, uint32_t messageType, std::vector<LeaveSlot> *out) {
    if (gContentOffset != 0) {
        std::string content;
        void *slot = const_cast<uint8_t *>(base + gContentOffset);
        if (ReadLibcppStringAt(slot, content)) out->push_back({slot, std::move(content)});
    }
    // type 49 的 +0x18 是 appmsg 模板串，不是群 ID/正文副本；改写它会把会话归属弄坏。
    if (messageType == kAppMessageType) return;
    void *fromSlot = const_cast<uint8_t *>(base + kCalibratedFromOffset);
    if (gContentOffset == kCalibratedFromOffset) return;
    std::string from;
    if (ReadLibcppStringAt(fromSlot, from) && !from.empty() && from[0] == '<') {
        out->push_back({fromSlot, std::move(from)});
    }
}

void AssignLeaveText(void *slot, const std::string &value) {
    std::string safe = UTF8Safe(value);
    if (!slot || safe.empty()) return;
    if (!IsAddressRangeReadable(slot, sizeof(std::string))) return;
    auto *text = reinterpret_cast<std::string *>(slot);
    if (text->find(kLeaveSentinel) != std::string::npos) return;
    text->assign(safe);
}

bool AssignFromUser(void *message, const std::string &groupID) {
    if (!message || groupID.empty()) return false;
    auto *base = reinterpret_cast<uint8_t *>(message);
    void *slot = base + kCalibratedFromOffset;
    std::string current;
    if (!ReadLibcppStringAt(slot, current)) return false;
    reinterpret_cast<std::string *>(slot)->assign(groupID);
    return true;
}

bool AssignMessageType(void *message, uint32_t type) {
    if (!message || gTypeOffset == 0) return false;
    auto *base = reinterpret_cast<uint8_t *>(message);
    if (!IsAddressRangeReadable(base + gTypeOffset, sizeof(type))) return false;
    memcpy(base + gTypeOffset, &type, sizeof(type));
    return true;
}

uint64_t ReadMessageServerID(const void *message) {
    if (!message || gServerIDOffset == 0) return 0;
    const auto *base = reinterpret_cast<const uint8_t *>(message);
    uint64_t serverID = 0;
    if (!IsAddressRangeReadable(base + gServerIDOffset, sizeof(serverID))) return 0;
    memcpy(&serverID, base + gServerIDOffset, sizeof(serverID));
    return serverID;
}

uint64_t ReadMessageCreateTimeMs(const void *message) {
    if (!message || gCreateTimeMsOffset == 0) return 0;
    const auto *base = reinterpret_cast<const uint8_t *>(message);
    uint64_t ms = 0;
    if (!IsAddressRangeReadable(base + gCreateTimeMsOffset, sizeof(ms))) return 0;
    memcpy(&ms, base + gCreateTimeMsOffset, sizeof(ms));
    return ms;
}

bool IsMessageFinalized(const void *message) {
    if (!message || gFinalizedOffset == 0) return false;
    const auto *base = reinterpret_cast<const uint8_t *>(message);
    uint8_t flag = 0;
    if (!IsAddressRangeReadable(base + gFinalizedOffset, sizeof(flag))) return false;
    memcpy(&flag, base + gFinalizedOffset, sizeof(flag));
    return flag != 0;
}

void ClearMessageFinalized(void *message) {
    if (!message || gFinalizedOffset == 0) return;
    auto *base = reinterpret_cast<uint8_t *>(message);
    if (!IsAddressRangeReadable(base + gFinalizedOffset, 1)) return;
    base[gFinalizedOffset] = 0;
}

// 群助手 49 号卡片转成 10000 灰字前，messagePrepare 已把 AppMsgExt 写进 ext 槽位。
// 不清掉旧的 shared_ptr<IMsgExt>，收口函数里的 ensure_ext 会直接返回，
// 后续 displayText 对 AppMsgExt 做 dynamic_cast<SystemMsgExt*> 拿到空指针而变空白。
void ResetMessageExt(void *message) {
    if (!message || gExtOffset == 0) return;
    auto *base = reinterpret_cast<uint8_t *>(message);
    void *slot = base + gExtOffset;
    if (!IsAddressRangeReadable(slot, sizeof(std::shared_ptr<void>))) return;
    reinterpret_cast<std::shared_ptr<void> *>(slot)->reset();
}

void ResolveExtGeometry(const WCRPatchProfile *profile,
                        uint64_t *finalizedOut,
                        uint64_t *extOut) {
    uint64_t finalized = 0;
    uint64_t ext = 0;
    if (profile && profile->buildVersion) {
        if (strcmp(profile->buildVersion, "270860") == 0 ||
            strcmp(profile->buildVersion, "270861") == 0) {
            finalized = 0x248;
            ext = 0x210;
        } else if (strcmp(profile->buildVersion, "270604") == 0 ||
                   strcmp(profile->buildVersion, "270627") == 0 ||
                   strcmp(profile->buildVersion, "270690") == 0 ||
                   strcmp(profile->buildVersion, "270691") == 0 ||
                   strcmp(profile->buildVersion, "270692") == 0) {
            finalized = 0x240;
            ext = 0x208;
        }
    }
    if (finalized == 0 && profile) {
        // 4.2.x arm64 收口首条指令为 ldrb w8, [x0, #finalized]，次条为 orn w8, w1, w8。
        const uint32_t p0 = profile->messageFinalizerPrologue[0];
        const uint32_t p1 = profile->messageFinalizerPrologue[1];
        if ((p0 & 0xFFC003FFu) == 0x39400008u && p1 == 0x2A280028u) {
            uint64_t decoded = (p0 >> 10) & 0xFFFu;
            if (decoded >= 0x200) {
                finalized = decoded;
                ext = decoded - 0x38;
            }
        }
    }
    if (finalizedOut) *finalizedOut = finalized;
    if (extOut) *extOut = ext;
}

#pragma mark - 同一次退群只提示一条

enum class LeaveClaim {
    Fresh,
    Replay,
    Upgrade,
    Duplicate,
};

struct SeenLeave {
    std::string groupID;
    std::string kind;   // id / name
    std::string value;
    double epoch = 0;
    bool linked = false;
    uint64_t serverID = 0;
    uint64_t createTimeMs = 0;
    uint32_t messageType = 0;
};

struct CachedCommandMember {
    std::string groupID;
    std::string normalizedName;
    Member member;
    double epoch = 0;
};

std::mutex gSeenMutex;
std::vector<SeenLeave> gSeenLeaves;
std::vector<CachedCommandMember> gRecentCommandMembers;

std::string NormalizeLeaveName(std::string name) {
    std::string out;
    out.reserve(name.size());
    for (size_t i = 0; i < name.size();) {
        if (name.compare(i, 3, "\xE2\x80\x8B") == 0) {
            i += 3;
            continue;
        }
        unsigned char c = static_cast<unsigned char>(name[i]);
        if (c == ' ' || c == '\t' || c == '\n' || c == '\r') {
            i++;
            continue;
        }
        out.push_back(name[i]);
        i++;
    }
    if (out == "未知成员") return "";
    return out;
}

bool SameLeaveMoment(double left, double right) {
    if (left <= 0 || right <= 0) return false;
    double gap = left - right;
    if (gap < 0) gap = -gap;
    return gap <= kLeaveDedupSeconds;
}

void PruneSeenLeaves() {
    if (gSeenLeaves.size() > 128) {
        gSeenLeaves.erase(gSeenLeaves.begin(), gSeenLeaves.end() - 128);
    }
    if (gRecentCommandMembers.size() > 32) {
        gRecentCommandMembers.erase(gRecentCommandMembers.begin(),
                                    gRecentCommandMembers.end() - 32);
    }
}

void RememberCommandMembers(const GroupLeaveEvent &event) {
    std::lock_guard<std::mutex> lock(gSeenMutex);
    PruneSeenLeaves();
    for (const auto &member : event.members) {
        if (!CanProfileLink(member)) continue;
        std::string norm = NormalizeLeaveName(member.name);
        if (norm.empty()) continue;
        bool updated = false;
        for (auto &item : gRecentCommandMembers) {
            if (item.groupID == event.groupID && item.normalizedName == norm &&
                SameLeaveMoment(item.epoch, event.epoch)) {
                item.member = member;
                item.epoch = event.epoch;
                updated = true;
                break;
            }
        }
        if (!updated) {
            gRecentCommandMembers.push_back({event.groupID, norm, member, event.epoch});
        }
    }
}

void EnrichFromCommandMembers(GroupLeaveEvent *event) {
    if (!event) return;
    for (const auto &member : event->members) {
        if (CanProfileLink(member)) return;
    }
    if (event->members.size() > 1) return;
    std::string norm = NormalizeLeaveName(event->who);
    if (norm.empty()) return;

    std::lock_guard<std::mutex> lock(gSeenMutex);
    for (auto it = gRecentCommandMembers.rbegin(); it != gRecentCommandMembers.rend(); ++it) {
        if (it->normalizedName != norm) continue;
        if (!SameLeaveMoment(event->epoch, it->epoch)) continue;
        if (!event->groupID.empty() && !it->groupID.empty() &&
            event->groupID != it->groupID) {
            continue;
        }
        if (event->members.empty()) {
            event->members.push_back(it->member);
        } else {
            event->members[0].id = it->member.id;
            event->members[0].serverUser = true;
            if (event->members[0].name.empty()) event->members[0].name = it->member.name;
        }
        if (event->whoID.empty()) event->whoID = it->member.id;
        return;
    }
}

bool SameMessageInstance(const SeenLeave &item,
                         uint64_t serverID,
                         uint64_t createTimeMs,
                         uint32_t messageType) {
    if (serverID != 0 && item.serverID != 0) {
        return item.serverID == serverID;
    }
    if (serverID == 0 && item.serverID == 0 &&
        createTimeMs != 0 && item.createTimeMs != 0) {
        return item.createTimeMs == createTimeMs && item.messageType == messageType;
    }
    return false;
}

bool SeenLeaveMatches(const SeenLeave &item, const std::string &group,
                      const std::string &kind, const std::string &value, double epoch) {
    if (value.empty() || item.kind != kind || item.value != value) return false;
    if (!SameLeaveMoment(epoch, item.epoch)) return false;
    if (!group.empty() && !item.groupID.empty() && group != item.groupID) return false;
    return true;
}

bool SeenLeaveValue(const std::string &group, const std::string &kind,
                    const std::string &value, double epoch) {
    if (value.empty()) return false;
    for (const auto &item : gSeenLeaves) {
        if (SeenLeaveMatches(item, group, kind, value, epoch)) return true;
    }
    return false;
}

bool SeenLeaveIsReplay(const std::string &group, const std::string &kind,
                       const std::string &value, double epoch,
                       uint64_t serverID, uint64_t createTimeMs, uint32_t messageType) {
    if (value.empty()) return false;
    for (const auto &item : gSeenLeaves) {
        if (SeenLeaveMatches(item, group, kind, value, epoch) &&
            SameMessageInstance(item, serverID, createTimeMs, messageType)) {
            return true;
        }
    }
    return false;
}

bool SeenLeaveWasLinked(const std::string &group, const std::string &kind,
                        const std::string &value, double epoch) {
    for (const auto &item : gSeenLeaves) {
        if (SeenLeaveMatches(item, group, kind, value, epoch) && item.linked) return true;
    }
    return false;
}

void MarkLeaveLinked(const std::string &group, const std::string &kind,
                     const std::string &value, double epoch) {
    for (auto &item : gSeenLeaves) {
        if (SeenLeaveMatches(item, group, kind, value, epoch)) item.linked = true;
    }
}

void RememberLeaveValue(const std::string &group, const std::string &kind,
                        const std::string &value, double epoch, bool linked,
                        uint64_t serverID, uint64_t createTimeMs, uint32_t messageType) {
    if (value.empty()) return;
    for (auto &item : gSeenLeaves) {
        if (!SeenLeaveMatches(item, group, kind, value, epoch)) continue;
        if (SameMessageInstance(item, serverID, createTimeMs, messageType) ||
            (serverID == 0 && item.serverID == 0 &&
             createTimeMs == 0 && item.createTimeMs == 0)) {
            if (linked) item.linked = true;
            return;
        }
    }
    gSeenLeaves.push_back({group, kind, value, epoch, linked, serverID, createTimeMs, messageType});
}

// 微信只渲染带 <sysmsgtemplate> / <template> 的 10002。纯 delchatroommember 是后台
// 同步指令，不进聊天气泡；改写它会打断微信自身成员同步，占位还会把随后到来的 10000 灰字吞空。
bool IsHiddenSystemCommand(uint32_t messageType, const std::vector<LeaveSlot> &slots) {
    if (messageType != kSystemCommandType) return false;
    bool matchedLeave = false;
    for (const auto &slot : slots) {
        if (AlreadyRewritten(slot.text) || !LooksLikeGroupLeave(slot.text)) continue;
        matchedLeave = true;
        if (slot.text.find("<sysmsgtemplate") != std::string::npos ||
            slot.text.find("<template") != std::string::npos) {
            return false;
        }
    }
    return matchedLeave;
}

bool TrustedAccountID(const std::string &id) {
    if (id.rfind("wxid_", 0) != 0 && id.rfind("gh_", 0) != 0) return false;
    if (id.size() < 4 || id.size() > 64 || EndsWithChatroom(id)) return false;
    for (unsigned char c : id) {
        if (!std::isalnum(c) && c != '_' && c != '-') return false;
    }
    return true;
}

std::string ActualSenderID(const void *message) {
    if (!message) return "";
    std::string value;
    const auto *base = reinterpret_cast<const uint8_t *>(message);
    if (!ReadLibcppStringAt(base + kActualSenderOffset, value)) return "";
    return value;
}

// 灰字经常只有「阿远退出了群聊」，用户名在 +0x48。已经有成员表账号时不覆盖。
void ApplyActualSender(GroupLeaveEvent *event, const std::string &sender) {
    if (!event || !TrustedAccountID(sender) || sender == event->groupID) return;
    @autoreleasepool {
        NSString *selfID = WCROriginalIDSelfWXID();
        const char *selfBytes = selfID.UTF8String;
        if (selfBytes && sender == selfBytes) return;
    }
    for (const auto &member : event->members) {
        if (CanProfileLink(member)) return;
    }
    if (event->members.size() > 1) return;
    if (event->members.empty()) {
        std::string name = NormalizeLeaveName(event->who);
        if (name.empty()) name = sender;
        event->members.push_back({sender, name, true});
    } else if (event->members[0].id.empty() || !event->members[0].serverUser) {
        event->members[0].id = sender;
        event->members[0].serverUser = true;
    }
    if (event->whoID.empty()) event->whoID = sender;
}

bool EventCanProfileLink(const GroupLeaveEvent &event) {
    int linkable = 0;
    for (const auto &member : event.members) {
        if (CanProfileLink(member)) linkable++;
    }
    return linkable == 1;
}

std::string MemberDisplayName(const Member &member) {
    std::string name = NormalizeLeaveName(member.name);
    if (name.empty() || name == member.id) return "";
    return name;
}

// 同一群、消息时间相差 10 分钟内，显示名或账号对上过，就是同一次退群。
// 用消息自己的时间，不用当前时钟：收口晚了，按当前时钟会把早已分开的几条一起放行。
// 同一条消息从数据库重载或再次进入收口时（同 serverID / 同本地毫秒时间戳），按重放放行
// 重新渲染但不重复发文字通知，避免把原本应该显示的灰字擦成空白。
// 有新人时仍提示，避免「A 已提示、随后 A 和 B 被一起移出」把 B 吞掉。
LeaveClaim ClaimLeaveNotice(const GroupLeaveEvent &event,
                            uint64_t serverID,
                            uint64_t createTimeMs,
                            uint32_t messageType) {
    struct Identity {
        std::string id;
        std::string name;
    };
    std::vector<Identity> people;
    for (const auto &member : event.members) {
        std::string name = MemberDisplayName(member);
        std::string id = member.id;
        if (id.empty() && name.empty()) continue;
        people.push_back({id, name});
    }
    std::string who = NormalizeLeaveName(event.who);
    if (people.empty() && !who.empty()) {
        people.push_back({"", who});
    }

    std::lock_guard<std::mutex> lock(gSeenMutex);
    PruneSeenLeaves();
    int comparable = 0;
    bool allSeen = true;
    bool isReplay = false;
    for (const auto &person : people) {
        bool hasID = !person.id.empty();
        bool hasName = !person.name.empty();
        if (!hasID && !hasName) continue;
        comparable++;
        bool idSeen = hasID && SeenLeaveValue(event.groupID, "id", person.id, event.epoch);
        bool nameSeen = hasName && SeenLeaveValue(event.groupID, "name", person.name, event.epoch);
        if (!(idSeen || nameSeen)) allSeen = false;
        if ((hasID && SeenLeaveIsReplay(event.groupID, "id", person.id, event.epoch,
                                        serverID, createTimeMs, messageType)) ||
            (hasName && SeenLeaveIsReplay(event.groupID, "name", person.name, event.epoch,
                                          serverID, createTimeMs, messageType))) {
            isReplay = true;
        }
    }
    if (!who.empty() && SeenLeaveValue(event.groupID, "name", who, event.epoch)) {
        comparable++;
        // who 已经提示过，这一条就是重复，即使成员表里还有一个对不上的别名。
        allSeen = true;
        if (SeenLeaveIsReplay(event.groupID, "name", who, event.epoch,
                              serverID, createTimeMs, messageType)) {
            isReplay = true;
        }
    }
    if (comparable == 0) return LeaveClaim::Fresh;
    bool incomingLink = EventCanProfileLink(event);
    if (isReplay) {
        if (incomingLink) {
            for (const auto &person : people) {
                MarkLeaveLinked(event.groupID, "id", person.id, event.epoch);
                MarkLeaveLinked(event.groupID, "name", person.name, event.epoch);
            }
            if (!who.empty()) MarkLeaveLinked(event.groupID, "name", who, event.epoch);
        }
        return LeaveClaim::Replay;
    }
    // 先到的灰字没有用户名时，后面那条带资料链的不要吞掉，名字才能点开。
    if (allSeen) {
        if (!incomingLink) return LeaveClaim::Duplicate;
        bool priorLinked = false;
        for (const auto &person : people) {
            if (!person.id.empty() &&
                SeenLeaveWasLinked(event.groupID, "id", person.id, event.epoch)) {
                priorLinked = true;
            }
            if (!person.name.empty() &&
                SeenLeaveWasLinked(event.groupID, "name", person.name, event.epoch)) {
                priorLinked = true;
            }
        }
        if (!who.empty() &&
            SeenLeaveWasLinked(event.groupID, "name", who, event.epoch)) {
            priorLinked = true;
        }
        if (priorLinked) return LeaveClaim::Duplicate;
        for (const auto &person : people) {
            MarkLeaveLinked(event.groupID, "id", person.id, event.epoch);
            MarkLeaveLinked(event.groupID, "name", person.name, event.epoch);
            RememberLeaveValue(event.groupID, "id", person.id, event.epoch, true,
                               serverID, createTimeMs, messageType);
            RememberLeaveValue(event.groupID, "name", person.name, event.epoch, true,
                               serverID, createTimeMs, messageType);
        }
        if (!who.empty()) {
            MarkLeaveLinked(event.groupID, "name", who, event.epoch);
            RememberLeaveValue(event.groupID, "name", who, event.epoch, true,
                               serverID, createTimeMs, messageType);
        }
        return LeaveClaim::Upgrade;
    }

    for (const auto &person : people) {
        RememberLeaveValue(event.groupID, "id", person.id, event.epoch, incomingLink,
                           serverID, createTimeMs, messageType);
        RememberLeaveValue(event.groupID, "name", person.name, event.epoch, incomingLink,
                           serverID, createTimeMs, messageType);
    }
    if (!who.empty()) {
        RememberLeaveValue(event.groupID, "name", who, event.epoch, incomingLink,
                           serverID, createTimeMs, messageType);
    }
    return LeaveClaim::Fresh;
}

// 短于 23 字节会落进短字符串。微信再按严格 UTF-8 编 JSON 时会读到尾部垃圾。
std::string HiddenLeaveText() {
    std::string hidden(24, ' ');
    hidden += kLeaveSentinel;
    return hidden;
}

void EraseTagBlock(std::string *xml, const char *open, const char *close) {
    size_t openLength = strlen(open);
    size_t closeLength = strlen(close);
    while (true) {
        size_t start = xml->find(open);
        if (start == std::string::npos) return;
        size_t end = xml->find(close, start + openLength);
        if (end == std::string::npos) return;
        xml->erase(start, end + closeLength - start);
    }
}

// 同一人后面的那几条不再写监控模板。明文收成空格；10002 只把正文改成空格并拆掉
// 资料链接，不改消息类型，也不把 XML 换成非 XML。空的 link_profile 会在渲染时闪退。
void HideDuplicateLeave(void *message, uint32_t messageType,
                        const std::vector<LeaveSlot> &slots,
                        const std::string &groupID) {
    const std::string hidden = HiddenLeaveText();
    bool hideApp = false;
    bool mutated = false;
    for (const auto &slot : slots) {
        if (AlreadyRewritten(slot.text) || !LooksLikeGroupLeave(slot.text)) continue;
        if (slot.text.find('<') == std::string::npos) {
            if (messageType == kSystemCommandType) continue;
            AssignLeaveText(slot.address, hidden);
            mutated = true;
            continue;
        }
        if (messageType == kAppMessageType) {
            AssignLeaveText(slot.address, hidden);
            hideApp = true;
            mutated = true;
            continue;
        }
        std::string xml = slot.text;
        bool replaced = ReplaceMatchingTag(&xml, "template", " ");
        replaced = ReplaceMatchingTag(&xml, "text", " ") || replaced;
        if (!replaced) continue;
        EraseTagBlock(&xml, "<link_list>", "</link_list>");
        if (xml.find(kLeaveSentinel) == std::string::npos) xml += kLeaveSentinel;
        AssignLeaveText(slot.address, xml);
        mutated = true;
    }
    if (hideApp) {
        AssignMessageType(message, kSystemTipType);
        ResetMessageExt(message);
        if (!groupID.empty()) AssignFromUser(message, groupID);
    }
    if (mutated) {
        if (!hideApp && IsMessageFinalized(message)) ResetMessageExt(message);
        ClearMessageFinalized(message);
    }
}

}  // namespace

// 捕获点观察者回调：每条进入收口函数的消息都会经过这里。先认 10000/10002/49，
// 再认退群文案。官方那句保留，监控接在后面；有一个真实用户名时名字做成资料链接。
// 正文里已有哨兵就不再接。同一人 10 分钟内只留第一条监控提示，后面的明文和 XML
// 收掉，不再各发一条。文字通知同样只发一次。
// 任何异常都必须吞掉——绝不能让解析器带病运行。
extern "C" void WCRGroupLeaveOnMessage(const void *message) {
    if (!message || !gEnabled.load()) return;

    const auto *base = reinterpret_cast<const uint8_t *>(message);
    uint32_t messageType = 0;
    if (!IsAddressRangeReadable(base + gTypeOffset, sizeof(messageType))) return;
    memcpy(&messageType, base + gTypeOffset, sizeof(messageType));
    if (messageType != kSystemTipType && messageType != kSystemCommandType &&
        messageType != kAppMessageType) return;

    @autoreleasepool {
        try {
            std::vector<LeaveSlot> slots;
            CollectLeaveSlots(base, messageType, &slots);

            bool hiddenCommand = IsHiddenSystemCommand(messageType, slots);

            std::vector<Member> borrowed;
            bool borrowedFromTable = false;
            GroupLeaveEvent noticeEvent;
            bool haveNotice = false;
            int noticeRank = -1;
            std::string convertedGroupID;
            bool anyRewritten = false;
            bool wroteProfile = false;
            // 同一人 10 分钟内只保留第一条监控提示。后面的灰字、XML、群助手卡片
            // 收掉，避免聊天里连出好几条「检测有人逃离此群」。
            bool notify = true;
            for (const auto &slot : slots) {
                if (AlreadyRewritten(slot.text) || !LooksLikeGroupLeave(slot.text)) continue;
                GroupLeaveEvent event;
                if (!ParseGroupLeaveEvent(slot.text, const_cast<void *>(message), &event)) continue;
                if (messageType != kAppMessageType) {
                    ApplyActualSender(&event, ActualSenderID(message));
                }
                if (!hiddenCommand) {
                    EnrichFromCommandMembers(&event);
                }
                bool memberTable = slot.text.find("<member>") != std::string::npos ||
                                   slot.text.find("<Member>") != std::string::npos;
                int rank = memberTable ? 4 : 0;
                std::vector<Member> linkable;
                for (const auto &member : event.members) {
                    if (!MemberLinkable(member)) continue;
                    rank += 1;
                    linkable.push_back(member);
                }
                // 成员表里的群名片优先于明文里的微信昵称。
                if (!haveNotice || rank > noticeRank) {
                    noticeEvent = event;
                    noticeRank = rank;
                    haveNotice = true;
                }
                if (memberTable && !linkable.empty()) {
                    borrowed = linkable;
                    borrowedFromTable = true;
                } else if (borrowed.empty()) {
                    borrowed = linkable;
                }
            }

            if (hiddenCommand) {
                if (haveNotice) RememberCommandMembers(noticeEvent);
                return;
            }

            uint64_t serverID = ReadMessageServerID(message);
            uint64_t createTimeMs = ReadMessageCreateTimeMs(message);
            if (haveNotice) {
                LeaveClaim claim = ClaimLeaveNotice(noticeEvent, serverID, createTimeMs,
                                                    messageType);
                if (claim == LeaveClaim::Duplicate) {
                    HideDuplicateLeave(const_cast<void *>(message), messageType, slots,
                                       noticeEvent.groupID);
                    os_log_info(WCRLeaveLog(), "group leave duplicate suppressed");
                    return;
                }
                if (claim == LeaveClaim::Replay || claim == LeaveClaim::Upgrade) {
                    notify = false;
                }
            }

            for (const auto &slot : slots) {
                if (AlreadyRewritten(slot.text) || !LooksLikeGroupLeave(slot.text)) continue;
                GroupLeaveEvent event;
                if (!ParseGroupLeaveEvent(slot.text, const_cast<void *>(message), &event)) continue;
                bool slotCanLink = false;
                for (const auto &member : event.members) {
                    if (MemberLinkable(member)) slotCanLink = true;
                }
                if (borrowedFromTable || (!slotCanLink && !borrowed.empty())) {
                    event.members = borrowed;
                }
                if (messageType != kAppMessageType) {
                    ApplyActualSender(&event, ActualSenderID(message));
                }
                EnrichFromCommandMembers(&event);
                std::string rewritten = RenderedPayload(slot.text, event);
                if (rewritten != slot.text) {
                    AssignLeaveText(slot.address, rewritten);
                    anyRewritten = true;
                    if (rewritten.find("tmpl_type_profile") != std::string::npos) wroteProfile = true;
                    if (convertedGroupID.empty()) convertedGroupID = event.groupID;
                }
            }

            // 资料链接必须留在能画蓝字的类型上。10002 的 sysmsg 保持原类型；
            // 49 的卡片改成 10000，否则还是发送者头像下的「不支持的消息」。
            // 没有用户名、退回普通灰字时，10002/49 仍收成 10000，避免解析器
            // 拿纯文本当 XML。
            bool typeChanged = false;
            if (anyRewritten && wroteProfile && messageType == kAppMessageType) {
                AssignMessageType(const_cast<void *>(message), kSystemTipType);
                typeChanged = true;
                if (!convertedGroupID.empty()) {
                    AssignFromUser(const_cast<void *>(message), convertedGroupID);
                }
                os_log_info(WCRLeaveLog(), "group leave appmsg converted to system tip");
            } else if (anyRewritten && !wroteProfile && messageType != kSystemTipType) {
                AssignMessageType(const_cast<void *>(message), kSystemTipType);
                typeChanged = true;
                if (!convertedGroupID.empty()) {
                    AssignFromUser(const_cast<void *>(message), convertedGroupID);
                }
                os_log_info(WCRLeaveLog(), "group leave converted to plain system tip");
            }

            if (anyRewritten) {
                if (typeChanged || IsMessageFinalized(message)) {
                    ResetMessageExt(const_cast<void *>(message));
                }
                ClearMessageFinalized(const_cast<void *>(message));
            }

            if (anyRewritten && haveNotice && notify) {
                bool concealed = WCRConcealsPrivateFriend(OwnedUTF8(noticeEvent.groupID));
                if (!concealed) {
                    for (const auto &member : noticeEvent.members) {
                        if (WCRConcealsPrivateFriend(OwnedUTF8(member.id))) {
                            concealed = true;
                            break;
                        }
                    }
                }
                if (!concealed && noticeEvent.members.empty() && !noticeEvent.whoID.empty()) {
                    concealed = WCRConcealsPrivateFriend(OwnedUTF8(noticeEvent.whoID));
                }
                if (!concealed) {
                    std::string notice = RenderLeaveTemplate(noticeEvent.who, noticeEvent.timeText,
                                                             noticeEvent.whoID, noticeEvent.groupID,
                                                             false);
                    if (!notice.empty()) {
                        WCRRecallNotifySendLeaveText(OwnedUTF8(notice), OwnedUTF8(noticeEvent.groupID));
                    }
                }
            }
        } catch (...) {
            // 退群事件解析失败不能影响微信消息管线。
        }
    }
}

BOOL WCRGroupLeaveMonitorSupportsProfile(const WCRPatchProfile *profile) {
#if defined(__x86_64__)
    return profile && profile->messageFinalizerAddress != 0 &&
           profile->messageTypeOffset != 0 && profile->messageContentOffset != 0;
#else
    return profile && profile->messageFinalizerAddress != 0 &&
           profile->messageFinalizerContinuation != 0 &&
           profile->messageTypeOffset != 0 && profile->messageContentOffset != 0;
#endif
}

BOOL WCRGroupLeaveMonitorInstall(const WCRPatchProfile *profile, NSError **error) {
    if (gEnabled.load()) return YES;
    if (!WCRGroupLeaveMonitorSupportsProfile(profile)) {
        if (error) {
            *error = WCRLeaveError(@"当前微信构建尚未登记消息收口函数信息，退群监控不可用");
        }
        return NO;
    }

    gTypeOffset = profile->messageTypeOffset;
    gContentOffset = profile->messageContentOffset;
    gCreateTimeSecOffset = profile->messageCreateTimeSecOffset;
    gCreateTimeMsOffset = profile->messageCreateTimeMsOffset;
    gServerIDOffset = profile->messageServerIDOffset;
    ResolveExtGeometry(profile, &gFinalizedOffset, &gExtOffset);
    // 观察者槽位由 WCRefineMac.mm 的统一分发器持有（WCRMessageCaptureDispatch
    // 转发给本函数），这里只开自己的开关。
    gEnabled.store(true);
    return YES;
}

BOOL WCRGroupLeaveMonitorUninstall(NSError **error) {
    (void)error;
    gEnabled.store(false);
    std::lock_guard<std::mutex> lock(gSeenMutex);
    gSeenLeaves.clear();
    gRecentCommandMembers.clear();
    return YES;
}

BOOL WCRGroupLeaveMonitorIsInstalled(void) {
    return gEnabled.load();
}

NSString *WCRGroupLeaveDefaultTemplate(void) {
    return @"检测有人逃离此群！\n逃犯编号：{name}\n逃离时间：{time}";
}

NSString *WCRGroupLeaveStoredTemplate(void) {
    @autoreleasepool {
        NSString *stored = [[NSUserDefaults standardUserDefaults] stringForKey:kTemplateDefaultsKey];
        NSString *trimmed = [stored stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (trimmed.length == 0 || trimmed.length > kMaxTemplateBytes) {
            return WCRGroupLeaveDefaultTemplate();
        }
        return trimmed;
    }
}

void WCRGroupLeaveSetStoredTemplate(NSString *templateString) {
    @autoreleasepool {
        NSString *trimmed = [templateString stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
        if (trimmed.length == 0 || trimmed.length > kMaxTemplateBytes) {
            [[NSUserDefaults standardUserDefaults] removeObjectForKey:kTemplateDefaultsKey];
            return;
        }
        [[NSUserDefaults standardUserDefaults] setObject:trimmed forKey:kTemplateDefaultsKey];
    }
}
