#import "WCRPrivateFriendStore.h"

#import <CommonCrypto/CommonCrypto.h>
#import <Security/SecRandom.h>
#import <os/lock.h>
#import <os/log.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdio>
#include <cstring>
#include <fcntl.h>
#include <functional>
#include <mutex>
#include <string>
#include <string_view>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <unordered_set>
#include <vector>

NSString *const WCRPrivateFriendStateDidChangeNotification =
    @"com.wcrefine.mac.private-friend.state-did-change";
NSString *const WCRPrivateFriendErrorDomain = @"com.wcrefine.mac.private-friend";

NSString *const WCRPrivateFriendBatchKeyEnabled = @"enabled";
NSString *const WCRPrivateFriendBatchKeyUsernames = @"usernames";
NSString *const WCRPrivateFriendBatchKeyDisplayNames = @"displayNames";
NSString *const WCRPrivateFriendBatchKeyNotifyMode = @"notifyMode";
NSString *const WCRPrivateFriendBatchKeyDisguiseTitle = @"disguiseTitle";
NSString *const WCRPrivateFriendBatchKeyDisguiseBody = @"disguiseBody";
NSString *const WCRPrivateFriendBatchKeySearchUnlockEnabled = @"searchUnlockEnabled";
NSString *const WCRPrivateFriendBatchKeyReturnHomeAfterSearchUnlock = @"returnHomeAfterSearchUnlock";
NSString *const WCRPrivateFriendBatchKeyQuickRemoveByWxid = @"quickRemoveByWxid";
NSString *const WCRPrivateFriendBatchKeyLockOnScreenLock = @"lockOnScreenLock";
NSString *const WCRPrivateFriendBatchKeyLockOnMinimize = @"lockOnMinimize";
NSString *const WCRPrivateFriendBatchKeyLockOnResignDelaySeconds = @"lockOnResignDelaySeconds";
NSString *const WCRPrivateFriendBatchKeyIdleLockMinutes = @"idleLockMinutes";
NSString *const WCRPrivateFriendBatchKeyHideMenuWhenLocked = @"hideMenuWhenLocked";
NSString *const WCRPrivateFriendBatchKeyTouchIDEnabled = @"touchIDEnabled";
NSString *const WCRPrivateFriendBatchKeyBlockVoipEnabled = @"blockVoipEnabled";
NSString *const WCRPrivateFriendBatchKeyHideMomentsEnabled = @"hideMomentsEnabled";
NSString *const WCRPrivateFriendBatchKeyChatCommandUnlockEnabled = @"chatCommandUnlockEnabled";
NSString *const WCRPrivateFriendBatchKeyUnreadDotEnabled = @"unreadDotEnabled";
NSString *const WCRPrivateFriendBatchKeyUnreadDotSize = @"unreadDotSize";
NSString *const WCRPrivateFriendBatchKeyUnreadDotColorLight = @"unreadDotColorLight";
NSString *const WCRPrivateFriendBatchKeyUnreadDotColorDark = @"unreadDotColorDark";
NSString *const WCRPrivateFriendBatchKeyUnreadPetColorEnabled = @"unreadPetColorEnabled";
NSString *const WCRPrivateFriendBatchKeyUnreadPetAlertHue = @"unreadPetAlertHue";
NSString *const WCRPrivateFriendBatchKeyHotkeyKeyCode = @"hotkeyKeyCode";
NSString *const WCRPrivateFriendBatchKeyHotkeyModifiers = @"hotkeyModifiers";

namespace {

constexpr int kSchemaVersion = 1;
constexpr size_t kPepperLength = 16;
constexpr size_t kSaltLength = 16;
constexpr size_t kHashLength = 32;
constexpr size_t kSHA256HexLength = 64;
constexpr uint32_t kPBKDF2Iterations = 120000;
constexpr uint32_t kMinPBKDF2Iterations = 10000;
constexpr uint32_t kMaxPBKDF2Iterations = 1000000;
constexpr NSUInteger kMinPasswordLength = 4;
constexpr NSUInteger kMaxPasswordLength = 32;
constexpr NSUInteger kMaxDisplayNameLength = 128;
constexpr NSUInteger kMaxDisguiseTitleLength = 64;
constexpr NSUInteger kMaxDisguiseBodyLength = 160;
constexpr NSInteger kMaxResignDelaySeconds = 86400;
constexpr NSInteger kMaxIdleLockMinutes = 1440;
constexpr NSInteger kDefaultUnreadDotSize = 6;
constexpr NSInteger kMinUnreadDotSize = 1;
constexpr NSInteger kMaxUnreadDotSize = 15;
constexpr NSInteger kDefaultUnreadPetAlertHue = -1;
constexpr NSInteger kMinUnreadPetAlertHue = 0;
constexpr NSInteger kMaxUnreadPetAlertHue = 359;
constexpr NSUInteger kMaxBackupFiles = 8;
constexpr int kRateLimitFirstThreshold = 5;
constexpr int kRateLimitSecondThreshold = 8;
constexpr double kRateLimitFirstCooldown = 30.0;
constexpr double kRateLimitSecondCooldown = 60.0;
constexpr size_t kSearchPBKDF2BudgetCount = 20;
constexpr double kSearchPBKDF2WindowSeconds = 10.0;
constexpr double kSearchPBKDF2CooldownSeconds = 30.0;
constexpr double kAuthModalTailGraceSeconds = 2.5;

constexpr uint32_t kFlagEnabled = 1u << 0;
constexpr uint32_t kFlagLocked = 1u << 1;
constexpr uint32_t kFlagHasPassword = 1u << 2;
constexpr uint32_t kFlagHasDisablePassword = 1u << 3;
constexpr uint32_t kFlagIsDefaultPassword = 1u << 4;
constexpr uint32_t kFlagHasSelected = 1u << 5;
constexpr uint32_t kFlagBlockVoip = 1u << 6;
constexpr uint32_t kFlagHideMoments = 1u << 7;
constexpr uint32_t kFlagChatCommandUnlock = 1u << 8;
constexpr uint32_t kFlagUnreadDot = 1u << 9;
constexpr uint32_t kFlagUnreadPetColor = 1u << 10;
constexpr uint32_t kDefaultFlags = kFlagLocked | kFlagHideMoments | kFlagChatCommandUnlock;

struct StringHash {
    using is_transparent = void;
    size_t operator()(std::string_view sv) const noexcept {
        return std::hash<std::string_view>{}(sv);
    }
    size_t operator()(const std::string &s) const noexcept {
        return std::hash<std::string_view>{}(s);
    }
};

}  // namespace

static NSString *const kDefaultSlotKey = @"default";
static NSString *const kExportSchema = @"wcrefine.private-friend.v1";
static NSString *const kVerifierModeNative = @"pbkdf2-sha256-v1";
static NSString *const kVerifierModeWCRefineS = @"wcr-s-sha256+pbkdf2-v1";
static NSString *const kDefaultPasswordSHA256Hex =
    @"9af15b336e6a9619928537df30b2e6a2376569fcf9d7e773eccede65606529a0";
static NSString *const kDefaultDisguiseTitle = @"微信";
static NSString *const kDefaultDisguiseBody = @"你收到一条新消息";
static NSString *const kDefaultUnreadDotColorLight = @"#000000";
static NSString *const kDefaultUnreadDotColorDark = @"#FFFFFF";
static NSString *const kSearchPrefix = @"#wcrmy";
static NSString *const kBackupPrefix = @"private-friends-";
static NSString *const kBackupSuffix = @".plist";

// Root plist keys
static NSString *const kKeySchemaVersion = @"schemaVersion";
static NSString *const kKeyPepper = @"pepper";
static NSString *const kKeyLastSlot = @"lastSlot";
static NSString *const kKeySlots = @"slots";

// Verifier dict keys
static NSString *const kKeyMode = @"mode";
static NSString *const kKeySalt = @"salt";
static NSString *const kKeyIterations = @"iterations";
static NSString *const kKeyHash = @"hash";
static NSString *const kKeyIsDefault = @"isDefault";

// Slot dict keys
static NSString *const kKeyEnabled = @"enabled";
static NSString *const kKeyUsernames = @"usernames";
static NSString *const kKeyDisplayNames = @"displayNames";
static NSString *const kKeyPasswordVerifier = @"passwordVerifier";
static NSString *const kKeyDisableVerifier = @"disableVerifier";
static NSString *const kKeyNotifyMode = @"notifyMode";
static NSString *const kKeyDisguiseTitle = @"disguiseTitle";
static NSString *const kKeyDisguiseBody = @"disguiseBody";
static NSString *const kKeySearchUnlockEnabled = @"searchUnlockEnabled";
static NSString *const kKeyReturnHomeAfterSearchUnlock = @"returnHomeAfterSearchUnlock";
static NSString *const kKeyQuickRemoveByWxid = @"quickRemoveByWxid";
static NSString *const kKeyLockOnScreenLock = @"lockOnScreenLock";
static NSString *const kKeyLockOnMinimize = @"lockOnMinimize";
static NSString *const kKeyLockOnResignDelaySeconds = @"lockOnResignDelaySeconds";
static NSString *const kKeyIdleLockMinutes = @"idleLockMinutes";
static NSString *const kKeyHideMenuWhenLocked = @"hideMenuWhenLocked";
static NSString *const kKeyTouchIDEnabled = @"touchIDEnabled";
static NSString *const kKeyBlockVoipEnabled = @"blockVoipEnabled";
static NSString *const kKeyHideMomentsEnabled = @"hideMomentsEnabled";
static NSString *const kKeyChatCommandUnlockEnabled = @"chatCommandUnlockEnabled";
static NSString *const kKeyUnreadDotEnabled = @"unreadDotEnabled";
static NSString *const kKeyUnreadDotSize = @"unreadDotSize";
static NSString *const kKeyUnreadDotColorLight = @"unreadDotColorLight";
static NSString *const kKeyUnreadDotColorDark = @"unreadDotColorDark";
static NSString *const kKeyUnreadPetColorEnabled = @"unreadPetColorEnabled";
static NSString *const kKeyUnreadPetAlertHue = @"unreadPetAlertHue";
static NSString *const kKeyHotkeyKeyCode = @"hotkeyKeyCode";
static NSString *const kKeyHotkeyModifiers = @"hotkeyModifiers";

static os_log_t StoreLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.wcrefine.mac", "private-friend");
    });
    return log;
}

// Primary state lock (never acquired from gFastLock or notification observers).
static std::mutex gLock;
static NSString *gTestStoragePath = nil;
static std::atomic<bool> gLoaded{false};
static bool gPreLoginUnion = false;
static bool gAccountSynced = false;
static NSString *gCurrentOwnerWxid = nil;
static NSString *gActiveSlotKey = nil;
static NSMutableDictionary<NSString *, id> *gRoot = nil;
static bool gSlotEnabled = false;
static bool gLocked = true;
static int gFailedAttempts = 0;
static double gRateLimitUntil = 0.0;
static std::vector<double> gSearchPBKDF2Timestamps;
static double gSearchPBKDF2CooldownUntil = 0.0;

// Leaf lock for zero-ObjC-allocation UTF-8 hot path.
static os_unfair_lock gFastLock = OS_UNFAIR_LOCK_INIT;
static std::unordered_set<std::string, StringHash, std::equal_to<>> gFastSelected;
static bool gFastConcealing = false;
static bool gFastHasSelected = false;

static constexpr WCRPrivateFriendHotkeyModifiers kAllHotkeyModifiersMask =
    WCRPrivateFriendHotkeyModifierControl |
    WCRPrivateFriendHotkeyModifierOption |
    WCRPrivateFriendHotkeyModifierShift |
    WCRPrivateFriendHotkeyModifierCommand;

static constexpr uint32_t PackHotkey(NSInteger keyCode, WCRPrivateFriendHotkeyModifiers mods) {
    return (static_cast<uint32_t>(static_cast<uint16_t>(static_cast<int16_t>(keyCode)))) |
           (static_cast<uint32_t>(mods & kAllHotkeyModifiersMask) << 16);
}

static bool IsFunctionKeyCode(NSInteger keyCode) {
    switch (keyCode) {
        case 0x7A: // F1
        case 0x78: // F2
        case 0x63: // F3
        case 0x76: // F4
        case 0x60: // F5
        case 0x61: // F6
        case 0x62: // F7
        case 0x64: // F8
        case 0x65: // F9
        case 0x6D: // F10
        case 0x67: // F11
        case 0x6F: // F12
        case 0x69: // F13
        case 0x6B: // F14
        case 0x71: // F15
        case 0x6A: // F16
        case 0x40: // F17
        case 0x4F: // F18
        case 0x50: // F19
        case 0x5A: // F20
            return true;
        default:
            return false;
    }
}

static bool IsPureModifierKeyCode(NSInteger keyCode) {
    return keyCode >= 0x36 && keyCode <= 0x3F;
}

static void NormalizeHotkey(NSInteger rawKeyCode,
                            NSUInteger rawModifiers,
                            NSInteger *outKeyCode,
                            WCRPrivateFriendHotkeyModifiers *outModifiers) {
    WCRPrivateFriendHotkeyModifiers mods =
        static_cast<WCRPrivateFriendHotkeyModifiers>(rawModifiers & kAllHotkeyModifiersMask);
    if (rawKeyCode == WCRPrivateFriendHotkeyDisabledKeyCode) {
        if (outKeyCode) *outKeyCode = WCRPrivateFriendHotkeyDisabledKeyCode;
        if (outModifiers) *outModifiers = WCRPrivateFriendHotkeyModifierNone;
        return;
    }
    if (WCRPrivateFriendIsValidHotkey(rawKeyCode, mods)) {
        if (outKeyCode) *outKeyCode = rawKeyCode;
        if (outModifiers) *outModifiers = mods;
        return;
    }
    if (outKeyCode) *outKeyCode = WCRPrivateFriendDefaultHotkeyKeyCode;
    if (outModifiers) *outModifiers = WCRPrivateFriendDefaultHotkeyModifiers;
}

static std::atomic<uint32_t> gFlags{kDefaultFlags};
static std::atomic<uint32_t> gPackedHotkey{
    PackHotkey(WCRPrivateFriendDefaultHotkeyKeyCode, WCRPrivateFriendDefaultHotkeyModifiers)};
static std::atomic<uint64_t> gStateGeneration{1};

// Auth modal / Touch ID grace state.
static std::atomic<int> gAuthModalDepth{0};
static std::atomic<double> gResignIgnoreUntil{0.0};

static double MonotonicNowSeconds(void) {
    struct timespec ts {};
    if (clock_gettime(CLOCK_MONOTONIC, &ts) != 0) {
        return static_cast<double>(CFAbsoluteTimeGetCurrent());
    }
    return static_cast<double>(ts.tv_sec) + static_cast<double>(ts.tv_nsec) * 1e-9;
}

static void SetError(NSError * _Nullable * _Nullable error,
                     NSInteger code,
                     NSString *message) {
    if (!error) return;
    *error = [NSError errorWithDomain:WCRPrivateFriendErrorDomain
                                 code:code
                             userInfo:@{NSLocalizedDescriptionKey: message ?: @"操作失败"}];
}

static void PostStateDidChange(void) {
    [[NSNotificationCenter defaultCenter] postNotificationName:WCRPrivateFriendStateDidChangeNotification
                                                        object:nil];
}

static BOOL HostIsWeChat(void) {
    NSString *bundleID = [NSBundle mainBundle].bundleIdentifier ?: @"";
    return [bundleID isEqualToString:@"com.tencent.xinWeChat"] ||
           [bundleID hasPrefix:@"com.tencent.xinWeChat.WCRefineMulti"];
}

static BOOL CanAccessDiskLocked(void) {
    return gTestStoragePath.length > 0 || HostIsWeChat();
}

static NSString *ActiveStoragePathLocked(void) {
    return gTestStoragePath.length > 0 ? gTestStoragePath : WCRPrivateFriendStoreDefaultPath();
}

static NSString *TrimWhitespace(id value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static NSString *TrimAndClamp(id value, NSUInteger maxLen) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    NSString *src = (NSString *)value;
    const NSUInteger srcLen = src.length;
    if (srcLen == 0 || maxLen == 0) return @"";

    unichar stackChars[256];
    std::vector<unichar> heapChars;
    unichar *dst = stackChars;
    if (srcLen > 256) {
        heapChars.resize(srcLen);
        dst = heapChars.data();
    }

    NSUInteger outLen = 0;
    for (NSUInteger i = 0; i < srcLen; ++i) {
        unichar ch = [src characterAtIndex:i];
        if (ch == '\n' || ch == '\r' || ch == '\t' ||
            ch == 0x0085 || ch == 0x2028 || ch == 0x2029) {
            dst[outLen++] = ' ';
        } else if (ch < 0x20 || ch == 0x7F) {
            continue;
        } else if (ch >= 0xD800 && ch <= 0xDBFF) {
            if (i + 1 < srcLen) {
                unichar next = [src characterAtIndex:i + 1];
                if (next >= 0xDC00 && next <= 0xDFFF) {
                    dst[outLen++] = ch;
                    dst[outLen++] = next;
                    ++i;
                }
            }
        } else if (ch >= 0xDC00 && ch <= 0xDFFF) {
            continue;
        } else {
            dst[outLen++] = ch;
        }
    }

    NSString *cleaned = [[NSString alloc] initWithCharacters:dst length:outLen];
    NSString *trimmed = [cleaned stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
    if (trimmed.length <= maxLen) return trimmed;
    NSRange range = [trimmed rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, maxLen)];
    if (range.length > maxLen) {
        NSRange spanning = [trimmed rangeOfComposedCharacterSequenceAtIndex:maxLen - 1];
        return [trimmed substringToIndex:spanning.location];
    }
    return [trimmed substringToIndex:range.length];
}

static BOOL IsNonBoolFiniteNumber(id _Nullable raw) {
    if (![raw isKindOfClass:[NSNumber class]]) return NO;
    if (CFGetTypeID((__bridge CFTypeRef)raw) == CFBooleanGetTypeID()) return NO;
    return std::isfinite([(NSNumber *)raw doubleValue]) ? YES : NO;
}

static NSInteger ClampUnreadDotSize(NSInteger size) {
    return std::clamp<NSInteger>(size, kMinUnreadDotSize, kMaxUnreadDotSize);
}

static NSInteger ClampUnreadPetAlertHue(NSInteger hue) {
    if (hue < 0) return kDefaultUnreadPetAlertHue;
    if (hue == 360) return 0;
    return std::clamp<NSInteger>(hue, kMinUnreadPetAlertHue, kMaxUnreadPetAlertHue);
}

static NSString * _Nullable NormalizeHexColor(id _Nullable value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = TrimWhitespace(value);
    if ([trimmed hasPrefix:@"#"]) {
        trimmed = [trimmed substringFromIndex:1];
    }
    if (trimmed.length != 6 && trimmed.length != 8) return nil;
    for (NSUInteger i = 0; i < trimmed.length; ++i) {
        unichar ch = [trimmed characterAtIndex:i];
        BOOL isHex = (ch >= '0' && ch <= '9') ||
                     (ch >= 'a' && ch <= 'f') ||
                     (ch >= 'A' && ch <= 'F');
        if (!isHex) return nil;
    }
    return [@"#" stringByAppendingString:[trimmed uppercaseString]];
}

static NSString *NormalizeOwnerWxid(NSString * _Nullable ownerWxid) {
    if (![ownerWxid isKindOfClass:[NSString class]]) return @"";
    NSString *trimmed = TrimWhitespace(ownerWxid);
    if (trimmed.length == 0 || trimmed.length > 128) return @"";
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) {
        return @"";
    }
    return trimmed;
}

static BOOL IsASCIIDigitOnly(NSString *text) {
    if (text.length == 0) return NO;
    for (NSUInteger i = 0; i < text.length; ++i) {
        unichar ch = [text characterAtIndex:i];
        if (ch < '0' || ch > '9') return NO;
    }
    return YES;
}

