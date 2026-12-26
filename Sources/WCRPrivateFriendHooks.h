#import "WCRPatchProfiles.h"

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_OPTIONS(uint32_t, WCRPrivateFriendCapabilities) {
    WCRPrivateFriendCapabilityNone               = 0,
    WCRPrivateFriendCapabilitySessionList        = 1u << 0, // Tier 0: session list + unread badges
    WCRPrivateFriendCapabilitySearchUnlock       = 1u << 1, // Tier 0: search-box password unlock + clear
    WCRPrivateFriendCapabilitySearchFilter       = 1u << 2, // Tier 0: contact/chatroom/message FTS filtering
    WCRPrivateFriendCapabilityContactList        = 1u << 3, // Tier 1: Contacts tab hiding & live refresh
    WCRPrivateFriendCapabilityActiveChatGuard    = 1u << 4, // Tier 1: active chat block/evict + pop-out close
    WCRPrivateFriendCapabilityForwardPicker      = 1u << 5, // Tier 1: forward recent picker filtering
    WCRPrivateFriendCapabilityNotificationFilter = 1u << 6, // Tier 1: zero-offset MMNotificationService + bounce
    WCRPrivateFriendCapabilityProfileDisguise    = 1u << 7, // Tier 1: profile card non-friend disguise when locked
};

typedef void (*WCRPrivateFriendHUDCallback)(NSString *message, BOOL unlocked);
typedef void (*WCRPrivateFriendUnreadDotCallback)(uint32_t concealedUnreadCount);

/// Returns YES if the running build has verified Tier-0 private-friend hooks.
BOOL WCRPrivateFriendSupportsProfile(const WCRPatchProfile * _Nullable profile);

/// Installs zero-offset ObjC notification hooks and profile-verified C++ hooks.
BOOL WCRPrivateFriendHooksInstall(const WCRPatchProfile * _Nullable profile,
                                  NSError * _Nullable * _Nullable error);

/// Uninstalls C++ inline hooks cleanly (restoring saved prologues).
BOOL WCRPrivateFriendHooksUninstall(NSError * _Nullable * _Nullable error);

BOOL WCRPrivateFriendHooksAreInstalled(void);
WCRPrivateFriendCapabilities WCRPrivateFriendActiveCapabilities(void);

/// Human-readable multi-line status report for "保护状态检查…".
NSString *WCRPrivateFriendCapabilityReport(void);

/// Refreshes Session List, Unread Badges, and Contact List live on the main thread.
/// When evictActiveChats is YES (transitioning to locked), clears the main chat pane
/// if viewing a concealed friend, closes matching standalone chat windows, and purges
/// already-delivered Notification Center items for concealed friends.
void WCRPrivateFriendRefreshAllUI(BOOL evictActiveChats);

/// Registers the HUD toast callback invoked when search-box unlock/disable/quick-remove triggers.
void WCRPrivateFriendSetHUDCallback(WCRPrivateFriendHUDCallback _Nullable callback);

/// Latest unmuted unread message total across concealed sessions (0 when unlocked/disabled).
uint32_t WCRPrivateFriendConcealedUnreadCount(void);

/// Registers the main-thread UI callback invoked when concealed unread count changes or refreshes.
void WCRPrivateFriendSetUnreadDotCallback(WCRPrivateFriendUnreadDotCallback _Nullable callback);

NS_ASSUME_NONNULL_END
