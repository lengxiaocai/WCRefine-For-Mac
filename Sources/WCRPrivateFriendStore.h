#import <Foundation/Foundation.h>

#ifdef __cplusplus
#include <cstddef>
#endif

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const WCRPrivateFriendStateDidChangeNotification;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendErrorDomain;

FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyUsernames;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyDisplayNames;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyNotifyMode;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyDisguiseTitle;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyDisguiseBody;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeySearchUnlockEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyReturnHomeAfterSearchUnlock;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyQuickRemoveByWxid;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyLockOnScreenLock;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyLockOnMinimize;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyLockOnResignDelaySeconds;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyIdleLockMinutes;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyHideMenuWhenLocked;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyTouchIDEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyBlockVoipEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyHideMomentsEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyChatCommandUnlockEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyUnreadDotEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyUnreadDotSize;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyUnreadDotColorLight;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyUnreadDotColorDark;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyUnreadPetColorEnabled;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyUnreadPetAlertHue;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyHotkeyKeyCode;
FOUNDATION_EXPORT NSString *const WCRPrivateFriendBatchKeyHotkeyModifiers;

typedef NS_OPTIONS(NSUInteger, WCRPrivateFriendHotkeyModifiers) {
    WCRPrivateFriendHotkeyModifierNone    = 0,
    WCRPrivateFriendHotkeyModifierControl = 1u << 0,
    WCRPrivateFriendHotkeyModifierOption  = 1u << 1,
    WCRPrivateFriendHotkeyModifierShift   = 1u << 2,
    WCRPrivateFriendHotkeyModifierCommand = 1u << 3,
};

static const NSInteger WCRPrivateFriendHotkeyDisabledKeyCode = -1;
static const NSInteger WCRPrivateFriendDefaultHotkeyKeyCode = 0x25; // kVK_ANSI_L
static const WCRPrivateFriendHotkeyModifiers WCRPrivateFriendDefaultHotkeyModifiers =
    WCRPrivateFriendHotkeyModifierControl |
    WCRPrivateFriendHotkeyModifierOption |
    WCRPrivateFriendHotkeyModifierCommand;

typedef NS_ENUM(NSInteger, WCRPrivateFriendErrorCode) {
    WCRPrivateFriendErrorNotAllowed = 1,
    WCRPrivateFriendErrorPasswordRequired = 2,
    WCRPrivateFriendErrorInvalidPassword = 3,
    WCRPrivateFriendErrorInvalidHash = 4,
    WCRPrivateFriendErrorPasswordConflict = 5,
    WCRPrivateFriendErrorCryptoFailed = 6,
    WCRPrivateFriendErrorIOFailed = 7,
    WCRPrivateFriendErrorBackupMissing = 8,
};

typedef NS_ENUM(NSInteger, WCRPrivateFriendUnlockResult) {
    WCRPrivateFriendUnlockResultNoMatch = 0,
    WCRPrivateFriendUnlockResultUnlocked,
    WCRPrivateFriendUnlockResultDisabled,
    WCRPrivateFriendUnlockResultRateLimited,
};

typedef NS_ENUM(NSInteger, WCRPrivateFriendNotifyMode) {
    WCRPrivateFriendNotifyModeSuppress = 0,
    WCRPrivateFriendNotifyModeDisguise = 1,
};

/// Synchronously loads the pre-login union snapshot from private-friends.plist
/// so cold launch starts locked with zero-frame flash.
void WCRPrivateFriendStoreBootstrap(void);

/// Switches active account slot when self wxid resolves or changes.
/// Always forces locked=YES on account change.
void WCRPrivateFriendStoreSyncAccount(NSString * _Nullable ownerWxid);

/// Test hook: redirects private-friends.plist storage to a temporary path.
void WCRPrivateFriendStoreSetStoragePathForTesting(NSString * _Nullable path);
NSString *WCRPrivateFriendStoreDefaultPath(void);

/// Core state predicates (thread-safe).
BOOL WCRPrivateFriendIsEnabled(void);
BOOL WCRPrivateFriendIsLocked(void);
BOOL WCRPrivateFriendAreHidden(void);
BOOL WCRPrivateFriendHasPassword(void);
BOOL WCRPrivateFriendHasDisablePassword(void);
BOOL WCRPrivateFriendIsDefaultPassword(void);

/// Monotonically incremented on every store load, account switch, lock/unlock,
/// list edit, setting change, or enable/disable transition. Lock-free read.
uint64_t WCRPrivateFriendStateGeneration(void);

BOOL WCRPrivateFriendIsSelectedUsername(NSString * _Nullable username);
BOOL WCRPrivateFriendShouldConcealUsername(NSString * _Nullable username);
BOOL WCRPrivateFriendValidUsername(NSString * _Nullable username);