static BOOL SessionLocalOK(NSString *local) {
    if (local.length == 0 || local.length > 96) return NO;
    for (NSUInteger i = 0; i < local.length; ++i) {
        unichar ch = [local characterAtIndex:i];
        BOOL ok = (ch >= 'A' && ch <= 'Z') ||
                  (ch >= 'a' && ch <= 'z') ||
                  (ch >= '0' && ch <= '9') ||
                  ch == '_' || ch == '-';
        if (!ok) return NO;
    }
    return YES;
}

static BOOL ValidUsernameLocked(NSString * _Nullable username) {
    if (![username isKindOfClass:[NSString class]]) return NO;
    if (username.length < 5 || username.length > 128) return NO;
    if ([username isEqualToString:@"filehelper"]) return NO;
    if ([username isEqualToString:@"wxid_wi_1d142z0zdj03"]) return NO;
    if (gCurrentOwnerWxid.length > 0 && [username isEqualToString:gCurrentOwnerWxid]) return NO;
    if ([username rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) {
        return NO;
    }
    if ([username hasSuffix:@"@im.chatroom"]) {
        return SessionLocalOK([username substringToIndex:username.length - 12]);
    }
    if ([username hasSuffix:@"@openim"]) {
        return SessionLocalOK([username substringToIndex:username.length - 7]);
    }
    if ([username hasSuffix:@"@chatroom"]) {
        return IsASCIIDigitOnly([username substringToIndex:username.length - 9]);
    }
    if ([username containsString:@"@"]) return NO;
    return SessionLocalOK(username);
}

static void BytesToLowerHex(const uint8_t *bytes, size_t length, char *outHex) {
    static const char kHex[] = "0123456789abcdef";
    for (size_t i = 0; i < length; ++i) {
        outHex[i * 2] = kHex[(bytes[i] >> 4) & 0x0f];
        outHex[i * 2 + 1] = kHex[bytes[i] & 0x0f];
    }
}

static NSString *NormalizedSHA256Hex(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = TrimWhitespace(value);
    if (trimmed.length != kSHA256HexLength) return nil;
    for (NSUInteger i = 0; i < trimmed.length; ++i) {
        unichar ch = [trimmed characterAtIndex:i];
        BOOL isHex = (ch >= '0' && ch <= '9') ||
                     (ch >= 'a' && ch <= 'f') ||
                     (ch >= 'A' && ch <= 'F');
        if (!isHex) return nil;
    }
    return [trimmed lowercaseString];
}

static BOOL ValidPasswordLength(NSString *trimmed) {
    return trimmed.length >= kMinPasswordLength && trimmed.length <= kMaxPasswordLength;
}

static BOOL CopyPasswordUTF8(NSString *trimmed,
                             uint8_t *stackBuf,
                             size_t stackCap,
                             const uint8_t **outPtr,
                             size_t *outLen,
                             NSMutableData **outHeapBuf) {
    *outPtr = nullptr;
    *outLen = 0;
    *outHeapBuf = nil;

    NSUInteger used = 0;
    NSRange remaining = NSMakeRange(0, 0);
    BOOL ok = [trimmed getBytes:stackBuf
                      maxLength:stackCap
                     usedLength:&used
                       encoding:NSUTF8StringEncoding
                        options:0
                          range:NSMakeRange(0, trimmed.length)
                 remainingRange:&remaining];
    if (ok && remaining.length == 0 && used > 0) {
        *outPtr = stackBuf;
        *outLen = used;
        return YES;
    }

    NSUInteger maxBytes = [trimmed maximumLengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (maxBytes == 0) return NO;
    NSMutableData *heap = [NSMutableData dataWithLength:maxBytes];
    if (!heap) return NO;
    ok = [trimmed getBytes:heap.mutableBytes
                 maxLength:maxBytes
                usedLength:&used
                  encoding:NSUTF8StringEncoding
                   options:0
                     range:NSMakeRange(0, trimmed.length)
            remainingRange:&remaining];
    if (!ok || remaining.length != 0 || used == 0) {
        (void)memset_s(heap.mutableBytes, heap.length, 0, heap.length);
        return NO;
    }
    *outHeapBuf = heap;
    *outPtr = static_cast<const uint8_t *>(heap.mutableBytes);
    *outLen = used;
    return YES;
}

static void WipeHeapBuffer(NSMutableData *heap) {
    if (heap && heap.length > 0) {
        (void)memset_s(heap.mutableBytes, heap.length, 0, heap.length);
    }
}

static BOOL DerivePBKDF2(const uint8_t *inputBytes,
                         size_t inputLen,
                         const uint8_t *saltBytes,
                         size_t saltLen,
                         uint32_t iterations,
                         uint8_t outHash[kHashLength]) {
    if (!inputBytes || inputLen == 0 || !saltBytes || saltLen == 0) return NO;
    if (iterations < kMinPBKDF2Iterations || iterations > kMaxPBKDF2Iterations) return NO;
    int status = CCKeyDerivationPBKDF(kCCPBKDF2,
                                      reinterpret_cast<const char *>(inputBytes),
                                      inputLen,
                                      saltBytes,
                                      saltLen,
                                      kCCPRFHmacAlgSHA256,
                                      iterations,
                                      outHash,
                                      kHashLength);
    return status == kCCSuccess;
}

static BOOL IsValidVerifierDict(id obj) {
    if (![obj isKindOfClass:[NSDictionary class]]) return NO;
    NSDictionary *dict = (NSDictionary *)obj;
    id mode = dict[kKeyMode];
    id salt = dict[kKeySalt];
    id iterations = dict[kKeyIterations];
    id hash = dict[kKeyHash];
    if (![mode isKindOfClass:[NSString class]]) return NO;
    if (![mode isEqualToString:kVerifierModeNative] &&
        ![mode isEqualToString:kVerifierModeWCRefineS]) {
        return NO;
    }
    if (![salt isKindOfClass:[NSData class]]) return NO;
    NSUInteger saltLen = ((NSData *)salt).length;
    if (saltLen < 8 || saltLen > 64) return NO;
    if (![iterations isKindOfClass:[NSNumber class]]) return NO;
    long long iters = [(NSNumber *)iterations longLongValue];
    if (iters < static_cast<long long>(kMinPBKDF2Iterations) ||
        iters > static_cast<long long>(kMaxPBKDF2Iterations)) {
        return NO;
    }
    if (![hash isKindOfClass:[NSData class]] || ((NSData *)hash).length != kHashLength) {
        return NO;
    }
    return YES;
}

static BOOL VerifiersIdentical(id a, id b) {
    if (!IsValidVerifierDict(a) || !IsValidVerifierDict(b)) return NO;
    NSDictionary *da = (NSDictionary *)a;
    NSDictionary *db = (NSDictionary *)b;
    return [da[kKeyMode] isEqual:db[kKeyMode]] &&
           [da[kKeySalt] isEqual:db[kKeySalt]] &&
           [da[kKeyIterations] isEqual:db[kKeyIterations]] &&
           [da[kKeyHash] isEqual:db[kKeyHash]];
}

static NSDictionary * _Nullable ExportVerifierCopy(id obj) {
    if (!IsValidVerifierDict(obj)) return nil;
    NSDictionary *src = (NSDictionary *)obj;
    id mode = [src[kKeyMode] copy];
    id salt = [src[kKeySalt] copy];
    id iterations = [src[kKeyIterations] copy];
    id hash = [src[kKeyHash] copy];
    if (!mode || !salt || !iterations || !hash) return nil;
    NSMutableDictionary *out = [@{
        kKeyMode: mode,
        kKeySalt: salt,
        kKeyIterations: iterations,
        kKeyHash: hash,
    } mutableCopy];
    id isDefault = src[kKeyIsDefault];
    if ([isDefault isKindOfClass:[NSNumber class]]) {
        out[kKeyIsDefault] = @([(NSNumber *)isDefault boolValue]);
    }
    return [out copy];
}

static NSMutableDictionary * _Nullable CreateNativeVerifier(NSString *trimmedPassword,
                                                            NSError * _Nullable * _Nullable error) {
    if (!ValidPasswordLength(trimmedPassword)) {
        SetError(error, WCRPrivateFriendErrorInvalidPassword, @"密码长度需为 4 到 32 个字符");
        return nil;
    }
    uint8_t salt[kSaltLength];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(salt), salt) != errSecSuccess) {
        SetError(error, WCRPrivateFriendErrorCryptoFailed, @"无法生成安全随机盐值");
        return nil;
    }

    uint8_t stackPwd[256];
    const uint8_t *pwdPtr = nullptr;
    size_t pwdLen = 0;
    NSMutableData *heapPwd = nil;
    if (!CopyPasswordUTF8(trimmedPassword, stackPwd, sizeof(stackPwd), &pwdPtr, &pwdLen, &heapPwd)) {
        (void)memset_s(salt, sizeof(salt), 0, sizeof(salt));
        (void)memset_s(stackPwd, sizeof(stackPwd), 0, sizeof(stackPwd));
        SetError(error, WCRPrivateFriendErrorInvalidPassword, @"密码编码无效");
        return nil;
    }

    uint8_t derived[kHashLength];
    BOOL ok = DerivePBKDF2(pwdPtr, pwdLen, salt, sizeof(salt), kPBKDF2Iterations, derived);
    (void)memset_s(stackPwd, sizeof(stackPwd), 0, sizeof(stackPwd));
    WipeHeapBuffer(heapPwd);
    if (!ok) {
        (void)memset_s(salt, sizeof(salt), 0, sizeof(salt));
        (void)memset_s(derived, sizeof(derived), 0, sizeof(derived));
        SetError(error, WCRPrivateFriendErrorCryptoFailed, @"密码摘要计算失败");
        return nil;
    }

    BOOL isDefault = [trimmedPassword isEqualToString:@"0000"];
    NSMutableDictionary *verifier = [@{
        kKeyMode: kVerifierModeNative,
        kKeySalt: [NSData dataWithBytes:salt length:sizeof(salt)],
        kKeyIterations: @(kPBKDF2Iterations),
        kKeyHash: [NSData dataWithBytes:derived length:sizeof(derived)],
        kKeyIsDefault: @(isDefault),
    } mutableCopy];
    (void)memset_s(salt, sizeof(salt), 0, sizeof(salt));
    (void)memset_s(derived, sizeof(derived), 0, sizeof(derived));
    return verifier;
}

static NSMutableDictionary * _Nullable CreateWCRefineSVerifier(NSString *lowerHex,
                                                              NSError * _Nullable * _Nullable error) {
    if (lowerHex.length != kSHA256HexLength) {
        SetError(error, WCRPrivateFriendErrorInvalidHash, @"密码哈希格式无效");
        return nil;
    }
    char hexBuf[kSHA256HexLength + 1];
    if (![lowerHex getCString:hexBuf maxLength:sizeof(hexBuf) encoding:NSASCIIStringEncoding]) {
        SetError(error, WCRPrivateFriendErrorInvalidHash, @"密码哈希格式无效");
        return nil;
    }

    uint8_t salt[kSaltLength];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(salt), salt) != errSecSuccess) {
        (void)memset_s(hexBuf, sizeof(hexBuf), 0, sizeof(hexBuf));
        SetError(error, WCRPrivateFriendErrorCryptoFailed, @"无法生成安全随机盐值");
        return nil;
    }

    uint8_t derived[kHashLength];
    BOOL ok = DerivePBKDF2(reinterpret_cast<const uint8_t *>(hexBuf),
                           kSHA256HexLength,
                           salt,
                           sizeof(salt),
                           kPBKDF2Iterations,
                           derived);
    (void)memset_s(hexBuf, sizeof(hexBuf), 0, sizeof(hexBuf));
    if (!ok) {
        (void)memset_s(salt, sizeof(salt), 0, sizeof(salt));
        (void)memset_s(derived, sizeof(derived), 0, sizeof(derived));
        SetError(error, WCRPrivateFriendErrorCryptoFailed, @"密码摘要计算失败");
        return nil;
    }

    BOOL isDefault = [lowerHex isEqualToString:kDefaultPasswordSHA256Hex];
    NSMutableDictionary *verifier = [@{
        kKeyMode: kVerifierModeWCRefineS,
        kKeySalt: [NSData dataWithBytes:salt length:sizeof(salt)],
        kKeyIterations: @(kPBKDF2Iterations),
        kKeyHash: [NSData dataWithBytes:derived length:sizeof(derived)],
        kKeyIsDefault: @(isDefault),
    } mutableCopy];
    (void)memset_s(salt, sizeof(salt), 0, sizeof(salt));
    (void)memset_s(derived, sizeof(derived), 0, sizeof(derived));
    return verifier;
}

static BOOL VerifyPasswordAgainstVerifier(id verifierObj,
                                          NSString *trimmedPassword,
                                          BOOL * _Nullable outNeedsUpgrade) {
    if (outNeedsUpgrade) *outNeedsUpgrade = NO;
    if (!IsValidVerifierDict(verifierObj) || !ValidPasswordLength(trimmedPassword)) return NO;

    NSDictionary *verifier = (NSDictionary *)verifierObj;
    NSString *mode = verifier[kKeyMode];
    NSData *salt = verifier[kKeySalt];
    uint32_t iterations = static_cast<uint32_t>([verifier[kKeyIterations] unsignedIntValue]);
    NSData *expectedHash = verifier[kKeyHash];

    uint8_t stackPwd[256];
    const uint8_t *pwdPtr = nullptr;
    size_t pwdLen = 0;
    NSMutableData *heapPwd = nil;
    if (!CopyPasswordUTF8(trimmedPassword, stackPwd, sizeof(stackPwd), &pwdPtr, &pwdLen, &heapPwd)) {
        (void)memset_s(stackPwd, sizeof(stackPwd), 0, sizeof(stackPwd));
        return NO;
    }

    uint8_t derived[kHashLength];
    BOOL derivedOK = NO;
    BOOL isWCRefineS = [mode isEqualToString:kVerifierModeWCRefineS];
    if (isWCRefineS) {
        uint8_t digest[CC_SHA256_DIGEST_LENGTH];
        char hexBuf[kSHA256HexLength];
        CC_SHA256(pwdPtr, static_cast<CC_LONG>(pwdLen), digest);
        BytesToLowerHex(digest, sizeof(digest), hexBuf);
        derivedOK = DerivePBKDF2(reinterpret_cast<const uint8_t *>(hexBuf),
                                 sizeof(hexBuf),
                                 static_cast<const uint8_t *>(salt.bytes),
                                 salt.length,
                                 iterations,
                                 derived);
        (void)memset_s(digest, sizeof(digest), 0, sizeof(digest));
        (void)memset_s(hexBuf, sizeof(hexBuf), 0, sizeof(hexBuf));
    } else {
        derivedOK = DerivePBKDF2(pwdPtr,
                                 pwdLen,
                                 static_cast<const uint8_t *>(salt.bytes),
                                 salt.length,
                                 iterations,
                                 derived);
    }

    (void)memset_s(stackPwd, sizeof(stackPwd), 0, sizeof(stackPwd));
    WipeHeapBuffer(heapPwd);

    BOOL matched = NO;
    if (derivedOK) {
        matched = (timingsafe_bcmp(derived, expectedHash.bytes, kHashLength) == 0);
    }
    (void)memset_s(derived, sizeof(derived), 0, sizeof(derived));

    if (matched && isWCRefineS && outNeedsUpgrade) {
        *outNeedsUpgrade = YES;
    }
    return matched;
}

static BOOL VerifyWCRefineSHashAgainstVerifier(id verifierObj, NSString *lowerHex) {
    if (!IsValidVerifierDict(verifierObj) || lowerHex.length != kSHA256HexLength) return NO;
    NSDictionary *verifier = (NSDictionary *)verifierObj;
    if (![verifier[kKeyMode] isEqualToString:kVerifierModeWCRefineS]) return NO;

    NSData *salt = verifier[kKeySalt];
    uint32_t iterations = static_cast<uint32_t>([verifier[kKeyIterations] unsignedIntValue]);
    NSData *expectedHash = verifier[kKeyHash];

    char hexBuf[kSHA256HexLength + 1];
    if (![lowerHex getCString:hexBuf maxLength:sizeof(hexBuf) encoding:NSASCIIStringEncoding]) {
        return NO;
    }

    uint8_t derived[kHashLength];
    BOOL derivedOK = DerivePBKDF2(reinterpret_cast<const uint8_t *>(hexBuf),
                                  kSHA256HexLength,
                                  static_cast<const uint8_t *>(salt.bytes),
                                  salt.length,
                                  iterations,
                                  derived);
    (void)memset_s(hexBuf, sizeof(hexBuf), 0, sizeof(hexBuf));

    BOOL matched = NO;
    if (derivedOK) {
        matched = (timingsafe_bcmp(derived, expectedHash.bytes, kHashLength) == 0);
    }
    (void)memset_s(derived, sizeof(derived), 0, sizeof(derived));
    return matched;
}

static BOOL VerifierIsDefaultPassword(id verifierObj) {
    if (!IsValidVerifierDict(verifierObj)) return NO;
    NSDictionary *verifier = (NSDictionary *)verifierObj;
    id cached = verifier[kKeyIsDefault];
    if ([cached isKindOfClass:[NSNumber class]]) {
        return [(NSNumber *)cached boolValue];
    }
    BOOL isDefault = VerifyPasswordAgainstVerifier(verifier, @"0000", nullptr);
    if ([verifierObj isKindOfClass:[NSMutableDictionary class]]) {
        ((NSMutableDictionary *)verifierObj)[kKeyIsDefault] = @(isDefault);
    }
    return isDefault;
}

static BOOL EnsurePrivateDirectory(NSString *directory, NSError * _Nullable * _Nullable error) {
    if (directory.length == 0) {
        SetError(error, WCRPrivateFriendErrorIOFailed, @"配置目录无效");
        return NO;
    }
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *fsError = nil;
    BOOL ok = [fm createDirectoryAtPath:directory
            withIntermediateDirectories:YES
                             attributes:@{NSFilePosixPermissions: @(0700)}
                                  error:&fsError];
    if (!ok) {
        os_log_error(StoreLog(), "private friend store directory create failed");
        SetError(error, WCRPrivateFriendErrorIOFailed, @"无法创建私有配置目录");
        return NO;
    }
    (void)chmod(directory.fileSystemRepresentation, 0700);
    return YES;
}

static BOOL WriteAllBytesFD(int fd, const uint8_t *bytes, size_t length) {
    size_t written = 0;
    while (written < length) {
        ssize_t n = write(fd, bytes + written, length - written);
        if (n < 0) {
            if (errno == EINTR) continue;
            return NO;
        }
        written += static_cast<size_t>(n);
    }
    return YES;
}

static BOOL WritePrivateFileAtomically(NSString *path,
                                       NSData *data,
                                       NSError * _Nullable * _Nullable error) {
    NSString *directory = [path stringByDeletingLastPathComponent];
    if (!EnsurePrivateDirectory(directory, error)) return NO;

    NSString *tempTemplate = [directory stringByAppendingPathComponent:@".private-friends.XXXXXX"];
    const char *tplCStr = tempTemplate.fileSystemRepresentation;
    if (!tplCStr) {
        SetError(error, WCRPrivateFriendErrorIOFailed, @"配置路径无效");
        return NO;
    }
    std::vector<char> mutableTemplate(tplCStr, tplCStr + std::strlen(tplCStr) + 1);
    int fd = mkstemp(mutableTemplate.data());
    if (fd < 0) {
        os_log_error(StoreLog(), "private friend store temp file create failed");
        SetError(error, WCRPrivateFriendErrorIOFailed, @"无法创建临时配置文件");
        return NO;
    }

    (void)fchmod(fd, 0600);
    BOOL ok = WriteAllBytesFD(fd, static_cast<const uint8_t *>(data.bytes), data.length);
    if (ok && fsync(fd) != 0) {
        ok = NO;
    }
    if (close(fd) != 0) {
        ok = NO;
    }
    if (!ok) {
        (void)unlink(mutableTemplate.data());
        os_log_error(StoreLog(), "private friend store write failed");
        SetError(error, WCRPrivateFriendErrorIOFailed, @"写入私有配置文件失败");
        return NO;
    }

    const char *destCStr = path.fileSystemRepresentation;
    if (!destCStr || rename(mutableTemplate.data(), destCStr) != 0) {
        (void)unlink(mutableTemplate.data());
        os_log_error(StoreLog(), "private friend store rename failed");
        SetError(error, WCRPrivateFriendErrorIOFailed, @"保存私有配置文件失败");
        return NO;
    }
    (void)chmod(destCStr, 0600);
    return YES;
}

