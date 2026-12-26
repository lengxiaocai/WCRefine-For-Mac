#import <Foundation/Foundation.h>

#import "WCRPrivateFriendStore.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WCRPrivateFriendImportSourceKind) {
    WCRPrivateFriendImportSourceKindUnknown = 0,
    WCRPrivateFriendImportSourceKindWCRefineSZip,
    WCRPrivateFriendImportSourceKindWCRefineSPlist,
    WCRPrivateFriendImportSourceKindWCRefineSSnapshot,
    WCRPrivateFriendImportSourceKindMacExport,
    WCRPrivateFriendImportSourceKindStandaloneJSON,
    WCRPrivateFriendImportSourceKindPlainTextList,
};

typedef NS_ENUM(NSInteger, WCRPrivateFriendImportMode) {
    WCRPrivateFriendImportModeMerge = 0,
    WCRPrivateFriendImportModeReplace = 1,
};

typedef NS_ENUM(NSInteger, WCRPrivateFriendPasswordImportPolicy) {
    WCRPrivateFriendPasswordImportPolicyImportIfMissing = 0,
    WCRPrivateFriendPasswordImportPolicyAlwaysOverwrite = 1,
    WCRPrivateFriendPasswordImportPolicyKeepExisting = 2,
};

@interface WCRPrivateFriendImportAccount : NSObject
@property (nonatomic, copy) NSString *ownerKey;
@property (nonatomic, copy) NSString *maskedOwner;
@property (nonatomic, copy) NSArray<NSString *> *usernames;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *displayNames;
@property (nonatomic, copy, nullable) NSString *plaintextPassword;
@property (nonatomic, copy, nullable) NSString *passwordHashHex;
@property (nonatomic, copy, nullable) NSString *disablePasswordHashHex;
@property (nonatomic, copy, nullable) NSDictionary *passwordVerifierDict;
@property (nonatomic, copy, nullable) NSDictionary *disableVerifierDict;
@property (nonatomic, assign) BOOL isDefaultPassword;
@property (nonatomic, assign) BOOL sourceEnabled;
@property (nonatomic, assign) BOOL disguiseEnabled;
@property (nonatomic, assign) BOOL hasNotifyMode;
@property (nonatomic, assign) WCRPrivateFriendNotifyMode notifyMode;
@property (nonatomic, copy, nullable) NSString *disguiseTitle;
@property (nonatomic, copy, nullable) NSString *disguiseBody;
@property (nonatomic, assign) BOOL hasSearchUnlockSetting;
@property (nonatomic, assign) BOOL searchUnlockEnabled;
@property (nonatomic, assign) BOOL hasReturnHomeSetting;
@property (nonatomic, assign) BOOL returnHomeAfterSearchUnlock;
@property (nonatomic, assign) BOOL hasQuickRemoveSetting;
@property (nonatomic, assign) BOOL quickRemoveByWxid;
@property (nonatomic, assign) BOOL hasLockOnScreenLockSetting;
@property (nonatomic, assign) BOOL lockOnScreenLock;
@property (nonatomic, assign) BOOL hasLockOnMinimizeSetting;
@property (nonatomic, assign) BOOL lockOnMinimize;
@property (nonatomic, assign) BOOL hasLockOnResignDelaySetting;
@property (nonatomic, assign) NSInteger lockOnResignDelaySeconds;
@property (nonatomic, assign) BOOL hasIdleLockMinutesSetting;
@property (nonatomic, assign) NSInteger idleLockMinutes;
@property (nonatomic, assign) BOOL hasHideMenuWhenLockedSetting;
@property (nonatomic, assign) BOOL hideMenuWhenLocked;
@property (nonatomic, assign) BOOL hasTouchIDSetting;
@property (nonatomic, assign) BOOL touchIDEnabled;
@property (nonatomic, assign) BOOL hasBlockVoipSetting;
@property (nonatomic, assign) BOOL blockVoipEnabled;
@property (nonatomic, assign) BOOL hasHideMomentsSetting;
@property (nonatomic, assign) BOOL hideMomentsEnabled;
@property (nonatomic, assign) BOOL hasChatCommandUnlockSetting;
@property (nonatomic, assign) BOOL chatCommandUnlockEnabled;
@property (nonatomic, assign) BOOL hasUnreadDotSetting;
@property (nonatomic, assign) BOOL unreadDotEnabled;
@property (nonatomic, assign) BOOL hasUnreadDotSizeSetting;
@property (nonatomic, assign) NSInteger unreadDotSize;
@property (nonatomic, copy, nullable) NSString *unreadDotColorLight;
@property (nonatomic, copy, nullable) NSString *unreadDotColorDark;
@property (nonatomic, assign) BOOL hasUnreadPetColorSetting;
@property (nonatomic, assign) BOOL unreadPetColorEnabled;
@property (nonatomic, assign) BOOL hasUnreadPetAlertHueSetting;
@property (nonatomic, assign) NSInteger unreadPetAlertHue;
@property (nonatomic, assign) BOOL hasHotkeySetting;
@property (nonatomic, assign) NSInteger hotkeyKeyCode;
@property (nonatomic, assign) WCRPrivateFriendHotkeyModifiers hotkeyModifiers;
@property (nonatomic, assign) BOOL hasAutoHideOnExitSetting;
@property (nonatomic, assign) BOOL autoHideOnExit;
@property (nonatomic, assign) NSUInteger skippedInvalidCount;
@property (nonatomic, assign) NSUInteger ignoredIOSKeyCount;
@property (nonatomic, readonly) BOOL hasAnyPassword;
@end

@interface WCRPrivateFriendImportPreview : NSObject
@property (nonatomic, assign) WCRPrivateFriendImportSourceKind sourceKind;
@property (nonatomic, copy) NSString *sourceDescription;
@property (nonatomic, copy) NSArray<WCRPrivateFriendImportAccount *> *accounts;
@property (nonatomic, assign) NSInteger recommendedAccountIndex;
@property (nonatomic, assign) BOOL containsSensitivePasswordFields;
@end

/// Parses raw bytes of WCRefineBackup.zip, com.qimiao.WCRefine.plist,
/// private_friend_snapshot.plist, Mac private-friend export, JSON, or plain text.
/// ZIP extraction runs purely in memory via zlib (zero temp files, Zip-Slip safe).
WCRPrivateFriendImportPreview * _Nullable WCRPrivateFriendParseImportData(
    NSData *data,
    NSString * _Nullable fileName,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error);

WCRPrivateFriendImportPreview * _Nullable WCRPrivateFriendParseImportFile(
    NSString *filePath,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error);

WCRPrivateFriendImportPreview * _Nullable WCRPrivateFriendParseImportText(
    NSString *text,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error);

/// Backs up current private-friends.plist, applies the chosen account slot with
/// merge/replace + password policy, forces locked=YES if enabled, and returns a
/// user-facing Chinese summary string (never containing secrets or raw wxids).
BOOL WCRPrivateFriendApplyImportAccount(
    WCRPrivateFriendImportAccount *account,
    WCRPrivateFriendImportMode mode,
    WCRPrivateFriendPasswordImportPolicy passwordPolicy,
    BOOL allowAutoEnable,
    NSString * _Nullable * _Nullable summaryOut,
    NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