#ifdef __cplusplus
bool WCRPrivateFriendShouldConcealUTF8(const char * _Nullable data, size_t length);
bool WCRPrivateFriendIsSelectedUTF8(const char * _Nullable data, size_t length);
#endif

/// Pure in-memory scanner for WeChat <favitem> XML checking <fromusr>, <tousr>,
/// <realchatname>, and <chatusr> tags against the currently concealed username set.
/// Returns NO when Private Friends is not actively hiding or input is empty/oversized (>16 MB).
BOOL WCRPrivateFriendFavXmlMatchesConcealedUTF8(const char * _Nullable bytes, size_t length);

/// Friend list & private display name management (never written to public contact-names.plist).
NSArray<NSString *> *WCRPrivateFriendSelectedUsernames(void);
NSDictionary<NSString *, NSString *> *WCRPrivateFriendDisplayNames(void);
NSString * _Nullable WCRPrivateFriendDisplayNameForUsername(NSString *username);

void WCRPrivateFriendSetSelectedUsernames(NSArray<NSString *> *usernames);
BOOL WCRPrivateFriendAddUsername(NSString *username, NSString * _Nullable displayName);
BOOL WCRPrivateFriendRemoveUsername(NSString *username);
void WCRPrivateFriendClearSelectedUsernames(void);
void WCRPrivateFriendMergeDisplayNames(NSDictionary<NSString *, NSString *> *displayNames,
                                       BOOL overwriteExisting);

/// Lock / enable / password state machine.
/// Turning enabled ON requires an existing password and forces locked=YES.
BOOL WCRPrivateFriendSetEnabled(BOOL enabled, NSError * _Nullable * _Nullable error);
void WCRPrivateFriendLockNow(void);
void WCRPrivateFriendUnlockAuthenticated(void);

/// Constant-time verification supporting both native PBKDF2-HMAC-SHA256
/// and WCRefine-S nested SHA-256+PBKDF2 (with transparent in-place upgrade).
BOOL WCRPrivateFriendVerifyPassword(NSString *password);
BOOL WCRPrivateFriendVerifyPasswordRateLimited(
    NSString *password,
    NSTimeInterval * _Nullable retryAfterSeconds);
WCRPrivateFriendUnlockResult WCRPrivateFriendTryUnlockWithPassword(
    NSString *password,
    NSTimeInterval * _Nullable retryAfterSeconds);

/// Extracts trimmed unlock candidate from search input (plain password or "#wcrmy <pwd>").
NSString * _Nullable WCRPrivateFriendExtractUnlockCandidateFromSearchText(NSString * _Nullable text);

/// Parses a chat command starting with case-insensitive "#wcrmy" followed by whitespace.
/// Returns YES if matched (even if candidate is empty so the command is swallowed).
BOOL WCRPrivateFriendParseChatCommand(NSString * _Nullable text,
                                      NSString * _Nullable * _Nullable candidateOut);

/// If quickRemoveByWxid is enabled and text exactly matches a selected raw username,
/// removes it and returns YES.
BOOL WCRPrivateFriendTryQuickRemoveFromSearchText(
    NSString * _Nullable text,
    NSString * _Nullable * _Nullable removedDisplayName);

/// Password setters (4..32 UTF-16 chars after trimming; stored as salted PBKDF2-HMAC-SHA256).
BOOL WCRPrivateFriendSetPassword(NSString *newPassword, NSError * _Nullable * _Nullable error);
BOOL WCRPrivateFriendSetPasswordFromWCRefineSHash(NSString *sha256Hex,
                                                  NSError * _Nullable * _Nullable error);
BOOL WCRPrivateFriendSetDisablePassword(NSString * _Nullable newDisablePassword,
                                        NSError * _Nullable * _Nullable error);
BOOL WCRPrivateFriendSetDisablePasswordFromWCRefineSHash(NSString * _Nullable sha256Hex,
                                                         NSError * _Nullable * _Nullable error);
BOOL WCRPrivateFriendImportVerifierDicts(NSDictionary * _Nullable passwordVerifier,
                                         NSDictionary * _Nullable disableVerifier,
                                         NSError * _Nullable * _Nullable error);
BOOL WCRPrivateFriendSetVerifierDictsExact(NSDictionary * _Nullable passwordVerifier,
                                           NSDictionary * _Nullable disableVerifier,
                                           NSError * _Nullable * _Nullable error);

/// Atomically applies a batch of manager settings/list/enabled updates with a single
/// disk write and notification. Preserves unlocked state when already enabled & unlocked.
BOOL WCRPrivateFriendApplyManagerBatch(NSDictionary<NSString *, id> *updates,
                                       NSError * _Nullable * _Nullable error);

/// Configurable behavior settings (persisted inside private-friends.plist, NOT NSUserDefaults).
WCRPrivateFriendNotifyMode WCRPrivateFriendNotifyModeCurrent(void);
void WCRPrivateFriendSetNotifyMode(WCRPrivateFriendNotifyMode mode);