static NSMutableDictionary<NSString *, id> *NewEmptyRootLocked(void) {
    NSMutableDictionary<NSString *, id> *root = [NSMutableDictionary dictionary];
    root[kKeySchemaVersion] = @(kSchemaVersion);
    root[kKeySlots] = [NSMutableDictionary dictionary];
    return root;
}

static BOOL EnsurePepperLocked(NSError * _Nullable * _Nullable error) {
    if (!gRoot) gRoot = NewEmptyRootLocked();
    id existing = gRoot[kKeyPepper];
    if ([existing isKindOfClass:[NSData class]] && ((NSData *)existing).length == kPepperLength) {
        return YES;
    }
    uint8_t pepper[kPepperLength];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(pepper), pepper) != errSecSuccess) {
        SetError(error, WCRPrivateFriendErrorCryptoFailed, @"无法生成账户槽位密钥");
        return NO;
    }
    gRoot[kKeyPepper] = [NSData dataWithBytes:pepper length:sizeof(pepper)];
    (void)memset_s(pepper, sizeof(pepper), 0, sizeof(pepper));
    return YES;
}

static NSString * _Nullable SlotKeyForOwnerLocked(NSString *ownerWxid,
                                                  NSError * _Nullable * _Nullable error) {
    if (ownerWxid.length == 0) return kDefaultSlotKey;
    if (!EnsurePepperLocked(error)) return nil;
    NSData *pepper = gRoot[kKeyPepper];
    NSData *ownerData = [ownerWxid dataUsingEncoding:NSUTF8StringEncoding];
    if (!ownerData || ownerData.length == 0) return kDefaultSlotKey;

    uint8_t mac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, pepper.bytes, pepper.length, ownerData.bytes, ownerData.length, mac);
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1];
    BytesToLowerHex(mac, sizeof(mac), hex);
    hex[sizeof(hex) - 1] = '\0';
    (void)memset_s(mac, sizeof(mac), 0, sizeof(mac));
    return [[NSString alloc] initWithBytes:hex length:sizeof(hex) - 1 encoding:NSASCIIStringEncoding];
}

static NSMutableDictionary<NSString *, id> *SlotsDictLocked(void) {
    if (!gRoot) gRoot = NewEmptyRootLocked();
    id slots = gRoot[kKeySlots];
    if ([slots isKindOfClass:[NSMutableDictionary class]]) {
        return (NSMutableDictionary<NSString *, id> *)slots;
    }
    NSMutableDictionary<NSString *, id> *mutableSlots = [NSMutableDictionary dictionary];
    if ([slots isKindOfClass:[NSDictionary class]]) {
        [(NSDictionary *)slots enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
            (void)stop;
            if ([key isKindOfClass:[NSString class]] && [obj isKindOfClass:[NSDictionary class]]) {
                mutableSlots[key] = [(NSDictionary *)obj mutableCopy];
            }
        }];
    }
    gRoot[kKeySlots] = mutableSlots;
    return mutableSlots;
}

static NSDictionary<NSString *, id> * _Nullable ExistingSlotLocked(NSString *slotKey) {
    if (!gRoot || slotKey.length == 0) return nil;
    NSDictionary *slots = [gRoot[kKeySlots] isKindOfClass:[NSDictionary class]] ? gRoot[kKeySlots] : nil;
    id slot = slots[slotKey];
    return [slot isKindOfClass:[NSDictionary class]] ? (NSDictionary<NSString *, id> *)slot : nil;
}

static NSMutableDictionary<NSString *, id> *MutableSlotLocked(NSString *slotKey) {
    NSMutableDictionary<NSString *, id> *slots = SlotsDictLocked();
    NSString *key = slotKey.length > 0 ? slotKey : kDefaultSlotKey;
    id existing = slots[key];
    if ([existing isKindOfClass:[NSMutableDictionary class]]) {
        return (NSMutableDictionary<NSString *, id> *)existing;
    }
    NSMutableDictionary<NSString *, id> *slot =
        [existing isKindOfClass:[NSDictionary class]]
            ? [(NSDictionary *)existing mutableCopy]
            : [NSMutableDictionary dictionary];
    slots[key] = slot;
    return slot;
}

static BOOL SlotBoolValue(NSDictionary * _Nullable slot, NSString *key, BOOL defaultValue) {
    id val = slot[key];
    return [val isKindOfClass:[NSNumber class]] ? [val boolValue] : defaultValue;
}

static BOOL SlotEffectiveEnabledLocked(NSDictionary * _Nullable slot) {
    return SlotBoolValue(slot, kKeyEnabled, NO) &&
           IsValidVerifierDict(slot[kKeyPasswordVerifier]);
}

static NSString *EffectiveSlotKeyLocked(void) {
    if (!gPreLoginUnion) {
        return gActiveSlotKey.length > 0 ? gActiveSlotKey : kDefaultSlotKey;
    }

    NSDictionary *slots = [gRoot[kKeySlots] isKindOfClass:[NSDictionary class]] ? gRoot[kKeySlots] : nil;
    NSArray<NSString *> *sortedKeys =
        slots.count > 0 ? [[slots allKeys] sortedArrayUsingSelector:@selector(compare:)] : nil;

    __block BOOL anyEffectivelyEnabled = NO;
    [slots enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
        (void)key;
        if ([obj isKindOfClass:[NSDictionary class]] &&
            SlotEffectiveEnabledLocked((NSDictionary *)obj)) {
            anyEffectivelyEnabled = YES;
            *stop = YES;
        }
    }];

    id lastSlot = gRoot[kKeyLastSlot];
    NSString *lastKey = ([lastSlot isKindOfClass:[NSString class]] && ((NSString *)lastSlot).length > 0)
                            ? (NSString *)lastSlot
                            : nil;

    if (anyEffectivelyEnabled) {
        if (lastKey && SlotEffectiveEnabledLocked(ExistingSlotLocked(lastKey))) {
            return lastKey;
        }
        if (SlotEffectiveEnabledLocked(ExistingSlotLocked(kDefaultSlotKey))) {
            return kDefaultSlotKey;
        }
        for (NSString *key in sortedKeys) {
            if (![key isKindOfClass:[NSString class]] || key.length == 0) continue;
            id obj = slots[key];
            if ([obj isKindOfClass:[NSDictionary class]] &&
                SlotEffectiveEnabledLocked((NSDictionary *)obj)) {
                return key;
            }
        }
        return kDefaultSlotKey;
    }

    if (lastKey && ExistingSlotLocked(lastKey)) {
        return lastKey;
    }
    if (ExistingSlotLocked(kDefaultSlotKey)) {
        return kDefaultSlotKey;
    }
    for (NSString *key in sortedKeys) {
        if (![key isKindOfClass:[NSString class]] || key.length == 0) continue;
        id obj = slots[key];
        if ([obj isKindOfClass:[NSDictionary class]] &&
            IsValidVerifierDict(((NSDictionary *)obj)[kKeyPasswordVerifier])) {
            return key;
        }
    }
    return kDefaultSlotKey;
}

static void BindSlotLocked(NSString *targetKey) {
    gActiveSlotKey = targetKey.length > 0 ? targetKey : kDefaultSlotKey;
    if (gPreLoginUnion) {
        gPreLoginUnion = false;
        gSlotEnabled = SlotEffectiveEnabledLocked(ExistingSlotLocked(gActiveSlotKey));
    }
}

static NSDictionary<NSString *, id> * _Nullable SettingsSlotLocked(void) {
    return ExistingSlotLocked(EffectiveSlotKeyLocked());
}

static NSArray<NSString *> *SanitizedUsernamesFromSlotLocked(NSDictionary * _Nullable slot) {
    id raw = slot[kKeyUsernames];
    if (![raw isKindOfClass:[NSArray class]]) return @[];
    NSMutableSet<NSString *> *unique = [NSMutableSet set];
    for (id item in (NSArray *)raw) {
        if ([item isKindOfClass:[NSString class]] && ValidUsernameLocked((NSString *)item)) {
            [unique addObject:(NSString *)item];
        }
    }
    return [[unique allObjects] sortedArrayUsingSelector:@selector(compare:)];
}

static NSDictionary<NSString *, NSString *> *SanitizedDisplayNamesFromSlotLocked(NSDictionary * _Nullable slot) {
    id raw = slot[kKeyDisplayNames];
    if (![raw isKindOfClass:[NSDictionary class]]) return @{};
    NSMutableDictionary<NSString *, NSString *> *out = [NSMutableDictionary dictionary];
    [(NSDictionary *)raw enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
        (void)stop;
        if (![key isKindOfClass:[NSString class]] || !ValidUsernameLocked((NSString *)key)) return;
        NSString *name = TrimAndClamp(obj, kMaxDisplayNameLength);
        if (name.length > 0) out[(NSString *)key] = name;
    }];
    return out;
}

static NSArray<NSString *> *PreLoginUnionUsernamesLocked(bool * _Nullable outAnyEnabled) {
    __block bool anyEnabled = false;
    NSMutableSet<NSString *> *unionSet = [NSMutableSet set];
    NSDictionary *slots = [gRoot[kKeySlots] isKindOfClass:[NSDictionary class]] ? gRoot[kKeySlots] : nil;
    [slots enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
        (void)key;
        (void)stop;
        if (![obj isKindOfClass:[NSDictionary class]]) return;
        NSDictionary *slot = (NSDictionary *)obj;
        if (!SlotEffectiveEnabledLocked(slot)) return;
        anyEnabled = true;
        for (NSString *username in SanitizedUsernamesFromSlotLocked(slot)) {
            [unionSet addObject:username];
        }
    }];
    if (outAnyEnabled) *outAnyEnabled = anyEnabled;
    return [[unionSet allObjects] sortedArrayUsingSelector:@selector(compare:)];
}

static NSInteger SlotIntegerValue(NSDictionary * _Nullable slot,
                                  NSString *key,
                                  NSInteger defaultValue) {
    id val = slot[key];
    return [val isKindOfClass:[NSNumber class]] ? [val integerValue] : defaultValue;
}

static void RefreshFastSnapshotLocked(void) {
    NSArray<NSString *> *usernames = nil;
    bool effectiveEnabled = false;
    bool effectiveLocked = true;

    if (gPreLoginUnion) {
        bool anyEnabled = false;
        usernames = PreLoginUnionUsernamesLocked(&anyEnabled);
        effectiveEnabled = anyEnabled;
        effectiveLocked = true;
        gSlotEnabled = anyEnabled;
        gLocked = true;
    } else {
        NSDictionary *slot = ExistingSlotLocked(gActiveSlotKey ?: kDefaultSlotKey);
        usernames = SanitizedUsernamesFromSlotLocked(slot);
        effectiveEnabled = gSlotEnabled;
        effectiveLocked = gLocked;
    }

    NSString *effectiveKey = EffectiveSlotKeyLocked();
    NSDictionary *activeSlot = ExistingSlotLocked(effectiveKey);
    id pwdVerifier = activeSlot[kKeyPasswordVerifier];
    id disableVerifier = activeSlot[kKeyDisableVerifier];
    bool hasPassword = IsValidVerifierDict(pwdVerifier);
    bool hasDisable = IsValidVerifierDict(disableVerifier);
    bool isDefaultPwd = hasPassword && VerifierIsDefaultPassword(pwdVerifier);

    bool blockVoip = SlotBoolValue(activeSlot, kKeyBlockVoipEnabled, NO);
    bool hideMoments = SlotBoolValue(activeSlot, kKeyHideMomentsEnabled, YES);
    bool chatCommandUnlock = SlotBoolValue(activeSlot, kKeyChatCommandUnlockEnabled, YES);
    bool unreadDot = SlotBoolValue(activeSlot, kKeyUnreadDotEnabled, NO);
    bool unreadPetColor = SlotBoolValue(activeSlot, kKeyUnreadPetColorEnabled, NO);

    if (gPreLoginUnion) {
        NSDictionary *slots =
            [gRoot[kKeySlots] isKindOfClass:[NSDictionary class]] ? gRoot[kKeySlots] : nil;
        __block bool anyEnabledSlot = false;
        __block bool unionBlockVoip = false;
        __block bool unionHideMoments = false;
        __block bool unionChatCmd = false;
        __block bool unionUnreadDot = false;
        __block bool unionUnreadPetColor = false;
        __block bool anyEnabledHasPwd = false;
        [slots enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
            (void)key;
            (void)stop;
            if (![obj isKindOfClass:[NSDictionary class]]) return;
            NSDictionary *slot = (NSDictionary *)obj;
            if (!SlotEffectiveEnabledLocked(slot)) return;
            anyEnabledSlot = true;
            anyEnabledHasPwd = true;
            unionBlockVoip = unionBlockVoip || SlotBoolValue(slot, kKeyBlockVoipEnabled, NO);
            unionHideMoments = unionHideMoments || SlotBoolValue(slot, kKeyHideMomentsEnabled, YES);
            unionChatCmd = unionChatCmd || SlotBoolValue(slot, kKeyChatCommandUnlockEnabled, YES);
            unionUnreadDot = unionUnreadDot || SlotBoolValue(slot, kKeyUnreadDotEnabled, NO);
            unionUnreadPetColor =
                unionUnreadPetColor || SlotBoolValue(slot, kKeyUnreadPetColorEnabled, NO);
        }];
        if (!hasPassword && anyEnabledHasPwd) {
            hasPassword = true;
        }
        if (anyEnabledSlot) {
            blockVoip = unionBlockVoip;
            hideMoments = unionHideMoments;
            chatCommandUnlock = unionChatCmd;
            unreadDot = unionUnreadDot;
            unreadPetColor = unionUnreadPetColor;
        }
    }

    std::unordered_set<std::string, StringHash, std::equal_to<>> nextSet;
    nextSet.reserve(usernames.count);
    for (NSString *username in usernames) {
        const char *utf8 = username.UTF8String;
        if (utf8 && utf8[0] != '\0') {
            nextSet.emplace(utf8);
        }
    }

    bool hasSelected = !nextSet.empty();
    bool concealing = effectiveEnabled && effectiveLocked;

    os_unfair_lock_lock(&gFastLock);
    gFastSelected.swap(nextSet);
    gFastConcealing = concealing;
    gFastHasSelected = hasSelected;
    os_unfair_lock_unlock(&gFastLock);

    uint32_t flags = 0;
    if (effectiveEnabled) flags |= kFlagEnabled;
    if (effectiveLocked) flags |= kFlagLocked;
    if (hasPassword) flags |= kFlagHasPassword;
    if (hasDisable) flags |= kFlagHasDisablePassword;
    if (isDefaultPwd) flags |= kFlagIsDefaultPassword;
    if (hasSelected) flags |= kFlagHasSelected;
    if (blockVoip) flags |= kFlagBlockVoip;
    if (hideMoments) flags |= kFlagHideMoments;
    if (chatCommandUnlock) flags |= kFlagChatCommandUnlock;
    if (unreadDot) flags |= kFlagUnreadDot;
    if (unreadPetColor) flags |= kFlagUnreadPetColor;
    gFlags.store(flags, std::memory_order_release);

    NSInteger hkCode = WCRPrivateFriendDefaultHotkeyKeyCode;
    WCRPrivateFriendHotkeyModifiers hkMods = WCRPrivateFriendDefaultHotkeyModifiers;
    if (activeSlot && activeSlot[kKeyHotkeyKeyCode] != nil) {
        NSInteger rawCode = SlotIntegerValue(activeSlot, kKeyHotkeyKeyCode, WCRPrivateFriendDefaultHotkeyKeyCode);
        NSInteger rawMods = SlotIntegerValue(activeSlot, kKeyHotkeyModifiers,
                                             (NSInteger)WCRPrivateFriendDefaultHotkeyModifiers);
        NormalizeHotkey(rawCode, static_cast<NSUInteger>(rawMods), &hkCode, &hkMods);
    }
    gPackedHotkey.store(PackHotkey(hkCode, hkMods), std::memory_order_release);

    gStateGeneration.fetch_add(1, std::memory_order_acq_rel);
}

static void ResetRateLimiterLocked(void) {
    gFailedAttempts = 0;
    gRateLimitUntil = 0.0;
}

static void ResetSearchBudgetLocked(void) {
    gSearchPBKDF2Timestamps.clear();
    gSearchPBKDF2CooldownUntil = 0.0;
}

static bool RecordFailedAttemptLocked(double now, NSTimeInterval * _Nullable retryAfterSeconds) {
    gFailedAttempts += 1;
    if (gFailedAttempts >= kRateLimitSecondThreshold) {
        gRateLimitUntil = now + kRateLimitSecondCooldown;
        if (retryAfterSeconds) *retryAfterSeconds = kRateLimitSecondCooldown;
        return true;
    }
    if (gFailedAttempts >= kRateLimitFirstThreshold) {
        gRateLimitUntil = now + kRateLimitFirstCooldown;
        if (retryAfterSeconds) *retryAfterSeconds = kRateLimitFirstCooldown;
        return true;
    }
    return false;
}

static NSArray<NSString *> *CandidateSlotKeysLocked(NSString *effectiveKey, BOOL requirePwdVerifier) {
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSDictionary *effectiveSlot = ExistingSlotLocked(effectiveKey);
    BOOL effectiveValid = requirePwdVerifier
                              ? IsValidVerifierDict(effectiveSlot[kKeyPasswordVerifier])
                              : (IsValidVerifierDict(effectiveSlot[kKeyPasswordVerifier]) ||
                                 IsValidVerifierDict(effectiveSlot[kKeyDisableVerifier]));
    if (gPreLoginUnion && gSlotEnabled && !SlotEffectiveEnabledLocked(effectiveSlot)) {
        effectiveValid = NO;
    }
    if (effectiveValid) {
        [keys addObject:effectiveKey];
    }
    if (gPreLoginUnion) {
        NSDictionary *slots =
            [gRoot[kKeySlots] isKindOfClass:[NSDictionary class]] ? gRoot[kKeySlots] : nil;
        NSArray<NSString *> *sortedKeys =
            [[slots allKeys] sortedArrayUsingSelector:@selector(compare:)];
        for (NSString *key in sortedKeys) {
            if (![key isKindOfClass:[NSString class]] || key.length == 0) continue;
            if ([key isEqualToString:effectiveKey]) continue;
            id obj = slots[key];
            if (![obj isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary *slot = (NSDictionary *)obj;
            if (!SlotEffectiveEnabledLocked(slot)) continue;
            BOOL valid = requirePwdVerifier
                             ? IsValidVerifierDict(slot[kKeyPasswordVerifier])
                             : (IsValidVerifierDict(slot[kKeyPasswordVerifier]) ||
                                IsValidVerifierDict(slot[kKeyDisableVerifier]));
            if (valid) {
                [keys addObject:key];
            }
        }
    }
    return keys;
}

static void LoadRootFromDiskLocked(void) {
    gRoot = NewEmptyRootLocked();
    if (!CanAccessDiskLocked()) return;

    NSString *path = ActiveStoragePathLocked();
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data || data.length == 0) return;

    NSError *parseError = nil;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                         options:NSPropertyListMutableContainers
                                                          format:nullptr
                                                           error:&parseError];
    if (![plist isKindOfClass:[NSDictionary class]]) {
        os_log_error(StoreLog(), "private friend store plist invalid");
        return;
    }

    NSDictionary *dict = (NSDictionary *)plist;
    gRoot[kKeySchemaVersion] = @(kSchemaVersion);
    id pepper = dict[kKeyPepper];
    if ([pepper isKindOfClass:[NSData class]] && ((NSData *)pepper).length == kPepperLength) {
        gRoot[kKeyPepper] = [(NSData *)pepper copy];
    }
    id lastSlot = dict[kKeyLastSlot];
    if ([lastSlot isKindOfClass:[NSString class]] && ((NSString *)lastSlot).length > 0) {
        gRoot[kKeyLastSlot] = [(NSString *)lastSlot copy];
    }

    NSMutableDictionary<NSString *, id> *cleanSlots = [NSMutableDictionary dictionary];
    id rawSlots = dict[kKeySlots];
    if ([rawSlots isKindOfClass:[NSDictionary class]]) {
        [(NSDictionary *)rawSlots enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
            (void)stop;
            if (![key isKindOfClass:[NSString class]] || ((NSString *)key).length == 0) return;
            if (![obj isKindOfClass:[NSDictionary class]]) return;
            cleanSlots[key] = [(NSDictionary *)obj mutableCopy];
        }];
    }
    gRoot[kKeySlots] = cleanSlots;
}

