#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef BOOL (*WCRPrivateFriendSyncCallback)(NSError * _Nullable * _Nullable error);

/// Registers the synchronous hook-sync bridge invoked when enabling/disabling from the manager window.
void WCRPrivateFriendUISetSyncCallback(WCRPrivateFriendSyncCallback _Nullable callback);

/// Installs macOS auto-lock observers (screen lock, sleep, fast user switch,
/// resign-active, idle timer), customizable local lock/unlock hotkey (default Ctrl+Opt+Cmd+L),
/// HUD callback, unread-dot indicator observers, and state-change refresh listener. Idempotent.
void WCRPrivateFriendUIInstallObservers(void);

/// Shows a non-activating AppKit HUD toast that never steals focus from Qt.
void WCRPrivateFriendShowHUDToast(NSString *message, BOOL unlocked);

/// Presents Touch ID (if enabled) or NSSecureTextField password prompt to unlock private friends.
void WCRPrivateFriendPresentUnlockPrompt(NSString * _Nullable reason,
                                         void (^ _Nullable completion)(BOOL authenticated));

/// Verifies identity via Touch ID (if enabled) or rate-limited password prompt
/// WITHOUT unlocking WeChat UI or refreshing concealed views.
void WCRPrivateFriendPresentAuthPrompt(NSString * _Nullable reason,
                                       void (^ _Nullable completion)(BOOL authenticated));

/// Presents the Private Friends management & settings window (requires auth if password is set).
void WCRPrivateFriendPresentManagerWindow(void);

/// Presents file picker to import WCRefineBackup.zip / com.qimiao.WCRefine.plist / JSON / Mac export.
void WCRPrivateFriendPresentImportFromFile(void);

/// Presents multi-line paste/JSON import sheet (never auto-reads clipboard without button click).
void WCRPrivateFriendPresentImportFromText(void);

/// Presents authenticated export save panel for Mac private-friends config.
void WCRPrivateFriendPresentExportToFile(void);

/// Presents 3-step password setup/change flow and disable-password flow.
void WCRPrivateFriendPresentSetPasswordFlow(void);
void WCRPrivateFriendPresentSetPasswordFlowWithCompletion(void (^ _Nullable completion)(BOOL saved));
void WCRPrivateFriendPresentSetDisablePasswordFlow(void);

/// Presents the Tier 0 / Tier 1 / Tier 2 hook verification status dialog.
void WCRPrivateFriendPresentStatusReport(void);

NS_ASSUME_NONNULL_END