NSString *WCRPrivateFriendDisguiseTitle(void);
void WCRPrivateFriendSetDisguiseTitle(NSString * _Nullable title);

NSString *WCRPrivateFriendDisguiseBody(void);
void WCRPrivateFriendSetDisguiseBody(NSString * _Nullable body);

BOOL WCRPrivateFriendSearchUnlockEnabled(void);
void WCRPrivateFriendSetSearchUnlockEnabled(BOOL enabled);

BOOL WCRPrivateFriendReturnHomeAfterSearchUnlock(void);
void WCRPrivateFriendSetReturnHomeAfterSearchUnlock(BOOL enabled);

BOOL WCRPrivateFriendQuickRemoveByWxidEnabled(void);
void WCRPrivateFriendSetQuickRemoveByWxidEnabled(BOOL enabled);

BOOL WCRPrivateFriendLockOnScreenLockEnabled(void);
void WCRPrivateFriendSetLockOnScreenLockEnabled(BOOL enabled);

BOOL WCRPrivateFriendLockOnMinimizeEnabled(void);
void WCRPrivateFriendSetLockOnMinimizeEnabled(BOOL enabled);

/// -1 = disabled (default), 0 = immediate, >0 = delay in seconds.
NSInteger WCRPrivateFriendLockOnResignDelaySeconds(void);
void WCRPrivateFriendSetLockOnResignDelaySeconds(NSInteger seconds);

/// 0 = disabled (default), >0 = idle timeout in minutes.
NSInteger WCRPrivateFriendIdleLockMinutes(void);
void WCRPrivateFriendSetIdleLockMinutes(NSInteger minutes);

BOOL WCRPrivateFriendHideMenuWhenLocked(void);
void WCRPrivateFriendSetHideMenuWhenLocked(BOOL hide);

BOOL WCRPrivateFriendTouchIDEnabled(void);
void WCRPrivateFriendSetTouchIDEnabled(BOOL enabled);

BOOL WCRPrivateFriendBlockVoipEnabled(void);
void WCRPrivateFriendSetBlockVoipEnabled(BOOL enabled);

BOOL WCRPrivateFriendHideMomentsEnabled(void);
void WCRPrivateFriendSetHideMomentsEnabled(BOOL enabled);

BOOL WCRPrivateFriendChatCommandUnlockEnabled(void);
void WCRPrivateFriendSetChatCommandUnlockEnabled(BOOL enabled);

BOOL WCRPrivateFriendUnreadDotEnabled(void);
void WCRPrivateFriendSetUnreadDotEnabled(BOOL enabled);

NSInteger WCRPrivateFriendUnreadDotSize(void);
void WCRPrivateFriendSetUnreadDotSize(NSInteger size);

NSString *WCRPrivateFriendUnreadDotColorLight(void);
void WCRPrivateFriendSetUnreadDotColorLight(NSString * _Nullable hexColor);

NSString *WCRPrivateFriendUnreadDotColorDark(void);
void WCRPrivateFriendSetUnreadDotColorDark(NSString * _Nullable hexColor);

BOOL WCRPrivateFriendUnreadPetColorEnabled(void);
void WCRPrivateFriendSetUnreadPetColorEnabled(BOOL enabled);

/// -1 = auto-contrast hue (default), 0..359 = explicit alert hue in degrees.
NSInteger WCRPrivateFriendUnreadPetAlertHue(void);
void WCRPrivateFriendSetUnreadPetAlertHue(NSInteger hue);

/// Lock/unlock hotkey (keyCode: -1 = disabled, 0..127 = macOS virtual keyCode).
/// Lock-free read suitable for NSEvent keyDown monitors.
/// Returns YES when a hotkey is enabled, NO when disabled.
BOOL WCRPrivateFriendGetHotkey(NSInteger * _Nullable keyCodeOut,
                               WCRPrivateFriendHotkeyModifiers * _Nullable modifiersOut);
void WCRPrivateFriendSetHotkey(NSInteger keyCode, WCRPrivateFriendHotkeyModifiers modifiers);
BOOL WCRPrivateFriendIsValidHotkey(NSInteger keyCode, WCRPrivateFriendHotkeyModifiers modifiers);

/// Backup & authenticated export helpers.
BOOL WCRPrivateFriendBackupCurrentFile(NSError * _Nullable * _Nullable error);
NSDictionary *WCRPrivateFriendExportDictionary(BOOL includePasswordVerifier);

/// Auth modal / Touch ID grace counter (prevents false resign-active relock).
void WCRPrivateFriendNoteAuthModalBegin(void);
void WCRPrivateFriendNoteAuthModalEnd(void);
BOOL WCRPrivateFriendShouldIgnoreResignActive(void);

NS_ASSUME_NONNULL_END