static void EnsureLoadedLocked(void) {
    if (gLoaded.load(std::memory_order_acquire)) return;

    LoadRootFromDiskLocked();
    ResetRateLimiterLocked();
    ResetSearchBudgetLocked();
    gLocked = true;

    if (gAccountSynced && gCurrentOwnerWxid.length > 0) {
        gPreLoginUnion = false;
        NSString *slotKey = SlotKeyForOwnerLocked(gCurrentOwnerWxid, nullptr);
        gActiveSlotKey = slotKey ?: kDefaultSlotKey;
        NSDictionary *slot = ExistingSlotLocked(gActiveSlotKey);
        gSlotEnabled = SlotEffectiveEnabledLocked(slot);
    } else {
        gPreLoginUnion = true;
        gActiveSlotKey = kDefaultSlotKey;
        gSlotEnabled = false;
    }

    RefreshFastSnapshotLocked();
    gLoaded.store(true, std::memory_order_release);
}

static void EnsureLoadedIfNeeded(void) {
    if (gLoaded.load(std::memory_order_acquire)) return;
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
}

static BOOL SaveRootLocked(NSError * _Nullable * _Nullable error) {
    if (!CanAccessDiskLocked()) {
        SetError(error, WCRPrivateFriendErrorNotAllowed, @"当前宿主进程不允许写入私有好友配置");
        return NO;
    }
    if (!EnsurePepperLocked(error)) return NO;

    gRoot[kKeySchemaVersion] = @(kSchemaVersion);
    id prevLastSlot = gRoot[kKeyLastSlot];
    NSString *slotKey = gActiveSlotKey.length > 0 ? gActiveSlotKey : kDefaultSlotKey;
    if (ExistingSlotLocked(slotKey)) {
        gRoot[kKeyLastSlot] = slotKey;
    }

    NSError *serError = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:gRoot
                                                              format:NSPropertyListBinaryFormat_v1_0
                                                             options:0
                                                               error:&serError];
    if (!data) {
        if (prevLastSlot) {
            gRoot[kKeyLastSlot] = prevLastSlot;
        } else {
            [gRoot removeObjectForKey:kKeyLastSlot];
        }
        os_log_error(StoreLog(), "private friend store serialize failed");
        SetError(error, WCRPrivateFriendErrorIOFailed, @"序列化私有配置失败");
        return NO;
    }
    BOOL ok = WritePrivateFileAtomically(ActiveStoragePathLocked(), data, error);
    if (!ok) {
        if (prevLastSlot) {
            gRoot[kKeyLastSlot] = prevLastSlot;
        } else {
            [gRoot removeObjectForKey:kKeyLastSlot];
        }
    }
    return ok;
}

static BOOL UpgradeVerifierInPlaceLocked(NSMutableDictionary *slot,
                                         NSString *verifierKey,
                                         NSString *trimmedPassword) {
    NSMutableDictionary *upgraded = CreateNativeVerifier(trimmedPassword, nullptr);
    if (!upgraded) return NO;
    id previous = slot[verifierKey];
    slot[verifierKey] = upgraded;
    if (!SaveRootLocked(nullptr)) {
        if (previous) {
            slot[verifierKey] = previous;
        } else {
            [slot removeObjectForKey:verifierKey];
        }
        return NO;
    }
    return YES;
}

static void PruneBackupsInDirectory(NSString *backupDir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:backupDir error:nil];
    if (!entries) return;

    NSMutableArray<NSDictionary<NSString *, id> *> *files = [NSMutableArray array];
    for (NSString *name in entries) {
        if (![name hasPrefix:kBackupPrefix] || ![name hasSuffix:kBackupSuffix]) continue;
        NSString *fullPath = [backupDir stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
        NSDate *mtime = attrs[NSFileModificationDate] ?: [NSDate distantPast];
        [files addObject:@{@"path": fullPath, @"name": name, @"date": mtime}];
    }

    if (files.count <= kMaxBackupFiles) return;
    [files sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        NSComparisonResult cmp = [((NSDate *)a[@"date"]) compare:(NSDate *)b[@"date"]];
        if (cmp != NSOrderedSame) return cmp;
        return [((NSString *)a[@"name"]) compare:(NSString *)b[@"name"]];
    }];

    NSUInteger removeCount = files.count - kMaxBackupFiles;
    for (NSUInteger i = 0; i < removeCount; ++i) {
        [fm removeItemAtPath:files[i][@"path"] error:nil];
    }
}

#pragma mark - Lifecycle & Account Sync

void WCRPrivateFriendStoreBootstrap(void) {
    {
        std::lock_guard<std::mutex> lock(gLock);
        gLoaded.store(false, std::memory_order_release);
        EnsureLoadedLocked();
    }
    PostStateDidChange();
}

void WCRPrivateFriendStoreSyncAccount(NSString * _Nullable ownerWxid) {
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *normalized = NormalizeOwnerWxid(ownerWxid);

        if (normalized.length == 0) {
            if (!gAccountSynced && gPreLoginUnion) return;
            gAccountSynced = false;
            gCurrentOwnerWxid = nil;
            gActiveSlotKey = kDefaultSlotKey;
            gPreLoginUnion = true;
            ResetRateLimiterLocked();
            ResetSearchBudgetLocked();
            gLocked = true;
            RefreshFastSnapshotLocked();
            shouldPost = YES;
        } else if (gAccountSynced && [gCurrentOwnerWxid isEqualToString:normalized]) {
            return;
        } else {
            NSString *slotKey = SlotKeyForOwnerLocked(normalized, nullptr);
            if (!slotKey) return;
            gCurrentOwnerWxid = [normalized copy];
            gAccountSynced = true;
            gPreLoginUnion = false;
            gActiveSlotKey = slotKey;
            ResetRateLimiterLocked();
            ResetSearchBudgetLocked();

            BOOL migratedDefault = NO;
            if (![slotKey isEqualToString:kDefaultSlotKey]) {
                NSDictionary *defaultSlot = ExistingSlotLocked(kDefaultSlotKey);
                if (defaultSlot) {
                    NSMutableDictionary<NSString *, id> *slots = SlotsDictLocked();
                    NSDictionary *existingTarget = ExistingSlotLocked(slotKey);
                    id prevDefaultCopy = [defaultSlot mutableCopy];
                    id prevTargetCopy = existingTarget ? [existingTarget mutableCopy] : nil;
                    id prevLastSlot = gRoot[kKeyLastSlot];

                    if (!existingTarget) {
                        NSMutableDictionary *moved = [defaultSlot mutableCopy];
                        moved[kKeyUsernames] = SanitizedUsernamesFromSlotLocked(moved);
                        moved[kKeyDisplayNames] = SanitizedDisplayNamesFromSlotLocked(moved);
                        slots[slotKey] = moved;
                    } else {
                        NSMutableDictionary *merged = [existingTarget mutableCopy];
                        NSMutableSet<NSString *> *mergedUsers =
                            [NSMutableSet setWithArray:SanitizedUsernamesFromSlotLocked(merged)];
                        for (NSString *u in SanitizedUsernamesFromSlotLocked(defaultSlot)) {
                            [mergedUsers addObject:u];
                        }
                        merged[kKeyUsernames] =
                            [[mergedUsers allObjects] sortedArrayUsingSelector:@selector(compare:)];

                        NSMutableDictionary<NSString *, NSString *> *mergedNames =
                            [SanitizedDisplayNamesFromSlotLocked(merged) mutableCopy];
                        NSDictionary<NSString *, NSString *> *defaultNames =
                            SanitizedDisplayNamesFromSlotLocked(defaultSlot);
                        [defaultNames enumerateKeysAndObjectsUsingBlock:^(NSString *k, NSString *v, BOOL *stop) {
                            (void)stop;
                            if (mergedNames[k].length == 0 && v.length > 0) {
                                mergedNames[k] = v;
                            }
                        }];
                        merged[kKeyDisplayNames] = mergedNames;

                        if (!IsValidVerifierDict(merged[kKeyPasswordVerifier]) &&
                            IsValidVerifierDict(defaultSlot[kKeyPasswordVerifier])) {
                            merged[kKeyPasswordVerifier] =
                                [defaultSlot[kKeyPasswordVerifier] mutableCopy];
                        }
                        if (!IsValidVerifierDict(merged[kKeyDisableVerifier]) &&
                            IsValidVerifierDict(defaultSlot[kKeyDisableVerifier]) &&
                            !VerifiersIdentical(merged[kKeyPasswordVerifier],
                                                defaultSlot[kKeyDisableVerifier])) {
                            merged[kKeyDisableVerifier] =
                                [defaultSlot[kKeyDisableVerifier] mutableCopy];
                        }

                        NSArray<NSString *> *settingKeys = @[
                            kKeyNotifyMode,
                            kKeyDisguiseTitle,
                            kKeyDisguiseBody,
                            kKeySearchUnlockEnabled,
                            kKeyReturnHomeAfterSearchUnlock,
                            kKeyQuickRemoveByWxid,
                            kKeyLockOnScreenLock,
                            kKeyLockOnMinimize,
                            kKeyLockOnResignDelaySeconds,
                            kKeyIdleLockMinutes,
                            kKeyHideMenuWhenLocked,
                            kKeyTouchIDEnabled,
                            kKeyBlockVoipEnabled,
                            kKeyHideMomentsEnabled,
                            kKeyChatCommandUnlockEnabled,
                            kKeyUnreadDotEnabled,
                            kKeyUnreadDotSize,
                            kKeyUnreadDotColorLight,
                            kKeyUnreadDotColorDark,
                            kKeyUnreadPetColorEnabled,
                            kKeyUnreadPetAlertHue,
                            kKeyHotkeyKeyCode,
                            kKeyHotkeyModifiers,
                        ];
                        for (NSString *settingKey in settingKeys) {
                            if (merged[settingKey] == nil && defaultSlot[settingKey] != nil) {
                                merged[settingKey] = [defaultSlot[settingKey] copy];
                            }
                        }

                        BOOL mergedEnabled =
                            (SlotBoolValue(merged, kKeyEnabled, NO) ||
                             SlotBoolValue(defaultSlot, kKeyEnabled, NO)) &&
                            IsValidVerifierDict(merged[kKeyPasswordVerifier]);
                        merged[kKeyEnabled] = @(mergedEnabled);
                        slots[slotKey] = merged;
                    }

                    [slots removeObjectForKey:kDefaultSlotKey];
                    gRoot[kKeyLastSlot] = slotKey;

                    if (CanAccessDiskLocked()) {
                        if (!SaveRootLocked(nullptr)) {
                            slots[kDefaultSlotKey] = prevDefaultCopy;
                            if (prevTargetCopy) {
                                slots[slotKey] = prevTargetCopy;
                            } else {
                                [slots removeObjectForKey:slotKey];
                            }
                            if (prevLastSlot) {
                                gRoot[kKeyLastSlot] = prevLastSlot;
                            } else {
                                [gRoot removeObjectForKey:kKeyLastSlot];
                            }
                        } else {
                            migratedDefault = YES;
                        }
                    } else {
                        migratedDefault = YES;
                    }
                }
            }

            NSDictionary *slot = ExistingSlotLocked(slotKey);
            gSlotEnabled = SlotEffectiveEnabledLocked(slot);
            gLocked = true;
            RefreshFastSnapshotLocked();

            if (!migratedDefault && slot && CanAccessDiskLocked()) {
                NSString *path = ActiveStoragePathLocked();
                id prevLastSlot = gRoot[kKeyLastSlot];
                if ([[NSFileManager defaultManager] fileExistsAtPath:path] &&
                    ![prevLastSlot isEqual:slotKey]) {
                    gRoot[kKeyLastSlot] = slotKey;
                    if (!SaveRootLocked(nullptr)) {
                        if (prevLastSlot) {
                            gRoot[kKeyLastSlot] = prevLastSlot;
                        } else {
                            [gRoot removeObjectForKey:kKeyLastSlot];
                        }
                    }
                }
            }
            shouldPost = YES;
        }
    }
    if (shouldPost) PostStateDidChange();
}

void WCRPrivateFriendStoreSetStoragePathForTesting(NSString * _Nullable path) {
    std::lock_guard<std::mutex> lock(gLock);
    gTestStoragePath = path.length > 0 ? [path copy] : nil;
    gLoaded.store(false, std::memory_order_release);
    gPreLoginUnion = false;
    gAccountSynced = false;
    gCurrentOwnerWxid = nil;
    gActiveSlotKey = kDefaultSlotKey;
    gRoot = nil;
    gSlotEnabled = false;
    gLocked = true;
    ResetRateLimiterLocked();
    ResetSearchBudgetLocked();
    gAuthModalDepth.store(0, std::memory_order_release);
    gResignIgnoreUntil.store(0.0, std::memory_order_release);

    os_unfair_lock_lock(&gFastLock);
    gFastSelected.clear();
    gFastConcealing = false;
    gFastHasSelected = false;
    os_unfair_lock_unlock(&gFastLock);

    gFlags.store(kDefaultFlags, std::memory_order_release);
    gPackedHotkey.store(
        PackHotkey(WCRPrivateFriendDefaultHotkeyKeyCode, WCRPrivateFriendDefaultHotkeyModifiers),
        std::memory_order_release);
}

NSString *WCRPrivateFriendStoreDefaultPath(void) {
    return [[NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/WCRefine"]
        stringByAppendingPathComponent:@"private-friends.plist"];
}

#pragma mark - Core Predicates & Hot Path

BOOL WCRPrivateFriendIsEnabled(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagEnabled) != 0;
}

BOOL WCRPrivateFriendIsLocked(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagLocked) != 0;
}

BOOL WCRPrivateFriendAreHidden(void) {
    EnsureLoadedIfNeeded();
    const uint32_t flags = gFlags.load(std::memory_order_acquire);
    return (flags & (kFlagEnabled | kFlagLocked)) == (kFlagEnabled | kFlagLocked);
}

BOOL WCRPrivateFriendHasPassword(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagHasPassword) != 0;
}

BOOL WCRPrivateFriendHasDisablePassword(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagHasDisablePassword) != 0;
}

BOOL WCRPrivateFriendIsDefaultPassword(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagIsDefaultPassword) != 0;
}

uint64_t WCRPrivateFriendStateGeneration(void) {
    if (!gLoaded.load(std::memory_order_acquire)) {
        @autoreleasepool {
            EnsureLoadedIfNeeded();
        }
    }
    return gStateGeneration.load(std::memory_order_acquire);
}

BOOL WCRPrivateFriendValidUsername(NSString * _Nullable username) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return ValidUsernameLocked(username);
}

bool WCRPrivateFriendShouldConcealUTF8(const char * _Nullable data, size_t length) {
    if (!data || length < 5 || length > 128) return false;
    if (!gLoaded.load(std::memory_order_acquire)) {
        @autoreleasepool {
            EnsureLoadedIfNeeded();
        }
    }
    const uint32_t flags = gFlags.load(std::memory_order_acquire);
    if ((flags & (kFlagEnabled | kFlagLocked)) != (kFlagEnabled | kFlagLocked)) return false;

    std::string_view key(data, length);
    os_unfair_lock_lock(&gFastLock);
    bool hit = gFastConcealing && !gFastSelected.empty() &&
               gFastSelected.find(key) != gFastSelected.end();
    os_unfair_lock_unlock(&gFastLock);
    return hit;
}

bool WCRPrivateFriendIsSelectedUTF8(const char * _Nullable data, size_t length) {
    if (!data || length < 5 || length > 128) return false;
    if (!gLoaded.load(std::memory_order_acquire)) {
        @autoreleasepool {
            EnsureLoadedIfNeeded();
        }
    }
    const uint32_t flags = gFlags.load(std::memory_order_acquire);
    if ((flags & kFlagHasSelected) == 0) return false;

    std::string_view key(data, length);
    os_unfair_lock_lock(&gFastLock);
    bool hit = gFastHasSelected && !gFastSelected.empty() &&
               gFastSelected.find(key) != gFastSelected.end();
    os_unfair_lock_unlock(&gFastLock);
    return hit;
}

BOOL WCRPrivateFriendIsSelectedUsername(NSString * _Nullable username) {
    if (![username isKindOfClass:[NSString class]] || username.length < 5 || username.length > 128) {
        return NO;
    }
    EnsureLoadedIfNeeded();
    if ((gFlags.load(std::memory_order_acquire) & kFlagHasSelected) == 0) return NO;

    char stackBuf[256];
    if ([username getCString:stackBuf maxLength:sizeof(stackBuf) encoding:NSUTF8StringEncoding]) {
        return WCRPrivateFriendIsSelectedUTF8(stackBuf, std::strlen(stackBuf)) ? YES : NO;
    }
    const char *utf8 = username.UTF8String;
    return utf8 ? (WCRPrivateFriendIsSelectedUTF8(utf8, std::strlen(utf8)) ? YES : NO) : NO;
}

BOOL WCRPrivateFriendShouldConcealUsername(NSString * _Nullable username) {
    if (![username isKindOfClass:[NSString class]] || username.length < 5 || username.length > 128) {
        return NO;
    }
    EnsureLoadedIfNeeded();
    const uint32_t flags = gFlags.load(std::memory_order_acquire);
    if ((flags & (kFlagEnabled | kFlagLocked)) != (kFlagEnabled | kFlagLocked)) return NO;

    char stackBuf[256];
    if ([username getCString:stackBuf maxLength:sizeof(stackBuf) encoding:NSUTF8StringEncoding]) {
        return WCRPrivateFriendShouldConcealUTF8(stackBuf, std::strlen(stackBuf)) ? YES : NO;
    }
    const char *utf8 = username.UTF8String;
    return utf8 ? (WCRPrivateFriendShouldConcealUTF8(utf8, std::strlen(utf8)) ? YES : NO) : NO;
}

static inline char AsciiLower(char c) noexcept {
    return (c >= 'A' && c <= 'Z') ? static_cast<char>(c + ('a' - 'A')) : c;
}

static inline bool IsAsciiWhitespace(char c) noexcept {
    return c == ' ' || c == '\t' || c == '\r' || c == '\n';
}

static bool AsciiEqualIgnoreCase(const char *a, const char *b, size_t len) noexcept {
    for (size_t i = 0; i < len; ++i) {
        if (AsciiLower(a[i]) != AsciiLower(b[i])) return false;
    }
    return true;
}

static size_t FindFavXmlTagCaseInsensitive(const char *bytes,
                                           size_t start,
                                           size_t end,
                                           const char *needle,
                                           size_t needleLen) noexcept {
    if (end < start || needleLen == 0 || end - start < needleLen) return end;
    const size_t limit = end - needleLen + 1;
    size_t pos = start;
    const char firstChar = needle[0];
    while (pos < limit) {
        const void *hit = std::memchr(bytes + pos, firstChar, limit - pos);
        if (!hit) return end;
        const size_t idx = static_cast<size_t>(static_cast<const char *>(hit) - bytes);
        if (AsciiEqualIgnoreCase(bytes + idx, needle, needleLen)) {
            return idx;
        }
        pos = idx + 1;
    }
    return end;
}

static bool ScanFavXmlTagSlice(const char *bytes,
                               size_t length,
                               const char *openTag,
                               size_t openTagLen,
                               const char *closeTag,
                               size_t closeTagLen) {
    static constexpr char kCdataPrefix[] = "<![cdata[";
    static constexpr size_t kCdataPrefixLen = sizeof(kCdataPrefix) - 1;
    static constexpr char kCdataSuffix[] = "]]>";
    static constexpr size_t kCdataSuffixLen = sizeof(kCdataSuffix) - 1;

    size_t pos = 0;
    while (pos < length) {
        const size_t openPos =
            FindFavXmlTagCaseInsensitive(bytes, pos, length, openTag, openTagLen);
        if (openPos >= length) return false;

        const size_t valStart = openPos + openTagLen;
        const size_t searchEnd = std::min(length, valStart + static_cast<size_t>(256));
        const size_t closePos =
            FindFavXmlTagCaseInsensitive(bytes, valStart, searchEnd, closeTag, closeTagLen);
        const size_t nestedPos =
            FindFavXmlTagCaseInsensitive(bytes, valStart, closePos, openTag, openTagLen);
        if (nestedPos < closePos) {
            pos = nestedPos;
            continue;
        }
        if (closePos >= searchEnd) {
            pos = valStart;
            continue;
        }

        const char *innerPtr = bytes + valStart;
        size_t innerLen = closePos - valStart;
        while (innerLen > 0 && IsAsciiWhitespace(innerPtr[0])) {
            ++innerPtr;
            --innerLen;
        }
        while (innerLen > 0 && IsAsciiWhitespace(innerPtr[innerLen - 1])) {
            --innerLen;
        }

        if (innerLen >= kCdataPrefixLen + kCdataSuffixLen &&
            AsciiEqualIgnoreCase(innerPtr, kCdataPrefix, kCdataPrefixLen) &&
            std::memcmp(innerPtr + innerLen - kCdataSuffixLen, kCdataSuffix, kCdataSuffixLen) == 0) {
            innerPtr += kCdataPrefixLen;
            innerLen -= (kCdataPrefixLen + kCdataSuffixLen);
            while (innerLen > 0 && IsAsciiWhitespace(innerPtr[0])) {
                ++innerPtr;
                --innerLen;
            }
            while (innerLen > 0 && IsAsciiWhitespace(innerPtr[innerLen - 1])) {
                --innerLen;
            }
        }

        if (innerLen >= 1 && innerLen <= 128 &&
            WCRPrivateFriendShouldConcealUTF8(innerPtr, innerLen)) {
            return true;
        }
        pos = closePos + closeTagLen;
    }
    return false;
}

static bool ScanFavXmlSlice(const char *bytes, size_t length) {
    if (!bytes || length == 0) return false;
    return ScanFavXmlTagSlice(bytes, length, "<fromusr>", 9, "</fromusr>", 10) ||
           ScanFavXmlTagSlice(bytes, length, "<tousr>", 7, "</tousr>", 8) ||
           ScanFavXmlTagSlice(bytes, length, "<realchatname>", 14, "</realchatname>", 15) ||
           ScanFavXmlTagSlice(bytes, length, "<chatusr>", 9, "</chatusr>", 10);
}

BOOL WCRPrivateFriendFavXmlMatchesConcealedUTF8(const char * _Nullable bytes, size_t length) {
    constexpr size_t kMaxXmlBytes = 16u * 1024u * 1024u;
    constexpr size_t kDirectScanLimit = 256u * 1024u;
    constexpr size_t kWindowBytes = 128u * 1024u;

    if (!bytes || length == 0 || length > kMaxXmlBytes) return NO;
    if (!gLoaded.load(std::memory_order_acquire)) {
        @autoreleasepool {
            EnsureLoadedIfNeeded();
        }
    }
    if (!WCRPrivateFriendAreHidden()) return NO;
    if ((gFlags.load(std::memory_order_acquire) & kFlagHasSelected) == 0) return NO;

    if (length <= kDirectScanLimit) {
        return ScanFavXmlSlice(bytes, length) ? YES : NO;
    }
    if (ScanFavXmlSlice(bytes, kWindowBytes)) return YES;
    return ScanFavXmlSlice(bytes + (length - kWindowBytes), kWindowBytes) ? YES : NO;
}

#pragma mark - Friend List & Display Names

NSArray<NSString *> *WCRPrivateFriendSelectedUsernames(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    if (gPreLoginUnion) {
        return PreLoginUnionUsernamesLocked(nullptr);
    }
    return SanitizedUsernamesFromSlotLocked(ExistingSlotLocked(gActiveSlotKey ?: kDefaultSlotKey));
}

NSDictionary<NSString *, NSString *> *WCRPrivateFriendDisplayNames(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SanitizedDisplayNamesFromSlotLocked(ExistingSlotLocked(EffectiveSlotKeyLocked()));
}

NSString * _Nullable WCRPrivateFriendDisplayNameForUsername(NSString *username) {
    if (![username isKindOfClass:[NSString class]] || username.length == 0) return nil;
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    NSDictionary *slot = ExistingSlotLocked(EffectiveSlotKeyLocked());
    NSDictionary *names = [slot[kKeyDisplayNames] isKindOfClass:[NSDictionary class]]
                              ? slot[kKeyDisplayNames]
                              : nil;
    NSString *value = TrimAndClamp(names[username], kMaxDisplayNameLength);
    return value.length > 0 ? value : nil;
}

void WCRPrivateFriendSetSelectedUsernames(NSArray<NSString *> *usernames) {
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSMutableSet<NSString *> *nextSet = [NSMutableSet set];
        if ([usernames isKindOfClass:[NSArray class]]) {
            for (id item in usernames) {
                if ([item isKindOfClass:[NSString class]] && ValidUsernameLocked((NSString *)item)) {
                    [nextSet addObject:(NSString *)item];
                }
            }
        }
        NSArray<NSString *> *sorted = [[nextSet allObjects] sortedArrayUsingSelector:@selector(compare:)];
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        NSArray<NSString *> *previous = SanitizedUsernamesFromSlotLocked(existing);
        id prevNames = existing[kKeyDisplayNames];
        NSMutableDictionary<NSString *, NSString *> *keptNames = [NSMutableDictionary dictionary];
        if ([prevNames isKindOfClass:[NSDictionary class]]) {
            [(NSDictionary *)prevNames enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
                (void)stop;
                if ([key isKindOfClass:[NSString class]] && [nextSet containsObject:(NSString *)key]) {
                    NSString *name = TrimAndClamp(obj, kMaxDisplayNameLength);
                    if (name.length > 0) keptNames[(NSString *)key] = name;
                }
            }];
        }

        BOOL namesChanged = ![(prevNames ?: @{}) isEqual:keptNames];
        if ([previous isEqualToArray:sorted] && !namesChanged) return;

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldUsers = slot[kKeyUsernames];
        slot[kKeyUsernames] = sorted;
        slot[kKeyDisplayNames] = keptNames;
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(nullptr)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else {
                if (oldUsers) {
                    slot[kKeyUsernames] = oldUsers;
                } else {
                    [slot removeObjectForKey:kKeyUsernames];
                }
                if (prevNames) {
                    slot[kKeyDisplayNames] = prevNames;
                } else {
                    [slot removeObjectForKey:kKeyDisplayNames];
                }
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
}

BOOL WCRPrivateFriendAddUsername(NSString *username, NSString * _Nullable displayName) {
    BOOL shouldPost = NO;
    BOOL ok = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        if (!ValidUsernameLocked(username)) return NO;

        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        NSMutableSet<NSString *> *set =
            [NSMutableSet setWithArray:SanitizedUsernamesFromSlotLocked(existing)];
        BOOL listChanged = ![set containsObject:username];
        [set addObject:username];

        NSMutableDictionary<NSString *, NSString *> *names =
            [SanitizedDisplayNamesFromSlotLocked(existing) mutableCopy];
        BOOL nameChanged = NO;
        NSString *trimmedName = TrimAndClamp(displayName, kMaxDisplayNameLength);
        if (trimmedName.length > 0 && ![names[username] isEqualToString:trimmedName]) {
            names[username] = trimmedName;
            nameChanged = YES;
        }

        if (!listChanged && !nameChanged) return YES;

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldUsers = slot[kKeyUsernames];
        id oldNames = slot[kKeyDisplayNames];
        slot[kKeyUsernames] = [[set allObjects] sortedArrayUsingSelector:@selector(compare:)];
        slot[kKeyDisplayNames] = names;
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(nullptr)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else {
                if (oldUsers) {
                    slot[kKeyUsernames] = oldUsers;
                } else {
                    [slot removeObjectForKey:kKeyUsernames];
                }
                if (oldNames) {
                    slot[kKeyDisplayNames] = oldNames;
                } else {
                    [slot removeObjectForKey:kKeyDisplayNames];
                }
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return NO;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
        ok = YES;
    }
    if (shouldPost) PostStateDidChange();
    return ok;
}

BOOL WCRPrivateFriendRemoveUsername(NSString *username) {
    if (![username isKindOfClass:[NSString class]] || username.length == 0) return NO;
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        if (!existing) return NO;

        NSMutableSet<NSString *> *set =
            [NSMutableSet setWithArray:SanitizedUsernamesFromSlotLocked(existing)];
        if (![set containsObject:username]) return NO;

        [set removeObject:username];
        NSMutableDictionary<NSString *, NSString *> *names =
            [SanitizedDisplayNamesFromSlotLocked(existing) mutableCopy];
        [names removeObjectForKey:username];

        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldUsers = slot[kKeyUsernames];
        id oldNames = slot[kKeyDisplayNames];
        slot[kKeyUsernames] = [[set allObjects] sortedArrayUsingSelector:@selector(compare:)];
        slot[kKeyDisplayNames] = names;
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(nullptr)) {
            if (oldUsers) {
                slot[kKeyUsernames] = oldUsers;
            } else {
                [slot removeObjectForKey:kKeyUsernames];
            }
            if (oldNames) {
                slot[kKeyDisplayNames] = oldNames;
            } else {
                [slot removeObjectForKey:kKeyDisplayNames];
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return NO;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

void WCRPrivateFriendClearSelectedUsernames(void) {
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        if (!existing) return;

        NSArray *prevUsers = SanitizedUsernamesFromSlotLocked(existing);
        NSDictionary *prevNames = SanitizedDisplayNamesFromSlotLocked(existing);
        if (prevUsers.count == 0 && prevNames.count == 0) return;

        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldUsers = slot[kKeyUsernames];
        id oldNames = slot[kKeyDisplayNames];
        slot[kKeyUsernames] = @[];
        slot[kKeyDisplayNames] = @{};
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(nullptr)) {
            if (oldUsers) {
                slot[kKeyUsernames] = oldUsers;
            } else {
                [slot removeObjectForKey:kKeyUsernames];
            }
            if (oldNames) {
                slot[kKeyDisplayNames] = oldNames;
            } else {
                [slot removeObjectForKey:kKeyDisplayNames];
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
}

void WCRPrivateFriendMergeDisplayNames(NSDictionary<NSString *, NSString *> *displayNames,
                                       BOOL overwriteExisting) {
    if (![displayNames isKindOfClass:[NSDictionary class]] || displayNames.count == 0) return;
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        NSMutableDictionary<NSString *, NSString *> *merged =
            [SanitizedDisplayNamesFromSlotLocked(existing) mutableCopy];
        __block BOOL changed = NO;

        [displayNames enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
            (void)stop;
            if (![key isKindOfClass:[NSString class]] || !ValidUsernameLocked((NSString *)key)) return;
            NSString *name = TrimAndClamp(obj, kMaxDisplayNameLength);
            if (name.length == 0) return;
            NSString *current = merged[(NSString *)key];
            if (current.length > 0 && !overwriteExisting) return;
            if ([current isEqualToString:name]) return;
            merged[(NSString *)key] = name;
            changed = YES;
        }];

        if (!changed) return;
        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldNames = slot[kKeyDisplayNames];
        slot[kKeyDisplayNames] = merged;
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(nullptr)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else if (oldNames) {
                slot[kKeyDisplayNames] = oldNames;
            } else {
                [slot removeObjectForKey:kKeyDisplayNames];
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
}

#pragma mark - Lock / Enable / Password State Machine

BOOL WCRPrivateFriendSetEnabled(BOOL enabled, NSError * _Nullable * _Nullable error) {
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        if (enabled && !IsValidVerifierDict(existing[kKeyPasswordVerifier])) {
            SetError(error, WCRPrivateFriendErrorPasswordRequired, @"请先设置私有好友密码");
            return NO;
        }

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldEnabledVal = slot[kKeyEnabled];
        bool oldEnabled = gSlotEnabled;
        bool oldLocked = gLocked;

        slot[kKeyEnabled] = enabled ? @YES : @NO;
        gActiveSlotKey = targetKey;
        gPreLoginUnion = false;
        gSlotEnabled = enabled ? true : false;
        gLocked = enabled ? true : false;
        ResetRateLimiterLocked();

        if (!SaveRootLocked(error)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else if (oldEnabledVal) {
                slot[kKeyEnabled] = oldEnabledVal;
            } else {
                [slot removeObjectForKey:kKeyEnabled];
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = oldEnabled;
            gLocked = oldLocked;
            return NO;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

void WCRPrivateFriendLockNow(void) {
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        if (!gSlotEnabled || gLocked) return;
        gLocked = true;
        ResetRateLimiterLocked();
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
}

void WCRPrivateFriendUnlockAuthenticated(void) {
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        if (!gSlotEnabled) return;
        if (gPreLoginUnion) {
            gActiveSlotKey = EffectiveSlotKeyLocked();
            gPreLoginUnion = false;
            gSlotEnabled = SlotEffectiveEnabledLocked(ExistingSlotLocked(gActiveSlotKey));
        }
        gLocked = false;
        ResetRateLimiterLocked();
        ResetSearchBudgetLocked();
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
}

static BOOL VerifyPasswordInternal(NSString *password,
                                   NSTimeInterval * _Nullable retryAfterSeconds) {
    if (retryAfterSeconds) *retryAfterSeconds = 0.0;
    BOOL matched = NO;
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();

        NSString *effectiveKey = EffectiveSlotKeyLocked();
        NSArray<NSString *> *candidateKeys = CandidateSlotKeysLocked(effectiveKey, YES);
        if (candidateKeys.count == 0) return NO;

        double now = MonotonicNowSeconds();
        if (now < gRateLimitUntil) {
            if (retryAfterSeconds) {
                *retryAfterSeconds = std::max(0.0, gRateLimitUntil - now);
            }
            return NO;
        }

        NSString *trimmed = [password isKindOfClass:[NSString class]] ? TrimWhitespace(password) : @"";
        if (!ValidPasswordLength(trimmed)) {
            if (trimmed.length > 0) {
                (void)RecordFailedAttemptLocked(now, retryAfterSeconds);
            }
            return NO;
        }

        for (NSString *candidateKey in candidateKeys) {
            NSDictionary *slotDict = ExistingSlotLocked(candidateKey);
            id verifier = slotDict[kKeyPasswordVerifier];
            if (!IsValidVerifierDict(verifier)) continue;

            BOOL needsUpgrade = NO;
            if (VerifyPasswordAgainstVerifier(verifier, trimmed, &needsUpgrade)) {
                matched = YES;
                if (gPreLoginUnion) {
                    gActiveSlotKey = candidateKey;
                    gPreLoginUnion = false;
                    gSlotEnabled = SlotEffectiveEnabledLocked(slotDict);
                    RefreshFastSnapshotLocked();
                    shouldPost = YES;
                }
                if (needsUpgrade) {
                    NSMutableDictionary *slot = MutableSlotLocked(candidateKey);
                    (void)UpgradeVerifierInPlaceLocked(slot, kKeyPasswordVerifier, trimmed);
                }
                ResetRateLimiterLocked();
                ResetSearchBudgetLocked();
                break;
            }
        }

        if (!matched) {
            (void)RecordFailedAttemptLocked(now, retryAfterSeconds);
        }
    }
    if (shouldPost) PostStateDidChange();
    return matched;
}

BOOL WCRPrivateFriendVerifyPasswordRateLimited(
    NSString *password,
    NSTimeInterval * _Nullable retryAfterSeconds) {
    return VerifyPasswordInternal(password, retryAfterSeconds);
}

BOOL WCRPrivateFriendVerifyPassword(NSString *password) {
    return WCRPrivateFriendVerifyPasswordRateLimited(password, nullptr);
}

WCRPrivateFriendUnlockResult WCRPrivateFriendTryUnlockWithPassword(
    NSString *password,
    NSTimeInterval * _Nullable retryAfterSeconds) {
    if (retryAfterSeconds) *retryAfterSeconds = 0.0;
    const BOOL manualAttempt = (retryAfterSeconds != nullptr);

    WCRPrivateFriendUnlockResult result = WCRPrivateFriendUnlockResultNoMatch;
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();

        NSString *effectiveKey = EffectiveSlotKeyLocked();
        NSArray<NSString *> *candidateKeys = CandidateSlotKeysLocked(effectiveKey, NO);
        if (candidateKeys.count == 0) return WCRPrivateFriendUnlockResultNoMatch;

        double now = MonotonicNowSeconds();
        if (now < gRateLimitUntil) {
            if (retryAfterSeconds) {
                *retryAfterSeconds = std::max(0.0, gRateLimitUntil - now);
            }
            return WCRPrivateFriendUnlockResultRateLimited;
        }

        NSString *trimmed = [password isKindOfClass:[NSString class]] ? TrimWhitespace(password) : @"";
        if (!ValidPasswordLength(trimmed)) {
            if (manualAttempt && trimmed.length > 0) {
                if (RecordFailedAttemptLocked(now, retryAfterSeconds)) {
                    return WCRPrivateFriendUnlockResultRateLimited;
                }
            }
            return WCRPrivateFriendUnlockResultNoMatch;
        }

        if (!manualAttempt) {
            if (now < gSearchPBKDF2CooldownUntil) {
                return WCRPrivateFriendUnlockResultRateLimited;
            }
            while (!gSearchPBKDF2Timestamps.empty() &&
                   now - gSearchPBKDF2Timestamps.front() > kSearchPBKDF2WindowSeconds) {
                gSearchPBKDF2Timestamps.erase(gSearchPBKDF2Timestamps.begin());
            }
        }

        size_t evaluatedSlots = 0;
        for (NSString *candidateKey in candidateKeys) {
            NSDictionary *slotDict = ExistingSlotLocked(candidateKey);
            id pwdVerifier = slotDict[kKeyPasswordVerifier];
            id disableVerifier = slotDict[kKeyDisableVerifier];
            BOOL hasPwd = IsValidVerifierDict(pwdVerifier);
            BOOL hasDisable = IsValidVerifierDict(disableVerifier);
            if (!hasPwd && !hasDisable) continue;

            if (!manualAttempt &&
                gSearchPBKDF2Timestamps.size() + evaluatedSlots >= kSearchPBKDF2BudgetCount) {
                gSearchPBKDF2CooldownUntil = now + kSearchPBKDF2CooldownSeconds;
                gSearchPBKDF2Timestamps.clear();
                result = WCRPrivateFriendUnlockResultRateLimited;
                break;
            }
            ++evaluatedSlots;

            BOOL pwdNeedsUpgrade = NO;
            BOOL pwdMatched = hasPwd &&
                              VerifyPasswordAgainstVerifier(pwdVerifier, trimmed, &pwdNeedsUpgrade);

            BOOL disableNeedsUpgrade = NO;
            BOOL disableMatched = hasDisable &&
                                  VerifyPasswordAgainstVerifier(disableVerifier, trimmed, &disableNeedsUpgrade);

            if (pwdMatched) {
                // Cross-mode conflict rule: unlock password wins and removes conflicting disableVerifier.
                gActiveSlotKey = candidateKey;
                gPreLoginUnion = false;
                if (disableMatched || pwdNeedsUpgrade) {
                    NSMutableDictionary *slot = MutableSlotLocked(candidateKey);
                    id oldPwd = slot[kKeyPasswordVerifier];
                    id oldDisable = slot[kKeyDisableVerifier];
                    BOOL mutated = NO;
                    if (disableMatched && oldDisable) {
                        [slot removeObjectForKey:kKeyDisableVerifier];
                        mutated = YES;
                    }
                    if (pwdNeedsUpgrade) {
                        NSMutableDictionary *upgraded = CreateNativeVerifier(trimmed, nullptr);
                        if (upgraded) {
                            slot[kKeyPasswordVerifier] = upgraded;
                            mutated = YES;
                        }
                    }
                    if (mutated && !SaveRootLocked(nullptr)) {
                        if (oldPwd) slot[kKeyPasswordVerifier] = oldPwd;
                        if (oldDisable) slot[kKeyDisableVerifier] = oldDisable;
                    }
                }
                gSlotEnabled = SlotEffectiveEnabledLocked(ExistingSlotLocked(candidateKey));
                gLocked = false;
                ResetRateLimiterLocked();
                ResetSearchBudgetLocked();
                RefreshFastSnapshotLocked();
                result = WCRPrivateFriendUnlockResultUnlocked;
                shouldPost = YES;
                break;
            }

            if (disableMatched) {
                NSMutableDictionary *slot = MutableSlotLocked(candidateKey);
                if (disableNeedsUpgrade) {
                    NSMutableDictionary *upgraded = CreateNativeVerifier(trimmed, nullptr);
                    if (upgraded) slot[kKeyDisableVerifier] = upgraded;
                }
                slot[kKeyEnabled] = @NO;
                gActiveSlotKey = candidateKey;
                gPreLoginUnion = false;
                gSlotEnabled = false;
                gLocked = false;
                ResetRateLimiterLocked();
                ResetSearchBudgetLocked();
                (void)SaveRootLocked(nullptr);
                RefreshFastSnapshotLocked();
                result = WCRPrivateFriendUnlockResultDisabled;
                shouldPost = YES;
                break;
            }
        }

        if (result == WCRPrivateFriendUnlockResultNoMatch) {
            if (manualAttempt) {
                if (RecordFailedAttemptLocked(now, retryAfterSeconds)) {
                    result = WCRPrivateFriendUnlockResultRateLimited;
                }
            } else if (evaluatedSlots > 0) {
                for (size_t i = 0; i < evaluatedSlots; ++i) {
                    gSearchPBKDF2Timestamps.push_back(now);
                }
                if (gSearchPBKDF2Timestamps.size() >= kSearchPBKDF2BudgetCount) {
                    gSearchPBKDF2CooldownUntil = now + kSearchPBKDF2CooldownSeconds;
                    gSearchPBKDF2Timestamps.clear();
                    result = WCRPrivateFriendUnlockResultRateLimited;
                }
            }
        }
    }

    if (shouldPost) PostStateDidChange();
    return result;
}

NSString * _Nullable WCRPrivateFriendExtractUnlockCandidateFromSearchText(NSString * _Nullable text) {
    if (![text isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = TrimWhitespace(text);
    if (trimmed.length == 0) return nil;

    const NSStringCompareOptions prefixOpts = (NSCaseInsensitiveSearch | NSLiteralSearch);
    NSUInteger prefixLen = kSearchPrefix.length;
    if (trimmed.length > prefixLen) {
        NSString *head = [trimmed substringToIndex:prefixLen];
        if ([head compare:kSearchPrefix options:prefixOpts] == NSOrderedSame) {
            unichar sep = [trimmed characterAtIndex:prefixLen];
            if ([[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:sep]) {
                NSString *rest = TrimWhitespace([trimmed substringFromIndex:prefixLen + 1]);
                return rest.length > 0 ? rest : nil;
            }
        }
    } else if ([trimmed compare:kSearchPrefix options:prefixOpts] == NSOrderedSame) {
        return nil;
    }

    return trimmed;
}

BOOL WCRPrivateFriendParseChatCommand(NSString * _Nullable text,
                                      NSString * _Nullable * _Nullable candidateOut) {
    if (candidateOut) *candidateOut = nil;
    if (![text isKindOfClass:[NSString class]] || text.length == 0) return NO;

    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSUInteger len = text.length;
    NSUInteger start = 0;
    while (start < len && [ws characterIsMember:[text characterAtIndex:start]]) {
        ++start;
    }
    if (start >= len) return NO;

    NSUInteger prefixLen = kSearchPrefix.length;
    if (len - start <= prefixLen) return NO;

    NSString *head = [text substringWithRange:NSMakeRange(start, prefixLen)];
    if ([head compare:kSearchPrefix options:(NSCaseInsensitiveSearch | NSLiteralSearch)] != NSOrderedSame) {
        return NO;
    }

    unichar sep = [text characterAtIndex:start + prefixLen];
    if (![ws characterIsMember:sep]) return NO;

    NSString *rest = TrimWhitespace([text substringFromIndex:start + prefixLen + 1]);
    if (candidateOut) *candidateOut = rest;
    return YES;
}

BOOL WCRPrivateFriendTryQuickRemoveFromSearchText(
    NSString * _Nullable text,
    NSString * _Nullable * _Nullable removedDisplayName) {
    if (removedDisplayName) *removedDisplayName = nil;
    if (![text isKindOfClass:[NSString class]]) return NO;
    NSString *trimmed = TrimWhitespace(text);
    if (trimmed.length == 0) return NO;

    NSString *capturedDisplayName = nil;
    BOOL removed = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        if (!gSlotEnabled || gPreLoginUnion || gLocked) return NO;
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        if (!SlotBoolValue(existing, kKeyQuickRemoveByWxid, NO)) return NO;

        NSMutableSet<NSString *> *set =
            [NSMutableSet setWithArray:SanitizedUsernamesFromSlotLocked(existing)];
        if (![set containsObject:trimmed]) return NO;

        NSMutableDictionary<NSString *, NSString *> *names =
            [SanitizedDisplayNamesFromSlotLocked(existing) mutableCopy];
        NSString *display = names[trimmed];
        capturedDisplayName = display.length > 0 ? display : trimmed;

        [set removeObject:trimmed];
        [names removeObjectForKey:trimmed];

        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldUsers = slot[kKeyUsernames];
        id oldNames = slot[kKeyDisplayNames];
        slot[kKeyUsernames] = [[set allObjects] sortedArrayUsingSelector:@selector(compare:)];
        slot[kKeyDisplayNames] = names;
        if (!SaveRootLocked(nullptr)) {
            if (oldUsers) {
                slot[kKeyUsernames] = oldUsers;
            } else {
                [slot removeObjectForKey:kKeyUsernames];
            }
            if (oldNames) {
                slot[kKeyDisplayNames] = oldNames;
            } else {
                [slot removeObjectForKey:kKeyDisplayNames];
            }
            return NO;
        }
        RefreshFastSnapshotLocked();
        removed = YES;
    }

    if (removed) {
        if (removedDisplayName) *removedDisplayName = capturedDisplayName;
        PostStateDidChange();
    }
    return removed;
}

BOOL WCRPrivateFriendSetPassword(NSString *newPassword, NSError * _Nullable * _Nullable error) {
    if (![newPassword isKindOfClass:[NSString class]]) {
        SetError(error, WCRPrivateFriendErrorInvalidPassword, @"密码长度需为 4 到 32 个字符");
        return NO;
    }
    NSString *trimmed = TrimWhitespace(newPassword);
    if (!ValidPasswordLength(trimmed)) {
        SetError(error, WCRPrivateFriendErrorInvalidPassword, @"密码长度需为 4 到 32 个字符");
        return NO;
    }

    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        id disableVerifier = existing[kKeyDisableVerifier];
        if (IsValidVerifierDict(disableVerifier) &&
            VerifyPasswordAgainstVerifier(disableVerifier, trimmed, nullptr)) {
            SetError(error, WCRPrivateFriendErrorPasswordConflict, @"解锁密码不能与停用密码相同");
            return NO;
        }

        NSMutableDictionary *verifier = CreateNativeVerifier(trimmed, error);
        if (!verifier) return NO;

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldVerifier = slot[kKeyPasswordVerifier];
        slot[kKeyPasswordVerifier] = verifier;
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(error)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else if (oldVerifier) {
                slot[kKeyPasswordVerifier] = oldVerifier;
            } else {
                [slot removeObjectForKey:kKeyPasswordVerifier];
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return NO;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

BOOL WCRPrivateFriendSetPasswordFromWCRefineSHash(NSString *sha256Hex,
                                                  NSError * _Nullable * _Nullable error) {
    NSString *lowerHex = NormalizedSHA256Hex(sha256Hex);
    if (!lowerHex) {
        SetError(error, WCRPrivateFriendErrorInvalidHash, @"密码哈希格式无效");
        return NO;
    }

    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        if (VerifyWCRefineSHashAgainstVerifier(existing[kKeyDisableVerifier], lowerHex)) {
            SetError(error, WCRPrivateFriendErrorPasswordConflict, @"解锁密码不能与停用密码相同");
            return NO;
        }

        NSMutableDictionary *verifier = CreateWCRefineSVerifier(lowerHex, error);
        if (!verifier) return NO;

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldVerifier = slot[kKeyPasswordVerifier];
        slot[kKeyPasswordVerifier] = verifier;
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(error)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else if (oldVerifier) {
                slot[kKeyPasswordVerifier] = oldVerifier;
            } else {
                [slot removeObjectForKey:kKeyPasswordVerifier];
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return NO;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

BOOL WCRPrivateFriendSetDisablePassword(NSString * _Nullable newDisablePassword,
                                        NSError * _Nullable * _Nullable error) {
    NSString *trimmed = TrimWhitespace(newDisablePassword);
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        if (trimmed.length == 0) {
            NSDictionary *existing = ExistingSlotLocked(targetKey);
            if (!existing || !existing[kKeyDisableVerifier]) return YES;
            NSString *prevActiveKey = gActiveSlotKey;
            bool prevPreLogin = gPreLoginUnion;
            bool prevSlotEnabled = gSlotEnabled;
            NSMutableDictionary *slot = MutableSlotLocked(targetKey);
            id oldVerifier = slot[kKeyDisableVerifier];
            [slot removeObjectForKey:kKeyDisableVerifier];
            BindSlotLocked(targetKey);
            if (!SaveRootLocked(error)) {
                slot[kKeyDisableVerifier] = oldVerifier;
                gActiveSlotKey = prevActiveKey;
                gPreLoginUnion = prevPreLogin;
                gSlotEnabled = prevSlotEnabled;
                return NO;
            }
            RefreshFastSnapshotLocked();
            shouldPost = YES;
        } else {
            if (!ValidPasswordLength(trimmed)) {
                SetError(error, WCRPrivateFriendErrorInvalidPassword, @"停用密码长度需为 4 到 32 个字符");
                return NO;
            }
            NSDictionary *existing = ExistingSlotLocked(targetKey);
            id pwdVerifier = existing[kKeyPasswordVerifier];
            if (IsValidVerifierDict(pwdVerifier) &&
                VerifyPasswordAgainstVerifier(pwdVerifier, trimmed, nullptr)) {
                SetError(error, WCRPrivateFriendErrorPasswordConflict, @"停用密码不能与解锁密码相同");
                return NO;
            }

            NSMutableDictionary *verifier = CreateNativeVerifier(trimmed, error);
            if (!verifier) return NO;

            BOOL slotExisted = (existing != nil);
            NSString *prevActiveKey = gActiveSlotKey;
            bool prevPreLogin = gPreLoginUnion;
            bool prevSlotEnabled = gSlotEnabled;
            NSMutableDictionary *slot = MutableSlotLocked(targetKey);
            id oldVerifier = slot[kKeyDisableVerifier];
            slot[kKeyDisableVerifier] = verifier;
            BindSlotLocked(targetKey);
            if (!SaveRootLocked(error)) {
                if (!slotExisted) {
                    [SlotsDictLocked() removeObjectForKey:targetKey];
                } else if (oldVerifier) {
                    slot[kKeyDisableVerifier] = oldVerifier;
                } else {
                    [slot removeObjectForKey:kKeyDisableVerifier];
                }
                gActiveSlotKey = prevActiveKey;
                gPreLoginUnion = prevPreLogin;
                gSlotEnabled = prevSlotEnabled;
                return NO;
            }
            RefreshFastSnapshotLocked();
            shouldPost = YES;
        }
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

BOOL WCRPrivateFriendSetDisablePasswordFromWCRefineSHash(NSString * _Nullable sha256Hex,
                                                         NSError * _Nullable * _Nullable error) {
    NSString *trimmed = TrimWhitespace(sha256Hex);
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        if (trimmed.length == 0) {
            NSDictionary *existing = ExistingSlotLocked(targetKey);
            if (!existing || !existing[kKeyDisableVerifier]) return YES;
            NSString *prevActiveKey = gActiveSlotKey;
            bool prevPreLogin = gPreLoginUnion;
            bool prevSlotEnabled = gSlotEnabled;
            NSMutableDictionary *slot = MutableSlotLocked(targetKey);
            id oldVerifier = slot[kKeyDisableVerifier];
            [slot removeObjectForKey:kKeyDisableVerifier];
            BindSlotLocked(targetKey);
            if (!SaveRootLocked(error)) {
                slot[kKeyDisableVerifier] = oldVerifier;
                gActiveSlotKey = prevActiveKey;
                gPreLoginUnion = prevPreLogin;
                gSlotEnabled = prevSlotEnabled;
                return NO;
            }
            RefreshFastSnapshotLocked();
            shouldPost = YES;
        } else {
            NSString *lowerHex = NormalizedSHA256Hex(trimmed);
            if (!lowerHex) {
                SetError(error, WCRPrivateFriendErrorInvalidHash, @"停用密码哈希格式无效");
                return NO;
            }
            NSDictionary *existing = ExistingSlotLocked(targetKey);
            if (VerifyWCRefineSHashAgainstVerifier(existing[kKeyPasswordVerifier], lowerHex)) {
                SetError(error, WCRPrivateFriendErrorPasswordConflict, @"停用密码不能与解锁密码相同");
                return NO;
            }

            NSMutableDictionary *verifier = CreateWCRefineSVerifier(lowerHex, error);
            if (!verifier) return NO;

            BOOL slotExisted = (existing != nil);
            NSString *prevActiveKey = gActiveSlotKey;
            bool prevPreLogin = gPreLoginUnion;
            bool prevSlotEnabled = gSlotEnabled;
            NSMutableDictionary *slot = MutableSlotLocked(targetKey);
            id oldVerifier = slot[kKeyDisableVerifier];
            slot[kKeyDisableVerifier] = verifier;
            BindSlotLocked(targetKey);
            if (!SaveRootLocked(error)) {
                if (!slotExisted) {
                    [SlotsDictLocked() removeObjectForKey:targetKey];
                } else if (oldVerifier) {
                    slot[kKeyDisableVerifier] = oldVerifier;
                } else {
                    [slot removeObjectForKey:kKeyDisableVerifier];
                }
                gActiveSlotKey = prevActiveKey;
                gPreLoginUnion = prevPreLogin;
                gSlotEnabled = prevSlotEnabled;
                return NO;
            }
            RefreshFastSnapshotLocked();
            shouldPost = YES;
        }
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

BOOL WCRPrivateFriendImportVerifierDicts(NSDictionary * _Nullable passwordVerifier,
                                         NSDictionary * _Nullable disableVerifier,
                                         NSError * _Nullable * _Nullable error) {
    if (!passwordVerifier && !disableVerifier) return YES;

    NSDictionary *pwdClean = nil;
    if (passwordVerifier) {
        pwdClean = ExportVerifierCopy(passwordVerifier);
        if (!pwdClean) {
            SetError(error, WCRPrivateFriendErrorInvalidHash, @"密码校验器格式无效");
            return NO;
        }
    }
    NSDictionary *disableClean = nil;
    if (disableVerifier) {
        disableClean = ExportVerifierCopy(disableVerifier);
        if (!disableClean) {
            SetError(error, WCRPrivateFriendErrorInvalidHash, @"停用密码校验器格式无效");
            return NO;
        }
    }

    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        id effectivePwd = pwdClean ?: existing[kKeyPasswordVerifier];
        id effectiveDisable = disableClean ?: existing[kKeyDisableVerifier];
        if (VerifiersIdentical(effectivePwd, effectiveDisable)) {
            SetError(error, WCRPrivateFriendErrorPasswordConflict, @"解锁密码不能与停用密码相同");
            return NO;
        }

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldPwd = slot[kKeyPasswordVerifier];
        id oldDisable = slot[kKeyDisableVerifier];
        if (pwdClean) slot[kKeyPasswordVerifier] = [pwdClean mutableCopy];
        if (disableClean) slot[kKeyDisableVerifier] = [disableClean mutableCopy];
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(error)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else {
                if (oldPwd) {
                    slot[kKeyPasswordVerifier] = oldPwd;
                } else {
                    [slot removeObjectForKey:kKeyPasswordVerifier];
                }
                if (oldDisable) {
                    slot[kKeyDisableVerifier] = oldDisable;
                } else {
                    [slot removeObjectForKey:kKeyDisableVerifier];
                }
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return NO;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

BOOL WCRPrivateFriendSetVerifierDictsExact(NSDictionary * _Nullable passwordVerifier,
                                           NSDictionary * _Nullable disableVerifier,
                                           NSError * _Nullable * _Nullable error) {
    NSDictionary *pwdClean = nil;
    if (passwordVerifier) {
        pwdClean = ExportVerifierCopy(passwordVerifier);
        if (!pwdClean) {
            SetError(error, WCRPrivateFriendErrorInvalidHash, @"密码校验器格式无效");
            return NO;
        }
    }
    NSDictionary *disableClean = nil;
    if (disableVerifier) {
        disableClean = ExportVerifierCopy(disableVerifier);
        if (!disableClean) {
            SetError(error, WCRPrivateFriendErrorInvalidHash, @"停用密码校验器格式无效");
            return NO;
        }
    }
    if (pwdClean && disableClean && VerifiersIdentical(pwdClean, disableClean)) {
        SetError(error, WCRPrivateFriendErrorPasswordConflict, @"解锁密码不能与停用密码相同");
        return NO;
    }

    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        if (!pwdClean && (gSlotEnabled || SlotBoolValue(existing, kKeyEnabled, NO))) {
            SetError(error, WCRPrivateFriendErrorPasswordRequired, @"启用状态下不能移除解锁密码");
            return NO;
        }

        id existingPwd = existing[kKeyPasswordVerifier];
        id existingDisable = existing[kKeyDisableVerifier];
        BOOL pwdSame = (!pwdClean && !existingPwd) ||
                       (pwdClean && existingPwd && [existingPwd isEqual:pwdClean]);
        BOOL disableSame = (!disableClean && !existingDisable) ||
                           (disableClean && existingDisable && [existingDisable isEqual:disableClean]);
        if (pwdSame && disableSame) return YES;

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldPwd = slot[kKeyPasswordVerifier];
        id oldDisable = slot[kKeyDisableVerifier];

        if (pwdClean) {
            slot[kKeyPasswordVerifier] = [pwdClean mutableCopy];
        } else {
            [slot removeObjectForKey:kKeyPasswordVerifier];
        }
        if (disableClean) {
            slot[kKeyDisableVerifier] = [disableClean mutableCopy];
        } else {
            [slot removeObjectForKey:kKeyDisableVerifier];
        }

        BindSlotLocked(targetKey);
        if (!SaveRootLocked(error)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else {
                if (oldPwd) {
                    slot[kKeyPasswordVerifier] = oldPwd;
                } else {
                    [slot removeObjectForKey:kKeyPasswordVerifier];
                }
                if (oldDisable) {
                    slot[kKeyDisableVerifier] = oldDisable;
                } else {
                    [slot removeObjectForKey:kKeyDisableVerifier];
                }
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return NO;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

BOOL WCRPrivateFriendApplyManagerBatch(NSDictionary<NSString *, id> *updates,
                                       NSError * _Nullable * _Nullable error) {
    if (![updates isKindOfClass:[NSDictionary class]] || updates.count == 0) {
        return YES;
    }

    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();

        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);

        id rawEnabled = updates[WCRPrivateFriendBatchKeyEnabled];
        BOOL hasEnabledUpdate = [rawEnabled isKindOfClass:[NSNumber class]];
        BOOL nextEnabled = hasEnabledUpdate ? [(NSNumber *)rawEnabled boolValue] : NO;
        if (hasEnabledUpdate && nextEnabled && !IsValidVerifierDict(existing[kKeyPasswordVerifier])) {
            SetError(error, WCRPrivateFriendErrorPasswordRequired, @"请先设置私有好友密码");
            return NO;
        }

        BOOL slotExisted = (existing != nil);
        NSMutableDictionary<NSString *, id> *prevSlotCopy =
            existing ? [existing mutableCopy] : nil;
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        bool prevLocked = gLocked;
        int prevFailedAttempts = gFailedAttempts;
        double prevRateLimitUntil = gRateLimitUntil;

        NSMutableDictionary<NSString *, id> *pendingValues = [NSMutableDictionary dictionary];
        BOOL anyChanged = NO;
        BOOL enabledTransition = NO;

        id rawUsernames = updates[WCRPrivateFriendBatchKeyUsernames];
        BOOL hasUsernamesUpdate = [rawUsernames isKindOfClass:[NSArray class]];
        NSSet<NSString *> *nextUsersSet = nil;
        if (hasUsernamesUpdate) {
            NSMutableSet<NSString *> *uSet = [NSMutableSet set];
            for (id item in (NSArray *)rawUsernames) {
                if ([item isKindOfClass:[NSString class]] && ValidUsernameLocked((NSString *)item)) {
                    [uSet addObject:(NSString *)item];
                }
            }
            nextUsersSet = uSet;
            NSArray<NSString *> *sortedUsers =
                [[uSet allObjects] sortedArrayUsingSelector:@selector(compare:)];
            NSArray<NSString *> *prevUsers = SanitizedUsernamesFromSlotLocked(existing);
            if (![prevUsers isEqualToArray:sortedUsers]) {
                pendingValues[kKeyUsernames] = sortedUsers;
                anyChanged = YES;
            }
        }

        id rawDisplayNames = updates[WCRPrivateFriendBatchKeyDisplayNames];
        BOOL hasDisplayNamesUpdate = [rawDisplayNames isKindOfClass:[NSDictionary class]];
        if (hasDisplayNamesUpdate) {
            NSMutableDictionary<NSString *, NSString *> *nextNames = [NSMutableDictionary dictionary];
            [(NSDictionary *)rawDisplayNames enumerateKeysAndObjectsUsingBlock:^(id key, id obj, BOOL *stop) {
                (void)stop;
                if (![key isKindOfClass:[NSString class]] || !ValidUsernameLocked((NSString *)key)) return;
                if (nextUsersSet && ![nextUsersSet containsObject:(NSString *)key]) return;
                NSString *cleaned = TrimAndClamp(obj, kMaxDisplayNameLength);
                if (cleaned.length > 0) {
                    nextNames[(NSString *)key] = cleaned;
                }
            }];
            NSDictionary<NSString *, NSString *> *prevNames =
                SanitizedDisplayNamesFromSlotLocked(existing);
            if (![prevNames isEqualToDictionary:nextNames]) {
                pendingValues[kKeyDisplayNames] = nextNames;
                anyChanged = YES;
            }
        } else if (hasUsernamesUpdate && nextUsersSet) {
            NSDictionary<NSString *, NSString *> *prevNames =
                SanitizedDisplayNamesFromSlotLocked(existing);
            NSMutableDictionary<NSString *, NSString *> *keptNames = [NSMutableDictionary dictionary];
            [prevNames enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *obj, BOOL *stop) {
                (void)stop;
                if ([nextUsersSet containsObject:key]) {
                    keptNames[key] = obj;
                }
            }];
            if (![prevNames isEqualToDictionary:keptNames]) {
                pendingValues[kKeyDisplayNames] = keptNames;
                anyChanged = YES;
            }
        }

        auto checkBoolKey = [&](NSString *batchKey, NSString *slotKey, BOOL defaultVal) {
            id raw = updates[batchKey];
            if (![raw isKindOfClass:[NSNumber class]]) return;
            BOOL nextVal = [(NSNumber *)raw boolValue];
            BOOL curVal = SlotBoolValue(existing, slotKey, defaultVal);
            if (nextVal != curVal) {
                pendingValues[slotKey] = nextVal ? @YES : @NO;
                anyChanged = YES;
            }
        };

        id rawNotifyMode = updates[WCRPrivateFriendBatchKeyNotifyMode];
        if (IsNonBoolFiniteNumber(rawNotifyMode)) {
            NSInteger raw = [(NSNumber *)rawNotifyMode integerValue];
            WCRPrivateFriendNotifyMode nextMode =
                (raw == WCRPrivateFriendNotifyModeDisguise)
                    ? WCRPrivateFriendNotifyModeDisguise
                    : WCRPrivateFriendNotifyModeSuppress;
            NSInteger curRaw =
                SlotIntegerValue(existing, kKeyNotifyMode, WCRPrivateFriendNotifyModeSuppress);
            WCRPrivateFriendNotifyMode curMode =
                (curRaw == WCRPrivateFriendNotifyModeDisguise)
                    ? WCRPrivateFriendNotifyModeDisguise
                    : WCRPrivateFriendNotifyModeSuppress;
            if (nextMode != curMode) {
                pendingValues[kKeyNotifyMode] = @(nextMode);
                anyChanged = YES;
            }
        }

        id rawTitle = updates[WCRPrivateFriendBatchKeyDisguiseTitle];
        if ([rawTitle isKindOfClass:[NSString class]]) {
            NSString *cleaned = TrimAndClamp(rawTitle, kMaxDisguiseTitleLength);
            NSString *nextTitle = cleaned.length > 0 ? cleaned : kDefaultDisguiseTitle;
            NSString *curRaw = TrimAndClamp(existing[kKeyDisguiseTitle], kMaxDisguiseTitleLength);
            NSString *curTitle = curRaw.length > 0 ? curRaw : kDefaultDisguiseTitle;
            if (![nextTitle isEqualToString:curTitle]) {
                pendingValues[kKeyDisguiseTitle] = nextTitle;
                anyChanged = YES;
            }
        }

        id rawBody = updates[WCRPrivateFriendBatchKeyDisguiseBody];
        if ([rawBody isKindOfClass:[NSString class]]) {
            NSString *cleaned = TrimAndClamp(rawBody, kMaxDisguiseBodyLength);
            NSString *nextBody = cleaned.length > 0 ? cleaned : kDefaultDisguiseBody;
            NSString *curRaw = TrimAndClamp(existing[kKeyDisguiseBody], kMaxDisguiseBodyLength);
            NSString *curBody = curRaw.length > 0 ? curRaw : kDefaultDisguiseBody;
            if (![nextBody isEqualToString:curBody]) {
                pendingValues[kKeyDisguiseBody] = nextBody;
                anyChanged = YES;
            }
        }

        checkBoolKey(WCRPrivateFriendBatchKeySearchUnlockEnabled, kKeySearchUnlockEnabled, YES);
        checkBoolKey(WCRPrivateFriendBatchKeyReturnHomeAfterSearchUnlock, kKeyReturnHomeAfterSearchUnlock, YES);
        checkBoolKey(WCRPrivateFriendBatchKeyQuickRemoveByWxid, kKeyQuickRemoveByWxid, NO);
        checkBoolKey(WCRPrivateFriendBatchKeyLockOnScreenLock, kKeyLockOnScreenLock, YES);
        checkBoolKey(WCRPrivateFriendBatchKeyLockOnMinimize, kKeyLockOnMinimize, YES);
        checkBoolKey(WCRPrivateFriendBatchKeyHideMenuWhenLocked, kKeyHideMenuWhenLocked, YES);
        checkBoolKey(WCRPrivateFriendBatchKeyTouchIDEnabled, kKeyTouchIDEnabled, NO);
        checkBoolKey(WCRPrivateFriendBatchKeyBlockVoipEnabled, kKeyBlockVoipEnabled, NO);
        checkBoolKey(WCRPrivateFriendBatchKeyHideMomentsEnabled, kKeyHideMomentsEnabled, YES);
        checkBoolKey(WCRPrivateFriendBatchKeyChatCommandUnlockEnabled, kKeyChatCommandUnlockEnabled, YES);
        checkBoolKey(WCRPrivateFriendBatchKeyUnreadDotEnabled, kKeyUnreadDotEnabled, NO);
        checkBoolKey(WCRPrivateFriendBatchKeyUnreadPetColorEnabled, kKeyUnreadPetColorEnabled, NO);

        id rawResign = updates[WCRPrivateFriendBatchKeyLockOnResignDelaySeconds];
        if (IsNonBoolFiniteNumber(rawResign)) {
            NSInteger raw = [(NSNumber *)rawResign integerValue];
            NSInteger nextVal = (raw < 0) ? -1 : std::min(raw, kMaxResignDelaySeconds);
            NSInteger curRaw = SlotIntegerValue(existing, kKeyLockOnResignDelaySeconds, -1);
            NSInteger curVal = (curRaw < 0) ? -1 : std::min(curRaw, kMaxResignDelaySeconds);
            if (nextVal != curVal) {
                pendingValues[kKeyLockOnResignDelaySeconds] = @(nextVal);
                anyChanged = YES;
            }
        }

        id rawIdle = updates[WCRPrivateFriendBatchKeyIdleLockMinutes];
        if (IsNonBoolFiniteNumber(rawIdle)) {
            NSInteger raw = [(NSNumber *)rawIdle integerValue];
            NSInteger nextVal = (raw <= 0) ? 0 : std::min(raw, kMaxIdleLockMinutes);
            NSInteger curRaw = SlotIntegerValue(existing, kKeyIdleLockMinutes, 0);
            NSInteger curVal = (curRaw <= 0) ? 0 : std::min(curRaw, kMaxIdleLockMinutes);
            if (nextVal != curVal) {
                pendingValues[kKeyIdleLockMinutes] = @(nextVal);
                anyChanged = YES;
            }
        }

        id rawDotSize = updates[WCRPrivateFriendBatchKeyUnreadDotSize];
        if (IsNonBoolFiniteNumber(rawDotSize)) {
            NSInteger nextVal = ClampUnreadDotSize([(NSNumber *)rawDotSize integerValue]);
            NSInteger curVal =
                ClampUnreadDotSize(SlotIntegerValue(existing, kKeyUnreadDotSize, kDefaultUnreadDotSize));
            if (nextVal != curVal) {
                pendingValues[kKeyUnreadDotSize] = @(nextVal);
                anyChanged = YES;
            }
        }

        id rawLightColor = updates[WCRPrivateFriendBatchKeyUnreadDotColorLight];
        if ([rawLightColor isKindOfClass:[NSString class]]) {
            NSString *trimmed = TrimWhitespace(rawLightColor);
            NSString *nextColor =
                (trimmed.length == 0) ? kDefaultUnreadDotColorLight : NormalizeHexColor(trimmed);
            if (nextColor) {
                NSString *curColor =
                    NormalizeHexColor(existing[kKeyUnreadDotColorLight])
                        ?: kDefaultUnreadDotColorLight;
                if (![nextColor isEqualToString:curColor]) {
                    pendingValues[kKeyUnreadDotColorLight] = nextColor;
                    anyChanged = YES;
                }
            }
        }

        id rawDarkColor = updates[WCRPrivateFriendBatchKeyUnreadDotColorDark];
        if ([rawDarkColor isKindOfClass:[NSString class]]) {
            NSString *trimmed = TrimWhitespace(rawDarkColor);
            NSString *nextColor =
                (trimmed.length == 0) ? kDefaultUnreadDotColorDark : NormalizeHexColor(trimmed);
            if (nextColor) {
                NSString *curColor =
                    NormalizeHexColor(existing[kKeyUnreadDotColorDark])
                        ?: kDefaultUnreadDotColorDark;
                if (![nextColor isEqualToString:curColor]) {
                    pendingValues[kKeyUnreadDotColorDark] = nextColor;
                    anyChanged = YES;
                }
            }
        }

        id rawPetAlertHue = updates[WCRPrivateFriendBatchKeyUnreadPetAlertHue];
        if (IsNonBoolFiniteNumber(rawPetAlertHue)) {
            NSInteger nextHue = ClampUnreadPetAlertHue([(NSNumber *)rawPetAlertHue integerValue]);
            NSInteger curHue = ClampUnreadPetAlertHue(
                SlotIntegerValue(existing, kKeyUnreadPetAlertHue, kDefaultUnreadPetAlertHue));
            if (nextHue != curHue) {
                pendingValues[kKeyUnreadPetAlertHue] = @(nextHue);
                anyChanged = YES;
            }
        }

        id rawHotkeyCode = updates[WCRPrivateFriendBatchKeyHotkeyKeyCode];
        id rawHotkeyMods = updates[WCRPrivateFriendBatchKeyHotkeyModifiers];
        if (IsNonBoolFiniteNumber(rawHotkeyCode) || IsNonBoolFiniteNumber(rawHotkeyMods)) {
            NSInteger curCode = WCRPrivateFriendDefaultHotkeyKeyCode;
            WCRPrivateFriendHotkeyModifiers curMods = WCRPrivateFriendDefaultHotkeyModifiers;
            if (existing && existing[kKeyHotkeyKeyCode] != nil) {
                NormalizeHotkey(
                    SlotIntegerValue(existing, kKeyHotkeyKeyCode, WCRPrivateFriendDefaultHotkeyKeyCode),
                    static_cast<NSUInteger>(SlotIntegerValue(existing, kKeyHotkeyModifiers,
                                                             (NSInteger)WCRPrivateFriendDefaultHotkeyModifiers)),
                    &curCode,
                    &curMods);
            }
            NSInteger candCode = IsNonBoolFiniteNumber(rawHotkeyCode)
                ? [(NSNumber *)rawHotkeyCode integerValue]
                : curCode;
            NSUInteger candMods = IsNonBoolFiniteNumber(rawHotkeyMods)
                ? static_cast<NSUInteger>([(NSNumber *)rawHotkeyMods integerValue])
                : (candCode == WCRPrivateFriendHotkeyDisabledKeyCode ? 0 : static_cast<NSUInteger>(curMods));
            NSInteger nextCode = curCode;
            WCRPrivateFriendHotkeyModifiers nextMods = curMods;
            NormalizeHotkey(candCode, candMods, &nextCode, &nextMods);
            if (nextCode != curCode || nextMods != curMods) {
                pendingValues[kKeyHotkeyKeyCode] = @(nextCode);
                pendingValues[kKeyHotkeyModifiers] = @(static_cast<NSUInteger>(nextMods));
                anyChanged = YES;
            }
        }

        if (hasEnabledUpdate) {
            BOOL persistedEnabled = SlotBoolValue(existing, kKeyEnabled, NO);
            bool nextEnabledBool = nextEnabled ? true : false;
            if (nextEnabledBool != gSlotEnabled || nextEnabled != persistedEnabled) {
                pendingValues[kKeyEnabled] = nextEnabled ? @YES : @NO;
                enabledTransition = YES;
                anyChanged = YES;
            }
        }

        if (!anyChanged) {
            return YES;
        }

        NSMutableDictionary<NSString *, id> *slot = MutableSlotLocked(targetKey);
        [pendingValues enumerateKeysAndObjectsUsingBlock:^(NSString *k, id v, BOOL *stop) {
            (void)stop;
            slot[k] = v;
        }];

        if (enabledTransition) {
            gActiveSlotKey = targetKey;
            gPreLoginUnion = false;
            gSlotEnabled = nextEnabled ? true : false;
            gLocked = nextEnabled ? true : false;
            ResetRateLimiterLocked();
        } else {
            BindSlotLocked(targetKey);
        }

        if (!SaveRootLocked(error)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else if (prevSlotCopy) {
                SlotsDictLocked()[targetKey] = prevSlotCopy;
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            gLocked = prevLocked;
            gFailedAttempts = prevFailedAttempts;
            gRateLimitUntil = prevRateLimitUntil;
            return NO;
        }

        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
    return YES;
}

#pragma mark - Behavior Settings

static void SetSlotValue(NSString *key, id value) {
    BOOL shouldPost = NO;
    {
        std::lock_guard<std::mutex> lock(gLock);
        EnsureLoadedLocked();
        NSString *targetKey = EffectiveSlotKeyLocked();
        NSDictionary *existing = ExistingSlotLocked(targetKey);
        if ([existing[key] isEqual:value]) return;

        BOOL slotExisted = (existing != nil);
        NSString *prevActiveKey = gActiveSlotKey;
        bool prevPreLogin = gPreLoginUnion;
        bool prevSlotEnabled = gSlotEnabled;
        NSMutableDictionary *slot = MutableSlotLocked(targetKey);
        id oldValue = slot[key];
        slot[key] = value;
        BindSlotLocked(targetKey);
        if (!SaveRootLocked(nullptr)) {
            if (!slotExisted) {
                [SlotsDictLocked() removeObjectForKey:targetKey];
            } else if (oldValue) {
                slot[key] = oldValue;
            } else {
                [slot removeObjectForKey:key];
            }
            gActiveSlotKey = prevActiveKey;
            gPreLoginUnion = prevPreLogin;
            gSlotEnabled = prevSlotEnabled;
            return;
        }
        RefreshFastSnapshotLocked();
        shouldPost = YES;
    }
    if (shouldPost) PostStateDidChange();
}

WCRPrivateFriendNotifyMode WCRPrivateFriendNotifyModeCurrent(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    NSInteger raw = SlotIntegerValue(SettingsSlotLocked(), kKeyNotifyMode, WCRPrivateFriendNotifyModeSuppress);
    return raw == WCRPrivateFriendNotifyModeDisguise
               ? WCRPrivateFriendNotifyModeDisguise
               : WCRPrivateFriendNotifyModeSuppress;
}

void WCRPrivateFriendSetNotifyMode(WCRPrivateFriendNotifyMode mode) {
    WCRPrivateFriendNotifyMode clamped =
        (mode == WCRPrivateFriendNotifyModeDisguise)
            ? WCRPrivateFriendNotifyModeDisguise
            : WCRPrivateFriendNotifyModeSuppress;
    SetSlotValue(kKeyNotifyMode, @(clamped));
}

NSString *WCRPrivateFriendDisguiseTitle(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    NSString *title = TrimAndClamp(SettingsSlotLocked()[kKeyDisguiseTitle], kMaxDisguiseTitleLength);
    return title.length > 0 ? title : kDefaultDisguiseTitle;
}

void WCRPrivateFriendSetDisguiseTitle(NSString * _Nullable title) {
    NSString *cleaned = TrimAndClamp(title, kMaxDisguiseTitleLength);
    SetSlotValue(kKeyDisguiseTitle, cleaned.length > 0 ? cleaned : kDefaultDisguiseTitle);
}

NSString *WCRPrivateFriendDisguiseBody(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    NSString *body = TrimAndClamp(SettingsSlotLocked()[kKeyDisguiseBody], kMaxDisguiseBodyLength);
    return body.length > 0 ? body : kDefaultDisguiseBody;
}

void WCRPrivateFriendSetDisguiseBody(NSString * _Nullable body) {
    NSString *cleaned = TrimAndClamp(body, kMaxDisguiseBodyLength);
    SetSlotValue(kKeyDisguiseBody, cleaned.length > 0 ? cleaned : kDefaultDisguiseBody);
}

BOOL WCRPrivateFriendSearchUnlockEnabled(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SlotBoolValue(SettingsSlotLocked(), kKeySearchUnlockEnabled, YES);
}

void WCRPrivateFriendSetSearchUnlockEnabled(BOOL enabled) {
    SetSlotValue(kKeySearchUnlockEnabled, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendReturnHomeAfterSearchUnlock(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SlotBoolValue(SettingsSlotLocked(), kKeyReturnHomeAfterSearchUnlock, YES);
}

void WCRPrivateFriendSetReturnHomeAfterSearchUnlock(BOOL enabled) {
    SetSlotValue(kKeyReturnHomeAfterSearchUnlock, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendQuickRemoveByWxidEnabled(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SlotBoolValue(SettingsSlotLocked(), kKeyQuickRemoveByWxid, NO);
}

void WCRPrivateFriendSetQuickRemoveByWxidEnabled(BOOL enabled) {
    SetSlotValue(kKeyQuickRemoveByWxid, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendLockOnScreenLockEnabled(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SlotBoolValue(SettingsSlotLocked(), kKeyLockOnScreenLock, YES);
}

void WCRPrivateFriendSetLockOnScreenLockEnabled(BOOL enabled) {
    SetSlotValue(kKeyLockOnScreenLock, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendLockOnMinimizeEnabled(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SlotBoolValue(SettingsSlotLocked(), kKeyLockOnMinimize, YES);
}

void WCRPrivateFriendSetLockOnMinimizeEnabled(BOOL enabled) {
    SetSlotValue(kKeyLockOnMinimize, enabled ? @YES : @NO);
}

NSInteger WCRPrivateFriendLockOnResignDelaySeconds(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    NSInteger value = SlotIntegerValue(SettingsSlotLocked(), kKeyLockOnResignDelaySeconds, -1);
    if (value < 0) return -1;
    return std::min(value, kMaxResignDelaySeconds);
}

void WCRPrivateFriendSetLockOnResignDelaySeconds(NSInteger seconds) {
    NSInteger clamped = (seconds < 0) ? -1 : std::min(seconds, kMaxResignDelaySeconds);
    SetSlotValue(kKeyLockOnResignDelaySeconds, @(clamped));
}

NSInteger WCRPrivateFriendIdleLockMinutes(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    NSInteger value = SlotIntegerValue(SettingsSlotLocked(), kKeyIdleLockMinutes, 0);
    if (value <= 0) return 0;
    return std::min(value, kMaxIdleLockMinutes);
}

void WCRPrivateFriendSetIdleLockMinutes(NSInteger minutes) {
    NSInteger clamped = (minutes <= 0) ? 0 : std::min(minutes, kMaxIdleLockMinutes);
    SetSlotValue(kKeyIdleLockMinutes, @(clamped));
}

BOOL WCRPrivateFriendHideMenuWhenLocked(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SlotBoolValue(SettingsSlotLocked(), kKeyHideMenuWhenLocked, YES);
}

void WCRPrivateFriendSetHideMenuWhenLocked(BOOL hide) {
    SetSlotValue(kKeyHideMenuWhenLocked, hide ? @YES : @NO);
}

BOOL WCRPrivateFriendTouchIDEnabled(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return SlotBoolValue(SettingsSlotLocked(), kKeyTouchIDEnabled, NO);
}

void WCRPrivateFriendSetTouchIDEnabled(BOOL enabled) {
    SetSlotValue(kKeyTouchIDEnabled, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendBlockVoipEnabled(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagBlockVoip) != 0;
}

void WCRPrivateFriendSetBlockVoipEnabled(BOOL enabled) {
    SetSlotValue(kKeyBlockVoipEnabled, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendHideMomentsEnabled(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagHideMoments) != 0;
}

void WCRPrivateFriendSetHideMomentsEnabled(BOOL enabled) {
    SetSlotValue(kKeyHideMomentsEnabled, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendChatCommandUnlockEnabled(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagChatCommandUnlock) != 0;
}

void WCRPrivateFriendSetChatCommandUnlockEnabled(BOOL enabled) {
    SetSlotValue(kKeyChatCommandUnlockEnabled, enabled ? @YES : @NO);
}

BOOL WCRPrivateFriendUnreadDotEnabled(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagUnreadDot) != 0;
}

void WCRPrivateFriendSetUnreadDotEnabled(BOOL enabled) {
    SetSlotValue(kKeyUnreadDotEnabled, enabled ? @YES : @NO);
}

NSInteger WCRPrivateFriendUnreadDotSize(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return ClampUnreadDotSize(
        SlotIntegerValue(SettingsSlotLocked(), kKeyUnreadDotSize, kDefaultUnreadDotSize));
}

void WCRPrivateFriendSetUnreadDotSize(NSInteger size) {
    SetSlotValue(kKeyUnreadDotSize, @(ClampUnreadDotSize(size)));
}

NSString *WCRPrivateFriendUnreadDotColorLight(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return NormalizeHexColor(SettingsSlotLocked()[kKeyUnreadDotColorLight])
               ?: kDefaultUnreadDotColorLight;
}

void WCRPrivateFriendSetUnreadDotColorLight(NSString * _Nullable hexColor) {
    NSString *normalized = NormalizeHexColor(hexColor) ?: kDefaultUnreadDotColorLight;
    SetSlotValue(kKeyUnreadDotColorLight, normalized);
}

NSString *WCRPrivateFriendUnreadDotColorDark(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return NormalizeHexColor(SettingsSlotLocked()[kKeyUnreadDotColorDark])
               ?: kDefaultUnreadDotColorDark;
}

void WCRPrivateFriendSetUnreadDotColorDark(NSString * _Nullable hexColor) {
    NSString *normalized = NormalizeHexColor(hexColor) ?: kDefaultUnreadDotColorDark;
    SetSlotValue(kKeyUnreadDotColorDark, normalized);
}

BOOL WCRPrivateFriendUnreadPetColorEnabled(void) {
    EnsureLoadedIfNeeded();
    return (gFlags.load(std::memory_order_acquire) & kFlagUnreadPetColor) != 0;
}

void WCRPrivateFriendSetUnreadPetColorEnabled(BOOL enabled) {
    SetSlotValue(kKeyUnreadPetColorEnabled, enabled ? @YES : @NO);
}

NSInteger WCRPrivateFriendUnreadPetAlertHue(void) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    return ClampUnreadPetAlertHue(
        SlotIntegerValue(SettingsSlotLocked(), kKeyUnreadPetAlertHue, kDefaultUnreadPetAlertHue));
}

void WCRPrivateFriendSetUnreadPetAlertHue(NSInteger hue) {
    SetSlotValue(kKeyUnreadPetAlertHue, @(ClampUnreadPetAlertHue(hue)));
}

BOOL WCRPrivateFriendIsValidHotkey(NSInteger keyCode, WCRPrivateFriendHotkeyModifiers modifiers) {
    WCRPrivateFriendHotkeyModifiers masked =
        static_cast<WCRPrivateFriendHotkeyModifiers>(modifiers & kAllHotkeyModifiersMask);
    if (keyCode == WCRPrivateFriendHotkeyDisabledKeyCode) {
        return masked == WCRPrivateFriendHotkeyModifierNone;
    }
    if (keyCode < 0 || keyCode > 127 || IsPureModifierKeyCode(keyCode)) {
        return NO;
    }
    if (IsFunctionKeyCode(keyCode)) {
        return YES;
    }
    const WCRPrivateFriendHotkeyModifiers requiredAny =
        WCRPrivateFriendHotkeyModifierControl |
        WCRPrivateFriendHotkeyModifierOption |
        WCRPrivateFriendHotkeyModifierCommand;
    return (masked & requiredAny) != 0;
}

BOOL WCRPrivateFriendGetHotkey(NSInteger * _Nullable keyCodeOut,
                               WCRPrivateFriendHotkeyModifiers * _Nullable modifiersOut) {
    EnsureLoadedIfNeeded();
    uint32_t packed = gPackedHotkey.load(std::memory_order_acquire);
    NSInteger code = static_cast<int16_t>(packed & 0xFFFFu);
    WCRPrivateFriendHotkeyModifiers mods =
        static_cast<WCRPrivateFriendHotkeyModifiers>((packed >> 16) & kAllHotkeyModifiersMask);
    if (keyCodeOut) *keyCodeOut = code;
    if (modifiersOut) *modifiersOut = mods;
    return code >= 0;
}

void WCRPrivateFriendSetHotkey(NSInteger keyCode, WCRPrivateFriendHotkeyModifiers modifiers) {
    NSInteger normCode = WCRPrivateFriendDefaultHotkeyKeyCode;
    WCRPrivateFriendHotkeyModifiers normMods = WCRPrivateFriendDefaultHotkeyModifiers;
    NormalizeHotkey(keyCode, static_cast<NSUInteger>(modifiers), &normCode, &normMods);
    (void)WCRPrivateFriendApplyManagerBatch(@{
        WCRPrivateFriendBatchKeyHotkeyKeyCode: @(normCode),
        WCRPrivateFriendBatchKeyHotkeyModifiers: @(static_cast<NSUInteger>(normMods)),
    }, nil);
}

#pragma mark - Backup & Export

BOOL WCRPrivateFriendBackupCurrentFile(NSError * _Nullable * _Nullable error) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    if (!CanAccessDiskLocked()) {
        SetError(error, WCRPrivateFriendErrorNotAllowed, @"当前宿主进程不允许备份私有好友配置");
        return NO;
    }

    NSString *sourcePath = ActiveStoragePathLocked();
    NSFileManager *fm = [NSFileManager defaultManager];
    if (![fm fileExistsAtPath:sourcePath]) {
        SetError(error, WCRPrivateFriendErrorBackupMissing, @"当前没有可备份的私有好友配置文件");
        return NO;
    }

    NSData *payload = [NSData dataWithContentsOfFile:sourcePath];
    if (!payload) {
        os_log_error(StoreLog(), "private friend backup read failed");
        SetError(error, WCRPrivateFriendErrorIOFailed, @"读取私有好友配置文件失败");
        return NO;
    }

    NSString *backupDir = [[sourcePath stringByDeletingLastPathComponent]
        stringByAppendingPathComponent:@"backups"];
    if (!EnsurePrivateDirectory(backupDir, error)) return NO;

    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyyMMdd-HHmmss";
    NSString *stamp = [formatter stringFromDate:[NSDate date]];

    NSString *baseName = [NSString stringWithFormat:@"%@%@%@", kBackupPrefix, stamp, kBackupSuffix];
    NSString *destPath = [backupDir stringByAppendingPathComponent:baseName];
    for (NSUInteger suffix = 1; [fm fileExistsAtPath:destPath] && suffix < 100; ++suffix) {
        NSString *altName = [NSString stringWithFormat:@"%@%@-%02lu%@",
                             kBackupPrefix, stamp, (unsigned long)suffix, kBackupSuffix];
        destPath = [backupDir stringByAppendingPathComponent:altName];
    }

    if (!WritePrivateFileAtomically(destPath, payload, error)) {
        os_log_error(StoreLog(), "private friend backup write failed");
        return NO;
    }

    PruneBackupsInDirectory(backupDir);
    return YES;
}

NSDictionary *WCRPrivateFriendExportDictionary(BOOL includePasswordVerifier) {
    std::lock_guard<std::mutex> lock(gLock);
    EnsureLoadedLocked();
    NSDictionary *slot = ExistingSlotLocked(EffectiveSlotKeyLocked());

    NSInteger notifyRaw = SlotIntegerValue(slot, kKeyNotifyMode, WCRPrivateFriendNotifyModeSuppress);
    WCRPrivateFriendNotifyMode notifyMode =
        (notifyRaw == WCRPrivateFriendNotifyModeDisguise)
            ? WCRPrivateFriendNotifyModeDisguise
            : WCRPrivateFriendNotifyModeSuppress;
    NSString *title = TrimAndClamp(slot[kKeyDisguiseTitle], kMaxDisguiseTitleLength);
    NSString *body = TrimAndClamp(slot[kKeyDisguiseBody], kMaxDisguiseBodyLength);
    NSInteger resignDelay = SlotIntegerValue(slot, kKeyLockOnResignDelaySeconds, -1);
    resignDelay = (resignDelay < 0) ? -1 : std::min(resignDelay, kMaxResignDelaySeconds);
    NSInteger idleMinutes = SlotIntegerValue(slot, kKeyIdleLockMinutes, 0);
    idleMinutes = (idleMinutes <= 0) ? 0 : std::min(idleMinutes, kMaxIdleLockMinutes);

    NSMutableDictionary *out = [NSMutableDictionary dictionary];
    out[@"schema"] = kExportSchema;
    out[kKeyEnabled] = @(SlotBoolValue(slot, kKeyEnabled, NO));
    out[kKeyUsernames] = SanitizedUsernamesFromSlotLocked(slot);
    out[kKeyDisplayNames] = SanitizedDisplayNamesFromSlotLocked(slot);
    out[kKeyNotifyMode] = @(notifyMode);
    out[kKeyDisguiseTitle] = title.length > 0 ? title : kDefaultDisguiseTitle;
    out[kKeyDisguiseBody] = body.length > 0 ? body : kDefaultDisguiseBody;
    out[kKeySearchUnlockEnabled] = @(SlotBoolValue(slot, kKeySearchUnlockEnabled, YES));
    out[kKeyReturnHomeAfterSearchUnlock] = @(SlotBoolValue(slot, kKeyReturnHomeAfterSearchUnlock, YES));
    out[kKeyQuickRemoveByWxid] = @(SlotBoolValue(slot, kKeyQuickRemoveByWxid, NO));
    out[kKeyLockOnScreenLock] = @(SlotBoolValue(slot, kKeyLockOnScreenLock, YES));
    out[kKeyLockOnMinimize] = @(SlotBoolValue(slot, kKeyLockOnMinimize, YES));
    out[kKeyLockOnResignDelaySeconds] = @(resignDelay);
    out[kKeyIdleLockMinutes] = @(idleMinutes);
    out[kKeyHideMenuWhenLocked] = @(SlotBoolValue(slot, kKeyHideMenuWhenLocked, YES));
    out[kKeyTouchIDEnabled] = @(SlotBoolValue(slot, kKeyTouchIDEnabled, NO));
    out[kKeyBlockVoipEnabled] = @(SlotBoolValue(slot, kKeyBlockVoipEnabled, NO));
    out[kKeyHideMomentsEnabled] = @(SlotBoolValue(slot, kKeyHideMomentsEnabled, YES));
    out[kKeyChatCommandUnlockEnabled] = @(SlotBoolValue(slot, kKeyChatCommandUnlockEnabled, YES));
    out[kKeyUnreadDotEnabled] = @(SlotBoolValue(slot, kKeyUnreadDotEnabled, NO));
    out[kKeyUnreadDotSize] =
        @(ClampUnreadDotSize(SlotIntegerValue(slot, kKeyUnreadDotSize, kDefaultUnreadDotSize)));
    out[kKeyUnreadDotColorLight] =
        NormalizeHexColor(slot[kKeyUnreadDotColorLight]) ?: kDefaultUnreadDotColorLight;
    out[kKeyUnreadDotColorDark] =
        NormalizeHexColor(slot[kKeyUnreadDotColorDark]) ?: kDefaultUnreadDotColorDark;
    out[kKeyUnreadPetColorEnabled] = @(SlotBoolValue(slot, kKeyUnreadPetColorEnabled, NO));
    out[kKeyUnreadPetAlertHue] =
        @(ClampUnreadPetAlertHue(SlotIntegerValue(slot, kKeyUnreadPetAlertHue, kDefaultUnreadPetAlertHue)));

    NSInteger exportHkCode = WCRPrivateFriendDefaultHotkeyKeyCode;
    WCRPrivateFriendHotkeyModifiers exportHkMods = WCRPrivateFriendDefaultHotkeyModifiers;
    if (slot && slot[kKeyHotkeyKeyCode] != nil) {
        NormalizeHotkey(
            SlotIntegerValue(slot, kKeyHotkeyKeyCode, WCRPrivateFriendDefaultHotkeyKeyCode),
            static_cast<NSUInteger>(SlotIntegerValue(slot, kKeyHotkeyModifiers,
                                                     (NSInteger)WCRPrivateFriendDefaultHotkeyModifiers)),
            &exportHkCode,
            &exportHkMods);
    }
    out[kKeyHotkeyKeyCode] = @(exportHkCode);
    out[kKeyHotkeyModifiers] = @(static_cast<NSUInteger>(exportHkMods));

    if (includePasswordVerifier) {
        NSDictionary *pwdCopy = ExportVerifierCopy(slot[kKeyPasswordVerifier]);
        if (pwdCopy) out[kKeyPasswordVerifier] = pwdCopy;
        NSDictionary *disableCopy = ExportVerifierCopy(slot[kKeyDisableVerifier]);
        if (disableCopy) out[kKeyDisableVerifier] = disableCopy;
    }

    return [out copy];
}

#pragma mark - Auth Modal Grace

void WCRPrivateFriendNoteAuthModalBegin(void) {
    gAuthModalDepth.fetch_add(1, std::memory_order_acq_rel);
}

void WCRPrivateFriendNoteAuthModalEnd(void) {
    int current = gAuthModalDepth.load(std::memory_order_acquire);
    while (current > 0) {
        if (gAuthModalDepth.compare_exchange_weak(current,
                                                  current - 1,
                                                  std::memory_order_acq_rel,
                                                  std::memory_order_acquire)) {
            break;
        }
    }
    double target = MonotonicNowSeconds() + kAuthModalTailGraceSeconds;
    double existing = gResignIgnoreUntil.load(std::memory_order_acquire);
    while (target > existing) {
        if (gResignIgnoreUntil.compare_exchange_weak(existing,
                                                     target,
                                                     std::memory_order_acq_rel,
                                                     std::memory_order_acquire)) {
            break;
        }
    }
}

BOOL WCRPrivateFriendShouldIgnoreResignActive(void) {
    if (gAuthModalDepth.load(std::memory_order_acquire) > 0) return YES;
    double until = gResignIgnoreUntil.load(std::memory_order_acquire);
    return MonotonicNowSeconds() < until;
}

#pragma mark - Runtime Cross-Module Bridge

@interface WCRPrivateFriendBridge : NSObject
+ (BOOL)shouldConcealUsername:(nullable NSString *)username;
+ (BOOL)isSelectedUsername:(nullable NSString *)username;
@end

@implementation WCRPrivateFriendBridge

+ (BOOL)shouldConcealUsername:(nullable NSString *)username {
    return WCRPrivateFriendShouldConcealUsername(username);
}

+ (BOOL)isSelectedUsername:(nullable NSString *)username {
    return WCRPrivateFriendIsSelectedUsername(username);
}

@end
