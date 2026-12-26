#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

#import "WCRPatchProfiles.h"
#import "WCRRecallTip.h"
#import "WCROriginalID.h"
#import "WCRFloatingID.h"
#import "WCRVoiceForward.h"
#import "WCRVoiceAutoText.h"
#import "WCRAvatarRound.h"
#import "WCRMessageRepeat.h"
#import "WCRImageToEmoticon.h"
#import "WCRMessageDecrypt.h"
#import "WCRCommentRepeat.h"
#import "WCRMessageBlock.h"
#import "WCRMessageCapture.h"
#import "WCRCodexReply.h"
#import "WCRConsole.h"
#import "WCRAutoReceive.h"
#import "WCRRedPacketGroupFilter.h"
#import "WCRTransferGroupFilter.h"
#import "WCRGroupLeaveMonitor.h"
#import "WCRScreenCapture.h"
#import "WCRWindowObserverGuard.h"
#import "WCRAutoUpdate.h"
#import "WCRSessionSelect.h"
#import "WCRRecallNotify.h"
#import "WCRMultiSelectLimit.h"
#import "WCRForwardLimit.h"
#import "WCRAutoMerge.h"
#import "WCRIDSearch.h"
#import "WCRMessageFold.h"
#import "WCRContactName.h"
#import "WCRContactPicker.h"
#import "WCRConfigStore.h"
#import "WCROtherApps.h"
#import "WCRPrivateFriendStore.h"
#import "WCRPrivateFriendImporter.h"
#import "WCRPrivateFriendHooks.h"
#import "WCRPrivateFriendUI.h"

#include <cstring>
#include <cstdlib>
#include <pthread.h>
#include <unistd.h>

static NSString *const kWCRDefaultsKeyAntiRevokeEnabled = @"WCRefineMacAntiRevokeEnabled";
static NSString *const kWCRDefaultsKeyRecallTipEnabled = @"WCRefineMacRecallTipEnabled";
static NSString *const kWCRDefaultsKeyRecallContentEnabled = @"WCRefineMacRecallContentEnabled";
static NSString *const kWCRDefaultsKeyOriginalIDEnabled = @"WCRefineMacOriginalIDEnabled";
static NSString *const kWCRDefaultsKeyFloatingIDEnabled = @"WCRefineMacFloatingIDEnabled";
static NSString *const kWCRDefaultsKeyVoiceForwardEnabled = @"WCRefineMacVoiceForwardEnabled";
static NSString *const kWCRDefaultsKeyMessageRepeatEnabled = @"WCRefineMacMessageRepeatEnabled";
static NSString *const kWCRDefaultsKeyMessageDecryptEnabled = @"WCRefineMacMessageDecryptEnabled";
static NSString *const kWCRDefaultsKeyEmoticonSaveEnabled = @"WCRefineMacEmoticonSaveEnabled";
static NSString *const kWCRDefaultsKeyImageToEmoticonEnabled = @"WCRefineMacImageToEmoticonEnabled";
static NSString *const kWCRDefaultsKeyMenuIconFillEnabled = @"WCRefineMacMenuIconFillEnabled";
static NSString *const kWCRDefaultsKeyMultiSelectLimitEnabled = @"WCRefineMacMultiSelectLimitEnabled";
static NSString *const kWCRDefaultsKeyForwardLimitEnabled = @"WCRefineMacForwardLimitEnabled";
static NSString *const kWCRDefaultsKeyAutoMergeEnabled = @"WCRefineMacAutoMergeEnabled";
static NSString *const kWCRDefaultsKeyIDSearchEnabled = @"WCRefineMacIDSearchEnabled";
static NSString *const kWCRDefaultsKeyMessageNoFoldEnabled = @"WCRefineMacMessageNoFoldEnabled";
static NSString *const kWCRDefaultsKeyCommentRepeatEnabled = @"WCRefineMacCommentRepeatEnabled";
static NSString *const kWCRDefaultsKeyAvatarRoundEnabled = @"WCRefineMacAvatarRoundEnabled";
static NSString *const kWCRDefaultsKeyGroupLeaveEnabled = @"WCRefineMacGroupLeaveEnabled";
static NSString *const kWCRDefaultsKeyScreenCaptureBypassEnabled = @"WCRefineMacScreenCaptureBypassEnabled";
static NSString *const kWCRDefaultsKeyAutoUpdateDisabled = @"WCRefineMacAutoUpdateDisabled";

/// 菜单里展示的插件版本号；构建时从 Resources/Info.plist 自动注入。
#ifndef WCR_PLUGIN_VERSION
#define WCR_PLUGIN_VERSION "2.0.2"
#endif
static NSString *const kWCRPluginVersion = @WCR_PLUGIN_VERSION;

/// Menu items with a tag >= this value are rebuilt every time the submenu
/// opens (original-ID rows and the option-key diagnostics entry).
static const NSInteger kWCRDynamicItemTag = 2422600;

static os_log_t WCRLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.wcrefine.mac", "plugin");
    });
    return log;
}

@class WCRMenuController;
static WCRMenuController *gMenuController = nil;
static void WCRRefreshMenu(void);

static void WCRMigrateReceiptPreferences(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *key in @[@"WCRefineMacAutoRedPacketPrivate", @"WCRefineMacAutoRedPacketGroup"]) {
        if ([defaults objectForKey:key]) [defaults removeObjectForKey:key];
    }
    for (NSString *key in @[kWCRRedPacketPrivateKey, kWCRRedPacketGroupKey,
                            kWCRTransferPrivateAccountKey, kWCRTransferGroupAccountKey]) {
        if ([defaults objectForKey:key] && [defaults dataForKey:key].length != 32) {
            [defaults removeObjectForKey:key];
        }
    }
    // 旧版共用的自动回复文本迁移到红包/转账两个独立键。
    NSString *legacyReplyKey = @"WCRefineMacAutoReceiveReplyText";
    NSString *legacyReply = [defaults stringForKey:legacyReplyKey];
    if (legacyReply.length) {
        if ([defaults objectForKey:kWCRAutoReceivePacketReplyKey] == nil) {
            [defaults setObject:legacyReply forKey:kWCRAutoReceivePacketReplyKey];
        }
        if ([defaults objectForKey:kWCRAutoReceiveTransferReplyKey] == nil) {
            [defaults setObject:legacyReply forKey:kWCRAutoReceiveTransferReplyKey];
        }
        [defaults removeObjectForKey:legacyReplyKey];
    }
    // 手动绑定账号已移除，清掉遗留值。
    if ([defaults objectForKey:@"WCRefineMacAutoReceiveManualAccount"]) {
        [defaults removeObjectForKey:@"WCRefineMacAutoReceiveManualAccount"];
    }
    if ([defaults objectForKey:kWCRTransferAccountKey] == nil) return;
    NSData *legacy = [defaults dataForKey:kWCRTransferAccountKey];
    if (legacy.length == 32) {
        if ([defaults objectForKey:kWCRTransferPrivateAccountKey] == nil) {
            [defaults setObject:legacy forKey:kWCRTransferPrivateAccountKey];
        }
        if ([defaults objectForKey:kWCRTransferGroupAccountKey] == nil) {
            [defaults setObject:legacy forKey:kWCRTransferGroupAccountKey];
        }
    }
    [defaults removeObjectForKey:kWCRTransferAccountKey];
}

/// 消息捕获点观察者分发：捕获模块只留一个观察者槽位，原始 ID 记录、
/// 退群监控和撤回通知都在这里转发。必须同步返回，不能把对象留到别的线程。
static void WCRMessageCaptureDispatch(const void *object) {
    WCROriginalIDObserveObject(object);
    WCRGroupLeaveOnMessage(object);
    WCRRecallNotifyObserveWrap(object);
}

static NSString *WCRRecallNotifyTargetLabel(void) {
    NSString *target = WCRRecallNotifyTargetSession();
    if (target.length == 0) return @"给自己";
    NSString *name = WCRContactNameDisplay(target);
    if (name.length == 0) name = target;
    return ([target hasSuffix:@"@chatroom"] || [target hasSuffix:@"@im.chatroom"])
        ? [NSString stringWithFormat:@"群 · %@", name]
        : [NSString stringWithFormat:@"联系人 · %@", name];
}

@interface WCRMenuController : NSObject <NSMenuDelegate>
@property(nonatomic, strong) NSMenuItem *toggleItem;
@property(nonatomic, strong) NSMenuItem *tipItem;
@property(nonatomic, strong) NSMenuItem *contentItem;
@property(nonatomic, strong) NSMenuItem *templateItem;
@property(nonatomic, strong) NSMenuItem *recallNotifyItem;
@property(nonatomic, strong) NSMenuItem *recallNotifySelfItem;
@property(nonatomic, strong) NSMenuItem *recallNotifyTargetItem;
@property(nonatomic, strong) NSMenu *recallNotifyTargetMenu;
@property(nonatomic, strong) NSMenuItem *recallNotifySessionItem;
@property(nonatomic, strong) NSMenuItem *recallNotifyForwardItem;
@property(nonatomic, strong) NSMenuItem *recallNotifyTemplateItem;
@property(nonatomic, strong) NSMenuItem *recallNotifyContactsItem;
@property(nonatomic, strong) NSMenuItem *recallNotifyContactsPickerItem;
@property(nonatomic, strong) NSMenuItem *voiceForwardItem;
@property(nonatomic, strong) NSMenu *voiceAutoTextMenu;
@property(nonatomic, strong) NSMenuItem *voiceAutoTextParentItem;
@property(nonatomic, strong) NSMenuItem *voiceAutoTextPrivateItem;
@property(nonatomic, strong) NSMenuItem *voiceAutoTextGroupItem;
@property(nonatomic, strong) NSMenuItem *voiceAutoTextIgnoreSelfItem;
@property(nonatomic, strong) NSMenuItem *messageRepeatItem;
@property(nonatomic, strong) NSMenu *emoticonMenu;
@property(nonatomic, strong) NSMenuItem *emoticonParentItem;
@property(nonatomic, strong) NSMenuItem *emoticonSaveItem;
@property(nonatomic, strong) NSMenuItem *imageToEmoticonItem;
@property(nonatomic, strong) NSMenuItem *menuIconFillItem;
@property(nonatomic, strong) NSMenuItem *messageDecryptParentItem;
@property(nonatomic, strong) NSMenuItem *messageDecryptItem;
@property(nonatomic, strong) NSMenuItem *messageDecryptFileItem;
@property(nonatomic, strong) NSMenuItem *messageDecryptClipboardItem;
@property(nonatomic, strong) NSMenuItem *multiSelectLimitItem;
@property(nonatomic, strong) NSMenuItem *forwardLimitItem;
@property(nonatomic, strong) NSMenuItem *autoMergeItem;
@property(nonatomic, strong) NSMenuItem *idSearchItem;
@property(nonatomic, strong) NSMenuItem *messageFoldItem;
@property(nonatomic, strong) NSMenuItem *commentRepeatItem;
@property(nonatomic, strong) NSMenuItem *redPacketParentItem;
@property(nonatomic, strong) NSMenuItem *redPacketPrivateItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupFilterParentItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupFilterAllItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupFilterAllowItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupFilterDenyItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupFilterPickerItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupFilterCurrentItem;
@property(nonatomic, strong) NSMenuItem *redPacketGroupFilterClearItem;
@property(nonatomic, strong) NSMenuItem *transferParentItem;
@property(nonatomic, strong) NSMenuItem *transferPrivateItem;
@property(nonatomic, strong) NSMenuItem *transferGroupItem;
@property(nonatomic, strong) NSMenuItem *transferGroupFilterParentItem;
@property(nonatomic, strong) NSMenuItem *transferGroupFilterAllItem;
@property(nonatomic, strong) NSMenuItem *transferGroupFilterAllowItem;
@property(nonatomic, strong) NSMenuItem *transferGroupFilterDenyItem;
@property(nonatomic, strong) NSMenuItem *transferGroupFilterPickerItem;
@property(nonatomic, strong) NSMenuItem *transferGroupFilterCurrentItem;
@property(nonatomic, strong) NSMenuItem *transferGroupFilterClearItem;
@property(nonatomic, strong) NSMenuItem *autoReceivePacketDelayItem;
@property(nonatomic, strong) NSMenuItem *autoReceiveTransferDelayItem;
@property(nonatomic, strong) NSMenuItem *autoReceivePacketReplyItem;
@property(nonatomic, strong) NSMenuItem *autoReceiveTransferReplyItem;
@property(nonatomic, strong) NSMenu *automationMenu;
@property(nonatomic, strong) NSMenuItem *automationParentItem;
@property(nonatomic, strong) NSMenuItem *messageBlockItem;
@property(nonatomic, strong) NSMenuItem *messageBlockParentItem;
@property(nonatomic, strong) NSMenuItem *messageBlockPickerItem;
@property(nonatomic, strong) NSMenuItem *messageBlockCurrentItem;
@property(nonatomic, strong) NSMenu *messageBlockManageMenu;
@property(nonatomic, strong) NSMenuItem *messageBlockTypeParentItem;
@property(nonatomic, strong) NSMenuItem *messageBlockAllTypesItem;
@property(nonatomic, strong) NSArray<NSMenuItem *> *messageBlockTypeItems;
@property(nonatomic, strong) NSMenuItem *messageBlockShowTipItem;
@property(nonatomic, strong) NSMenu *privateFriendMenu;
@property(nonatomic, strong) NSMenuItem *privateFriendItem;
@property(nonatomic, strong) NSMenuItem *privateFriendEnableItem;
@property(nonatomic, strong) NSMenuItem *privateFriendLockItem;
@property(nonatomic, strong) NSMenuItem *privateFriendManagerItem;
@property(nonatomic, strong) NSMenuItem *privateFriendImportFileItem;
@property(nonatomic, strong) NSMenuItem *privateFriendImportTextItem;
@property(nonatomic, strong) NSMenuItem *privateFriendExportItem;
@property(nonatomic, strong) NSMenuItem *privateFriendPasswordItem;
@property(nonatomic, strong) NSMenuItem *privateFriendDisablePasswordItem;
@property(nonatomic, strong) NSMenuItem *privateFriendStatusItem;
@property(nonatomic, assign) BOOL privateFriendStealthRevealed;
@property(nonatomic, strong) NSMenuItem *avatarToggleItem;
@property(nonatomic, strong) NSMenu *avatarSubmenu;
@property(nonatomic, strong) NSMenuItem *avatarParentItem;
@property(nonatomic, strong) NSMenuItem *antiRevokeParentItem;
@property(nonatomic, strong) NSMenu *groupLeaveMenu;
@property(nonatomic, strong) NSMenuItem *groupLeaveParentItem;
@property(nonatomic, strong) NSMenuItem *groupLeaveItem;
@property(nonatomic, strong) NSMenuItem *groupLeaveTemplateItem;
@property(nonatomic, strong) NSMenuItem *groupLeaveNotifySessionItem;
@property(nonatomic, strong) NSMenuItem *groupLeaveNotifySelfItem;
@property(nonatomic, strong) NSMenuItem *screenCaptureItem;
@property(nonatomic, strong) NSMenuItem *autoUpdateItem;
@property(nonatomic, strong) NSMenuItem *otherAppsParentItem;
@property(nonatomic, strong) NSArray<NSMenuItem *> *otherAppItems;
@property(nonatomic, strong) NSMenuItem *multiOpenItem;
@property(nonatomic, strong) NSMenu *multiOpenMenu;
@property(nonatomic, strong) NSMenuItem *originalIDToggleItem;
@property(nonatomic, strong) NSMenuItem *originalIDParentItem;
@property(nonatomic, strong) NSMenuItem *petSizeItem;
@property(nonatomic, strong) NSSlider *petSizeSlider;
@property(nonatomic, strong) NSMenuItem *petHueItem;
@property(nonatomic, strong) NSSlider *petHueSlider;
@property(nonatomic, strong) NSBox *petHueSwatch;
@property(nonatomic, strong) NSMenuItem *versionItem;
@property(nonatomic, copy) NSString *versionTitlePrefix;
@property(nonatomic, strong) NSMenuItem *topMenuItem;
/// 记录最近一次活跃的窗口：菜单打开时 NSApp.mainWindow 可能为空，
/// 而用户关心的恰恰是“刚才在看的那个窗口”（比如资料页）。
@property(nonatomic, weak) NSWindow *lastActiveWindow;
- (BOOL)attachMenuToMainMenu:(NSMenu *)mainMenu;
- (BOOL)moveTopItemToEndOfMainMenu:(NSMenu *)mainMenu;
- (void)restoreSystemMenusForMainMenu:(NSMenu *)mainMenu;
- (void)ensureMenu;
- (BOOL)antiRevokeEnabled;
- (BOOL)applyConfiguredMode:(NSError **)error;
/// 圆角头像跟随偏好安装。失败不清偏好：启动时 wechat.dylib 可能还没映射。
- (BOOL)syncAvatarRound:(NSError **)error;
/// 语音转发跟随偏好安装菜单入口。关闭时卸掉。
/// wechat.dylib 还没映射时保留偏好，启动重试再装。
- (BOOL)syncVoiceForward:(NSError **)error;
/// 私聊或群聊语音自动转文字开着就安装语音视图构造钩子。两个都关才卸掉。
/// 「忽略自己发的语音」只读偏好，不单独装钩子。
- (BOOL)syncVoiceAutoText:(NSError **)error;
/// 消息复读跟随偏好安装长按菜单 Hook。关闭时卸掉，菜单立即恢复原生。
- (BOOL)syncMessageRepeat:(NSError **)error;
- (BOOL)syncEmoticonSave:(NSError **)error;
- (BOOL)syncImageToEmoticon:(NSError **)error;
- (BOOL)syncMenuIconFill:(NSError **)error;
- (BOOL)syncMessageDecrypt:(NSError **)error;
/// 多选突破跟随偏好改写条数上限和转发校验。关闭时恢复原来的 100 条。
- (BOOL)syncMultiSelectLimit:(NSError **)error;
/// 转发突破上限跟随偏好改写转发弹窗会话多选上限。关闭时恢复原来的 9 个聊天。
- (BOOL)syncForwardLimit:(NSError **)error;
/// 自动勾选合并跟随偏好把多图合并从 3 张改成 2 张，并默认勾选。关闭时写回原指令。
- (BOOL)syncAutoMerge:(NSError **)error;
- (BOOL)autoMergeEnabled;
- (void)setAutoMergeEnabled:(BOOL)enabled;
- (BOOL)currentProfileSupportsAutoMerge;
- (void)toggleAutoMerge:(NSMenuItem *)sender;
- (BOOL)syncIDSearch:(NSError **)error;
/// 禁用消息折叠跟随偏好改掉长消息截断。关闭时恢复「…更多」。
- (BOOL)syncMessageFold:(NSError **)error;
/// 朋友圈评论复读跟随偏好安装评论菜单 Hook。关闭时卸掉。
- (BOOL)syncCommentRepeat:(NSError **)error;
/// 消息屏蔽跟随偏好安装新消息过滤 Hook。关闭时恢复微信原生行为。
- (BOOL)syncMessageBlock:(NSError **)error;
- (BOOL)syncPrivateFriend:(NSError **)error;
- (BOOL)currentProfileSupportsMessageBlock;
- (BOOL)currentProfileSupportsOriginalID;
- (BOOL)currentProfileSupportsPrivateFriend;
@end

/// 自定义菜单行。原生 NSMenuItem 在动作执行后会结束整个菜单跟踪；勾选项改用
/// 可交互的 view，点击时直接转发菜单项动作，菜单会继续展开。
/// 同一套行也给带子菜单、点了就关菜单的项用。标题一律从同一左边距起画。
/// 同一个菜单里的开关对号对齐到最长开关标题的右侧，短标题的对号不会靠左。
/// 版本号、纯子菜单这类没有对号的行不参与这道宽度，否则会把对号顶到菜单右边。
/// 子菜单箭头留在最右，有勾没勾都不会把标题挤歪。
static const CGFloat kWCRMenuRowHeight = 28;
static const CGFloat kWCRMenuRowMinWidth = 248;
static const CGFloat kWCRMenuTitleMinX = 14;
static const CGFloat kWCRMenuContentY = 5;
static const CGFloat kWCRMenuContentHeight = 18;
static const CGFloat kWCRMenuCheckWidth = 16;
static const CGFloat kWCRMenuCheckGap = 4;
static const CGFloat kWCRMenuChevronPad = 22;
static const CGFloat kWCRMenuTrailingPad = 10;

static NSImage *WCRBlankMenuStateImage(void) {
    static NSImage *image;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        image = [[NSImage alloc] initWithSize:NSMakeSize(1, 1)];
    });
    return image;
}

/// 关掉原生勾选列。否则 AppKit 仍会给带 state 的项预留左侧空白，
/// 自定义行的标题就会和没勾的项错开。
static void WCRHideNativeMenuStateColumn(NSMenuItem *item) {
    if (!item) return;
    NSImage *blank = WCRBlankMenuStateImage();
    item.onStateImage = blank;
    item.offStateImage = blank;
    item.mixedStateImage = blank;
}

/// macOS 14 起菜单默认把带 state 的项收成选择组。点一下之后系统会把
/// item.state 写回打开前的值，自定义行若跟着 state 画，对号就像没点到。
/// SelectAny 让每一行各自勾选，不再互相覆盖。
static void WCRUseIndependentMenuChecks(NSMenu *menu) {
    if (!menu) return;
    if (@available(macOS 14.0, *)) {
#if __MAC_OS_X_VERSION_MAX_ALLOWED >= 140000
        if (menu.selectionMode != NSMenuSelectionModeSelectAny) {
            menu.selectionMode = NSMenuSelectionModeSelectAny;
        }
#else
        constexpr NSInteger kWCRMenuSelectionModeSelectAny = 2;
        SEL setter = NSSelectorFromString(@"setSelectionMode:");
        if ([menu respondsToSelector:setter]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(menu, setter, kWCRMenuSelectionModeSelectAny);
        }
#endif
    }
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu && item.submenu != menu) {
            WCRUseIndependentMenuChecks(item.submenu);
        }
    }
}

/// 行尾只留给子菜单箭头。对号不占最右一列。
static CGFloat WCRMenuRowTrailingPad(NSMenuItem *item) {
    CGFloat trailing = kWCRMenuTrailingPad;
    if (item.submenu) trailing += kWCRMenuChevronPad;
    return trailing;
}

static CGFloat WCRMenuRowAfterTitlePad(void) {
    return kWCRMenuCheckGap + kWCRMenuCheckWidth;
}

static CGFloat WCRMenuTitleColumnWidth(NSMenu *menu);

@interface WCRPersistentMenuItemRow : NSView
@property(nonatomic, weak) NSMenuItem *item;
@property(nonatomic, strong) NSTrackingArea *trackingArea;
@property(nonatomic, assign) BOOL hovered;
@property(nonatomic, assign) BOOL interceptsClicks;
@property(nonatomic, assign) BOOL dismissesMenu;
@property(nonatomic, assign) BOOL checked;
- (void)reflectItemState;
- (void)applyTitleColumn:(CGFloat)column;
- (instancetype)initWithMenuItem:(NSMenuItem *)item;
- (instancetype)initWithMenuItem:(NSMenuItem *)item interceptsClicks:(BOOL)interceptsClicks;
- (instancetype)initWithMenuItem:(NSMenuItem *)item
                interceptsClicks:(BOOL)interceptsClicks
                   dismissesMenu:(BOOL)dismissesMenu;
- (void)performMenuItemAction;
- (void)performActionForItem:(NSMenuItem *)item;
- (NSMenuItem *)mirroredToggleItem;
- (BOOL)eventHitsChevron:(NSEvent *)event;
- (void)openSubmenu;
@end

/// 会画出对号的行。版本说明和只负责展开的子菜单不算，它们的标题往往更长。
static BOOL WCRMenuRowAlignsCheck(WCRPersistentMenuItemRow *row) {
    if (!row || !row.interceptsClicks || row.dismissesMenu) return NO;
    NSMenuItem *item = row.item;
    if (!item || item.title.length == 0) return NO;
    if (item.submenu) return [row mirroredToggleItem] != nil;
    return YES;
}

/// 这一层菜单里最长的开关标题。对号都画在这道宽度的右侧，上下才是一条直线。
static CGFloat WCRMenuTitleColumnWidth(NSMenu *menu) {
    if (!menu) return 0;
    NSFont *font = [NSFont menuFontOfSize:0];
    NSDictionary *attributes = @{NSFontAttributeName : font};
    CGFloat column = 0;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.isHidden) continue;
        if (item.isSeparatorItem || item.title.length == 0) continue;
        if (![item.view isKindOfClass:[WCRPersistentMenuItemRow class]]) continue;
        if (!WCRMenuRowAlignsCheck((WCRPersistentMenuItemRow *)item.view)) continue;
        CGFloat width = ceil([item.title sizeWithAttributes:attributes].width);
        if (width > column) column = width;
    }
    return column;
}

static void WCRAlignMenuCheckColumn(NSMenu *menu) {
    CGFloat column = WCRMenuTitleColumnWidth(menu);
    for (NSMenuItem *item in menu.itemArray) {
        if (item.isHidden) continue;
        if (![item.view isKindOfClass:[WCRPersistentMenuItemRow class]]) continue;
        [(WCRPersistentMenuItemRow *)item.view applyTitleColumn:column];
    }
}

@implementation WCRPersistentMenuItemRow

- (instancetype)initWithMenuItem:(NSMenuItem *)item {
    return [self initWithMenuItem:item interceptsClicks:YES dismissesMenu:NO];
}

- (instancetype)initWithMenuItem:(NSMenuItem *)item interceptsClicks:(BOOL)interceptsClicks {
    return [self initWithMenuItem:item interceptsClicks:interceptsClicks dismissesMenu:NO];
}

- (instancetype)initWithMenuItem:(NSMenuItem *)item
                interceptsClicks:(BOOL)interceptsClicks
                   dismissesMenu:(BOOL)dismissesMenu {
    WCRHideNativeMenuStateColumn(item);
    NSFont *font = [NSFont menuFontOfSize:0];
    CGFloat titleWidth = ceil([item.title sizeWithAttributes:@{NSFontAttributeName : font}].width);
    CGFloat trailing = WCRMenuRowTrailingPad(item);
    CGFloat width = MAX(kWCRMenuRowMinWidth,
                        kWCRMenuTitleMinX + titleWidth + WCRMenuRowAfterTitlePad() + trailing);
    self = [super initWithFrame:NSMakeRect(0, 0, width, kWCRMenuRowHeight)];
    if (!self) return nil;
    _item = item;
    _interceptsClicks = interceptsClicks;
    _dismissesMenu = dismissesMenu;
    // 对号不跟 item.state 走。macOS 14 之后菜单会把勾选态收成选择组，
    // 自定义 view 自己改完 state，跟踪结束又写回开，看起来就像点了没反应。
    _checked = item.state == NSControlStateValueOn;
    self.autoresizingMask = NSViewWidthSizable;
    return self;
}

- (void)reflectItemState {
    self.checked = self.item.state == NSControlStateValueOn;
    [self setNeedsDisplay:YES];
}

- (void)applyTitleColumn:(CGFloat)column {
    NSMenuItem *item = self.item;
    if (!item) return;
    NSFont *font = [NSFont menuFontOfSize:0];
    CGFloat titleWidth = ceil([item.title sizeWithAttributes:@{NSFontAttributeName : font}].width);
    CGFloat used = MAX(column, titleWidth);
    CGFloat width = MAX(kWCRMenuRowMinWidth,
                        kWCRMenuTitleMinX + used + WCRMenuRowAfterTitlePad() +
                            WCRMenuRowTrailingPad(item));
    if (fabs(NSWidth(self.frame) - width) > 0.5) {
        [self setFrameSize:NSMakeSize(width, kWCRMenuRowHeight)];
    }
}

- (void)updateTrackingAreas {
    [super updateTrackingAreas];
    if (self.trackingArea) {
        [self removeTrackingArea:self.trackingArea];
        self.trackingArea = nil;
    }
    self.trackingArea = [[NSTrackingArea alloc]
        initWithRect:NSZeroRect
             options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways |
                     NSTrackingInVisibleRect
               owner:self
            userInfo:nil];
    [self addTrackingArea:self.trackingArea];
}

- (NSView *)hitTest:(NSPoint)point {
    if (!self.interceptsClicks) return nil;
    return [super hitTest:point];
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event {
    (void)event;
    return YES;
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow {
    [super viewWillMoveToWindow:newWindow];
    if (!newWindow && self.hovered) {
        self.hovered = NO;
    }
}

- (void)mouseEntered:(NSEvent *)event {
    (void)event;
    NSMenu *menu = self.item.menu;
    if (menu) {
        for (NSMenuItem *sibling in menu.itemArray) {
            if (sibling == self.item) continue;
            if ([sibling.view isKindOfClass:[WCRPersistentMenuItemRow class]]) {
                WCRPersistentMenuItemRow *other = (WCRPersistentMenuItemRow *)sibling.view;
                if (other.hovered || sibling.isHighlighted) {
                    other.hovered = NO;
                    [other setNeedsDisplay:YES];
                }
            }
        }
    }
    self.hovered = YES;
    [self setNeedsDisplay:YES];
}

- (void)mouseExited:(NSEvent *)event {
    (void)event;
    self.hovered = NO;
    [self setNeedsDisplay:YES];
}

- (NSMenuItem *)mirroredToggleItem {
    NSMenuItem *item = self.item;
    // 父行和子菜单里的同名开关不要共用 action。macOS 14 会把相同
    // target/action 收成一组，点一次变成互斥选择，勾着就关不掉。
    // setSubmenu: 会把父行 action 写成 submenuAction:。那只是标记，不是开关动作。
    if (!item.submenu || (item.action && item.action != @selector(submenuAction:))) return nil;
    for (NSMenuItem *child in item.submenu.itemArray) {
        if (!child.action || child.submenu || child.action == @selector(submenuAction:)) continue;
        if ([child.title isEqualToString:item.title]) return child;
    }
    return nil;
}

- (BOOL)eventHitsChevron:(NSEvent *)event {
    NSMenuItem *item = self.item;
    if (!item.submenu || !event) return NO;
    NSPoint point = [self convertPoint:event.locationInWindow fromView:nil];
    if (!NSMouseInRect(point, self.bounds, self.isFlipped)) return NO;
    return point.x >= NSWidth(self.bounds) - (kWCRMenuChevronPad + 6);
}

- (void)openSubmenu {
    NSMenuItem *item = self.item;
    NSMenu *submenu = item.submenu;
    NSMenu *menu = item.menu;
    if (!submenu || !menu) return;
    // 不要发 submenuAction:。它只是 setSubmenu: 写下的标记，NSMenu 没有这个实现。
    // 直接调用会 doesNotRecognizeSelector，微信把未捕获异常收成 abort。
    Ivar extraIvar = class_getInstanceVariable([NSMenu class], "_extra");
    id extra = extraIvar ? object_getIvar(menu, extraIvar) : nil;
    Ivar implIvar = extra ? class_getInstanceVariable(object_getClass(extra), "_impl") : nil;
    id impl = (extra && implIvar) ? object_getIvar(extra, implIvar) : nil;
    NSView *viewer = self;
    while (viewer && ![viewer respondsToSelector:@selector(menuItem)]) viewer = viewer.superview;
    SEL openSel = NSSelectorFromString(@"_highlightMenuItemView:shouldOpenSubmenu:");
    if (impl && viewer && [impl respondsToSelector:openSel]) {
        @try {
            ((void (*)(id, SEL, id, BOOL))objc_msgSend)(impl, openSel, viewer, YES);
            return;
        } @catch (NSException *exception) {
            os_log_error(WCRLog(), "open submenu failed: %{public}@", exception);
        }
    }
    NSPoint edge = [self convertPoint:NSMakePoint(NSMaxX(self.bounds), NSMaxY(self.bounds))
                              toView:nil];
    NSPoint screen = self.window ? [self.window convertPointToScreen:edge] : [NSEvent mouseLocation];
    NSMenu *root = menu;
    while (root.supermenu) root = root.supermenu;
    [root cancelTracking];
    dispatch_async(dispatch_get_main_queue(), ^{
        [submenu popUpMenuPositioningItem:nil atLocation:screen inView:nil];
    });
}

- (void)mouseDown:(NSEvent *)event {
    NSMenuItem *item = self.item;
    if (item && !item.enabled) return;
    // 带勾的父行：点标题或对号就切换；点右侧箭头才展开格式和通知。
    // 自定义 view 会挡住系统的子菜单展开，所以箭头要自己打开。
    NSMenuItem *mirrored = [self mirroredToggleItem];
    if (item.submenu && (mirrored == nil || [self eventHitsChevron:event])) {
        [self openSubmenu];
        return;
    }
    if (mirrored) {
        [self performActionForItem:mirrored];
        [self setNeedsDisplay:YES];
        [self displayIfNeeded];
        return;
    }
    if (!self.interceptsClicks) {
        [super mouseDown:event];
        return;
    }
    [self performMenuItemAction];
    [self setNeedsDisplay:YES];
    [self displayIfNeeded];
}

- (void)performMenuItemAction {
    [self performActionForItem:self.item];
}

- (void)performActionForItem:(NSMenuItem *)item {
    if (!item.enabled || !item.action || item.action == @selector(submenuAction:)) return;
    id target = item.target ?: [NSApp targetForAction:item.action to:nil from:item];
    SEL action = item.action;
    if (![target respondsToSelector:action]) return;
    IMP implementation = [target methodForSelector:action];
    if (!implementation) return;
    void (^invoke)(void) = ^{
        ((void (*)(id, SEL, NSMenuItem *))implementation)(target, action, item);
    };
    if (self.dismissesMenu) {
        // 弹窗必须等菜单跟踪结束，否则 NSAlert / NSWindow 会贴在菜单后面或根本不出现。
        NSMenu *root = item.menu;
        if (root) {
            while (root.supermenu) root = root.supermenu;
            [root cancelTracking];
        }
        dispatch_async(dispatch_get_main_queue(), invoke);
        return;
    }
    // NSApp sendAction 会被 NSMenu 观察到并结束跟踪，开关项直接调用以保持菜单打开。
    invoke();
    // 菜单跟踪期间仅 setNeedsDisplay 不一定立即刷新；显式通知菜单并强制当前行重绘。
    if (item.menu) [item.menu itemChanged:item];
    [self setNeedsDisplay:YES];
    [self displayIfNeeded];
}

- (BOOL)isAccessibilityElement {
    return YES;
}

- (NSString *)accessibilityRole {
    // 纯开关才报成复选框。带子菜单的父行仍是菜单项（行身切换，箭头展开）。
    if (self.interceptsClicks && !self.dismissesMenu && !self.item.submenu) {
        return NSAccessibilityCheckBoxRole;
    }
    return NSAccessibilityMenuItemRole;
}

- (NSString *)accessibilityLabel {
    return self.item.title;
}

- (id)accessibilityValue {
    return @(self.checked);
}

- (BOOL)accessibilityPerformPress {
    NSMenuItem *item = self.item;
    if (!item.enabled) return NO;
    NSMenuItem *mirrored = [self mirroredToggleItem];
    if (mirrored) {
        [self performActionForItem:mirrored];
        [self setNeedsDisplay:YES];
        return YES;
    }
    if (item.submenu) {
        [self openSubmenu];
        return YES;
    }
    if (!item.action || item.action == @selector(submenuAction:)) return NO;
    [self performMenuItemAction];
    [self setNeedsDisplay:YES];
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    NSMenuItem *item = self.item;
    if (!item) return;

    BOOL anySiblingHovered = NO;
    if (!self.hovered && item.isHighlighted && item.menu) {
        for (NSMenuItem *sibling in item.menu.itemArray) {
            if (sibling != item &&
                [sibling.view isKindOfClass:[WCRPersistentMenuItemRow class]] &&
                ((WCRPersistentMenuItemRow *)sibling.view).hovered) {
                anySiblingHovered = YES;
                break;
            }
        }
    }
    BOOL active = item.enabled && (self.hovered || (item.isHighlighted && !anySiblingHovered));
    if (active) {
        [[NSColor selectedContentBackgroundColor] setFill];
        NSBezierPath *highlight = [NSBezierPath
            bezierPathWithRoundedRect:NSInsetRect(self.bounds, 3, 2)
                              xRadius:5
                              yRadius:5];
        [highlight fill];
    }

    NSColor *textColor = item.enabled
        ? (active ? [NSColor selectedMenuItemTextColor] : [NSColor labelColor])
        : [NSColor disabledControlTextColor];
    NSMutableParagraphStyle *paragraph = [[NSMutableParagraphStyle alloc] init];
    paragraph.alignment = NSTextAlignmentLeft;
    paragraph.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary<NSAttributedStringKey, id> *attributes = @{
        NSFontAttributeName : [NSFont menuFontOfSize:0],
        NSForegroundColorAttributeName : textColor,
        NSParagraphStyleAttributeName : paragraph,
    };

    CGFloat titleWidth = ceil([item.title sizeWithAttributes:attributes].width);
    CGFloat column = WCRMenuTitleColumnWidth(item.menu);
    if (column < titleWidth) column = titleWidth;
    CGFloat checkX = kWCRMenuTitleMinX + column + kWCRMenuCheckGap;
    CGFloat checkLimit = NSWidth(self.bounds) - WCRMenuRowTrailingPad(item) - kWCRMenuCheckWidth;
    if (checkX > checkLimit) checkX = kWCRMenuTitleMinX + titleWidth + kWCRMenuCheckGap;
    CGFloat titleMaxWidth = MAX(0, checkX - kWCRMenuTitleMinX - kWCRMenuCheckGap);
    CGFloat titleDrawWidth = MIN(titleWidth, titleMaxWidth);
    [item.title drawInRect:NSMakeRect(kWCRMenuTitleMinX, kWCRMenuContentY,
                                      titleDrawWidth,
                                      kWCRMenuContentHeight)
            withAttributes:attributes];
    if (self.checked) {
        NSMutableParagraphStyle *checkParagraph = [[NSMutableParagraphStyle alloc] init];
        checkParagraph.alignment = NSTextAlignmentCenter;
        NSDictionary<NSAttributedStringKey, id> *checkAttributes = @{
            NSFontAttributeName : [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold],
            NSForegroundColorAttributeName : textColor,
            NSParagraphStyleAttributeName : checkParagraph,
        };
        [@"✓" drawInRect:NSMakeRect(checkX, kWCRMenuContentY,
                                    kWCRMenuCheckWidth, kWCRMenuContentHeight)
          withAttributes:checkAttributes];
    }
    if (item.submenu) {
        NSBezierPath *chevron = [NSBezierPath bezierPath];
        CGFloat x = NSWidth(self.bounds) - 16;
        CGFloat midY = NSMidY(self.bounds);
        [chevron moveToPoint:NSMakePoint(x - 4.5, midY + 5)];
        [chevron lineToPoint:NSMakePoint(x, midY)];
        [chevron lineToPoint:NSMakePoint(x - 4.5, midY - 5)];
        chevron.lineWidth = 1.4;
        chevron.lineCapStyle = NSLineCapStyleRound;
        chevron.lineJoinStyle = NSLineJoinStyleRound;
        [textColor setStroke];
        [chevron stroke];
    }
}

@end

/// 下一次开关看这一行自己画出来的勾，不看 item.state。
/// 菜单跟踪结束后系统可能把 state 拨回去，再拿它决定开或关，点了就没反应。
static BOOL WCRMenuItemChecked(NSMenuItem *item) {
    if ([item.view isKindOfClass:[WCRPersistentMenuItemRow class]]) {
        return ((WCRPersistentMenuItemRow *)item.view).checked;
    }
    return item.state == NSControlStateValueOn;
}

@implementation WCRMenuController

- (BOOL)antiRevokeEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyAntiRevokeEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)recallTipEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyRecallTipEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)recallContentEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyRecallContentEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)originalIDEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyOriginalIDEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)voiceForwardEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyVoiceForwardEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)voiceAutoTextEnabledForKey:(NSString *)key {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)voiceAutoTextPrivateEnabled {
    return [self voiceAutoTextEnabledForKey:kWCRVoiceAutoTextPrivateEnabledKey];
}

- (BOOL)voiceAutoTextGroupEnabled {
    return [self voiceAutoTextEnabledForKey:kWCRVoiceAutoTextGroupEnabledKey];
}

- (BOOL)voiceAutoTextIgnoreSelfEnabled {
    return [self voiceAutoTextEnabledForKey:kWCRVoiceAutoTextIgnoreSelfEnabledKey];
}

- (BOOL)messageRepeatEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyMessageRepeatEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)emoticonSaveEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyEmoticonSaveEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)imageToEmoticonEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyImageToEmoticonEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)menuIconFillEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyMenuIconFillEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)messageDecryptEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyMessageDecryptEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)multiSelectLimitEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyMultiSelectLimitEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)forwardLimitEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyForwardLimitEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)autoMergeEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyAutoMergeEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)idSearchEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyIDSearchEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)messageNoFoldEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyMessageNoFoldEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)commentRepeatEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyCommentRepeatEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)messageBlockEnabled {
    return WCRMessageBlockEnabled();
}

- (BOOL)avatarRoundEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyAvatarRoundEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)groupLeaveEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyGroupLeaveEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)screenCaptureBypassEnabled {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kWCRDefaultsKeyScreenCaptureBypassEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)autoUpdateDisabled {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kWCRDefaultsKeyAutoUpdateDisabled];
    return stored ? [stored boolValue] : YES;
}

- (void)setAntiRevokeEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyAntiRevokeEnabled];
}

- (void)setRecallTipEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyRecallTipEnabled];
}

- (void)setRecallContentEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyRecallContentEnabled];
}

- (void)setOriginalIDEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyOriginalIDEnabled];
}

- (BOOL)floatingIDEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kWCRDefaultsKeyFloatingIDEnabled];
    return stored ? [stored boolValue] : YES;
}

- (void)setFloatingIDEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyFloatingIDEnabled];
}

- (void)setVoiceForwardEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyVoiceForwardEnabled];
}

- (void)setMessageRepeatEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyMessageRepeatEnabled];
}

- (void)setEmoticonSaveEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyEmoticonSaveEnabled];
}

- (void)setImageToEmoticonEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyImageToEmoticonEnabled];
}

- (void)setMenuIconFillEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyMenuIconFillEnabled];
}

- (void)setMessageDecryptEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyMessageDecryptEnabled];
}

- (void)setMultiSelectLimitEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyMultiSelectLimitEnabled];
}

- (void)setForwardLimitEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyForwardLimitEnabled];
}

- (void)setAutoMergeEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyAutoMergeEnabled];
}

- (void)setIDSearchEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyIDSearchEnabled];
}

- (void)setMessageNoFoldEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyMessageNoFoldEnabled];
}

- (void)setCommentRepeatEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyCommentRepeatEnabled];
}

- (void)setMessageBlockEnabled:(BOOL)enabled {
    WCRMessageBlockSetEnabled(enabled);
}

- (void)setAvatarRoundEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyAvatarRoundEnabled];
}

- (void)setGroupLeaveEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kWCRDefaultsKeyGroupLeaveEnabled];
}

- (void)setScreenCaptureBypassEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
                                           forKey:kWCRDefaultsKeyScreenCaptureBypassEnabled];
}

- (void)setAutoUpdateDisabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
                                           forKey:kWCRDefaultsKeyAutoUpdateDisabled];
}

- (BOOL)currentProfileSupportsRecallTip {
    NSError *error = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&error);
    return profile && profile->revokeParserAddress != 0 &&
           profile->revokeNewMsgIdOffset != 0 && profile->revokeReplaceMsgOffset != 0;
}

- (BOOL)currentProfileSupportsVoiceForward {
    NSError *error = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&error);
    return WCRVoiceForwardSupportsProfile(profile);
}

- (BOOL)currentProfileSupportsVoiceAutoText {
    NSError *error = nil;
    return WCRVoiceAutoTextSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsMessageRepeat {
    NSError *error = nil;
    return WCRMessageRepeatSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsImageToEmoticon {
    NSError *error = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&error);
    return WCRMessageRepeatSupportsProfile(profile) &&
           WCRImageToEmoticonSupportsProfile(profile);
}

- (BOOL)currentProfileSupportsMultiSelectLimit {
    NSError *error = nil;
    return WCRMultiSelectLimitSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsForwardLimit {
    NSError *error = nil;
    return WCRForwardLimitSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsAutoMerge {
    NSError *error = nil;
    return WCRAutoMergeSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsIDSearch {
    NSError *error = nil;
    return WCRIDSearchSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsMessageFold {
    NSError *error = nil;
    return WCRMessageFoldSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsCommentRepeat {
    NSError *error = nil;
    return WCRCommentRepeatSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsMessageBlock {
    NSError *error = nil;
    return WCRMessageBlockSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsGroupLeave {
    NSError *error = nil;
    return WCRGroupLeaveMonitorSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsOriginalID {
    NSError *error = nil;
    return WCRMessageCaptureSupportsProfile(WCRCurrentProcessProfile(&error));
}

- (void)toggleSupport:(NSMenuItem *)item {
    if (WCRCodexGeneration()) WCRCodexStop();
    else if (!WCRCodexConfigure()) return;
    NSError *error = nil;
    if (![self syncMessageCapture:&error] && WCRCodexGeneration()) {
        WCRCodexStop();
        [self syncMessageCapture:nil];
        [self showFailureTitle:@"无法开启客户自动回复" error:error];
    }
    item.title = WCRCodexGeneration() ? @"停止客户自动回复" : @"客户自动回复…";
}

- (BOOL)currentProfileSupportsPrivateFriend {
    NSError *error = nil;
    return WCRPrivateFriendSupportsProfile(WCRCurrentProcessProfile(&error));
}

/// 消息收口 Hook 的统一装/卸：撤回原文捕获、原始 ID 记录与退群监控共用
/// 同一个 messageFinalizer Hook（WCRMessageCapture 独占安装，各消费方经
/// 观察者分发器取数据），任一开启就需要它，全部关闭才卸载。
- (BOOL)syncMessageCapture:(NSError **)error {
    WCRMigrateReceiptPreferences();
    BOOL groupLeaveRequested = [self groupLeaveEnabled];
    BOOL groupLeaveActive = NO;
    NSError *profileError = nil;
    NSError *leaveError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSData *privatePacketAccount = [defaults dataForKey:kWCRRedPacketPrivateKey];
    NSData *groupPacketAccount = [defaults dataForKey:kWCRRedPacketGroupKey];
    NSData *privateTransferAccount = [defaults dataForKey:kWCRTransferPrivateAccountKey];
    NSData *groupTransferAccount = [defaults dataForKey:kWCRTransferGroupAccountKey];
    BOOL transferRequested = (privateTransferAccount.length || groupTransferAccount.length) &&
                             WCRTransferReceiveSupportsProfile(profile);
    BOOL receiveRequested = (privatePacketAccount.length || groupPacketAccount.length || transferRequested) &&
                            WCRAutoReceiveSupportsProfile(profile);
    if (!receiveRequested) {
        WCRAutoReceiveDebugLog([NSString stringWithFormat:
            @"sync off profile=%p build=%s supports=%d transferSupports=%d pktPriv=%lu pktGroup=%lu trPriv=%lu trGroup=%lu installed=%d",
            profile, profile && profile->buildVersion ? profile->buildVersion : "(nil)",
            WCRAutoReceiveSupportsProfile(profile) ? 1 : 0,
            WCRTransferReceiveSupportsProfile(profile) ? 1 : 0,
            (unsigned long)privatePacketAccount.length, (unsigned long)groupPacketAccount.length,
            (unsigned long)privateTransferAccount.length, (unsigned long)groupTransferAccount.length,
            WCRMessageCaptureIsInstalled() ? 1 : 0]);
        WCRAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
    }

    if (groupLeaveRequested) {
        if (WCRGroupLeaveMonitorInstall(profile, &leaveError)) {
            groupLeaveActive = YES;
        } else {
            os_log_error(WCRLog(), "group-leave monitor install failed: %{public}@",
                         leaveError.localizedDescription ?: @"unknown");
        }
    } else {
        WCRGroupLeaveMonitorUninstall(nil);
    }
    WCRRecallNotifySetLeaveMonitorActive(groupLeaveActive);

    // 正文跟「撤回提示」开关走，不等提示钩子装上。启动后最先流过终结器的
    // 消息若只记到空正文，撤回时「撤回内容」这一行就会缺。
    BOOL tipNeedsCapture = [self antiRevokeEnabled] && [self recallTipEnabled] &&
                           profile && profile->revokeParserAddress != 0;
    // 有防撤回补丁点时，原始 ID 仍跟着防撤回开关。这一版没登记补丁点时，
    // 原始 ID 和当前会话置顶只看自己的开关，避免关掉无效的防撤回把它们一起卸掉。
    BOOL antiRevokeSite = profile && profile->patchAddress != 0;
    BOOL originalIDNeedsCapture = [self originalIDEnabled] &&
        (antiRevokeSite ? [self antiRevokeEnabled] : YES) &&
        profile && WCRMessageCaptureSupportsProfile(profile);
    // 通知借用同一条收口拍文字外壳和原消息快照。正文捕获仍只跟撤回提示走。
    BOOL notifyWanted = ((([self antiRevokeEnabled] && WCRRecallNotifyWantsCapture()) ||
                          WCRRecallNotifyLeaveWantsCapture()) &&
                         WCRRecallNotifySupportsProfile(profile));
    BOOL notifyNeedsCapture = NO;
    if (notifyWanted) {
        NSError *notifyError = nil;
        if (!WCRRecallNotifyPrepare(&notifyError)) {
            os_log_error(WCRLog(), "recall notify prepare failed: %{public}@",
                         notifyError.localizedDescription ?: @"unknown");
        }
        notifyNeedsCapture = WCRRecallNotifyIsReady();
    } else {
        WCRRecallNotifyReleaseHeldMessages();
    }
    WCRMessageCaptureSetContentCaptureEnabled(tipNeedsCapture);
    BOOL captureNeeded = WCRQueryEnabled() || WCRProbeActive() || WCRCodexGeneration() || groupLeaveActive || tipNeedsCapture || originalIDNeedsCapture ||
                         notifyNeedsCapture;
    BOOL captureReady = YES;
    if (!captureNeeded && !receiveRequested) {
        NSError *uninstallError = nil;
        if (!WCRMessageCaptureUninstall(&uninstallError)) {
            if (error) *error = uninstallError;
            captureReady = NO;
        }
    } else if (!WCRMessageCaptureIsInstalled()) {
        if (!profile) {
            if (error) *error = profileError;
            captureReady = NO;
        } else {
            NSError *installError = nil;
            captureReady = WCRMessageCaptureInstall(profile, &installError);
            if (!captureReady) {
                WCRAutoReceiveDebugLog([NSString stringWithFormat:
                    @"capture install failed: %@", installError.localizedDescription ?: @"(null)"]);
            }
            if (error && !captureReady && installError) *error = installError;
        }
    }
    WCRMessageCaptureSetPreCaptureActive(captureNeeded && captureReady);

    // 当前窗口置顶：270135 的 OnSelectedSession。原始 ID、消息屏蔽以及群聊
    // 自动收款范围选择都需要知道当前会话；全部关闭后才允许卸掉。
    // wechat.dylib 还没映射时跟收口 Hook 一样失败，启动重试会再装。
    BOOL sessionSelectNeeded = originalIDNeedsCapture || [self messageBlockEnabled] ||
                               groupPacketAccount.length > 0 || groupTransferAccount.length > 0;
    if (!sessionSelectNeeded) {
        NSError *sessionError = nil;
        if (!WCRSessionSelectUninstall(&sessionError)) {
            if (error && !*error) *error = sessionError;
            captureReady = NO;
        }
    } else if (profile && !WCRSessionSelectIsInstalled()) {
        NSError *sessionError = nil;
        if (!WCRSessionSelectInstall(profile, &sessionError)) {
            NSString *message = sessionError.localizedDescription ?: @"";
            if ([message containsString:@"尚未加载"]) {
                if (error && !*error) *error = sessionError;
                captureReady = NO;
            } else {
                os_log_error(WCRLog(), "session select hook skipped: %{public}@", message);
            }
        } else {
            os_log_info(WCRLog(), "session select hook installed");
        }
    }

    if (receiveRequested) {
        BOOL ready = WCRMessageCaptureIsInstalled();
        NSError *configureError = nil;
        if (!ready ||
            !WCRAutoReceiveConfigure(profile, privatePacketAccount, groupPacketAccount,
                                     transferRequested ? privateTransferAccount : nil,
                                     transferRequested ? groupTransferAccount : nil,
                                     &configureError)) {
            WCRAutoReceiveDebugLog([NSString stringWithFormat:
                @"sync configure failed ready=%d error=%@", ready ? 1 : 0,
                configureError.localizedDescription ?: @"(null)"]);
            WCRAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
            if (error && configureError) *error = configureError;
            return NO;
        }
    }

    // 开关打开但监控没装上时必须失败，否则菜单勾着、记录永远是空的。
    if (groupLeaveRequested && !groupLeaveActive) {
        if (error && !*error) *error = leaveError;
        return NO;
    }
    return captureReady;
}

/// 头像圆角开着，且当前构建登记了形状绘制点时安装钩子。
/// 关着只刷新透传缓存，已装上的钩子留着（绘制前看到开关关闭就原样返回）。
/// 启动调用方忽略返回值：wechat.dylib 还没映射时保持偏好，稍后重试。
- (BOOL)syncAvatarRound:(NSError **)error {
    WCRAvatarRoundRefreshPrefs();
    if (![self avatarRoundEnabled] || WCRAvatarRoundIsInstalled()) return YES;
    NSError *installError = nil;
    if (WCRAvatarRoundInstall(&installError)) return YES;
    NSString *message = installError.localizedDescription ?: @"";
    if ([message containsString:@"尚未加载"]) {
        os_log_debug(WCRLog(), "avatar round waiting for wechat.dylib");
    } else {
        os_log_error(WCRLog(), "avatar round install failed: %{public}@", message);
    }
    if (error) *error = installError;
    return NO;
}

/// 语音转发开着就安装菜单入口钩子，关掉就卸掉。
/// 启动时 wechat.dylib 可能还没映射，这种失败保留偏好。
- (BOOL)syncVoiceForward:(NSError **)error {
    // 消息复读也要经过微信的原生消息菜单。语音消息的原生菜单入口由同一个
    // 门控打开：复读已安装时即使“语音转发”独立开关关闭，也必须保留这项
    // 门控，否则语音消息不会出现长按菜单。
    BOOL repeatNeedsVoiceMenu = [self messageRepeatEnabled] &&
                                WCRMessageRepeatIsInstalled();
    if (![self voiceForwardEnabled] && !repeatNeedsVoiceMenu) {
        return WCRVoiceForwardUninstall(error);
    }
    if (WCRVoiceForwardIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return WCRVoiceForwardInstall(profile, error);
}

/// 私聊或群聊任一打开就安装。两个都关才卸掉。
/// 忽略自己发的语音由钩子每次读偏好，这里不处理。
/// 构建没登记时安装会失败；启动重试留下偏好，菜单仍可关掉。
- (BOOL)syncVoiceAutoText:(NSError **)error {
    BOOL wanted = [self voiceAutoTextPrivateEnabled] || [self voiceAutoTextGroupEnabled];
    if (!wanted) return WCRVoiceAutoTextUninstall(error);
    if (WCRVoiceAutoTextIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return WCRVoiceAutoTextInstall(profile, error);
}

/// 消息复读打开时安装长按菜单 Hook；关闭时恢复原生菜单。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
- (BOOL)syncMessageRepeat:(NSError **)error {
    if (![self messageRepeatEnabled]) {
        if (!WCRMessageRepeatUninstall(error)) return NO;
        return [self syncVoiceForward:error];
    }

    if (!WCRMessageRepeatIsInstalled()) {
        NSError *profileError = nil;
        const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!WCRMessageRepeatInstall(profile, error)) return NO;
    }
    // 语音消息的菜单可见性由 WCRVoiceForward 的门控负责。复读开启时也要求
    // 这个门控存在，但不改变“启用语音转发”的独立偏好。
    return [self syncVoiceForward:error];
}

/// 表情保存打开时复用消息右键菜单 Hook，在表情消息右键菜单中追加「保存本地」。
- (BOOL)syncEmoticonSave:(NSError **)error {
    if (![self emoticonSaveEnabled]) {
        return WCRMessageRepeatUninstallEmoticonSave(error);
    }

    if (!WCRMessageRepeatIsEmoticonSaveInstalled()) {
        NSError *profileError = nil;
        const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!WCRMessageRepeatInstallEmoticonSave(profile, error)) return NO;
    }
    return YES;
}

/// 图片转表情打开时复用消息右键菜单 Hook，在图片消息右键菜单中追加「转表情」。
- (BOOL)syncImageToEmoticon:(NSError **)error {
    if (![self imageToEmoticonEnabled]) {
        return WCRMessageRepeatUninstallImageToEmoticon(error);
    }

    if (!WCRMessageRepeatIsImageToEmoticonInstalled()) {
        NSError *profileError = nil;
        const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!WCRMessageRepeatInstallImageToEmoticon(profile, error)) return NO;
    }
    return YES;
}

/// 补全菜单图标打开时复用消息右键菜单 Hook，为缺失图标的原生条目补齐微信内置图标。
- (BOOL)syncMenuIconFill:(NSError **)error {
    if (![self menuIconFillEnabled]) {
        return WCRMessageRepeatUninstallMenuIconFill(error);
    }

    if (!WCRMessageRepeatIsMenuIconFillInstalled()) {
        NSError *profileError = nil;
        const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!WCRMessageRepeatInstallMenuIconFill(profile, error)) return NO;
    }
    return YES;
}

/// 消息解密打开时复用消息右键菜单 Hook，追加「解密」入口；关闭时卸载（若复读也未开）。
- (BOOL)syncMessageDecrypt:(NSError **)error {
    if (![self messageDecryptEnabled]) {
        return WCRMessageRepeatUninstallDecrypt(error);
    }

    if (!WCRMessageRepeatIsDecryptInstalled()) {
        NSError *profileError = nil;
        const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!WCRMessageRepeatInstallDecrypt(profile, error)) return NO;
    }
    return YES;
}

/// 多选突破打开时改内存里的上限和转发校验；关闭时写回原指令。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
/// 已经打开的多选面板仍拿着旧的 100，要退出重进才按新上限计。
- (BOOL)syncMultiSelectLimit:(NSError **)error {
    if (![self multiSelectLimitEnabled]) {
        return WCRMultiSelectLimitUninstall(error);
    }
    if (WCRMultiSelectLimitIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return WCRMultiSelectLimitInstall(profile, error);
}

/// 转发突破上限打开时把转发弹窗的会话多选上限从 9 改成 0（不设上限）；关闭时写回原指令。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
/// 已经打开的转发窗口仍拿着旧的 9，关闭重开后生效。
- (BOOL)syncForwardLimit:(NSError **)error {
    if (![self forwardLimitEnabled]) {
        return WCRForwardLimitUninstall(error);
    }
    if (WCRForwardLimitIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return WCRForwardLimitInstall(profile, error);
}

/// 自动勾选合并打开时，2 张及以上图片或视频显示「发送后合并展示照片」并默认勾选，
/// 发送路径同样在 2 张及以上时合并分组。关闭时写回原来的 3 张阈值和默认不勾选。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
- (BOOL)syncAutoMerge:(NSError **)error {
    if (![self autoMergeEnabled]) {
        return WCRAutoMergeUninstall(error);
    }
    if (WCRAutoMergeIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return WCRAutoMergeInstall(profile, error);
}

/// 原始 ID 搜索打开时，搜索框直接输入好友 wxid 或群 ID（至少 4 个 ASCII 字符）也能搜出结果。
/// 原微信号/备注/昵称 FTS 搜索完全保留，命中结果按匹配度追加到末尾。默认关闭。
/// 与私密好友共用 contact_fts 搜索 Hook：仅原始 ID 搜索开启时才追加 ID 命中项。
- (BOOL)syncIDSearch:(NSError **)error {
    BOOL idWanted = [self idSearchEnabled];
    BOOL pfWanted = WCRPrivateFriendIsEnabled();
    WCRIDSearchSetAppendIDMatchesEnabled(idWanted);
    if (!idWanted && !pfWanted) {
        return WCRIDSearchUninstall(error);
    }
    if (WCRIDSearchIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (idWanted) {
            if (error) *error = profileError;
            return NO;
        }
        return YES;
    }
    if (!WCRIDSearchSupportsProfile(profile)) {
        if (idWanted) {
            return WCRIDSearchInstall(profile, error);
        }
        return YES;
    }
    return WCRIDSearchInstall(profile, error);
}

/// 私密好友开启时同步当前登录账号槽位、安装隐藏与搜索框解锁 Hook，并协同挂载 contact_fts 过滤。
/// 关闭时卸载私密好友内联 Hook，并交由 syncIDSearch: 决定是否保留 contact_fts Hook。
- (BOOL)syncPrivateFriend:(NSError **)error {
    static thread_local bool inSync = false;
    if (inSync) return YES;
    struct WCRSyncGuard {
        bool *flag;
        ~WCRSyncGuard() { *flag = false; }
    } syncGuard{&inSync};
    inSync = true;

    NSString *selfWxid = WCROriginalIDSelfWXID();
    if (selfWxid.length > 0) {
        WCRPrivateFriendStoreSyncAccount(selfWxid);
    }
    if (!WCRPrivateFriendIsEnabled()) {
        if (WCRPrivateFriendHooksAreInstalled() && [NSThread isMainThread]) {
            WCRPrivateFriendRefreshAllUI(NO);
        }
        BOOL ok = WCRPrivateFriendHooksUninstall(error);
        [self syncIDSearch:nil];
        return ok;
    }
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    BOOL ok = WCRPrivateFriendHooksInstall(profile, error);
    NSError *ftsError = nil;
    BOOL ftsOk = [self syncIDSearch:&ftsError];
    if (!ftsOk) {
        os_log_error(WCRLog(), "private friend FTS filter sync failed: %{public}@",
                     ftsError.localizedDescription ?: @"unknown");
    }
    return ok;
}

/// 禁用消息折叠打开时，长消息不再截成前几个字加「…更多」；关闭时写回原跳转。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
/// 已经打开的会话仍是旧排版，重新进入后才显示全文。
- (BOOL)syncMessageFold:(NSError **)error {
    if (![self messageNoFoldEnabled]) {
        return WCRMessageFoldUninstall(error);
    }
    if (WCRMessageFoldIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return WCRMessageFoldInstall(profile, error);
}

/// 朋友圈评论复读打开时安装评论菜单 Hook；关闭时恢复原生菜单。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
- (BOOL)syncCommentRepeat:(NSError **)error {
    if (![self commentRepeatEnabled]) {
        return WCRCommentRepeatUninstall(error);
    }
    if (WCRCommentRepeatIsInstalled()) return YES;
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return WCRCommentRepeatInstall(profile, error);
}

/// 消息屏蔽打开时安装新消息过滤 Hook；关闭时恢复微信原生行为。
/// 同时让会话切换钩子可用，菜单才能知道“当前会话”是哪一个。
- (BOOL)syncMessageBlock:(NSError **)error {
    if (![self messageBlockEnabled]) {
        if (!WCRMessageBlockUninstall(error)) return NO;
        return [self syncMessageCapture:error];
    }

    if (!WCRMessageBlockIsInstalled()) {
        NSError *profileError = nil;
        const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!WCRMessageBlockInstall(profile, error)) return NO;
    }
    return [self syncMessageCapture:error];
}

- (WCRPatchState)currentState {
    if (WCRRecallTipIsInstalled()) return WCRPatchStateApplied;
    NSError *error = nil;
    return WCRCurrentProcessPatchState(&error);
}

- (BOOL)applyConfiguredMode:(NSError **)error {
    if (![self antiRevokeEnabled]) {
        if (!WCRRecallTipUninstall(error)) return NO;
        // 退群监控独立于防撤回开关：收口 Hook 是否保留交给 sync 统一裁决。
        if (![self syncMessageCapture:error]) return NO;
        return WCRRestoreAntiRevokePatch(error);
    }

    NSError *operationError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&operationError);
    if (!profile) {
        if (error) *error = operationError;
        return NO;
    }

    if ([self recallTipEnabled] && profile->revokeParserAddress != 0) {
        // Tip mode must run the real parser, so first remove the silent guard patch.
        if (!WCRRestoreAntiRevokePatch(&operationError)) {
            if (error) *error = operationError;
            return NO;
        }
        if (WCRRecallTipInstall(profile, &operationError)) {
            // 收口 Hook 服务撤回原文捕获与退群监控，统一由 sync 装/卸；
            // 只是增强：失败不影响防撤回。
            [self syncMessageCapture:nil];
            return YES;
        }

        NSError *tipError = operationError;
        os_log_error(WCRLog(), "recall tip install failed: %{public}@",
                     tipError.localizedDescription ?: @"unknown");
        WCRRecallTipUninstall(nil);
        if (!WCRApplyAntiRevokePatch(&operationError)) {
            if (error) *error = operationError ?: tipError;
            return NO;
        }
        if (error) *error = tipError;
        return NO;
    }

    if (!WCRRecallTipUninstall(&operationError)) {
        if (error) *error = operationError;
        return NO;
    }
    BOOL ok = WCRApplyAntiRevokePatch(error);
    // 收口 Hook（撤回原文捕获/原始 ID 记录/退群监控共用）由 sync 统一装/卸。
    [self syncMessageCapture:nil];
    return ok;
}

- (NSMenuItem *)persistentMenuItemWithTitle:(NSString *)title
                                     action:(SEL)action
                                       menu:(NSMenu *)menu {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    WCRHideNativeMenuStateColumn(item);
    // 开关项保持菜单展开，方便连续调整多个功能；重新打开菜单时仍会从偏好同步。
    item.view = [[WCRPersistentMenuItemRow alloc] initWithMenuItem:item];
    [menu addItem:item];
    return item;
}

- (void)attachAlignedRowToItem:(NSMenuItem *)item {
    if (!item || item.isSeparatorItem) return;
    WCRHideNativeMenuStateColumn(item);
    if (item.view) return;
    // 有自定义 view 的项，AppKit 不会发 action，也不会自动展开子菜单。
    // hitTest 再返回 nil 时，微信带搜索框的菜单点了没反应：带勾的父行关不掉。
    // 命令行（有动作、无子菜单）拦截后先收菜单再异步执行。
    // 子菜单行自己接点击：同名开关点行身切换，箭头或其余父行展开子菜单。
    BOOL command = item.action && !item.submenu;
    BOOL handleClick = command || item.submenu != nil;
    item.view = [[WCRPersistentMenuItemRow alloc] initWithMenuItem:item
                                                  interceptsClicks:handleClick
                                                     dismissesMenu:command];
}

- (void)attachAlignedRowsInMenu:(NSMenu *)menu {
    if (!menu) return;
    for (NSMenuItem *item in menu.itemArray) {
        [self attachAlignedRowToItem:item];
    }
    WCRAlignMenuCheckColumn(menu);
    for (NSMenuItem *item in menu.itemArray) {
        if (item.submenu && item.submenu != menu) {
            [self attachAlignedRowsInMenu:item.submenu];
        }
    }
}

- (void)refreshAlignedRowsInMenu:(NSMenu *)menu {
    if (!menu) return;
    for (NSMenuItem *item in menu.itemArray) {
        if (item.isHidden) continue;
        if ([item.view isKindOfClass:[WCRPersistentMenuItemRow class]]) {
            [(WCRPersistentMenuItemRow *)item.view reflectItemState];
        }
    }
    WCRAlignMenuCheckColumn(menu);
    for (NSMenuItem *item in menu.itemArray) {
        if (item.isHidden) continue;
        if (item.submenu && item.submenu != menu) {
            [self refreshAlignedRowsInMenu:item.submenu];
        }
    }
}

- (void)refreshPersistentMenuItemViews {
    [self refreshAlignedRowsInMenu:self.antiRevokeParentItem.menu];
}

- (void)ensureMenu {
    NSMenu *mainMenu = [NSApp mainMenu];
    if (!mainMenu) return;
    [self attachMenuToMainMenu:mainMenu];
    [self restoreSystemMenusForMainMenu:mainMenu];
    [self refreshState];
}

- (void)restoreSystemMenusForMainMenu:(NSMenu *)mainMenu {
    if (!mainMenu) return;
    NSMenu *helpMenu = nil;
    NSMenu *windowsMenu = nil;
    for (NSMenuItem *item in mainMenu.itemArray) {
        if (item == self.topMenuItem || !item.submenu) continue;
        NSString *title = item.submenu.title.length ? item.submenu.title : item.title;
        if (!helpMenu && ([title isEqualToString:@"帮助"] || [title isEqualToString:@"Help"] ||
                          [title isEqualToString:@"說明"])) {
            helpMenu = item.submenu;
        }
        if (!windowsMenu && ([title isEqualToString:@"窗口"] || [title isEqualToString:@"Window"] ||
                             [title isEqualToString:@"視窗"])) {
            windowsMenu = item.submenu;
        }
    }
    // 微信（Qt）未显式设置 NSApp.helpMenu / NSApp.windowsMenu；
    // WCRefine 排在菜单栏末尾时，AppKit 会按位置启发式把最后一项（WCRefine）当成
    // 系统 Help 菜单塞入无法点击的「搜索」框，并把倒数第二项（「帮助」）当成窗口菜单。
    // 显式绑定回微信原生的「帮助」与「窗口」菜单（尚未建好时先挂独立空菜单占位），
    // 即可去掉 WCRefine 顶部多余的系统搜索框并恢复原生菜单归属。
    if (helpMenu) {
        if (NSApp.helpMenu != helpMenu) {
            NSApp.helpMenu = helpMenu;
        }
    } else if (!NSApp.helpMenu || NSApp.helpMenu == self.topMenuItem.submenu) {
        static NSMenu *sDetachedHelpMenu = nil;
        if (!sDetachedHelpMenu) {
            sDetachedHelpMenu = [[NSMenu alloc] initWithTitle:@""];
        }
        NSApp.helpMenu = sDetachedHelpMenu;
    }
    if (windowsMenu &&
        (NSApp.windowsMenu == nil || NSApp.windowsMenu == helpMenu ||
         NSApp.windowsMenu == self.topMenuItem.submenu)) {
        NSApp.windowsMenu = windowsMenu;
    }
}

- (BOOL)moveTopItemToEndOfMainMenu:(NSMenu *)mainMenu {
    NSMenuItem *topItem = self.topMenuItem;
    if (!mainMenu || !topItem || topItem.menu != mainMenu) return NO;
    NSArray<NSMenuItem *> *items = mainMenu.itemArray;
    if (items.count == 0 || items.lastObject == topItem) {
        [self restoreSystemMenusForMainMenu:mainMenu];
        return NO;
    }
    [mainMenu removeItem:topItem];
    [mainMenu addItem:topItem];
    [self restoreSystemMenusForMainMenu:mainMenu];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (NSMenuItem *item in mainMenu.itemArray) {
        [titles addObject:item.title ?: @""];
    }
    os_log_info(WCRLog(), "WCRefine menu moved to end (order=%{public}@)",
                [titles componentsJoinedByString:@","]);
    return YES;
}

- (BOOL)attachMenuToMainMenu:(NSMenu *)mainMenu {
    if (!mainMenu) return NO;

    for (NSMenuItem *item in mainMenu.itemArray) {
        if (item == self.topMenuItem) {
            return [self moveTopItemToEndOfMainMenu:mainMenu];
        }
        if ([item.title isEqualToString:@"WCRefine"]) {
            return NO;
        }
    }

    if (self.topMenuItem) {
        if (self.topMenuItem.menu && self.topMenuItem.menu != mainMenu) {
            [self.topMenuItem.menu removeItem:self.topMenuItem];
        }
        [mainMenu addItem:self.topMenuItem];
        return YES;
    }

    NSMenu *submenu = [[NSMenu alloc] initWithTitle:@"WCRefine"];
    submenu.delegate = self;
    submenu.autoenablesItems = NO;

    NSMenuItem *support = [submenu addItemWithTitle:WCRCodexGeneration() ? @"停止客户自动回复" : @"客户自动回复…"
                                             action:@selector(toggleSupport:) keyEquivalent:@""];
    support.target = self;
    [submenu addItem:NSMenuItem.separatorItem];

    // 防撤回：二级菜单收纳主开关与提示子选项，顶层保持一行。
    NSMenu *antiRevokeMenu = [[NSMenu alloc] initWithTitle:@"消息防止撤回"];
    antiRevokeMenu.delegate = self;

    self.toggleItem = [self persistentMenuItemWithTitle:@"消息防止撤回"
                                                 action:@selector(toggleAntiRevoke:)
                                                   menu:antiRevokeMenu];

    self.tipItem = [self persistentMenuItemWithTitle:@"显示撤回提示"
                                              action:@selector(toggleRecallTip:)
                                                menu:antiRevokeMenu];

    self.contentItem = [self persistentMenuItemWithTitle:@"显示撤回内容"
                                                  action:@selector(toggleRecallContent:)
                                                    menu:antiRevokeMenu];

    self.templateItem = [[NSMenuItem alloc] initWithTitle:@"自定义撤回格式…"
                                                   action:@selector(editRecallTemplate:)
                                            keyEquivalent:@""];
    self.templateItem.target = self;
    [antiRevokeMenu addItem:self.templateItem];

    [antiRevokeMenu addItem:[NSMenuItem separatorItem]];

    self.recallNotifyItem = [self persistentMenuItemWithTitle:@"启用撤回消息通知"
                                                       action:@selector(toggleRecallNotify:)
                                                         menu:antiRevokeMenu];

    self.recallNotifySelfItem = [self persistentMenuItemWithTitle:@"通知给自己"
                                                           action:@selector(toggleRecallNotifySelf:)
                                                             menu:antiRevokeMenu];

    NSMenu *notifyTargetMenu = [[NSMenu alloc] initWithTitle:@"接收会话"];
    notifyTargetMenu.delegate = self;
    notifyTargetMenu.autoenablesItems = NO;
    self.recallNotifyTargetMenu = notifyTargetMenu;
    NSMenuItem *notifyTargetItem = [[NSMenuItem alloc]
        initWithTitle:[NSString stringWithFormat:@"接收会话：%@", WCRRecallNotifyTargetLabel()]
              action:nil
       keyEquivalent:@""];
    notifyTargetItem.submenu = notifyTargetMenu;
    self.recallNotifyTargetItem = notifyTargetItem;
    [antiRevokeMenu addItem:notifyTargetItem];

    self.recallNotifySessionItem = [self persistentMenuItemWithTitle:@"通知当前会话"
                                                              action:@selector(toggleRecallNotifySession:)
                                                                menu:antiRevokeMenu];

    self.recallNotifyForwardItem = [self persistentMenuItemWithTitle:@"转发原消息给自己"
                                                              action:@selector(toggleRecallNotifyForward:)
                                                                menu:antiRevokeMenu];

    self.recallNotifyTemplateItem = [[NSMenuItem alloc] initWithTitle:@"自定义通知格式…"
                                                               action:@selector(editRecallNotifyTemplate:)
                                                        keyEquivalent:@""];
    self.recallNotifyTemplateItem.target = self;
    [antiRevokeMenu addItem:self.recallNotifyTemplateItem];

    self.recallNotifyContactsItem = [self persistentMenuItemWithTitle:@"通知指定联系人"
                                                                action:@selector(toggleNotifyContacts:)
                                                                  menu:antiRevokeMenu];

    self.recallNotifyContactsPickerItem = [[NSMenuItem alloc] initWithTitle:@"选择通知联系人…"
                                                                      action:@selector(presentNotifyContacts:)
                                                               keyEquivalent:@""];
    self.recallNotifyContactsPickerItem.target = self;
    [antiRevokeMenu addItem:self.recallNotifyContactsPickerItem];

    NSMenuItem *antiRevokeParent = [[NSMenuItem alloc] initWithTitle:@"消息防止撤回"
                                                              action:nil
                                                       keyEquivalent:@""];
    self.antiRevokeParentItem = antiRevokeParent;
    antiRevokeParent.submenu = antiRevokeMenu;
    [submenu addItem:antiRevokeParent];

    [submenu addItem:[NSMenuItem separatorItem]];

    // 宠物大小必须在创建菜单时就放进子菜单。menuNeedsUpdate 里临时插入的行
    // 在这个带搜索框的菜单里不会出现，所以不能再插在开关下面。
    NSMenu *originalIDMenu = [[NSMenu alloc] initWithTitle:@"原始账号查询"];
    originalIDMenu.delegate = self;
    originalIDMenu.autoenablesItems = NO;

    self.originalIDToggleItem = [self persistentMenuItemWithTitle:@"原始账号查询"
                                                           action:@selector(toggleOriginalID:)
                                                             menu:originalIDMenu];
    [originalIDMenu addItem:[NSMenuItem separatorItem]];

    // 这一行本身就是滑杆，打开子菜单就能拖。不要再做成点开弹窗的标题。
    // 子视图必须用 frame：labelWithString 会关掉 autoresizing，这一行会变成空白。
    NSView *petSizeRow = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 248, 30)];
    petSizeRow.translatesAutoresizingMaskIntoConstraints = YES;

    NSTextField *petSizeLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(14, 6, 64, 18)];
    petSizeLabel.translatesAutoresizingMaskIntoConstraints = YES;
    petSizeLabel.stringValue = @"宠物大小";
    petSizeLabel.editable = NO;
    petSizeLabel.selectable = NO;
    petSizeLabel.bezeled = NO;
    petSizeLabel.drawsBackground = NO;
    petSizeLabel.font = [NSFont menuFontOfSize:0];
    petSizeLabel.textColor = [NSColor labelColor];

    NSSlider *petSizeSlider = [NSSlider sliderWithTarget:self
                                                  action:@selector(slideFloatingIDSize:)];
    petSizeSlider.translatesAutoresizingMaskIntoConstraints = YES;
    petSizeSlider.frame = NSMakeRect(80, 4, 124, 22);
    petSizeSlider.minValue = 9;
    petSizeSlider.maxValue = 28;
    petSizeSlider.doubleValue = WCRFloatingIDFontSize();
    petSizeSlider.continuous = YES;
    petSizeSlider.controlSize = NSControlSizeSmall;
    petSizeSlider.autoresizingMask = NSViewWidthSizable;
    self.petSizeSlider = petSizeSlider;

    NSTextField *petSizeValue = [[NSTextField alloc] initWithFrame:NSMakeRect(208, 6, 32, 18)];
    petSizeValue.translatesAutoresizingMaskIntoConstraints = YES;
    petSizeValue.tag = 91;
    petSizeValue.stringValue = [NSString stringWithFormat:@"%.0f", WCRFloatingIDFontSize()];
    petSizeValue.editable = NO;
    petSizeValue.selectable = NO;
    petSizeValue.bezeled = NO;
    petSizeValue.drawsBackground = NO;
    petSizeValue.alignment = NSTextAlignmentRight;
    petSizeValue.font = [NSFont menuFontOfSize:0];
    petSizeValue.textColor = [NSColor labelColor];
    petSizeValue.autoresizingMask = NSViewMinXMargin;

    [petSizeRow addSubview:petSizeLabel];
    [petSizeRow addSubview:petSizeSlider];
    [petSizeRow addSubview:petSizeValue];

    self.petSizeItem = [[NSMenuItem alloc] initWithTitle:@"宠物大小"
                                                  action:nil
                                           keyEquivalent:@""];
    self.petSizeItem.view = petSizeRow;
    [originalIDMenu addItem:self.petSizeItem];

    // 颜色也是这一行上的滑杆，拖的时候身体跟着变色。色块用 NSBox 画，菜单里才看得见。
    NSView *petHueRow = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 248, 30)];
    petHueRow.translatesAutoresizingMaskIntoConstraints = YES;

    NSTextField *petHueLabel = [[NSTextField alloc] initWithFrame:NSMakeRect(14, 6, 64, 18)];
    petHueLabel.translatesAutoresizingMaskIntoConstraints = YES;
    petHueLabel.stringValue = @"宠物颜色";
    petHueLabel.editable = NO;
    petHueLabel.selectable = NO;
    petHueLabel.bezeled = NO;
    petHueLabel.drawsBackground = NO;
    petHueLabel.font = [NSFont menuFontOfSize:0];
    petHueLabel.textColor = [NSColor labelColor];

    NSSlider *petHueSlider = [NSSlider sliderWithTarget:self
                                                 action:@selector(slideFloatingIDHue:)];
    petHueSlider.translatesAutoresizingMaskIntoConstraints = YES;
    petHueSlider.frame = NSMakeRect(80, 4, 124, 22);
    petHueSlider.minValue = 0;
    petHueSlider.maxValue = 360;
    petHueSlider.doubleValue = WCRFloatingIDHue();
    petHueSlider.continuous = YES;
    petHueSlider.controlSize = NSControlSizeSmall;
    petHueSlider.autoresizingMask = NSViewWidthSizable;
    self.petHueSlider = petHueSlider;

    NSBox *petHueSwatch = [[NSBox alloc] initWithFrame:NSMakeRect(212, 6, 18, 18)];
    petHueSwatch.translatesAutoresizingMaskIntoConstraints = YES;
    petHueSwatch.boxType = NSBoxCustom;
    petHueSwatch.titlePosition = NSNoTitle;
    petHueSwatch.borderWidth = 1;
    petHueSwatch.cornerRadius = 4;
    petHueSwatch.contentViewMargins = NSMakeSize(0, 0);
    petHueSwatch.fillColor = WCRFloatingIDHueColor(WCRFloatingIDHue());
    petHueSwatch.borderColor = [NSColor separatorColor];
    petHueSwatch.autoresizingMask = NSViewMinXMargin;
    self.petHueSwatch = petHueSwatch;

    [petHueRow addSubview:petHueLabel];
    [petHueRow addSubview:petHueSlider];
    [petHueRow addSubview:petHueSwatch];

    self.petHueItem = [[NSMenuItem alloc] initWithTitle:@"宠物颜色"
                                                 action:nil
                                          keyEquivalent:@""];
    self.petHueItem.view = petHueRow;
    [originalIDMenu addItem:self.petHueItem];

    NSMenuItem *originalIDParent = [[NSMenuItem alloc] initWithTitle:@"原始账号查询"
                                                              action:nil
                                                       keyEquivalent:@""];
    self.originalIDParentItem = originalIDParent;
    originalIDParent.submenu = originalIDMenu;
    [submenu addItem:originalIDParent];

    self.voiceForwardItem = [self persistentMenuItemWithTitle:@"启用语音转发"
                                                       action:@selector(toggleVoiceForward:)
                                                         menu:submenu];

    // 自动功能集中入口：语音自动转文、自动勾选合并、自动领取红包、自动接收转账。
    NSMenu *automationMenu = [[NSMenu alloc] initWithTitle:@"自动功能相关"];
    automationMenu.delegate = self;
    automationMenu.autoenablesItems = NO;
    self.automationMenu = automationMenu;
    NSMenuItem *automationParent = [[NSMenuItem alloc] initWithTitle:@"自动功能相关"
                                                              action:nil
                                                       keyEquivalent:@""];
    self.automationParentItem = automationParent;
    automationParent.submenu = automationMenu;
    [submenu addItem:automationParent];

    // 父行标题和三个子开关都不同，点父行只展开。子开关各自动作，避免被收成互斥组。
    NSMenu *voiceAutoTextMenu = [[NSMenu alloc] initWithTitle:@"语音自动转文"];
    voiceAutoTextMenu.delegate = self;
    voiceAutoTextMenu.autoenablesItems = NO;
    self.voiceAutoTextMenu = voiceAutoTextMenu;
    self.voiceAutoTextPrivateItem =
        [self persistentMenuItemWithTitle:@"私聊语音自动转文字"
                                   action:@selector(toggleVoiceAutoTextPrivate:)
                                     menu:voiceAutoTextMenu];
    self.voiceAutoTextGroupItem =
        [self persistentMenuItemWithTitle:@"群聊语音自动转文字"
                                   action:@selector(toggleVoiceAutoTextGroup:)
                                     menu:voiceAutoTextMenu];
    [voiceAutoTextMenu addItem:[NSMenuItem separatorItem]];
    self.voiceAutoTextIgnoreSelfItem =
        [self persistentMenuItemWithTitle:@"忽略自己发的语音"
                                   action:@selector(toggleVoiceAutoTextIgnoreSelf:)
                                     menu:voiceAutoTextMenu];
    NSMenuItem *voiceAutoTextParent = [[NSMenuItem alloc] initWithTitle:@"语音自动转文"
                                                                  action:nil
                                                           keyEquivalent:@""];
    self.voiceAutoTextParentItem = voiceAutoTextParent;
    voiceAutoTextParent.submenu = voiceAutoTextMenu;
    [automationMenu addItem:voiceAutoTextParent];

    self.messageRepeatItem = [self persistentMenuItemWithTitle:@"启用消息复读"
                                                        action:@selector(toggleMessageRepeat:)
                                                          menu:submenu];

    // 表情相关功能集中入口：表情保存本地、图片转表情。
    NSMenu *emoticonMenu = [[NSMenu alloc] initWithTitle:@"表情相关功能"];
    emoticonMenu.delegate = self;
    emoticonMenu.autoenablesItems = NO;
    self.emoticonMenu = emoticonMenu;
    self.emoticonSaveItem = [self persistentMenuItemWithTitle:@"表情保存本地"
                                                       action:@selector(toggleEmoticonSave:)
                                                         menu:emoticonMenu];
    self.imageToEmoticonItem = [self persistentMenuItemWithTitle:@"图片转表情"
                                                          action:@selector(toggleImageToEmoticon:)
                                                            menu:emoticonMenu];
    NSMenuItem *emoticonParent = [[NSMenuItem alloc] initWithTitle:@"表情相关功能"
                                                            action:nil
                                                     keyEquivalent:@""];
    self.emoticonParentItem = emoticonParent;
    emoticonParent.submenu = emoticonMenu;
    [submenu addItem:emoticonParent];

    self.menuIconFillItem = [self persistentMenuItemWithTitle:@"补全菜单图标"
                                                       action:@selector(toggleMenuIconFill:)
                                                         menu:submenu];

    NSMenu *messageDecryptMenu = [[NSMenu alloc] initWithTitle:@"启用消息解密"];
    messageDecryptMenu.delegate = self;
    messageDecryptMenu.autoenablesItems = NO;
    self.messageDecryptItem = [self persistentMenuItemWithTitle:@"启用消息解密"
                                                         action:@selector(toggleMessageDecrypt:)
                                                           menu:messageDecryptMenu];
    [messageDecryptMenu addItem:[NSMenuItem separatorItem]];
    self.messageDecryptFileItem = [[NSMenuItem alloc] initWithTitle:@"解密本地文件…"
                                                             action:@selector(decryptLocalFile:)
                                                      keyEquivalent:@""];
    self.messageDecryptFileItem.target = self;
    [messageDecryptMenu addItem:self.messageDecryptFileItem];
    self.messageDecryptClipboardItem = [[NSMenuItem alloc] initWithTitle:@"解密剪贴板文字…"
                                                                  action:@selector(decryptClipboardText:)
                                                           keyEquivalent:@""];
    self.messageDecryptClipboardItem.target = self;
    [messageDecryptMenu addItem:self.messageDecryptClipboardItem];
    NSMenuItem *messageDecryptParent = [[NSMenuItem alloc] initWithTitle:@"启用消息解密"
                                                                  action:nil
                                                           keyEquivalent:@""];
    self.messageDecryptParentItem = messageDecryptParent;
    messageDecryptParent.submenu = messageDecryptMenu;
    [submenu addItem:messageDecryptParent];
    self.multiSelectLimitItem = [self persistentMenuItemWithTitle:@"多选突破上限"
                                                           action:@selector(toggleMultiSelectLimit:)
                                                             menu:submenu];
    self.forwardLimitItem = [self persistentMenuItemWithTitle:@"转发突破上限"
                                                       action:@selector(toggleForwardLimit:)
                                                         menu:submenu];
    self.autoMergeItem = [self persistentMenuItemWithTitle:@"自动勾选合并"
                                                    action:@selector(toggleAutoMerge:)
                                                      menu:automationMenu];
    self.idSearchItem = [self persistentMenuItemWithTitle:@"原始 ID 搜索"
                                                   action:@selector(toggleIDSearch:)
                                                     menu:submenu];
    self.messageFoldItem = [self persistentMenuItemWithTitle:@"禁用消息折叠"
                                                      action:@selector(toggleMessageFold:)
                                                        menu:submenu];
    self.commentRepeatItem = [self persistentMenuItemWithTitle:@"友圈评论复读"
                                                        action:@selector(toggleCommentRepeat:)
                                                          menu:submenu];

    NSMenu *packetMenu = [[NSMenu alloc] initWithTitle:@"自动领取红包"];
    packetMenu.delegate = self;
    packetMenu.autoenablesItems = NO;
    self.redPacketPrivateItem = [self persistentMenuItemWithTitle:@"私聊红包"
                                                           action:@selector(toggleAutoReceive:)
                                                             menu:packetMenu];
    self.redPacketGroupItem = [self persistentMenuItemWithTitle:@"群聊红包"
                                                         action:@selector(toggleAutoReceive:)
                                                           menu:packetMenu];
    NSMenu *packetGroupFilterMenu = [[NSMenu alloc] initWithTitle:@"群聊生效范围"];
    packetGroupFilterMenu.delegate = self;
    packetGroupFilterMenu.autoenablesItems = NO;
    self.redPacketGroupFilterAllItem = [self persistentMenuItemWithTitle:@"全部群聊生效"
                                                                  action:@selector(selectRedPacketGroupFilterMode:)
                                                                    menu:packetGroupFilterMenu];
    self.redPacketGroupFilterAllItem.representedObject = @(WCRRedPacketGroupFilterModeAll);
    self.redPacketGroupFilterAllowItem = [self persistentMenuItemWithTitle:@"仅指定群聊生效"
                                                                    action:@selector(selectRedPacketGroupFilterMode:)
                                                                      menu:packetGroupFilterMenu];
    self.redPacketGroupFilterAllowItem.representedObject = @(WCRRedPacketGroupFilterModeAllowList);
    self.redPacketGroupFilterDenyItem = [self persistentMenuItemWithTitle:@"排除指定群聊"
                                                                   action:@selector(selectRedPacketGroupFilterMode:)
                                                                     menu:packetGroupFilterMenu];
    self.redPacketGroupFilterDenyItem.representedObject = @(WCRRedPacketGroupFilterModeDenyList);
    [packetGroupFilterMenu addItem:[NSMenuItem separatorItem]];
    self.redPacketGroupFilterPickerItem = [[NSMenuItem alloc] initWithTitle:@"选择指定群聊…"
                                                                     action:@selector(presentRedPacketGroupFilterPicker:)
                                                              keyEquivalent:@""];
    self.redPacketGroupFilterPickerItem.target = self;
    [packetGroupFilterMenu addItem:self.redPacketGroupFilterPickerItem];
    self.redPacketGroupFilterCurrentItem = [self persistentMenuItemWithTitle:@"当前群聊加入名单"
                                                                      action:@selector(toggleCurrentGroupRedPacketFilter:)
                                                                        menu:packetGroupFilterMenu];
    self.redPacketGroupFilterClearItem = [[NSMenuItem alloc] initWithTitle:@"清空指定群聊"
                                                                    action:@selector(clearRedPacketGroupFilter:)
                                                             keyEquivalent:@""];
    self.redPacketGroupFilterClearItem.target = self;
    [packetGroupFilterMenu addItem:self.redPacketGroupFilterClearItem];
    self.redPacketGroupFilterParentItem = [packetMenu addItemWithTitle:packetGroupFilterMenu.title
                                                                action:nil
                                                         keyEquivalent:@""];
    self.redPacketGroupFilterParentItem.submenu = packetGroupFilterMenu;
    [packetMenu addItem:[NSMenuItem separatorItem]];
    self.autoReceivePacketDelayItem = [[NSMenuItem alloc] initWithTitle:@"领取延迟…"
                                                                action:@selector(promptAutoReceiveDelay:)
                                                         keyEquivalent:@""];
    self.autoReceivePacketDelayItem.target = self;
    [packetMenu addItem:self.autoReceivePacketDelayItem];
    self.autoReceivePacketReplyItem = [[NSMenuItem alloc] initWithTitle:@"领取后自动回复…"
                                                                action:@selector(promptAutoReceiveReply:)
                                                         keyEquivalent:@""];
    self.autoReceivePacketReplyItem.target = self;
    self.autoReceivePacketReplyItem.representedObject = @NO;
    [packetMenu addItem:self.autoReceivePacketReplyItem];
    self.redPacketParentItem = [automationMenu addItemWithTitle:packetMenu.title
                                                          action:nil
                                                   keyEquivalent:@""];
    self.redPacketParentItem.submenu = packetMenu;

    NSMenu *transferMenu = [[NSMenu alloc] initWithTitle:@"自动接收转账"];
    transferMenu.delegate = self;
    transferMenu.autoenablesItems = NO;
    self.transferPrivateItem = [self persistentMenuItemWithTitle:@"私聊转账"
                                                         action:@selector(toggleAutoReceive:)
                                                           menu:transferMenu];
    self.transferGroupItem = [self persistentMenuItemWithTitle:@"群聊转账"
                                                       action:@selector(toggleAutoReceive:)
                                                         menu:transferMenu];
    NSMenu *transferGroupFilterMenu = [[NSMenu alloc] initWithTitle:@"群聊生效范围"];
    transferGroupFilterMenu.delegate = self;
    transferGroupFilterMenu.autoenablesItems = NO;
    self.transferGroupFilterAllItem = [self persistentMenuItemWithTitle:@"全部群聊生效"
                                                                 action:@selector(selectTransferGroupFilterMode:)
                                                                   menu:transferGroupFilterMenu];
    self.transferGroupFilterAllItem.representedObject = @(WCRTransferGroupFilterModeAll);
    self.transferGroupFilterAllowItem = [self persistentMenuItemWithTitle:@"仅指定群聊生效"
                                                                   action:@selector(selectTransferGroupFilterMode:)
                                                                     menu:transferGroupFilterMenu];
    self.transferGroupFilterAllowItem.representedObject = @(WCRTransferGroupFilterModeAllowList);
    self.transferGroupFilterDenyItem = [self persistentMenuItemWithTitle:@"排除指定群聊"
                                                                  action:@selector(selectTransferGroupFilterMode:)
                                                                    menu:transferGroupFilterMenu];
    self.transferGroupFilterDenyItem.representedObject = @(WCRTransferGroupFilterModeDenyList);
    [transferGroupFilterMenu addItem:[NSMenuItem separatorItem]];
    self.transferGroupFilterPickerItem = [[NSMenuItem alloc] initWithTitle:@"选择指定群聊…"
                                                                    action:@selector(presentTransferGroupFilterPicker:)
                                                             keyEquivalent:@""];
    self.transferGroupFilterPickerItem.target = self;
    [transferGroupFilterMenu addItem:self.transferGroupFilterPickerItem];
    self.transferGroupFilterCurrentItem = [self persistentMenuItemWithTitle:@"当前群聊加入名单"
                                                                     action:@selector(toggleCurrentGroupTransferFilter:)
                                                                       menu:transferGroupFilterMenu];
    self.transferGroupFilterClearItem = [[NSMenuItem alloc] initWithTitle:@"清空指定群聊"
                                                                   action:@selector(clearTransferGroupFilter:)
                                                            keyEquivalent:@""];
    self.transferGroupFilterClearItem.target = self;
    [transferGroupFilterMenu addItem:self.transferGroupFilterClearItem];
    self.transferGroupFilterParentItem = [transferMenu addItemWithTitle:transferGroupFilterMenu.title
                                                                 action:nil
                                                          keyEquivalent:@""];
    self.transferGroupFilterParentItem.submenu = transferGroupFilterMenu;
    [transferMenu addItem:[NSMenuItem separatorItem]];
    self.autoReceiveTransferDelayItem = [[NSMenuItem alloc] initWithTitle:@"领取延迟…"
                                                                  action:@selector(promptAutoReceiveDelay:)
                                                           keyEquivalent:@""];
    self.autoReceiveTransferDelayItem.target = self;
    [transferMenu addItem:self.autoReceiveTransferDelayItem];
    self.autoReceiveTransferReplyItem = [[NSMenuItem alloc] initWithTitle:@"领取后自动回复…"
                                                                  action:@selector(promptAutoReceiveReply:)
                                                           keyEquivalent:@""];
    self.autoReceiveTransferReplyItem.target = self;
    self.autoReceiveTransferReplyItem.representedObject = @YES;
    [transferMenu addItem:self.autoReceiveTransferReplyItem];
    self.transferParentItem = [automationMenu addItemWithTitle:transferMenu.title
                                                         action:nil
                                                  keyEquivalent:@""];
    self.transferParentItem.submenu = transferMenu;

    // 消息屏蔽：Mac 没有资料页注入点。用最近会话多选联系人和群，
    // 再按手机版的消息类型决定丢哪些。当前会话只是快捷入口。
    NSMenu *messageBlockMenu = [[NSMenu alloc] initWithTitle:@"启用消息屏蔽"];
    messageBlockMenu.delegate = self;
    messageBlockMenu.autoenablesItems = NO;

    self.messageBlockItem = [self persistentMenuItemWithTitle:@"启用消息屏蔽"
                                                       action:@selector(toggleMessageBlock:)
                                                         menu:messageBlockMenu];
    [messageBlockMenu addItem:[NSMenuItem separatorItem]];
    self.messageBlockPickerItem = [[NSMenuItem alloc] initWithTitle:@"选择联系人或群…"
                                                              action:@selector(presentMessageBlockPicker:)
                                                       keyEquivalent:@""];
    self.messageBlockPickerItem.target = self;
    [messageBlockMenu addItem:self.messageBlockPickerItem];
    self.messageBlockCurrentItem = [self persistentMenuItemWithTitle:@"屏蔽当前会话"
                                                              action:@selector(toggleCurrentSessionMessageBlock:)
                                                                menu:messageBlockMenu];

    NSMenu *manageMenu = [[NSMenu alloc] initWithTitle:@"已屏蔽会话"];
    manageMenu.delegate = self;
    manageMenu.autoenablesItems = NO;
    self.messageBlockManageMenu = manageMenu;
    NSMenuItem *manageParent = [[NSMenuItem alloc] initWithTitle:@"已屏蔽会话"
                                                          action:nil
                                                   keyEquivalent:@""];
    manageParent.submenu = manageMenu;
    [messageBlockMenu addItem:manageParent];
    [messageBlockMenu addItem:[NSMenuItem separatorItem]];

    NSMenu *typeMenu = [[NSMenu alloc] initWithTitle:@"屏蔽类型"];
    typeMenu.delegate = self;
    typeMenu.autoenablesItems = NO;
    self.messageBlockAllTypesItem = [self persistentMenuItemWithTitle:@"全类型屏蔽"
                                                               action:@selector(toggleMessageBlockAllTypes:)
                                                                 menu:typeMenu];
    [typeMenu addItem:[NSMenuItem separatorItem]];
    NSMutableArray<NSMenuItem *> *typeItems = [NSMutableArray array];
    for (NSString *key in WCRMessageBlockAllTypeKeys()) {
        NSMenuItem *row = [self persistentMenuItemWithTitle:WCRMessageBlockTitleForTypeKey(key)
                                                     action:@selector(toggleMessageBlockType:)
                                                       menu:typeMenu];
        row.representedObject = key;
        [typeItems addObject:row];
    }
    self.messageBlockTypeItems = typeItems;
    NSMenuItem *typeParent = [[NSMenuItem alloc] initWithTitle:@"屏蔽类型"
                                                        action:nil
                                                 keyEquivalent:@""];
    typeParent.submenu = typeMenu;
    self.messageBlockTypeParentItem = typeParent;
    [messageBlockMenu addItem:typeParent];
    self.messageBlockShowTipItem = [self persistentMenuItemWithTitle:@"显示屏蔽提示"
                                                              action:@selector(toggleMessageBlockShowTip:)
                                                                menu:messageBlockMenu];

    NSMenuItem *messageBlockParent = [[NSMenuItem alloc] initWithTitle:@"启用消息屏蔽"
                                                                action:nil
                                                         keyEquivalent:@""];
    self.messageBlockParentItem = messageBlockParent;
    messageBlockParent.submenu = messageBlockMenu;
    [submenu addItem:messageBlockParent];

    // 私密好友：独立加密存储（不入 NSUserDefaults），父行只展开子菜单，不与子开关共用 action。
    NSMenu *privateFriendMenu = [[NSMenu alloc] initWithTitle:@"私密好友"];
    privateFriendMenu.delegate = self;
    privateFriendMenu.autoenablesItems = NO;
    self.privateFriendMenu = privateFriendMenu;

    self.privateFriendEnableItem = [self persistentMenuItemWithTitle:@"启用私密好友"
                                                              action:@selector(togglePrivateFriend:)
                                                                menu:privateFriendMenu];

    self.privateFriendLockItem = [[NSMenuItem alloc] initWithTitle:@"解锁私密好友…"
                                                            action:@selector(togglePrivateFriendLock:)
                                                     keyEquivalent:@""];
    self.privateFriendLockItem.target = self;
    [privateFriendMenu addItem:self.privateFriendLockItem];

    [privateFriendMenu addItem:[NSMenuItem separatorItem]];

    self.privateFriendManagerItem = [[NSMenuItem alloc] initWithTitle:@"管理私密好友与设置…"
                                                               action:@selector(openPrivateFriendManager:)
                                                        keyEquivalent:@""];
    self.privateFriendManagerItem.target = self;
    [privateFriendMenu addItem:self.privateFriendManagerItem];

    self.privateFriendImportFileItem = [[NSMenuItem alloc] initWithTitle:@"导入 WCRefine-S 密友配置…"
                                                                  action:@selector(importPrivateFriendFromFile:)
                                                           keyEquivalent:@""];
    self.privateFriendImportFileItem.target = self;
    [privateFriendMenu addItem:self.privateFriendImportFileItem];

    self.privateFriendImportTextItem = [[NSMenuItem alloc] initWithTitle:@"粘贴导入密友名单 / JSON…"
                                                                  action:@selector(importPrivateFriendFromText:)
                                                           keyEquivalent:@""];
    self.privateFriendImportTextItem.target = self;
    [privateFriendMenu addItem:self.privateFriendImportTextItem];

    self.privateFriendExportItem = [[NSMenuItem alloc] initWithTitle:@"导出密友配置…"
                                                              action:@selector(exportPrivateFriendConfig:)
                                                       keyEquivalent:@""];
    self.privateFriendExportItem.target = self;
    [privateFriendMenu addItem:self.privateFriendExportItem];

    [privateFriendMenu addItem:[NSMenuItem separatorItem]];

    self.privateFriendPasswordItem = [[NSMenuItem alloc] initWithTitle:@"设置 / 修改密友密码…"
                                                                action:@selector(changePrivateFriendPassword:)
                                                         keyEquivalent:@""];
    self.privateFriendPasswordItem.target = self;
    [privateFriendMenu addItem:self.privateFriendPasswordItem];

    self.privateFriendDisablePasswordItem = [[NSMenuItem alloc] initWithTitle:@"设置关闭密友密码…"
                                                                       action:@selector(changePrivateFriendDisablePassword:)
                                                                keyEquivalent:@""];
    self.privateFriendDisablePasswordItem.target = self;
    [privateFriendMenu addItem:self.privateFriendDisablePasswordItem];

    self.privateFriendStatusItem = [[NSMenuItem alloc] initWithTitle:@"保护状态检查…"
                                                              action:@selector(showPrivateFriendStatus:)
                                                       keyEquivalent:@""];
    self.privateFriendStatusItem.target = self;
    [privateFriendMenu addItem:self.privateFriendStatusItem];

    NSMenuItem *privateFriendParent = [[NSMenuItem alloc] initWithTitle:@"私密好友"
                                                                 action:nil
                                                          keyEquivalent:@""];
    self.privateFriendItem = privateFriendParent;
    privateFriendParent.submenu = privateFriendMenu;
    [submenu addItem:privateFriendParent];

    // 圆角头像：二级菜单 = 开关 + 圆角大小预设（勾选当前档位）。
    NSMenu *avatarMenu = [[NSMenu alloc] initWithTitle:@"启用圆角头像"];
    avatarMenu.delegate = self;
    avatarMenu.autoenablesItems = NO;

    self.avatarToggleItem = [self persistentMenuItemWithTitle:@"启用圆角头像"
                                                       action:@selector(toggleAvatarRound:)
                                                         menu:avatarMenu];

    [avatarMenu addItem:[NSMenuItem separatorItem]];

    self.avatarSubmenu = avatarMenu;
    NSMenuItem *avatarParent = [[NSMenuItem alloc] initWithTitle:@"启用圆角头像"
                                                          action:nil
                                                   keyEquivalent:@""];
    self.avatarParentItem = avatarParent;
    avatarParent.submenu = avatarMenu;
    [submenu addItem:avatarParent];

    // 退群监控：二级菜单 = 灰字提示开关 + 格式 + 可选文字通知去向。
    NSMenu *groupLeaveMenu = [[NSMenu alloc] initWithTitle:@"启用退群监控"];
    groupLeaveMenu.delegate = self;
    groupLeaveMenu.autoenablesItems = NO;
    self.groupLeaveMenu = groupLeaveMenu;

    self.groupLeaveItem = [self persistentMenuItemWithTitle:@"启用退群监控"
                                                     action:@selector(toggleGroupLeave:)
                                                       menu:groupLeaveMenu];
    [groupLeaveMenu addItem:[NSMenuItem separatorItem]];

    self.groupLeaveTemplateItem = [[NSMenuItem alloc]
        initWithTitle:@"自定义退群格式…"
               action:@selector(editGroupLeaveTemplate:)
        keyEquivalent:@""];
    self.groupLeaveTemplateItem.target = self;
    [groupLeaveMenu addItem:self.groupLeaveTemplateItem];
    [groupLeaveMenu addItem:[NSMenuItem separatorItem]];

    self.groupLeaveNotifySessionItem =
        [self persistentMenuItemWithTitle:@"发送通知到当前群"
                                   action:@selector(toggleGroupLeaveNotifySession:)
                                     menu:groupLeaveMenu];

    self.groupLeaveNotifySelfItem =
        [self persistentMenuItemWithTitle:@"发送通知给自己"
                                   action:@selector(toggleGroupLeaveNotifySelf:)
                                     menu:groupLeaveMenu];

    NSMenuItem *groupLeaveParent = [[NSMenuItem alloc] initWithTitle:@"启用退群监控"
                                                              action:nil
                                                       keyEquivalent:@""];
    self.groupLeaveParentItem = groupLeaveParent;
    groupLeaveParent.submenu = groupLeaveMenu;
    [submenu addItem:groupLeaveParent];

    self.screenCaptureItem = [self persistentMenuItemWithTitle:@"禁用截图检测"
                                                        action:@selector(toggleScreenCaptureBypass:)
                                                          menu:submenu];

    self.autoUpdateItem = [self persistentMenuItemWithTitle:@"禁用微信更新"
                                                     action:@selector(toggleAutoUpdate:)
                                                       menu:submenu];

    // 其他应用：微信只列出带 zip 共享扩展的应用。勾选后为每个应用登记一个入口。
    NSMenu *otherAppsMenu = [[NSMenu alloc] initWithTitle:@"其他应用扩展"];
    otherAppsMenu.delegate = self;
    otherAppsMenu.autoenablesItems = NO;
    NSMutableArray<NSMenuItem *> *otherAppItems = [NSMutableArray array];
    NSUInteger otherAppCount = 0;
    const WCROtherAppSpec *otherAppSpecs = WCROtherAppSpecs(&otherAppCount);
    for (NSUInteger index = 0; index < otherAppCount; ++index) {
        NSMenuItem *row = [self persistentMenuItemWithTitle:otherAppSpecs[index].title
                                                     action:@selector(toggleOtherApp:)
                                                       menu:otherAppsMenu];
        row.representedObject = otherAppSpecs[index].identifier;
        [otherAppItems addObject:row];
    }
    self.otherAppItems = otherAppItems;
    NSMenuItem *otherAppsParent = [[NSMenuItem alloc] initWithTitle:@"其他应用扩展"
                                                             action:nil
                                                      keyEquivalent:@""];
    self.otherAppsParentItem = otherAppsParent;
    otherAppsParent.submenu = otherAppsMenu;
    [submenu addItem:otherAppsParent];

    // 配置在创建菜单时放进去。带搜索框的菜单不会显示
    // menuNeedsUpdate 里临时插入的行。
    NSMenu *configMenu = [[NSMenu alloc] initWithTitle:@"插件配置管理"];
    configMenu.delegate = self;
    configMenu.autoenablesItems = NO;
    NSMenuItem *exportItem = [[NSMenuItem alloc] initWithTitle:@"导出配置"
                                                        action:@selector(exportConfig:)
                                                 keyEquivalent:@""];
    exportItem.target = self;
    [configMenu addItem:exportItem];
    NSMenuItem *importItem = [[NSMenuItem alloc] initWithTitle:@"导入配置"
                                                        action:@selector(importConfig:)
                                                 keyEquivalent:@""];
    importItem.target = self;
    [configMenu addItem:importItem];
    NSMenuItem *configParent = [[NSMenuItem alloc] initWithTitle:@"插件配置管理" action:nil keyEquivalent:@""];
    configParent.submenu = configMenu;
    [submenu addItem:configParent];

    // 启用微信多开：子菜单直接选要再开几个，点了就拉起对应数量的多开副本。
    self.multiOpenMenu = [[NSMenu alloc] initWithTitle:@"启用微信多开"];
    self.multiOpenMenu.delegate = self;
    self.multiOpenMenu.autoenablesItems = NO;
    for (NSInteger count = 1; count <= 5; ++count) {
        NSMenuItem *countItem = [[NSMenuItem alloc]
            initWithTitle:[NSString stringWithFormat:@"多开 %ld 个微信", (long)count]
                   action:@selector(launchMultiInstances:)
            keyEquivalent:@""];
        countItem.target = self;
        countItem.representedObject = @(count);
        [self.multiOpenMenu addItem:countItem];
    }
    self.multiOpenItem = [[NSMenuItem alloc] initWithTitle:@"启用微信多开" action:nil keyEquivalent:@""];
    self.multiOpenItem.submenu = self.multiOpenMenu;
    [submenu addItem:self.multiOpenItem];

    NSMenu *updateMenu = [[NSMenu alloc] initWithTitle:@"获取新版插件"];
    updateMenu.delegate = self;
    NSMenuItem *githubItem = [[NSMenuItem alloc] initWithTitle:@"从 GitHub 获取"
                                                        action:@selector(openUpdateLink:)
                                                 keyEquivalent:@""];
    githubItem.target = self;
    githubItem.representedObject = [NSURL URLWithString:@"https://github.com/plumblossom26/WCRefine-For-Mac"];
    githubItem.toolTip = @"plumblossom26/WCRefine-For-Mac";
    [updateMenu addItem:githubItem];

    NSMenuItem *channelItem = [[NSMenuItem alloc] initWithTitle:@"从 Telegram 获取"
                                                         action:@selector(openUpdateLink:)
                                                  keyEquivalent:@""];
    channelItem.target = self;
    channelItem.representedObject = [NSURL URLWithString:@"https://t.me/WCRefine"];
    channelItem.toolTip = @"@WCRefine";
    [updateMenu addItem:channelItem];

    NSMenuItem *updateItem = [[NSMenuItem alloc] initWithTitle:@"获取新版插件"
                                                        action:nil
                                                 keyEquivalent:@""];
    updateItem.submenu = updateMenu;
    [submenu addItem:updateItem];

    [submenu addItem:[NSMenuItem separatorItem]];

    NSBundle *bundle = [NSBundle mainBundle];
    NSString *shortVersion = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?";
    NSString *buildVersion = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?";
    self.versionTitlePrefix = [NSString stringWithFormat:@"微信 %@（%@）· 插件 %@",
                                                        shortVersion, buildVersion, kWCRPluginVersion];
    self.versionItem = [[NSMenuItem alloc]
        initWithTitle:[self.versionTitlePrefix stringByAppendingString:@"（检查中…）"]
               action:nil
        keyEquivalent:@""];
    self.versionItem.enabled = NO;
    [submenu addItem:self.versionItem];

    NSMenuItem *topItem = [[NSMenuItem alloc] initWithTitle:@"WCRefine" action:nil keyEquivalent:@""];
    topItem.submenu = submenu;
    self.topMenuItem = topItem;
    [mainMenu addItem:topItem];
    [self restoreSystemMenusForMainMenu:mainMenu];
    [self attachAlignedRowsInMenu:submenu];

    os_log_info(WCRLog(), "WCRefine menu installed (items=%lu)", (unsigned long)mainMenu.numberOfItems);

    static dispatch_once_t windowTrackingOnce;
    dispatch_once(&windowTrackingOnce, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        NSOperationQueue *queue = [NSOperationQueue mainQueue];
        [center addObserverForName:NSWindowDidBecomeMainNotification
                            object:nil
                             queue:queue
                        usingBlock:^(NSNotification *note) {
            if (note.object) gMenuController.lastActiveWindow = note.object;
                        }];
        [center addObserverForName:NSWindowDidBecomeKeyNotification
                            object:nil
                             queue:queue
                        usingBlock:^(NSNotification *note) {
            if (note.object) gMenuController.lastActiveWindow = note.object;
                        }];
    });

    [self refreshState];
    return YES;
}

- (void)clearHoverStateInMenu:(NSMenu *)menu {
    if (!menu) return;
    for (NSMenuItem *item in menu.itemArray) {
        if ([item.view isKindOfClass:[WCRPersistentMenuItemRow class]]) {
            WCRPersistentMenuItemRow *row = (WCRPersistentMenuItemRow *)item.view;
            if (row.hovered) {
                row.hovered = NO;
                [row setNeedsDisplay:YES];
            }
        }
    }
}

- (void)menuWillOpen:(NSMenu *)menu {
    // 自定义行可能保留上次打开时的绘制状态；每次展开前都从偏好重新同步，
    // 避免“偏好已关，菜单仍全勾”的假状态。
    [self clearHoverStateInMenu:menu];
    if (menu == self.topMenuItem.submenu) {
        self.privateFriendStealthRevealed =
            self.privateFriendStealthRevealed ||
            ((NSEvent.modifierFlags & NSEventModifierFlagOption) != 0);
    }
    [self refreshState];
}

- (void)menuDidClose:(NSMenu *)menu {
    [self clearHoverStateInMenu:menu];
    if (menu == self.topMenuItem.submenu) {
        self.privateFriendStealthRevealed = NO;
        [self refreshState];
    }
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    for (NSMenuItem *item in [menu.itemArray copy]) {
        if (item.tag >= kWCRDynamicItemTag) [menu removeItem:item];
    }

    if (menu == self.topMenuItem.submenu) {
        self.privateFriendStealthRevealed =
            (NSEvent.modifierFlags & NSEventModifierFlagOption) != 0;
    }

    if (menu == self.messageBlockManageMenu) {
        NSArray<NSString *> *sessions = WCRMessageBlockSessions();
        if (sessions.count == 0) {
            NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"暂无已屏蔽会话"
                                                           action:nil
                                                    keyEquivalent:@""];
            empty.enabled = NO;
            empty.tag = kWCRDynamicItemTag;
            [menu addItem:empty];
        } else {
            for (NSString *session in sessions) {
                NSString *name = WCRContactNameDisplay(session);
                if (name.length == 0) name = session;
                NSMenu *personMenu = [[NSMenu alloc] initWithTitle:name];
                personMenu.autoenablesItems = NO;
                NSMenuItem *unblock = [[NSMenuItem alloc] initWithTitle:@"取消屏蔽"
                                                                 action:@selector(unblockMessageBlockSession:)
                                                          keyEquivalent:@""];
                unblock.target = self;
                unblock.representedObject = session;
                unblock.tag = kWCRDynamicItemTag;
                [personMenu addItem:unblock];
                [personMenu addItem:[NSMenuItem separatorItem]];
                NSMenuItem *follow = [self persistentMenuItemWithTitle:@"跟随全局类型"
                                                                action:@selector(toggleMessageBlockSessionFollowGlobal:)
                                                                  menu:personMenu];
                follow.representedObject = session;
                follow.tag = kWCRDynamicItemTag;
                for (NSString *key in WCRMessageBlockAllTypeKeys()) {
                    NSMenuItem *typeRow = [self persistentMenuItemWithTitle:WCRMessageBlockTitleForTypeKey(key)
                                                                     action:@selector(toggleMessageBlockSessionType:)
                                                                       menu:personMenu];
                    typeRow.representedObject = @{@"session": session, @"type": key};
                    typeRow.tag = kWCRDynamicItemTag;
                }
                [self applySessionTypeChecksInMenu:personMenu session:session];
                NSMenuItem *parent = [[NSMenuItem alloc] initWithTitle:name
                                                                action:nil
                                                         keyEquivalent:@""];
                parent.submenu = personMenu;
                parent.representedObject = session;
                parent.tag = kWCRDynamicItemTag;
                BOOL custom = WCRMessageBlockSessionUsesCustomTypes(session);
                parent.toolTip = custom
                    ? [NSString stringWithFormat:@"%@\n单独指定类型", session]
                    : [NSString stringWithFormat:@"%@\n跟随全局类型", session];
                [menu addItem:parent];
            }
            NSMenuItem *separator = [NSMenuItem separatorItem];
            separator.tag = kWCRDynamicItemTag;
            [menu addItem:separator];
            NSMenuItem *clear = [[NSMenuItem alloc] initWithTitle:@"清空屏蔽列表"
                                                           action:@selector(clearMessageBlockSessions:)
                                                    keyEquivalent:@""];
            clear.target = self;
            clear.tag = kWCRDynamicItemTag;
            [menu addItem:clear];
        }
        [self attachAlignedRowsInMenu:menu];
        [self refreshState];
        return;
    }

    // 圆角头像二级菜单：重建圆角大小预设行，勾选当前档位。
    if (menu == self.avatarSubmenu) {
        NSInteger current = WCRAvatarRoundRadiusPercent();
        const NSArray<NSDictionary<NSString *, id> *> *presets = @[
            @{@"percent": @0,  @"label": @"直角（0%）"},
            @{@"percent": @25, @"label": @"小圆角（25%）"},
            @{@"percent": @50, @"label": @"中圆角（50%）"},
            @{@"percent": @75, @"label": @"大圆角（75%）"},
            @{@"percent": @100, @"label": @"纯圆（100%）"},
        ];
        for (NSDictionary<NSString *, id> *preset in presets) {
            NSMenuItem *row = [self persistentMenuItemWithTitle:preset[@"label"]
                                                         action:@selector(setAvatarRadiusFromMenu:)
                                                           menu:menu];
            row.representedObject = preset[@"percent"];
            row.state = ([preset[@"percent"] integerValue] == current)
                ? NSControlStateValueOn : NSControlStateValueOff;
            row.tag = kWCRDynamicItemTag;
        }
        [self attachAlignedRowsInMenu:menu];
        [self refreshState];
        return;
    }

    // 接收会话：默认给自己，也可以从最近见过的会话里选群或联系人。
    if (menu == self.recallNotifyTargetMenu) {
        NSString *selected = WCRRecallNotifyTargetSession();
        BOOL selectedAdded = selected.length == 0;

        NSMenuItem *selfRow = [self persistentMenuItemWithTitle:@"给自己（默认）"
                                                         action:@selector(selectRecallNotifyTarget:)
                                                           menu:menu];
        selfRow.representedObject = @"";
        selfRow.state = selected.length == 0 ? NSControlStateValueOn : NSControlStateValueOff;
        selfRow.tag = kWCRDynamicItemTag;

        NSString *front = WCROriginalIDFrontValue();
        if (front.length) {
            NSString *frontName = WCRContactNameDisplay(front);
            if (frontName.length == 0) frontName = front;
            NSString *frontKind = ([front hasSuffix:@"@chatroom"] || [front hasSuffix:@"@im.chatroom"])
                ? @"群" : @"联系人";
            NSMenuItem *frontRow = [self persistentMenuItemWithTitle:
                [NSString stringWithFormat:@"当前会话 · %@ · %@", frontKind, frontName]
                                                             action:@selector(selectRecallNotifyTarget:)
                                                               menu:menu];
            frontRow.representedObject = front;
            frontRow.toolTip = front;
            frontRow.state = [front isEqualToString:selected]
                ? NSControlStateValueOn : NSControlStateValueOff;
            frontRow.tag = kWCRDynamicItemTag;
            if ([front isEqualToString:selected]) selectedAdded = YES;
        }

        NSMenuItem *recentSeparator = [NSMenuItem separatorItem];
        recentSeparator.tag = kWCRDynamicItemTag;
        [menu addItem:recentSeparator];

        for (NSDictionary<NSString *, NSString *> *record in WCROriginalIDRecentSessions()) {
            NSString *value = record[@"value"];
            if (![value isKindOfClass:[NSString class]] || value.length == 0) continue;
            if (front.length && [value isEqualToString:front]) continue;
            NSString *name = WCRContactNameDisplay(value);
            if (name.length == 0) name = value;
            NSString *kind = record[@"kind"] ?: @"会话";
            NSString *seen = record[@"lastSeen"] ?: @"";
            NSString *title = seen.length
                ? [NSString stringWithFormat:@"%@ · %@ · %@", kind, name, seen]
                : [NSString stringWithFormat:@"%@ · %@", kind, name];
            NSMenuItem *row = [self persistentMenuItemWithTitle:title
                                                         action:@selector(selectRecallNotifyTarget:)
                                                           menu:menu];
            row.representedObject = value;
            row.toolTip = value;
            row.state = [value isEqualToString:selected]
                ? NSControlStateValueOn : NSControlStateValueOff;
            row.tag = kWCRDynamicItemTag;
            if ([value isEqualToString:selected]) selectedAdded = YES;
        }

        if (!selectedAdded) {
            NSString *name = WCRContactNameDisplay(selected);
            if (name.length == 0) name = selected;
            NSMenuItem *row = [self persistentMenuItemWithTitle:
                [NSString stringWithFormat:@"当前 · %@", name]
                                                         action:@selector(selectRecallNotifyTarget:)
                                                           menu:menu];
            row.representedObject = selected;
            row.toolTip = selected;
            row.state = NSControlStateValueOn;
            row.tag = kWCRDynamicItemTag;
        }

        NSMenuItem *manualSeparator = [NSMenuItem separatorItem];
        manualSeparator.tag = kWCRDynamicItemTag;
        [menu addItem:manualSeparator];

        NSMenuItem *manual = [[NSMenuItem alloc]
            initWithTitle:@"手动输入会话 ID…"
                  action:@selector(promptRecallNotifyTarget:)
           keyEquivalent:@""];
        manual.target = self;
        manual.tag = kWCRDynamicItemTag;
        [menu addItem:manual];
        [self attachAlignedRowsInMenu:menu];
        [self refreshState];
        return;
    }

    // 语音自动转文字：未登记时在子菜单里说明。这里返回，避免落到下面的主菜单提示。
    if (menu == self.voiceAutoTextMenu) {
        if (![self currentProfileSupportsVoiceAutoText]) {
            NSMenuItem *hint = [[NSMenuItem alloc]
                initWithTitle:@"当前微信版本还没有登记语音自动转文字"
                          action:nil
                   keyEquivalent:@""];
            hint.enabled = NO;
            hint.tag = kWCRDynamicItemTag;
            [menu addItem:hint];
        }
        [self attachAlignedRowsInMenu:menu];
        [self refreshState];
        return;
    }

    // 语音转发：菜单入口还没登记时置灰，并说明原因。不把项点亮。
    if (![self currentProfileSupportsVoiceForward]) {
        NSInteger voiceIndex = [menu indexOfItem:self.voiceForwardItem];
        if (voiceIndex != NSNotFound) {
            NSMenuItem *hint = [[NSMenuItem alloc]
                initWithTitle:@"语音转发待适配：当前构建还没有登记发送入口"
                          action:nil
                   keyEquivalent:@""];
            hint.enabled = NO;
            hint.tag = kWCRDynamicItemTag;
            [menu insertItem:hint atIndex:voiceIndex + 1];
        }
    }

    [self attachAlignedRowsInMenu:menu];
    [self refreshState];
}

- (void)menu:(NSMenu *)menu willHighlightItem:(NSMenuItem *)item {
    (void)item;
    for (NSMenuItem *row in menu.itemArray) {
        if ([row.view isKindOfClass:[WCRPersistentMenuItemRow class]]) {
            [row.view setNeedsDisplay:YES];
        }
    }
}

#pragma mark - 退群监控

- (void)toggleScreenCaptureBypass:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setScreenCaptureBypassEnabled:enable];
    WCRScreenCaptureSetBypassEnabled(enable);
    [self refreshState];
    os_log_info(WCRLog(), "screen-capture bypass changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleOtherApp:(NSMenuItem *)sender {
    NSString *identifier = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : nil;
    const WCROtherAppSpec *spec = WCROtherAppSpecForIdentifier(identifier);
    if (!spec || !WCROtherAppIsInstalled(spec)) return;
    BOOL enable = !WCRMenuItemChecked(sender);
    if (!WCROtherAppsHostInstalled()) {
        NSMenu *root = sender.menu;
        while (root.supermenu) root = root.supermenu;
        if (root) [root cancelTracking];
        NSError *error = [NSError errorWithDomain:@"com.wcrefine.mac.other-apps"
                                              code:1
                                          userInfo:@{NSLocalizedDescriptionKey :
                                              @"其他应用扩展还没安装。请重新覆盖安装 WCRefine。"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showFailureTitle:@"无法加入其他应用" error:error];
        });
        return;
    }
    WCROtherAppSetEnabled(spec, enable);
    [self refreshState];
}

- (void)toggleAutoUpdate:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setAutoUpdateDisabled:enable];
    WCRAutoUpdateSetEnabled(enable);
    [self refreshState];
    os_log_info(WCRLog(), "auto-update block changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)applyAutoReceiveToggleForSender:(NSMenuItem *)sender
                                    key:(NSString *)key
                                 enable:(BOOL)enable
                               transfer:(BOOL)transfer
                               previous:(id)previous {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (enable) {
        NSError *accountError = nil;
        NSData *value = WCRAutoReceiveAccountTokenWithError(&accountError);
        if (!value) {
            [self showFailureTitle:@"无法识别登录账号"
                             error:accountError ?: [NSError errorWithDomain:@"com.wcrefine.mac.autoreceive"
                                                                       code:1
                                                                   userInfo:@{NSLocalizedDescriptionKey :
                                                                       @"暂时无法从微信读取当前登录账号，请确认微信已登录后再试。"}]];
            [self refreshState];
            return;
        }
        [defaults setObject:value forKey:key];
    } else {
        [defaults removeObjectForKey:key];
    }
    NSError *error = nil;
    if (![self syncMessageCapture:&error] && enable) {
        if (previous) [defaults setObject:previous forKey:key];
        else [defaults removeObjectForKey:key];
        [self syncMessageCapture:nil];
        NSString *title = transfer
            ? (sender == self.transferGroupItem ? @"无法开启群聊转账" : @"无法开启私聊转账")
            : @"无法开启自动领取红包";
        [self showFailureTitle:title error:error];
    }
    [self refreshState];
}

- (void)toggleAutoReceive:(NSMenuItem *)sender {
    WCRMigrateReceiptPreferences();
    BOOL transfer = sender == self.transferPrivateItem || sender == self.transferGroupItem;
    NSString *key = nil;
    if (transfer) {
        key = sender == self.transferGroupItem
            ? kWCRTransferGroupAccountKey : kWCRTransferPrivateAccountKey;
    } else {
        key = sender == self.redPacketGroupItem ? kWCRRedPacketGroupKey : kWCRRedPacketPrivateKey;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id previous = [defaults objectForKey:key];
    BOOL enable = !WCRAutoReceiveEnabledForKey(key);
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(nil);
    if (enable && !(transfer ? WCRTransferReceiveSupportsProfile(profile)
                             : WCRAutoReceiveSupportsProfile(profile))) return;
    if (enable && !WCRAutoReceiveAccountToken()) {
        // 开关项点击时菜单仍在跟踪，直接弹提示会被菜单压住。
        // 先收起整个菜单，下一轮主队列再弹失败提示并保持关闭。
        NSMenu *root = sender.menu;
        while (root.supermenu) root = root.supermenu;
        [root cancelTracking];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self applyAutoReceiveToggleForSender:sender key:key enable:YES
                                        transfer:transfer previous:previous];
        });
        return;
    }
    [self applyAutoReceiveToggleForSender:sender key:key enable:enable
                                transfer:transfer previous:previous];
}

- (void)promptAutoReceiveDelay:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"领取延迟";
    alert.informativeText = @"收到红包或转账后等待多少毫秒再领取。范围 0–10000 毫秒，默认 300。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 160, 24)];
    field.stringValue = [NSString stringWithFormat:@"%lld",
        (long long)WCRAutoReceiveDelayMilliseconds()];
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSInteger milliseconds = field.stringValue.integerValue;
    if (milliseconds < 0 || milliseconds > 10000) {
        NSAlert *invalid = [[NSAlert alloc] init];
        invalid.alertStyle = NSAlertStyleWarning;
        invalid.messageText = @"延迟无效";
        invalid.informativeText = @"请输入 0 到 10000 之间的整数毫秒。";
        [invalid runModal];
        return;
    }
    WCRAutoReceiveSetDelayMilliseconds(milliseconds);
    WCRConfigStoreBumpRevision();
    [self refreshState];
}

- (void)promptAutoReceiveReply:(NSMenuItem *)sender {
    BOOL transfer = [sender.representedObject isKindOfClass:[NSNumber class]] &&
                    [sender.representedObject boolValue];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = transfer ? @"转账领取后自动回复" : @"红包领取后自动回复";
    alert.informativeText = [NSString stringWithFormat:
        @"%@领取成功后在来源会话发送这句话；留空关闭%@自动回复。",
        transfer ? @"转账" : @"红包", transfer ? @"转账" : @"红包"];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 24)];
    field.placeholderString = @"例如：收到，谢谢！";
    field.stringValue = WCRAutoReceiveReplyText(transfer) ?: @"";
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    WCRAutoReceiveSetReplyText(field.stringValue, transfer);
    WCRConfigStoreBumpRevision();
    [self refreshState];
}

- (void)selectRedPacketGroupFilterMode:(NSMenuItem *)sender {
    if (![sender.representedObject isKindOfClass:[NSNumber class]]) return;
    WCRRedPacketGroupFilterMode mode =
        (WCRRedPacketGroupFilterMode)[sender.representedObject integerValue];
    WCRRedPacketGroupFilterSetMode(mode);
    [self refreshState];
}

- (void)presentRedPacketGroupFilterPicker:(id)sender {
    (void)sender;
    WCRRedPacketGroupFilterPresentPicker();
}

- (void)toggleCurrentGroupRedPacketFilter:(id)sender {
    (void)sender;
    NSString *front = WCROriginalIDFrontValue();
    if (!WCRRedPacketGroupFilterValidGroupID(front) ||
        WCRPrivateFriendShouldConcealUsername(front)) return;
    BOOL selected = WCRRedPacketGroupFilterContainsSession(front);
    WCRRedPacketGroupFilterSetSessionSelected(front, !selected);
    [self refreshState];
}

- (void)clearRedPacketGroupFilter:(id)sender {
    (void)sender;
    NSMutableArray<NSString *> *preserved = [NSMutableArray array];
    for (NSString *groupID in WCRRedPacketGroupFilterSessions()) {
        if (WCRPrivateFriendShouldConcealUsername(groupID)) {
            [preserved addObject:groupID];
        }
    }
    WCRRedPacketGroupFilterReplaceSessions(preserved);
    [self refreshState];
}

- (void)selectTransferGroupFilterMode:(NSMenuItem *)sender {
    if (![sender.representedObject isKindOfClass:[NSNumber class]]) return;
    WCRTransferGroupFilterMode mode =
        (WCRTransferGroupFilterMode)[sender.representedObject integerValue];
    WCRTransferGroupFilterSetMode(mode);
    [self refreshState];
}

- (void)presentTransferGroupFilterPicker:(id)sender {
    (void)sender;
    WCRTransferGroupFilterPresentPicker();
}

- (void)toggleCurrentGroupTransferFilter:(id)sender {
    (void)sender;
    NSString *front = WCROriginalIDFrontValue();
    if (!WCRTransferGroupFilterValidGroupID(front) ||
        WCRPrivateFriendShouldConcealUsername(front)) return;
    BOOL selected = WCRTransferGroupFilterContainsSession(front);
    WCRTransferGroupFilterSetSessionSelected(front, !selected);
    [self refreshState];
}

- (void)clearTransferGroupFilter:(id)sender {
    (void)sender;
    NSMutableArray<NSString *> *preserved = [NSMutableArray array];
    for (NSString *groupID in WCRTransferGroupFilterSessions()) {
        if (WCRPrivateFriendShouldConcealUsername(groupID)) {
            [preserved addObject:groupID];
        }
    }
    WCRTransferGroupFilterReplaceSessions(preserved);
    [self refreshState];
}

- (void)toggleGroupLeave:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setGroupLeaveEnabled:enable];
    // 收口 Hook 由消息捕获模块独占，退群监控经观察者分发器复用；装/卸
    // 统一由 sync 裁决（撤回原文捕获/原始 ID 记录可能仍需要 Hook）。
    NSError *error = nil;
    BOOL ok = [self syncMessageCapture:&error];
    if (enable && !ok) {
        // 先关掉偏好再同步一次，避免 Install 已置位但收口 Hook 没装上。
        [self setGroupLeaveEnabled:NO];
        [self syncMessageCapture:nil];
        [self showFailureTitle:@"无法开启退群监控" error:error];
    }
    [self refreshState];
    os_log_info(WCRLog(), "group leave monitor changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)applyGroupLeaveNotifyChange:(BOOL)enabling
                       failureTitle:(NSString *)title
                             revert:(void (^)(void))revert {
    if (enabling && [self groupLeaveEnabled]) {
        NSError *error = nil;
        if (!WCRRecallNotifyPrepare(&error)) {
            NSString *message = error.localizedDescription ?: @"";
            if (![message containsString:@"尚未加载"]) {
                if (revert) revert();
                [self syncMessageCapture:nil];
                [self showFailureTitle:title error:error];
                [self refreshState];
                return;
            }
        }
    }
    [self refreshState];
}

- (void)toggleGroupLeaveNotifySession:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    WCRRecallNotifySetLeaveSessionEnabled(enable);
    [self applyGroupLeaveNotifyChange:enable
                         failureTitle:@"无法开启退群通知"
                               revert:^{
        WCRRecallNotifySetLeaveSessionEnabled(!enable);
    }];
    os_log_info(WCRLog(), "group leave notify session changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleGroupLeaveNotifySelf:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    WCRRecallNotifySetLeaveSelfEnabled(enable);
    [self applyGroupLeaveNotifyChange:enable
                         failureTitle:@"无法开启退群通知"
                               revert:^{
        WCRRecallNotifySetLeaveSelfEnabled(!enable);
    }];
    os_log_info(WCRLog(), "group leave notify self changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)editGroupLeaveTemplate:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"自定义退群格式";
    alert.informativeText =
        @"可用变量：{name} 群昵称（有用户名时可以点开资料页）　{time} 逃离时间（精确到秒）\n"
        @"{wxid} 对方用户名　{group} 群 ID\n"
        @"灰色气泡由微信渲染，无法改字体颜色，可用 emoji 增色。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"恢复默认"];
    [alert addButtonWithTitle:@"取消"];

    NSTextView *editor = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    editor.string = WCRGroupLeaveStoredTemplate();
    editor.font = [NSFont userFixedPitchFontOfSize:12];
    editor.autoresizingMask = NSViewWidthSizable;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = editor;
    alert.accessoryView = scroll;

    NSModalResponse response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
        WCRGroupLeaveSetStoredTemplate(editor.string);
        os_log_info(WCRLog(), "group leave template updated (%{public}lu chars)",
                    (unsigned long)editor.string.length);
    } else if (response == NSAlertSecondButtonReturn) {
        WCRGroupLeaveSetStoredTemplate(nil);
    }
}

- (void)refreshState {
    WCRMigrateReceiptPreferences();
    WCRUseIndependentMenuChecks(self.antiRevokeParentItem.menu);
    BOOL enabled = [self antiRevokeEnabled];
    BOOL tipEnabled = [self recallTipEnabled];
    BOOL supportsTip = [self currentProfileSupportsRecallTip];
    NSError *error = nil;
    WCRPatchState state = WCRRecallTipIsInstalled()
        ? WCRPatchStateApplied
        : WCRCurrentProcessPatchState(&error);

    NSString *statusLabel = nil;
    NSString *statusDetail = nil;
    const WCRPatchProfile *statusProfile = WCRCurrentProcessProfile(nil);
    BOOL antiRevokeSite = statusProfile && statusProfile->patchAddress != 0;
    if (statusProfile && !antiRevokeSite) {
        // 构建已登记，但防撤回 cbz 对不上。不要报“字节不匹配”或“重试中”。
        statusLabel = enabled ? @"异常" : @"正常";
        statusDetail = @"防撤回未登记";
    } else switch (state) {
        case WCRPatchStateApplied:
            // 防撤回（静默或带提示）已生效，插件工作正常。
            statusLabel = @"正常";
            statusDetail = @"防撤回已生效";
            break;
        case WCRPatchStatePristine:
            statusLabel = enabled ? @"异常" : @"正常";
            statusDetail = enabled ? @"防撤回未生效，重试中" : @"防撤回已关闭";
            break;
        case WCRPatchStateInvalidBytes:
            statusLabel = @"异常";
            statusDetail = @"补丁点字节不匹配";
            break;
        case WCRPatchStateUnavailable:
        default:
            statusLabel = @"异常";
            statusDetail = error.localizedDescription ?: @"不支持当前微信构建";
            break;
    }
    if (self.versionItem && self.versionTitlePrefix) {
        self.versionItem.title = [self.versionTitlePrefix
            stringByAppendingFormat:@"（%@）", statusLabel];
        self.versionItem.toolTip = statusDetail
            ? [NSString stringWithFormat:@"插件运行情况：%@（%@）", statusLabel, statusDetail]
            : nil;
    }

    // 未登记防撤回时，开着的开关仍要能关掉；关掉之后置灰，避免再点开去写不存在的补丁。
    // 完全没有版本配置时保持置灰。
    BOOL available = !statusProfile ? NO
        : (antiRevokeSite ? (state != WCRPatchStateUnavailable) : enabled);
    self.toggleItem.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.toggleItem.enabled = available;
    self.antiRevokeParentItem.enabled = available;
    self.tipItem.state = tipEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.tipItem.enabled = supportsTip && enabled && available;
    self.contentItem.state = [self recallContentEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    self.contentItem.enabled = tipEnabled && supportsTip && enabled;
    self.templateItem.enabled = tipEnabled && supportsTip && enabled;
    const WCRPatchProfile *notifyProfile = WCRCurrentProcessProfile(nil);
    BOOL notifyAvailable = enabled && WCRRecallNotifySupportsProfile(notifyProfile);
    BOOL originalForward = WCRRecallNotifySupportsOriginalForward(notifyProfile);
    self.recallNotifyItem.state = WCRRecallNotifyMasterEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyItem.enabled = notifyAvailable;
    // 子项在总开关关闭时仍可勾，方便先选好去向。真正发送还要总开关打开。
    self.recallNotifySelfItem.state = WCRRecallNotifySelfEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyTargetItem.title = [NSString stringWithFormat:@"接收会话：%@",
        WCRRecallNotifyTargetLabel()];
    NSString *targetSession = WCRRecallNotifyTargetSession();
    self.recallNotifyTargetItem.toolTip = [NSString stringWithFormat:@"接收会话为%@。\n%@",
        targetSession.length ? targetSession : @"自己",
        originalForward ? @"文字直接发送，其他支持的类型调用微信转发。" : @"当前版本仅发送文字通知。"];
    self.recallNotifyTargetItem.enabled = YES;
    self.recallNotifySessionItem.state = WCRRecallNotifySessionEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyForwardItem.state = WCRRecallNotifyForwardSelfEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifySelfItem.enabled = notifyAvailable;
    self.recallNotifySessionItem.enabled = notifyAvailable;
    self.recallNotifyForwardItem.enabled = notifyAvailable;
    self.recallNotifyForwardItem.title = originalForward ? @"转发原消息给自己" : @"仅转发文字原文给自己";
    self.recallNotifyTemplateItem.enabled = notifyAvailable;
    self.recallNotifyContactsItem.state = WCRContactNameNotifyEnabled()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyContactsItem.enabled = notifyAvailable;
    self.recallNotifyContactsPickerItem.enabled = YES;
    self.voiceForwardItem.state = [self voiceForwardEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    // 语音转发独立于防撤回。只看当前构建有没有登记气泡菜单入口。
    self.voiceForwardItem.enabled = [self currentProfileSupportsVoiceForward];
    BOOL supportsVoiceAutoText = [self currentProfileSupportsVoiceAutoText];
    BOOL voiceAutoPrivateOn = [self voiceAutoTextPrivateEnabled];
    BOOL voiceAutoGroupOn = [self voiceAutoTextGroupEnabled];
    BOOL voiceAutoIgnoreOn = [self voiceAutoTextIgnoreSelfEnabled];
    NSString *voiceAutoUnsupported = @"当前微信版本还没有登记语音自动转文字";
    self.voiceAutoTextPrivateItem.state = voiceAutoPrivateOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.voiceAutoTextGroupItem.state = voiceAutoGroupOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.voiceAutoTextIgnoreSelfItem.state = voiceAutoIgnoreOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    // 未登记时置灰。已经打开的仍可点，方便关掉写不进去的钩子。
    self.voiceAutoTextPrivateItem.enabled = supportsVoiceAutoText || voiceAutoPrivateOn;
    self.voiceAutoTextGroupItem.enabled = supportsVoiceAutoText || voiceAutoGroupOn;
    self.voiceAutoTextIgnoreSelfItem.enabled = supportsVoiceAutoText || voiceAutoIgnoreOn;
    self.voiceAutoTextPrivateItem.toolTip = supportsVoiceAutoText
        ? @"私聊语音自动使用微信的「转文字」"
        : voiceAutoUnsupported;
    self.voiceAutoTextGroupItem.toolTip = supportsVoiceAutoText
        ? @"群聊语音自动使用微信的「转文字」"
        : voiceAutoUnsupported;
    self.voiceAutoTextIgnoreSelfItem.toolTip = supportsVoiceAutoText
        ? @"打开后，自己发出的语音不会自动转文字"
        : voiceAutoUnsupported;
    self.voiceAutoTextParentItem.state = (voiceAutoPrivateOn || voiceAutoGroupOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.voiceAutoTextParentItem.enabled = supportsVoiceAutoText || voiceAutoPrivateOn ||
                                            voiceAutoGroupOn || voiceAutoIgnoreOn;
    self.voiceAutoTextParentItem.toolTip = supportsVoiceAutoText
        ? @"收到语音后，自动使用微信的「转文字」"
        : voiceAutoUnsupported;
    BOOL supportsMessageRepeat = [self currentProfileSupportsMessageRepeat];
    self.messageRepeatItem.state = (supportsMessageRepeat && [self messageRepeatEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    // 复读依赖已登记构建的长按菜单收口和动作对象布局；未登记构建置灰。
    self.messageRepeatItem.enabled = supportsMessageRepeat;

    BOOL emoticonSaveOn = [self emoticonSaveEnabled];
    BOOL emoticonSaveActive = supportsMessageRepeat && emoticonSaveOn;
    self.emoticonSaveItem.state = emoticonSaveActive
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.emoticonSaveItem.enabled = supportsMessageRepeat || emoticonSaveOn;
    self.emoticonSaveItem.toolTip = @"右键聊天中的表情包，点击「保存本地」即可导出原图或动图";

    BOOL supportsImageToEmoticon = [self currentProfileSupportsImageToEmoticon];
    BOOL imageToEmoticonOn = [self imageToEmoticonEnabled];
    BOOL imageToEmoticonActive = supportsImageToEmoticon && imageToEmoticonOn;
    self.imageToEmoticonItem.state = imageToEmoticonActive
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.imageToEmoticonItem.enabled = supportsImageToEmoticon || imageToEmoticonOn;
    self.imageToEmoticonItem.toolTip = supportsImageToEmoticon
        ? @"右键聊天中的图片，点击「转表情」即可直接作为表情发送到当前会话（不加入表情收藏）"
        : @"当前微信版本暂不支持图片转表情";

    self.emoticonParentItem.state = (emoticonSaveActive || imageToEmoticonActive)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.emoticonParentItem.enabled = supportsMessageRepeat || emoticonSaveOn ||
                                      supportsImageToEmoticon || imageToEmoticonOn;
    self.emoticonParentItem.toolTip = @"表情保存本地、图片转表情";

    BOOL menuIconFillOn = [self menuIconFillEnabled];
    self.menuIconFillItem.state = (supportsMessageRepeat && menuIconFillOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.menuIconFillItem.enabled = supportsMessageRepeat || menuIconFillOn;
    self.menuIconFillItem.toolTip = @"为聊天右键菜单中微信未配置的条目（复制、多选、提醒、访达、另存为等）补齐原生图标，若新版微信已自带可关闭";

    BOOL messageDecryptOn = [self messageDecryptEnabled];
    self.messageDecryptItem.state = (supportsMessageRepeat && messageDecryptOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageDecryptItem.enabled = supportsMessageRepeat || messageDecryptOn;
    self.messageDecryptParentItem.state = self.messageDecryptItem.state;
    self.messageDecryptParentItem.enabled = YES;
    self.messageDecryptParentItem.toolTip = @"可解密 WCRefine 手机版的普通加密文字、图片、视频与文件";
    self.messageDecryptFileItem.enabled = YES;
    self.messageDecryptClipboardItem.enabled = YES;
    BOOL supportsMultiSelect = [self currentProfileSupportsMultiSelectLimit];
    self.multiSelectLimitItem.state = (supportsMultiSelect && [self multiSelectLimitEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.multiSelectLimitItem.enabled = supportsMultiSelect;
    self.multiSelectLimitItem.toolTip = supportsMultiSelect
        ? @"可以选择并转发超过 100 条。提示和条数判断不再读对象里旧的 100。"
        : @"当前微信版本还不支持多选突破 100 条";
    BOOL supportsForwardLimit = [self currentProfileSupportsForwardLimit];
    self.forwardLimitItem.state = (supportsForwardLimit && [self forwardLimitEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.forwardLimitItem.enabled = supportsForwardLimit;
    self.forwardLimitItem.toolTip = supportsForwardLimit
        ? @"转发选择会话不设上限，不再停在 9 个聊天。重新打开转发窗口后生效。"
        : @"当前微信版本还不支持转发突破上限";
    BOOL supportsAutoMerge = [self currentProfileSupportsAutoMerge];
    BOOL autoMergeOn = [self autoMergeEnabled];
    self.autoMergeItem.state = (supportsAutoMerge && autoMergeOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.autoMergeItem.enabled = supportsAutoMerge || autoMergeOn;
    self.autoMergeItem.toolTip = supportsAutoMerge
        ? @"发送 2 张及以上图片或视频时自动显示并默认勾选「发送后合并展示照片」，多图多媒体直接合并发送；仍可手动取消勾选。"
        : @"当前微信版本还不支持自动勾选合并";
    BOOL supportsIDSearch = [self currentProfileSupportsIDSearch];
    BOOL idSearchOn = [self idSearchEnabled];
    self.idSearchItem.state = (supportsIDSearch && idSearchOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.idSearchItem.enabled = supportsIDSearch || idSearchOn;
    self.idSearchItem.toolTip = supportsIDSearch
        ? @"在搜索框直接输入好友 wxid 或群 ID（至少 4 个字符）也能搜出结果，不影响原微信号搜索。"
        : @"当前微信版本还不支持原始 ID 搜索";
    BOOL supportsMessageFold = [self currentProfileSupportsMessageFold];
    BOOL messageFoldOn = [self messageNoFoldEnabled];
    self.messageFoldItem.state = messageFoldOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageFoldItem.enabled = supportsMessageFold || messageFoldOn;
    self.messageFoldItem.toolTip = supportsMessageFold
        ? @"长消息显示全文，不再收成开头几个字和「…更多」。重新进入会话后生效。"
        : @"当前微信版本还不支持禁用消息折叠";
    BOOL supportsCommentRepeat = [self currentProfileSupportsCommentRepeat];
    self.commentRepeatItem.state = (supportsCommentRepeat && [self commentRepeatEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.commentRepeatItem.enabled = supportsCommentRepeat;

    BOOL receiveSupported = WCRAutoReceiveSupportsProfile(statusProfile);
    BOOL privatePackets = receiveSupported && WCRAutoReceiveEnabledForKey(kWCRRedPacketPrivateKey);
    BOOL groupPackets = receiveSupported && WCRAutoReceiveEnabledForKey(kWCRRedPacketGroupKey);
    self.redPacketPrivateItem.state = privatePackets ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketGroupItem.state = groupPackets ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketPrivateItem.enabled = receiveSupported;
    self.redPacketGroupItem.enabled = receiveSupported;
    self.redPacketParentItem.state = (privatePackets || groupPackets) ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketParentItem.enabled = receiveSupported;
    NSString *frontGroup = WCROriginalIDFrontValue();
    BOOL frontIsRedPacketGroup = WCRRedPacketGroupFilterValidGroupID(frontGroup) &&
                                 !WCRPrivateFriendShouldConcealUsername(frontGroup);
    WCRRedPacketGroupFilterMode packetFilterMode = WCRRedPacketGroupFilterCurrentMode();
    NSUInteger packetFilterCount = WCRRedPacketGroupFilterVisibleSessionCount();
    self.redPacketGroupFilterParentItem.enabled = receiveSupported;
    self.redPacketGroupFilterParentItem.state =
        (packetFilterMode != WCRRedPacketGroupFilterModeAll)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketGroupFilterParentItem.title =
        [NSString stringWithFormat:@"群聊生效范围（%@）", WCRRedPacketGroupFilterSummaryText()];
    self.redPacketGroupFilterParentItem.toolTip =
        (packetFilterMode == WCRRedPacketGroupFilterModeAllowList && packetFilterCount == 0)
            ? @"当前为仅指定群聊生效，但尚未选择任何群聊（不会领取群聊红包）"
            : [NSString stringWithFormat:@"当前模式：%@", WCRRedPacketGroupFilterSummaryText()];
    self.redPacketGroupFilterAllItem.enabled = receiveSupported;
    self.redPacketGroupFilterAllItem.state =
        (packetFilterMode == WCRRedPacketGroupFilterModeAll)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketGroupFilterAllowItem.enabled = receiveSupported;
    self.redPacketGroupFilterAllowItem.state =
        (packetFilterMode == WCRRedPacketGroupFilterModeAllowList)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketGroupFilterDenyItem.enabled = receiveSupported;
    self.redPacketGroupFilterDenyItem.state =
        (packetFilterMode == WCRRedPacketGroupFilterModeDenyList)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketGroupFilterPickerItem.enabled = receiveSupported;
    BOOL frontInPacketFilter = frontIsRedPacketGroup &&
                               WCRRedPacketGroupFilterContainsSession(frontGroup);
    self.redPacketGroupFilterCurrentItem.enabled = receiveSupported && frontIsRedPacketGroup;
    self.redPacketGroupFilterCurrentItem.state = frontInPacketFilter
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketGroupFilterCurrentItem.title = frontInPacketFilter
        ? @"当前群聊移出名单" : @"当前群聊加入名单";
    self.redPacketGroupFilterClearItem.enabled = receiveSupported && packetFilterCount > 0;

    BOOL transferSupported = WCRTransferReceiveSupportsProfile(statusProfile);
    BOOL privateTransfers = transferSupported && WCRAutoReceiveEnabledForKey(kWCRTransferPrivateAccountKey);
    BOOL groupTransfers = transferSupported && WCRAutoReceiveEnabledForKey(kWCRTransferGroupAccountKey);
    self.transferPrivateItem.state = privateTransfers ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferGroupItem.state = groupTransfers ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferPrivateItem.enabled = transferSupported;
    self.transferGroupItem.enabled = transferSupported;
    self.transferParentItem.state = (privateTransfers || groupTransfers)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferParentItem.enabled = transferSupported;
    BOOL frontIsTransferGroup = WCRTransferGroupFilterValidGroupID(frontGroup) &&
                                !WCRPrivateFriendShouldConcealUsername(frontGroup);
    WCRTransferGroupFilterMode transferFilterMode = WCRTransferGroupFilterCurrentMode();
    NSUInteger transferFilterCount = WCRTransferGroupFilterVisibleSessionCount();
    self.transferGroupFilterParentItem.enabled = transferSupported;
    self.transferGroupFilterParentItem.state =
        (transferFilterMode != WCRTransferGroupFilterModeAll)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferGroupFilterParentItem.title =
        [NSString stringWithFormat:@"群聊生效范围（%@）", WCRTransferGroupFilterSummaryText()];
    self.transferGroupFilterParentItem.toolTip =
        (transferFilterMode == WCRTransferGroupFilterModeAllowList && transferFilterCount == 0)
            ? @"当前为仅指定群聊生效，但尚未选择任何群聊（不会接收群聊转账）"
            : [NSString stringWithFormat:@"当前模式：%@", WCRTransferGroupFilterSummaryText()];
    self.transferGroupFilterAllItem.enabled = transferSupported;
    self.transferGroupFilterAllItem.state =
        (transferFilterMode == WCRTransferGroupFilterModeAll)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferGroupFilterAllowItem.enabled = transferSupported;
    self.transferGroupFilterAllowItem.state =
        (transferFilterMode == WCRTransferGroupFilterModeAllowList)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferGroupFilterDenyItem.enabled = transferSupported;
    self.transferGroupFilterDenyItem.state =
        (transferFilterMode == WCRTransferGroupFilterModeDenyList)
            ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferGroupFilterPickerItem.enabled = transferSupported;
    BOOL frontInTransferFilter = frontIsTransferGroup &&
                                 WCRTransferGroupFilterContainsSession(frontGroup);
    self.transferGroupFilterCurrentItem.enabled = transferSupported && frontIsTransferGroup;
    self.transferGroupFilterCurrentItem.state = frontInTransferFilter
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferGroupFilterCurrentItem.title = frontInTransferFilter
        ? @"当前群聊移出名单" : @"当前群聊加入名单";
    self.transferGroupFilterClearItem.enabled = transferSupported && transferFilterCount > 0;

    // 自动功能总入口：任一子功能开启就点亮。
    BOOL anyAutomationOn = voiceAutoPrivateOn || voiceAutoGroupOn || autoMergeOn ||
        privatePackets || groupPackets || privateTransfers || groupTransfers;
    self.automationParentItem.state = anyAutomationOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.automationParentItem.toolTip = @"语音自动转文、自动勾选合并、自动领取红包、自动接收转账";
    NSString *packetStatus = WCRAutoReceiveStatusText(NO);
    NSString *transferStatus = WCRAutoReceiveStatusText(YES);
    self.redPacketPrivateItem.toolTip = packetStatus.length
        ? packetStatus : @"收到私聊红包后自动领取";
    self.redPacketGroupItem.toolTip = packetStatus.length
        ? packetStatus : @"收到群聊红包后自动领取";
    self.transferPrivateItem.toolTip = transferStatus.length
        ? transferStatus : @"收到私聊转账后自动收款";
    self.transferGroupItem.toolTip = transferStatus.length
        ? transferStatus : @"收到群聊转账后自动收款";
    NSString *delayTip = [NSString stringWithFormat:@"当前延迟 %lld 毫秒",
        (long long)WCRAutoReceiveDelayMilliseconds()];
    self.autoReceivePacketDelayItem.toolTip = delayTip;
    self.autoReceiveTransferDelayItem.toolTip = delayTip;
    NSString *packetReply = WCRAutoReceiveReplyText(NO);
    self.autoReceivePacketReplyItem.toolTip = packetReply.length
        ? [@"红包自动回复：" stringByAppendingString:packetReply] : @"未启用红包自动回复";
    NSString *transferReply = WCRAutoReceiveReplyText(YES);
    self.autoReceiveTransferReplyItem.toolTip = transferReply.length
        ? [@"转账自动回复：" stringByAppendingString:transferReply] : @"未启用转账自动回复";

    BOOL supportsMessageBlock = [self currentProfileSupportsMessageBlock];
    BOOL messageBlockOn = [self messageBlockEnabled];
    self.messageBlockItem.state = messageBlockOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockItem.enabled = supportsMessageBlock || messageBlockOn;
    self.messageBlockParentItem.state = self.messageBlockItem.state;
    self.messageBlockParentItem.enabled = supportsMessageBlock || messageBlockOn;
    NSString *frontSession = WCROriginalIDFrontValue();
    BOOL frontBlocked = frontSession.length > 0 &&
                        WCRMessageBlockIsSessionBlocked(frontSession);
    self.messageBlockCurrentItem.state = frontBlocked
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockCurrentItem.enabled = supportsMessageBlock && messageBlockOn &&
                                            frontSession.length > 0;
    self.messageBlockPickerItem.enabled = supportsMessageBlock;
    NSUInteger blockedCount = WCRMessageBlockSessions().count;
    self.messageBlockPickerItem.toolTip = blockedCount == 0
        ? @"从最近会话里勾选联系人或群，也可以手填用户名"
        : [NSString stringWithFormat:@"已屏蔽 %lu 个会话", (unsigned long)blockedCount];
    BOOL allMessageTypes = WCRMessageBlockSelectedTypes().count == 0;
    self.messageBlockAllTypesItem.state = allMessageTypes
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockAllTypesItem.enabled = supportsMessageBlock;
    NSArray<NSString *> *selectedTypes = WCRMessageBlockSelectedTypes();
    for (NSMenuItem *row in self.messageBlockTypeItems) {
        NSString *key = [row.representedObject isKindOfClass:[NSString class]]
            ? row.representedObject : @"";
        BOOL typeOn = allMessageTypes || [selectedTypes containsObject:key];
        row.state = typeOn ? NSControlStateValueOn : NSControlStateValueOff;
        row.enabled = supportsMessageBlock;
    }
    self.messageBlockTypeParentItem.enabled = supportsMessageBlock;
    self.messageBlockTypeParentItem.toolTip =
        [NSString stringWithFormat:@"当前：%@。单独指定的人在「已屏蔽会话」里改。",
            WCRMessageBlockTypeSummary()];
    self.messageBlockShowTipItem.state = WCRMessageBlockShowTip()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockShowTipItem.enabled = supportsMessageBlock;
    self.messageBlockShowTipItem.toolTip = WCRMessageBlockShowTip()
        ? @"被屏蔽的消息会变成一条灰字提示，写进这个会话。"
        : @"关闭时直接丢掉，会话里不留痕迹。";
    if (frontSession.length == 0) {
        self.messageBlockCurrentItem.title = @"屏蔽当前会话（未选择）";
        self.messageBlockCurrentItem.toolTip = @"先打开一个联系人或群聊";
    } else {
        NSString *frontName = WCRContactNameDisplay(frontSession);
        if (frontName.length == 0) frontName = frontSession;
        self.messageBlockCurrentItem.title = @"屏蔽当前会话";
        self.messageBlockCurrentItem.toolTip = [NSString stringWithFormat:
            @"%@\n%@", frontName, frontSession];
    }
    BOOL supportsPrivateFriend = [self currentProfileSupportsPrivateFriend];
    BOOL pfEnabled = WCRPrivateFriendIsEnabled();
    BOOL pfLocked = WCRPrivateFriendIsLocked();
    BOOL pfHidden = WCRPrivateFriendAreHidden();
    BOOL reveal = self.privateFriendStealthRevealed ||
        ((NSEvent.modifierFlags & NSEventModifierFlagOption) != 0);
    BOOL wasHidden = self.privateFriendItem.hidden;
    if (supportsPrivateFriend && pfHidden && WCRPrivateFriendHideMenuWhenLocked() && !reveal) {
        self.privateFriendItem.hidden = YES;
    } else {
        self.privateFriendItem.hidden = NO;
    }
    if (wasHidden != self.privateFriendItem.hidden && self.privateFriendItem.menu) {
        [self.privateFriendItem.menu itemChanged:self.privateFriendItem];
    }
    if (!supportsPrivateFriend && pfEnabled) {
        self.privateFriendItem.title = @"私密好友（当前版本未适配，未隐藏）";
        self.privateFriendItem.toolTip = @"当前微信构建尚未适配私密好友隐藏钩子，私密好友当前未被隐藏";
        self.privateFriendEnableItem.enabled = YES;
        self.privateFriendEnableItem.toolTip = @"当前微信构建尚未适配私密好友隐藏钩子，可点击关闭";
    } else if (!supportsPrivateFriend && !pfEnabled) {
        self.privateFriendItem.title = @"私密好友";
        self.privateFriendItem.toolTip = @"当前微信构建尚未适配私密好友隐藏钩子";
        self.privateFriendEnableItem.enabled = NO;
        self.privateFriendEnableItem.toolTip = @"当前微信构建尚未适配私密好友隐藏钩子";
    } else {
        if (!pfEnabled) {
            self.privateFriendItem.title = @"私密好友";
        } else if (pfHidden) {
            self.privateFriendItem.title = @"私密好友（已隐藏）";
        } else {
            self.privateFriendItem.title = @"私密好友（已解锁）";
        }
        self.privateFriendItem.toolTip = @"隐藏指定私密好友会话、通讯录、搜索结果与消息通知，支持搜索框输入密码解锁";
        self.privateFriendEnableItem.enabled = YES;
        self.privateFriendEnableItem.toolTip = @"开启后自动隐藏已选私密好友；关闭需验证密友密码或 Touch ID";
    }
    self.privateFriendEnableItem.state = (supportsPrivateFriend && pfEnabled)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.privateFriendItem.state = self.privateFriendEnableItem.state;
    self.privateFriendItem.enabled = YES;
    self.privateFriendLockItem.title = pfLocked ? @"解锁私密好友…" : @"立即锁定隐藏";
    self.privateFriendLockItem.enabled = supportsPrivateFriend && pfEnabled;
    self.privateFriendManagerItem.enabled = YES;
    self.privateFriendImportFileItem.enabled = YES;
    self.privateFriendImportTextItem.enabled = YES;
    self.privateFriendExportItem.enabled = YES;
    self.privateFriendPasswordItem.enabled = YES;
    self.privateFriendDisablePasswordItem.enabled = YES;
    self.privateFriendStatusItem.enabled = YES;

    self.avatarToggleItem.state = [self avatarRoundEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    // 容器行也要反映开关状态（用户期望：开启即打勾）。
    self.avatarParentItem.state = [self avatarRoundEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    self.antiRevokeParentItem.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    // 圆角头像开关始终可点：已登记构建会装形状钩子，未登记构建只保存偏好。
    self.avatarToggleItem.enabled = YES;
    NSInteger avatarRadius = WCRAvatarRoundRadiusPercent();
    for (NSMenuItem *row in self.avatarSubmenu.itemArray) {
        if (row.action != @selector(setAvatarRadiusFromMenu:)) continue;
        row.state = [row.representedObject integerValue] == avatarRadius
            ? NSControlStateValueOn : NSControlStateValueOff;
    }
    self.groupLeaveItem.state = [self groupLeaveEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    self.screenCaptureItem.state = [self screenCaptureBypassEnabled]
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.screenCaptureItem.enabled = YES;
    self.autoUpdateItem.state = [self autoUpdateDisabled]
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.autoUpdateItem.enabled = YES;
    // 退群监控复用消息捕获的收口 Hook，只在登记了收口几何信息的构建上可用
    // （与语音转发同一门控策略：没有登记就置灰，绝不猜测地址）。
    BOOL supportsGroupLeave = [self currentProfileSupportsGroupLeave];
    BOOL groupLeaveOn = [self groupLeaveEnabled];
    // 构建还不支持时，已经打开的开关仍要能关掉。置灰会把点击直接吃掉。
    self.groupLeaveItem.enabled = supportsGroupLeave || groupLeaveOn;
    self.groupLeaveParentItem.state = self.groupLeaveItem.state;
    self.groupLeaveParentItem.enabled = supportsGroupLeave || groupLeaveOn;
    self.groupLeaveTemplateItem.enabled = supportsGroupLeave;
    BOOL groupLeaveNotifyAvailable = [self groupLeaveEnabled] && supportsGroupLeave &&
                                     WCRRecallNotifySupportsProfile(notifyProfile);
    self.groupLeaveNotifySessionItem.state = WCRRecallNotifyLeaveSessionEnabled()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.groupLeaveNotifySelfItem.state = WCRRecallNotifyLeaveSelfEnabled()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.groupLeaveNotifySessionItem.enabled = groupLeaveNotifyAvailable;
    self.groupLeaveNotifySelfItem.enabled = groupLeaveNotifyAvailable;
    BOOL supportsOriginalID = [self currentProfileSupportsOriginalID];
    self.originalIDToggleItem.state = (supportsOriginalID && [self originalIDEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.originalIDToggleItem.enabled = supportsOriginalID;
    self.originalIDParentItem.state = self.originalIDToggleItem.state;
    self.petSizeItem.enabled = supportsOriginalID;
    if (self.petSizeSlider) {
        self.petSizeSlider.enabled = supportsOriginalID;
        CGFloat size = WCRFloatingIDFontSize();
        if (fabs(self.petSizeSlider.doubleValue - size) >= 0.5) {
            self.petSizeSlider.doubleValue = size;
        }
        NSView *value = [self.petSizeSlider.superview viewWithTag:91];
        if ([value isKindOfClass:[NSTextField class]]) {
            ((NSTextField *)value).stringValue = [NSString stringWithFormat:@"%.0f", size];
        }
    }
    self.petHueItem.enabled = supportsOriginalID;
    if (self.petHueSlider) {
        self.petHueSlider.enabled = supportsOriginalID;
        CGFloat hue = WCRFloatingIDHue();
        if (fabs(self.petHueSlider.doubleValue - hue) >= 0.5) {
            self.petHueSlider.doubleValue = hue;
        }
        self.petHueSwatch.fillColor = WCRFloatingIDHueColor(hue);
    }
    // 其他应用的对号在跟踪结束后再写。reflect 会按 item.state 覆盖，
    // 而跟踪期间系统会把刚写上的 state 拨回去，点了就像没反应。
    [self refreshPersistentMenuItemViews];
    [self refreshOtherApps];
}

- (void)refreshOtherApps {
    for (NSMenuItem *row in self.otherAppItems) {
        NSString *identifier = [row.representedObject isKindOfClass:[NSString class]]
            ? row.representedObject : nil;
        const WCROtherAppSpec *spec = WCROtherAppSpecForIdentifier(identifier);
        if (!spec) continue;
        BOOL installed = WCROtherAppIsInstalled(spec);
        BOOL on = installed && WCROtherAppEnabled(spec);
        // 不写 row.state。菜单跟踪里系统会把这次赋值拨回打开前的值，
        // 随后 reflect 再抄回来，新勾上的一行就一直是空的。
        if ([row.view isKindOfClass:[WCRPersistentMenuItemRow class]]) {
            WCRPersistentMenuItemRow *view = (WCRPersistentMenuItemRow *)row.view;
            view.checked = on;
            [view setNeedsDisplay:YES];
            [view displayIfNeeded];
        }
        row.enabled = installed;
        row.toolTip = WCROtherAppTooltip(spec);
    }
    self.otherAppsParentItem.enabled = YES;
    self.otherAppsParentItem.toolTip = @"把勾选的应用加进微信转发里的「其他应用」。";
    NSError *syncError = nil;
    if (![self WCR_syncOtherApps:&syncError] && syncError) {
        os_log_error(WCRLog(), "other apps sync: %{public}@", syncError.localizedDescription);
    }
}

- (BOOL)WCR_syncOtherApps:(NSError **)error {
    return WCROtherAppsRequestSyncIfSelectionChanged(error);
}

- (void)showFailureTitle:(NSString *)title error:(NSError *)error {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = title;
    alert.informativeText = error.localizedDescription ?: @"未知错误";
    [alert runModal];
}

- (void)toggleAntiRevoke:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    NSError *error = nil;
    BOOL ok = NO;
    if (enable) {
        [self setAntiRevokeEnabled:YES];
        ok = [self applyConfiguredMode:&error];
    } else {
        NSError *tipError = nil;
        if (!WCRRecallTipUninstall(&tipError)) {
            error = tipError;
        } else {
            ok = WCRRestoreAntiRevokePatch(&error);
            if (ok) [self setAntiRevokeEnabled:NO];
            // 收口 Hook 是否保留（退群监控/原始 ID 记录可能仍需要）由 sync 裁决。
            [self syncMessageCapture:nil];
        }
    }

    if (!ok) {
        if (enable) [self setAntiRevokeEnabled:NO];
        [self showFailureTitle:enable ? @"无法开启防撤回" : @"无法恢复微信行为" error:error];
        [self refreshState];
        return;
    }

    [self refreshState];
    os_log_info(WCRLog(), "anti-revoke changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleRecallTip:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setRecallTipEnabled:enable];
    NSError *error = nil;
    if ([self antiRevokeEnabled] && ![self applyConfiguredMode:&error]) {
        // 失败时恢复原偏好，避免“开关已关但 Hook 仍在”的不一致。
        [self setRecallTipEnabled:!enable];
        [self syncMessageCapture:nil];
        [self showFailureTitle:@"显示撤回提示切换失败" error:error];
    }
    [self refreshState];
}

- (void)toggleRecallContent:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    // 提示文案在每次撤回到达时实时读取默认值，这里只需保存，无需重装补丁。
    [self setRecallContentEnabled:enable];
    [self refreshState];
}

- (void)editRecallTemplate:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"自定义撤回格式";
    alert.informativeText =
        @"可用变量：{name} 撤回人　{time} 撤回时间（秒）　{content} 内容（前 20 字）\n"
        @"{wxid} 对方 wxid　{session} 会话 ID　{group} 群名\n"
        @"关闭“显示撤回内容”时，含 {content} 的整行会被去掉。读不到群名时，含 {group} 的整行也会去掉。\n"
        @"灰色气泡由微信渲染，无法改字体颜色，可用 emoji 增色。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"恢复默认"];
    [alert addButtonWithTitle:@"取消"];

    NSTextView *editor = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    editor.string = WCRRecallTipStoredTemplate();
    editor.font = [NSFont userFixedPitchFontOfSize:12];
    editor.autoresizingMask = NSViewWidthSizable;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = editor;
    alert.accessoryView = scroll;

    NSModalResponse response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
        WCRRecallTipSetStoredTemplate(editor.string);
        os_log_info(WCRLog(), "recall tip template updated (%{public}lu chars)",
                    (unsigned long)editor.string.length);
    } else if (response == NSAlertSecondButtonReturn) {
        WCRRecallTipSetStoredTemplate(nil);
    }
}

- (void)applyRecallNotifyChange:(BOOL)enabling
                   failureTitle:(NSString *)title
                         revert:(void (^)(void))revert {
    if (enabling && [self antiRevokeEnabled] && WCRRecallNotifyWantsCapture()) {
        NSError *error = nil;
        if (!WCRRecallNotifyPrepare(&error)) {
            NSString *message = error.localizedDescription ?: @"";
            if (![message containsString:@"尚未加载"]) {
                if (revert) revert();
                [self syncMessageCapture:nil];
                [self showFailureTitle:title error:error];
                [self refreshState];
                return;
            }
        }
    }
    [self syncMessageCapture:nil];
    [self refreshState];
}

- (void)toggleRecallNotify:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    WCRRecallNotifySetMasterEnabled(enable);
    [self applyRecallNotifyChange:enable failureTitle:@"无法开启撤回消息通知" revert:^{
        WCRRecallNotifySetMasterEnabled(NO);
    }];
    os_log_info(WCRLog(), "recall notify changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleRecallNotifySelf:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    WCRRecallNotifySetSelfEnabled(enable);
    [self applyRecallNotifyChange:enable && WCRRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        WCRRecallNotifySetSelfEnabled(!enable);
    }];
}

- (void)selectRecallNotifyTarget:(NSMenuItem *)sender {
    NSString *value = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (!WCRRecallNotifySetTargetSession(value.length ? value : nil)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"接收会话无效";
        alert.informativeText = @"请选择最近会话，或输入 wxid / 数字@chatroom。";
        [alert runModal];
        return;
    }
    WCRConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(WCRLog(), "recall notify target changed (%{public}lu chars)",
                (unsigned long)value.length);
}

- (void)promptRecallNotifyTarget:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"选择接收会话";
    alert.informativeText = [NSString stringWithFormat:@"输入 wxid 或数字@chatroom。留空恢复“通知给自己”。\n%@",
        WCRRecallNotifySupportsOriginalForward(WCRCurrentProcessProfile(nil))
            ? @"文字撤回直接发送文字通知，其他支持的类型调用微信转发。"
            : @"当前版本仅发送文字通知。"];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];

    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 24)];
    field.placeholderString = @"例如 wxid_abcde 或 123456@chatroom";
    field.stringValue = WCRRecallNotifyTargetSession();
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    if (!WCRRecallNotifySetTargetSession(field.stringValue)) {
        NSAlert *errorAlert = [[NSAlert alloc] init];
        errorAlert.alertStyle = NSAlertStyleWarning;
        errorAlert.messageText = @"接收会话无效";
        errorAlert.informativeText = @"需要 5 到 128 位的 wxid，或数字@chatroom。文件传输助手不能作为目标。";
        [errorAlert runModal];
        return;
    }
    WCRConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(WCRLog(), "recall notify target entered manually");
}

- (void)toggleRecallNotifySession:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    WCRRecallNotifySetSessionEnabled(enable);
    [self applyRecallNotifyChange:enable && WCRRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        WCRRecallNotifySetSessionEnabled(!enable);
    }];
}

- (void)toggleNotifyContacts:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    WCRContactNameSetNotifyEnabled(enable);
    WCRConfigStoreBumpRevision();
    [self applyRecallNotifyChange:enable && WCRRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        WCRContactNameSetNotifyEnabled(!enable);
        WCRConfigStoreBumpRevision();
    }];
    os_log_info(WCRLog(), "recall notify contacts changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)presentNotifyContacts:(id)sender {
    (void)sender;
    WCRContactPickerPresentForNotify();
}

- (void)exportConfig:(id)sender {
    (void)sender;
    WCRConfigStorePresentExport(kWCRPluginVersion);
}

- (void)importConfig:(id)sender {
    (void)sender;
    WCRConfigStorePresentImport();
}

- (void)toggleRecallNotifyForward:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    WCRRecallNotifySetForwardSelfEnabled(enable);
    [self applyRecallNotifyChange:enable && WCRRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        WCRRecallNotifySetForwardSelfEnabled(!enable);
    }];
}

- (void)editRecallNotifyTemplate:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"自定义通知格式";
    alert.informativeText =
        @"这条通知和灰色撤回提示是两套文案。\n"
        @"可用变量：{name} 撤回人　{time} 撤回时间　{content} 完整内容\n"
        @"{wxid} 对方 wxid　{session} 会话 ID　{group} 群名\n"
        @"内容为空时，含 {content} 的整行会被去掉。读不到群名时，含 {group} 的整行也会去掉。内容不会截成 20 字。\n"
        @"需要同时打开「显示撤回提示」。文字通知要等开关打开后，有一条文字消息经过收口，才能发出。\n"
        @"“通知给自己”收到文字撤回时直接发这条文字；图片、语音等支持类型改为微信官方转发。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"恢复默认"];
    [alert addButtonWithTitle:@"取消"];

    NSTextView *editor = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    editor.string = WCRRecallNotifyStoredTemplate();
    editor.font = [NSFont userFixedPitchFontOfSize:12];
    editor.autoresizingMask = NSViewWidthSizable;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = editor;
    alert.accessoryView = scroll;

    NSModalResponse response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
        WCRRecallNotifySetStoredTemplate(editor.string);
        os_log_info(WCRLog(), "recall notice template updated (%{public}lu chars)",
                    (unsigned long)editor.string.length);
    } else if (response == NSAlertSecondButtonReturn) {
        WCRRecallNotifySetStoredTemplate(nil);
    }
}

- (void)toggleVoiceForward:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setVoiceForwardEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncVoiceForward:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setVoiceForwardEnabled:NO];
            [self syncVoiceForward:nil];
            [self showFailureTitle:@"无法开启语音转发" error:error];
        } else if (!enable) {
            [self setVoiceForwardEnabled:YES];
            [self showFailureTitle:@"无法关闭语音转发" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "voice forward changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)setVoiceAutoTextEnabled:(BOOL)enabled forKey:(NSString *)key {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:key];
}

- (void)toggleVoiceAutoTextKey:(NSString *)key
                        sender:(NSMenuItem *)sender
                     onFailure:(NSString *)onFailure
                    offFailure:(NSString *)offFailure {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setVoiceAutoTextEnabled:enable forKey:key];
    NSError *error = nil;
    BOOL ok = [self syncVoiceAutoText:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setVoiceAutoTextEnabled:NO forKey:key];
            [self syncVoiceAutoText:nil];
            [self showFailureTitle:onFailure error:error];
        } else if (!enable) {
            [self setVoiceAutoTextEnabled:YES forKey:key];
            [self showFailureTitle:offFailure error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "voice auto text %{public}@ enabled=%{public}d ok=%{public}d",
                key, enable ? 1 : 0, ok ? 1 : 0);
}

- (void)toggleVoiceAutoTextPrivate:(NSMenuItem *)sender {
    [self toggleVoiceAutoTextKey:kWCRVoiceAutoTextPrivateEnabledKey
                          sender:sender
                       onFailure:@"无法开启私聊语音自动转文字"
                      offFailure:@"无法关闭私聊语音自动转文字"];
}

- (void)toggleVoiceAutoTextGroup:(NSMenuItem *)sender {
    [self toggleVoiceAutoTextKey:kWCRVoiceAutoTextGroupEnabledKey
                          sender:sender
                       onFailure:@"无法开启群聊语音自动转文字"
                      offFailure:@"无法关闭群聊语音自动转文字"];
}

- (void)toggleVoiceAutoTextIgnoreSelf:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setVoiceAutoTextEnabled:enable forKey:kWCRVoiceAutoTextIgnoreSelfEnabledKey];
    [self refreshState];
    os_log_info(WCRLog(), "voice auto text ignore-self enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageRepeat:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setMessageRepeatEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageRepeat:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageRepeatEnabled:NO];
            [self syncMessageRepeat:nil];
            [self showFailureTitle:@"无法开启消息复读" error:error];
        } else if (!enable) {
            [self setMessageRepeatEnabled:YES];
            [self showFailureTitle:@"无法关闭消息复读" error:error];
        }
    }
    [self syncMessageCapture:nil];
    [self refreshState];
    os_log_info(WCRLog(), "message repeat changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleEmoticonSave:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setEmoticonSaveEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncEmoticonSave:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setEmoticonSaveEnabled:NO];
            [self syncEmoticonSave:nil];
            [self showFailureTitle:@"无法开启表情保存本地" error:error];
        } else if (!enable) {
            [self setEmoticonSaveEnabled:YES];
            [self showFailureTitle:@"无法关闭表情保存本地" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "emoticon save changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleImageToEmoticon:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setImageToEmoticonEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncImageToEmoticon:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setImageToEmoticonEnabled:NO];
            [self syncImageToEmoticon:nil];
            [self showFailureTitle:@"无法开启图片转表情" error:error];
        } else if (!enable) {
            [self setImageToEmoticonEnabled:YES];
            [self showFailureTitle:@"无法关闭图片转表情" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "image to emoticon changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMenuIconFill:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setMenuIconFillEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMenuIconFill:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMenuIconFillEnabled:NO];
            [self syncMenuIconFill:nil];
            [self showFailureTitle:@"无法开启补全菜单图标" error:error];
        } else if (!enable) {
            [self setMenuIconFillEnabled:YES];
            [self showFailureTitle:@"无法关闭补全菜单图标" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "menu icon fill changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageDecrypt:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setMessageDecryptEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageDecrypt:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageDecryptEnabled:NO];
            [self syncMessageDecrypt:nil];
            [self showFailureTitle:@"无法开启消息解密" error:error];
            [self refreshState];
            return;
        } else if (!enable) {
            [self setMessageDecryptEnabled:YES];
            [self showFailureTitle:@"无法关闭消息解密" error:error];
            [self refreshState];
            return;
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "message decrypt changed enabled=%{public}d", enable ? 1 : 0);

    if (enable) {
        NSMenu *root = sender.menu;
        if (root) {
            while (root.supermenu) root = root.supermenu;
            [root cancelTracking];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSAlert *alert = [[NSAlert alloc] init];
            alert.alertStyle = NSAlertStyleInformational;
            alert.messageText = @"已启用消息解密";
            alert.informativeText =
                @"可以解密 WCRefine 手机版的普通加密文件与消息（文字、图片、视频、文件）。\n\n"
                @"使用方式：\n"
                @"• 聊天中右键点击加密文字或已下载的加密文件，选择「解密」\n"
                @"• 或在「启用消息解密 → 解密本地文件…」中直接选取本地加密文件\n\n"
                @"注：指定用户加密与密码加密仅支持在手机端解密。";
            [alert addButtonWithTitle:@"好"];
            [alert runModal];
        });
    }
}

- (void)decryptLocalFile:(id)sender {
    (void)sender;
    WCRMessageDecryptPresentOpenFilePanel();
}

- (void)decryptClipboardText:(id)sender {
    (void)sender;
    WCRMessageDecryptPresentClipboardText();
}

- (void)toggleMultiSelectLimit:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setMultiSelectLimitEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMultiSelectLimit:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMultiSelectLimitEnabled:NO];
            [self syncMultiSelectLimit:nil];
            [self showFailureTitle:@"无法开启多选突破" error:error];
        } else if (!enable) {
            [self setMultiSelectLimitEnabled:YES];
            if (![self syncMultiSelectLimit:nil]) {
                [self setMultiSelectLimitEnabled:NO];
                [self syncMultiSelectLimit:nil];
            }
            [self showFailureTitle:@"无法关闭多选突破" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "multi-select limit changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleForwardLimit:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setForwardLimitEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncForwardLimit:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setForwardLimitEnabled:NO];
            [self syncForwardLimit:nil];
            [self showFailureTitle:@"无法开启转发突破上限" error:error];
        } else if (!enable) {
            [self setForwardLimitEnabled:YES];
            if (![self syncForwardLimit:nil]) {
                [self setForwardLimitEnabled:NO];
                [self syncForwardLimit:nil];
            }
            [self showFailureTitle:@"无法关闭转发突破上限" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "forward limit changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleAutoMerge:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setAutoMergeEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncAutoMerge:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setAutoMergeEnabled:NO];
            [self syncAutoMerge:nil];
            [self showFailureTitle:@"无法开启自动勾选合并" error:error];
        } else if (!enable) {
            [self setAutoMergeEnabled:YES];
            if (![self syncAutoMerge:nil]) {
                [self setAutoMergeEnabled:NO];
                [self syncAutoMerge:nil];
            }
            [self showFailureTitle:@"无法关闭自动勾选合并" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "auto merge changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleIDSearch:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setIDSearchEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncIDSearch:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setIDSearchEnabled:NO];
            [self syncIDSearch:nil];
            [self showFailureTitle:@"无法开启原始 ID 搜索" error:error];
        } else if (!enable) {
            [self setIDSearchEnabled:YES];
            [self showFailureTitle:@"无法关闭原始 ID 搜索" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "id search changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageFold:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setMessageNoFoldEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageFold:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageNoFoldEnabled:NO];
            [self syncMessageFold:nil];
            [self showFailureTitle:@"无法开启禁用消息折叠" error:error];
        } else if (!enable) {
            [self setMessageNoFoldEnabled:YES];
            if (![self syncMessageFold:nil]) {
                [self setMessageNoFoldEnabled:NO];
                [self syncMessageFold:nil];
            }
            [self showFailureTitle:@"无法关闭禁用消息折叠" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "message fold changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleCommentRepeat:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setCommentRepeatEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncCommentRepeat:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setCommentRepeatEnabled:NO];
            [self syncCommentRepeat:nil];
            [self showFailureTitle:@"无法开启友圈评论复读" error:error];
        } else if (!enable) {
            [self setCommentRepeatEnabled:YES];
            [self showFailureTitle:@"无法关闭友圈评论复读" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "comment repeat changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageBlock:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setMessageBlockEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageBlock:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageBlockEnabled:NO];
            [self syncMessageBlock:nil];
            [self showFailureTitle:@"无法开启消息屏蔽" error:error];
        } else if (!enable) {
            [self setMessageBlockEnabled:YES];
            [self syncMessageBlock:nil];
            if (!WCRMessageBlockIsInstalled()) {
                [self setMessageBlockEnabled:NO];
                [self syncMessageBlock:nil];
            }
            [self showFailureTitle:@"无法关闭消息屏蔽" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "message block changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)presentMessageBlockPicker:(id)sender {
    (void)sender;
    WCRMessageBlockPresentPicker();
}

- (void)toggleMessageBlockAllTypes:(NSMenuItem *)sender {
    if (WCRMenuItemChecked(sender)) {
        WCRMessageBlockSetSelectedTypes(@[kWCRMessageBlockTypeText]);
    } else {
        WCRMessageBlockSetSelectedTypes(@[]);
    }
    WCRConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleMessageBlockType:(NSMenuItem *)sender {
    NSString *key = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (key.length == 0) return;
    BOOL turnOn = !WCRMenuItemChecked(sender);
    NSMutableArray<NSString *> *selected = [WCRMessageBlockSelectedTypes() mutableCopy];
    if (selected.count == 0) selected = [WCRMessageBlockAllTypeKeys() mutableCopy];
    if (turnOn) {
        if (![selected containsObject:key]) [selected addObject:key];
    } else {
        [selected removeObject:key];
    }
    WCRMessageBlockSetSelectedTypes(selected);
    WCRConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleCurrentSessionMessageBlock:(NSMenuItem *)sender {
    (void)sender;
    if (![self messageBlockEnabled]) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = @"先启用消息屏蔽";
        alert.informativeText = @"先打开「启用消息屏蔽」，再选择要屏蔽的会话。";
        [alert runModal];
        return;
    }
    NSString *session = WCROriginalIDFrontValue();
    if (session.length == 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = @"当前没有打开的聊天";
        alert.informativeText = @"先打开要屏蔽的联系人或群，再回来点这一项。";
        [alert runModal];
        return;
    }
    BOOL blocked = WCRMessageBlockIsSessionBlocked(session);
    if (!WCRMessageBlockSetSessionBlocked(session, !blocked)) {
        [self showFailureTitle:@"无法保存消息屏蔽设置"
                         error:[NSError errorWithDomain:@"WCRefineMac.MessageBlock"
                                                   code:2
                                               userInfo:@{NSLocalizedDescriptionKey:
                                                   @"会话 ID 无效，或屏蔽列表已达到上限。"}]];
        return;
    }
    WCRConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(WCRLog(), "message block session changed blocked=%{public}d", blocked ? 0 : 1);
}

- (void)applySessionTypeChecksInMenu:(NSMenu *)menu session:(NSString *)session {
    BOOL custom = WCRMessageBlockSessionUsesCustomTypes(session);
    NSArray<NSString *> *customTypes = custom ? WCRMessageBlockCustomTypesForSession(session) : nil;
    BOOL globalAll = WCRMessageBlockSelectedTypes().count == 0;
    NSArray<NSString *> *globalTypes = WCRMessageBlockSelectedTypes();
    for (NSMenuItem *item in menu.itemArray) {
        if (item.action == @selector(toggleMessageBlockSessionFollowGlobal:)) {
            item.state = custom ? NSControlStateValueOff : NSControlStateValueOn;
        } else if (item.action == @selector(toggleMessageBlockSessionType:)) {
            NSString *key = [item.representedObject isKindOfClass:[NSDictionary class]]
                ? item.representedObject[@"type"] : @"";
            BOOL on = custom ? [customTypes containsObject:key]
                             : (globalAll || [globalTypes containsObject:key]);
            item.state = on ? NSControlStateValueOn : NSControlStateValueOff;
        } else {
            continue;
        }
        if ([item.view isKindOfClass:[WCRPersistentMenuItemRow class]]) {
            [(WCRPersistentMenuItemRow *)item.view reflectItemState];
        }
    }
}

- (void)unblockMessageBlockSession:(NSMenuItem *)sender {
    NSString *session = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (session.length == 0) return;
    if (!WCRMessageBlockSetSessionBlocked(session, NO)) {
        [self showFailureTitle:@"无法取消屏蔽"
                         error:[NSError errorWithDomain:@"WCRefineMac.MessageBlock"
                                                   code:2
                                               userInfo:@{NSLocalizedDescriptionKey:
                                                   @"这个会话没有从名单里去掉。"}]];
        return;
    }
    WCRConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleMessageBlockSessionFollowGlobal:(NSMenuItem *)sender {
    NSString *session = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (session.length == 0) return;
    if (WCRMessageBlockSessionUsesCustomTypes(session)) {
        WCRMessageBlockSetCustomTypesForSession(session, nil);
        WCRConfigStoreBumpRevision();
    }
    [self applySessionTypeChecksInMenu:sender.menu session:session];
}

- (void)toggleMessageBlockSessionType:(NSMenuItem *)sender {
    NSDictionary *info = [sender.representedObject isKindOfClass:[NSDictionary class]]
        ? sender.representedObject : nil;
    NSString *session = [info[@"session"] isKindOfClass:[NSString class]] ? info[@"session"] : @"";
    NSString *key = [info[@"type"] isKindOfClass:[NSString class]] ? info[@"type"] : @"";
    if (session.length == 0 || key.length == 0) return;
    BOOL turnOn = !WCRMenuItemChecked(sender);
    NSMutableArray<NSString *> *selected = nil;
    if (WCRMessageBlockSessionUsesCustomTypes(session)) {
        selected = [WCRMessageBlockCustomTypesForSession(session) mutableCopy] ?: [NSMutableArray array];
    } else if (WCRMessageBlockSelectedTypes().count == 0) {
        selected = [WCRMessageBlockAllTypeKeys() mutableCopy];
    } else {
        selected = [WCRMessageBlockSelectedTypes() mutableCopy];
    }
    if (turnOn) {
        if (![selected containsObject:key]) [selected addObject:key];
    } else {
        [selected removeObject:key];
    }
    WCRMessageBlockSetCustomTypesForSession(session, selected);
    WCRConfigStoreBumpRevision();
    [self applySessionTypeChecksInMenu:sender.menu session:session];
}

- (void)toggleMessageBlockShowTip:(NSMenuItem *)sender {
    WCRMessageBlockSetShowTip(!WCRMenuItemChecked(sender));
    WCRConfigStoreBumpRevision();
    [self refreshState];
}

- (void)clearMessageBlockSessions:(id)sender {
    (void)sender;
    if (WCRMessageBlockSessions().count == 0) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"清空消息屏蔽列表？";
    alert.informativeText = @"会取消所有联系人和群的屏蔽；已经收到的消息不会恢复。";
    [alert addButtonWithTitle:@"清空"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    WCRMessageBlockClearSessions();
    WCRConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(WCRLog(), "message block sessions cleared");
}

#pragma mark - 私密好友

- (void)dismissMenuForSender:(NSMenuItem *)sender {
    NSMenu *root = sender.menu;
    if (!root) return;
    while (root.supermenu) root = root.supermenu;
    [root cancelTracking];
}

- (void)enablePrivateFriendAfterPasswordReady {
    NSError *error = nil;
    if (!WCRPrivateFriendSetEnabled(YES, &error)) {
        [self refreshState];
        [self showFailureTitle:@"无法开启私密好友" error:error];
        return;
    }
    if (![self syncPrivateFriend:&error]) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (!pending) {
            WCRPrivateFriendSetEnabled(NO, nil);
            [self syncPrivateFriend:nil];
            [self refreshState];
            [self showFailureTitle:@"无法开启私密好友" error:error];
            return;
        }
    }
    WCRPrivateFriendRefreshAllUI(YES);
    [self refreshState];
    os_log_info(WCRLog(), "private friend changed enabled=1");
}

- (void)togglePrivateFriend:(NSMenuItem *)sender {
    BOOL enable = !WCRPrivateFriendIsEnabled();
    if (enable) {
        const WCRPatchProfile *profile = WCRCurrentProcessProfile(nil);
        if (!WCRPrivateFriendSupportsProfile(profile)) {
            [self dismissMenuForSender:sender];
            [self refreshState];
            dispatch_async(dispatch_get_main_queue(), ^{
                NSError *unsupported = [NSError errorWithDomain:@"com.wcrefine.mac.private-friend"
                                                           code:1
                                                       userInfo:@{NSLocalizedDescriptionKey :
                                                           @"当前微信构建尚未适配私密好友隐藏钩子。"}];
                [self showFailureTitle:@"无法开启私密好友" error:unsupported];
            });
            return;
        }
        if (!WCRPrivateFriendHasPassword()) {
            [self dismissMenuForSender:sender];
            [self refreshState];
            dispatch_async(dispatch_get_main_queue(), ^{
                WCRPrivateFriendNoteAuthModalBegin();
                NSAlert *prompt = [[NSAlert alloc] init];
                prompt.alertStyle = NSAlertStyleInformational;
                prompt.messageText = @"启用前需先设置密友密码";
                prompt.informativeText = @"私密好友隐藏后可通过微信搜索框输入密码或 Touch ID 解锁。是否现在设置解锁密码？";
                [prompt addButtonWithTitle:@"立即设置密码…"];
                [prompt addButtonWithTitle:@"取消"];
                NSModalResponse resp = [prompt runModal];
                WCRPrivateFriendNoteAuthModalEnd();
                if (resp != NSAlertFirstButtonReturn) {
                    [self refreshState];
                    return;
                }
                WCRPrivateFriendPresentSetPasswordFlowWithCompletion(^(BOOL saved) {
                    if (saved) {
                        [self enablePrivateFriendAfterPasswordReady];
                    } else {
                        [self refreshState];
                    }
                });
            });
            return;
        }
        [self dismissMenuForSender:sender];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self enablePrivateFriendAfterPasswordReady];
        });
        return;
    }

    [self dismissMenuForSender:sender];
    [self refreshState];
    dispatch_async(dispatch_get_main_queue(), ^{
        void (^disableBlock)(void) = ^{
            NSError *error = nil;
            if (!WCRPrivateFriendSetEnabled(NO, &error)) {
                [self refreshState];
                [self showFailureTitle:@"无法关闭私密好友" error:error];
                return;
            }
            if (WCRPrivateFriendHooksAreInstalled()) {
                WCRPrivateFriendRefreshAllUI(NO);
            }
            [self syncPrivateFriend:nil];
            WCRPrivateFriendShowHUDToast(@"私密好友已关闭", YES);
            [self refreshState];
            os_log_info(WCRLog(), "private friend changed enabled=0");
        };
        if (WCRPrivateFriendHasPassword()) {
            WCRPrivateFriendPresentAuthPrompt(@"关闭私密好友保护前，请先验证身份", ^(BOOL authenticated) {
                if (!authenticated) {
                    [self refreshState];
                    return;
                }
                disableBlock();
            });
        } else {
            disableBlock();
        }
    });
}

- (void)togglePrivateFriendLock:(id)sender {
    (void)sender;
    if (!WCRPrivateFriendIsEnabled()) return;
    if (!WCRPrivateFriendIsLocked()) {
        WCRPrivateFriendLockNow();
        WCRPrivateFriendRefreshAllUI(YES);
        [self refreshState];
        return;
    }
    WCRPrivateFriendPresentUnlockPrompt(@"输入特殊功能密码", ^(BOOL authenticated) {
        if (!authenticated || !WCRPrivateFriendIsEnabled()) {
            [self refreshState];
            return;
        }
        if (WCRPrivateFriendIsLocked()) {
            WCRPrivateFriendUnlockAuthenticated();
            WCRPrivateFriendRefreshAllUI(NO);
        }
        WCRPrivateFriendShowHUDToast(@"私密好友已解锁", YES);
        [self refreshState];
    });
}

- (void)openPrivateFriendManager:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentManagerWindow();
}

- (void)importPrivateFriendFromFile:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentImportFromFile();
}

- (void)importPrivateFriendFromText:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentImportFromText();
}

- (void)exportPrivateFriendConfig:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentExportToFile();
}

- (void)changePrivateFriendPassword:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentSetPasswordFlow();
}

- (void)changePrivateFriendDisablePassword:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentSetDisablePasswordFlow();
}

- (void)showPrivateFriendStatus:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentStatusReport();
}

- (void)toggleAvatarRound:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setAvatarRoundEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncAvatarRound:&error];
    if (enable && !ok) {
        // 模块还没映射时保留偏好，启动重试会再装。其余失败把勾选退回去。
        BOOL pending = [error.localizedDescription containsString:@"尚未加载"];
        if (!pending) {
            [self setAvatarRoundEnabled:NO];
            [self syncAvatarRound:nil];
            [self showFailureTitle:@"无法开启圆角头像" error:error];
        }
    }
    [self refreshState];
    os_log_info(WCRLog(), "avatar round changed enabled=%{public}d", enable ? 1 : 0);
}

/// 写入百分比并刷新钩子缓存。功能已开启但钩子还没装上时补装一次。
- (void)applyAvatarRadiusPercent:(NSInteger)percent {
    if (percent < 0) percent = 0;
    if (percent > 100) percent = 100;
    WCRAvatarRoundSetRadiusPercent(percent);
    NSError *error = nil;
    if ([self avatarRoundEnabled] && ![self syncAvatarRound:&error]) {
        NSString *message = error.localizedDescription ?: @"";
        if (![message containsString:@"尚未加载"] &&
            ![message containsString:@"尚未登记"]) {
            [self showFailureTitle:@"圆角大小已保存，形状钩子没装上" error:error];
        }
    } else if (![self avatarRoundEnabled]) {
        WCRAvatarRoundRefreshPrefs();
    }
    [self refreshState];
}

- (void)setAvatarRadiusFromMenu:(NSMenuItem *)sender {
    NSInteger percent = [sender.representedObject integerValue];
    [self applyAvatarRadiusPercent:percent];
    os_log_info(WCRLog(), "avatar radius preset selected (%ld%%)", (long)percent);
}

- (void)showOriginalIDQueryHelp {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"已开启原始账号查询";
    alert.informativeText =
        @"点击右下小宠物即可复制当前会话原始ID\n"
        @"长按可以拖动，双击重置位置";
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
}

- (void)toggleOriginalID:(NSMenuItem *)sender {
    BOOL enable = !WCRMenuItemChecked(sender);
    [self setOriginalIDEnabled:enable];
    if (enable) [self setFloatingIDEnabled:YES];
    const WCRPatchProfile *idProfile = WCRCurrentProcessProfile(nil);
    BOOL syncCapture = [self antiRevokeEnabled];
    if (idProfile && idProfile->patchAddress == 0) syncCapture = YES;
    if (syncCapture) {
        NSError *error = nil;
        BOOL ok = [self syncMessageCapture:&error];
        if (!ok && enable) {
            [self setOriginalIDEnabled:NO];
            [self syncMessageCapture:nil];
            [self showFailureTitle:@"无法开启原始账号查询" error:error];
        } else if (!ok) {
            os_log_error(WCRLog(), "capture mode uninstall failed: %{public}@",
                         error.localizedDescription ?: @"unknown");
        }
    }
    // 悬浮按钮是原始 ID 的子功能：关掉原始 ID 时一并收起。
    WCRFloatingIDSetEnabled([self originalIDEnabled] && [self floatingIDEnabled] &&
                            [self currentProfileSupportsOriginalID]);
    if (enable && [self originalIDEnabled]) {
        [self showOriginalIDQueryHelp];
    }
    [self refreshState];
}

- (void)toggleFloatingID:(NSMenuItem *)sender {
    BOOL enable = ![self floatingIDEnabled];
    [self setFloatingIDEnabled:enable];
    WCRFloatingIDSetEnabled(enable && [self originalIDEnabled] &&
                            [self currentProfileSupportsOriginalID]);
    [self refreshState];
}

- (void)slideFloatingIDSize:(NSSlider *)slider {
    if (![slider isKindOfClass:[NSSlider class]]) return;
    WCRFloatingIDSetFontSize(slider.doubleValue);
    NSView *value = [slider.superview viewWithTag:91];
    if ([value isKindOfClass:[NSTextField class]]) {
        ((NSTextField *)value).stringValue =
            [NSString stringWithFormat:@"%.0f", slider.doubleValue];
    }
}

- (void)slideFloatingIDHue:(NSSlider *)slider {
    if (![slider isKindOfClass:[NSSlider class]]) return;
    WCRFloatingIDSetHue(slider.doubleValue);
    self.petHueSwatch.fillColor = WCRFloatingIDHueColor(slider.doubleValue);
}

/// 多开副本的 bundle id 与 WCRInstaller 的 WCRMultiInstanceBundleIdentifier 保持一致。
/// 「多开 N 个」= 再拉起 N 个未运行的多开副本；副本不够时引导到管理器创建。
- (void)launchMultiInstances:(NSMenuItem *)sender {
    NSInteger desired = [sender.representedObject integerValue];
    if (desired < 1) desired = 1;

    NSInteger launched = 0;
    NSRunningApplication *firstRunning = nil;
    for (NSUInteger number = 2; number <= 99 && launched < desired; ++number) {
        NSString *bundleID = [NSString stringWithFormat:@"com.tencent.xinWeChat.WCRefineMulti%lu",
                                                        (unsigned long)number];
        NSArray<NSRunningApplication *> *running =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID];
        if (running.count > 0) {
            if (!firstRunning) firstRunning = running.firstObject;
            continue;
        }
        // URLForApplicationWithBundleIdentifier 走 LaunchServices 查询，不依赖
        // 沙盒内文件读权限；安装器装完会用 lsregister 登记副本。
        NSURL *url = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:bundleID];
        if (!url) continue;
        NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:url
                                              configuration:configuration
                                          completionHandler:^(NSRunningApplication *app, NSError *error) {
            (void)app;
            if (!error) return;
            os_log_error(WCRLog(), "multi-open launch failed: %{public}@",
                         error.localizedDescription ?: @"unknown");
            dispatch_async(dispatch_get_main_queue(), ^{
                NSAlert *alert = [[NSAlert alloc] init];
                alert.alertStyle = NSAlertStyleWarning;
                alert.messageText = @"多开副本启动失败";
                alert.informativeText = error.localizedDescription ?: @"未知错误";
                [alert runModal];
            });
        }];
        launched++;
    }

    if (launched >= desired) {
        os_log_info(WCRLog(), "multi-open launching %ld instance(s)", (long)launched);
        return;
    }
    if (firstRunning) {
        [firstRunning activateWithOptions:NSApplicationActivateIgnoringOtherApps];
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"多开副本不够";
    alert.informativeText = launched > 0
        ? [NSString stringWithFormat:@"已再开 %ld 个，剩下的多开副本都在运行了。每个多开副本对应一个可同时登录的微信；要开更多，请在 WCRefine for Mac 管理器点「创建多开副本」。", launched]
        : @"能开的多开副本都已在运行。每个多开副本对应一个可同时登录的微信；要开更多，请在 WCRefine for Mac 管理器点「创建多开副本」。";
    NSURL *managerURL = [[NSWorkspace sharedWorkspace]
        URLForApplicationWithBundleIdentifier:@"com.wcrefine.mac.manager"];
    if (managerURL) [alert addButtonWithTitle:@"打开管理器"];
    [alert addButtonWithTitle:@"好"];
    NSInteger response = [alert runModal];
    if (managerURL && response == NSAlertFirstButtonReturn) {
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:managerURL
                                              configuration:[NSWorkspaceOpenConfiguration configuration]
                                          completionHandler:nil];
    }
}

- (void)openUpdateLink:(NSMenuItem *)sender {
    NSURL *url = [sender.representedObject isKindOfClass:[NSURL class]]
        ? sender.representedObject : nil;
    if (!url) return;
    [[NSWorkspace sharedWorkspace] openURL:url];
}

@end

static IMP gOriginalSetMainMenu = NULL;
// 主菜单 addItem 通知合并/防重入状态（均在主队列串行访问）。
// 见 WCRInstallMenuGuard 里 NSMenuDidAddItemNotification 的说明。
static NSUInteger gMenuReorderGeneration = 0;
static BOOL gMenuReordering = NO;

static void WCRMainMenuSet(id self, SEL _cmd, NSMenu *menu) {
    // 在交给 AppKit 切换主菜单前同步挂好缓存的 WCRefine 菜单项，
    // 避免 Qt 频繁重建菜单栏时出现“先消失一帧再异步插回”的闪烁与跳动。
    static BOOL inAttach = NO;
    BOOL attachedSynchronously = NO;
    if (menu && gMenuController && [NSThread isMainThread] && !inAttach) {
        inAttach = YES;
        [gMenuController attachMenuToMainMenu:menu];
        [gMenuController restoreSystemMenusForMainMenu:menu];
        inAttach = NO;
        attachedSynchronously = YES;
    }
    if (gOriginalSetMainMenu) {
        ((void (*)(id, SEL, NSMenu *))gOriginalSetMainMenu)(self, _cmd, menu);
    }
    if (menu && gMenuController && [NSThread isMainThread]) {
        [gMenuController restoreSystemMenusForMainMenu:menu];
    }
    if (!attachedSynchronously) {
        WCRRefreshMenu();
    }
}

static void WCRInstallMenuGuard(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method method = class_getInstanceMethod([NSApplication class], @selector(setMainMenu:));
        if (!method) return;
        gOriginalSetMainMenu = method_setImplementation(method, (IMP)WCRMainMenuSet);
        // Qt 会在 setMainMenu 之后继续往主菜单里追加自己的菜单项，后加的项会把
        // WCRefine 顶到前面。原来的做法：每收到一次 addItem 通知就 dispatch 一次
        // removeItem/addItem 把 WCRefine 挪回末尾。但 addItem 自己也会发这个通知，
        // 于是形成「通知 -> 增删 -> 再通知」的连锁；Qt 重建菜单时一次加好几项，
        // 同一菜单项被反复移除/插入，在菜单栏上表现为闪烁和跳动（issue #2）。
        // 现在做两件事收敛抖动（不加延迟，避免位置短暂错位）：
        //   1) 重入保护：挪动过程中由 addItem 触发的通知直接忽略，切断连锁；
        //   2) 代次合并：同一批同步追加产生的多次通知只保留最后一代执行一次，
        //      避免为每个新增项各排一次位。
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSMenuDidAddItemNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            if (gMenuReordering) return;
            NSMenu *mainMenu = [NSApp mainMenu];
            if (!gMenuController || !mainMenu || note.object != mainMenu) return;
            gMenuReordering = YES;
            [gMenuController restoreSystemMenusForMainMenu:mainMenu];
            gMenuReordering = NO;
            NSUInteger generation = ++gMenuReorderGeneration;
            dispatch_async(dispatch_get_main_queue(), ^{
                // 有更新的代次入队，本代不再排位，交给最后一代统一处理。
                if (generation != gMenuReorderGeneration) return;
                NSMenu *current = [NSApp mainMenu];
                if (!current || !gMenuController) return;
                gMenuReordering = YES;
                BOOL moved = [gMenuController moveTopItemToEndOfMainMenu:current];
                gMenuReordering = NO;
                if (moved) {
                    [gMenuController refreshState];
                }
            });
        }];
    });
}

static void WCRRefreshMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [gMenuController ensureMenu];
    });
}

static BOOL WCRApplyStartupMode(NSError **error) {
    // 收口 Hook（撤回原文捕获/原始 ID 记录/退群监控共用）独立于防撤回开关，
    // 启动时先同步一次。
    NSError *guardError = nil;
    if (!WCRInstallNullProfileGuard(&guardError)) {
        os_log_error(WCRLog(), "null profile guard failed: %{public}@",
                     guardError.localizedDescription ?: @"unknown");
    }
    // 公众号搜索上报遇到非法 UTF-8 会直接 abort。字节对不上就不写。
    // wechat.dylib 还没映射时下一次启动重试再装，不当成失败。
    NSError *searchGuardError = nil;
    if (!WCRInstallBrandSearchDumpGuard(&searchGuardError)) {
        NSString *message = searchGuardError.localizedDescription ?: @"";
        if ([message containsString:@"尚未加载"]) {
            os_log_debug(WCRLog(), "brand search dump guard pending: %{public}@", message);
        } else {
            os_log_error(WCRLog(), "brand search dump guard failed: %{public}@", message);
        }
    }
    // 搜索聊天记录里的语音条在转写视图还没建好时会空指针闪退。字节对不上就不写。
    // wechat.dylib 还没映射时下一次启动重试再装，不当成失败。
    NSError *voiceGuardError = nil;
    if (!WCRInstallVoiceTextViewNullGuard(&voiceGuardError)) {
        NSString *message = voiceGuardError.localizedDescription ?: @"";
        if ([message containsString:@"尚未加载"]) {
            os_log_debug(WCRLog(), "voice text view null guard pending: %{public}@", message);
        } else {
            os_log_error(WCRLog(), "voice text view null guard failed: %{public}@", message);
        }
    }
    // 拦截撤回后 type 10000 的提示消息在取展示文案时会读空的接口指针闪退。
    // 字节对不上就不写。wechat.dylib 还没映射时下一次启动重试再装。
    NSError *displayGuardError = nil;
    if (!WCRInstallDisplayTextNullGuard(&displayGuardError)) {
        NSString *message = displayGuardError.localizedDescription ?: @"";
        if ([message containsString:@"尚未加载"]) {
            os_log_debug(WCRLog(), "display text null guard pending: %{public}@", message);
        } else {
            os_log_error(WCRLog(), "display text null guard failed: %{public}@", message);
        }
    }
    // 子窗口控制器的 subscriber 悬空时，关闭按钮 / 代理回调会跳非法地址闪退。
    // WindowObserver 类随 wechat.dylib 注册，没找到时下一次启动重试再装。
    WCRWindowObserverGuardInstall();
    [gMenuController syncMessageCapture:nil];
    // 头像圆角开着就安装绘制钩子。失败不清偏好。
    [gMenuController syncAvatarRound:nil];
    // 语音转发开着就安装菜单入口。失败不清偏好。
    [gMenuController syncVoiceForward:nil];
    // 私聊或群聊语音自动转文字开着就安装。失败不清偏好。
    [gMenuController syncVoiceAutoText:nil];
    // 消息复读默认关闭；开启后安装长按菜单 Hook。失败不清偏好。
    [gMenuController syncMessageRepeat:nil];
    // 表情保存本地默认开启；在表情消息右键菜单中追加「保存本地」。失败不清偏好。
    [gMenuController syncEmoticonSave:nil];
    // 图片转表情默认关闭；开启后在图片消息右键菜单中追加「转表情」。失败不清偏好。
    [gMenuController syncImageToEmoticon:nil];
    // 补全菜单图标默认关闭；开启后为聊天右键菜单缺失图标的条目补齐原生图标。
    [gMenuController syncMenuIconFill:nil];
    // 消息解密默认关闭；开启后复用消息右键菜单 Hook 追加「解密」。失败不清偏好。
    [gMenuController syncMessageDecrypt:nil];
    // 多选突破默认关闭；开启后把 100 条上限和转发校验改掉。失败不清偏好。
    [gMenuController syncMultiSelectLimit:nil];
    // 转发突破上限默认关闭；开启后转发选择会话不再停在 9 个。失败不清偏好。
    [gMenuController syncForwardLimit:nil];
    // 自动勾选合并默认关闭；开启后 2 张及以上图片或视频默认合并发送。失败不清偏好。
    [gMenuController syncAutoMerge:nil];
    // 私密好友按当前登录账号同步槽位，并挂载会话/通讯录/搜索/通知隐藏钩子。
    // 必须在 syncIDSearch: 之前调用，确保 contact_fts 过滤状态与启用态一致。
    [gMenuController syncPrivateFriend:nil];
    // 原始 ID 搜索默认关闭；开启后搜索框支持直接搜 wxid 和群 ID。失败不清偏好。
    [gMenuController syncIDSearch:nil];
    // 禁用消息折叠默认关闭；开启后长消息不再截成「…更多」。失败不清偏好。
    [gMenuController syncMessageFold:nil];
    // 朋友圈评论复读默认关闭；开启后安装评论菜单 Hook。失败不清偏好。
    [gMenuController syncCommentRepeat:nil];
    // 消息屏蔽默认关闭；开启后在新消息入库前过滤命中的会话。
    [gMenuController syncMessageBlock:nil];
    // wechat.dylib 可能晚于插件加载；映射后再补开悬浮按钮。
    if ([gMenuController originalIDEnabled] && [gMenuController floatingIDEnabled] &&
        [gMenuController currentProfileSupportsOriginalID]) {
        WCRFloatingIDSetEnabled(YES);
    }
    if (![gMenuController antiRevokeEnabled]) return YES;
    const WCRPatchProfile *startupProfile = WCRCurrentProcessProfile(nil);
    // 补丁点未登记时重试也不会写上。留着偏好，等用户自己关掉。
    if (startupProfile && startupProfile->patchAddress == 0) return YES;
    return [gMenuController applyConfiguredMode:error];
}

static void WCRScheduleStartup(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        WCRConsoleStart();
        for (NSNumber *delay in @[@0.2, @0.8, @1.5, @3.0, @6.0, @10.0, @20.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [gMenuController ensureMenu];
                NSError *error = nil;
                if (!WCRApplyStartupMode(&error)) {
                    os_log_error(WCRLog(), "anti-revoke apply failed: %{public}@",
                                 error.localizedDescription ?: @"unknown");
                }
                [gMenuController refreshState];
                WCRScreenCaptureApplyVisibleWindows();
                WCRAutoUpdateApply();
            });
        }
    });
}

static void WCRImageAdded(const struct mach_header *header, intptr_t slide) {
    // wechat.dylib 可能晚于插件加载。映射后再补装依赖它的功能。
    // 语音气泡在启动同一轮就会刷新。若把钩子再丢回主队列，会话先画完，
    // 已经出现的未读语音不会再进 SetState。wechat.dylib 刚映射时同步装上。
    (void)slide;
    Dl_info image;
    if (gMenuController && header && dladdr(header, &image) && image.dli_fname &&
        strstr(image.dli_fname, "/wechat.dylib")) {
        [gMenuController syncVoiceAutoText:nil];
        [gMenuController syncPrivateFriend:nil];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        NSError *error = nil;
        if (!WCRApplyStartupMode(&error)) {
            os_log_debug(WCRLog(), "anti-revoke pending: %{public}@",
                         error.localizedDescription ?: @"unknown");
        }
        [gMenuController refreshState];
    });
}

static BOOL WCRSelfTestApply(NSError **error) {
    if (!WCRApplyAntiRevokePatch(error)) return NO;
    return WCRCurrentProcessPatchState(error) == WCRPatchStateApplied;
}

static void *WCRSelfTestMain(void *) {
    @autoreleasepool {
        NSError *error = nil;
        for (int i = 0; i < 3000; ++i) {
            if (WCRSelfTestApply(&error)) {
                fprintf(stderr, "WCRefine self-test: patch applied\n");
                _exit(0);
            }
            NSString *message = error.localizedDescription ?: @"";
            if ([message containsString:@"补丁点字节不匹配"] ||
                [message containsString:@"入口字节不匹配"]) {
                fprintf(stderr, "WCRefine self-test: %s\n", message.UTF8String);
                _exit(3);
            }
            if ([message containsString:@"暂不支持当前微信构建"]) {
                fprintf(stderr, "WCRefine self-test: %s\n", message.UTF8String);
                _exit(2);
            }
            usleep(10 * 1000);
            error = nil;
        }
        NSString *message = error.localizedDescription ?: @"self-test timed out";
        fprintf(stderr, "WCRefine self-test: %s\n", message.UTF8String);
        _exit(2);
    }
}

static BOOL WCRIsSelfTest(void) {
    const char *raw = getenv("WCR_MAC_SELFTEST");
    return raw && strcmp(raw, "1") == 0;
}

static BOOL WCRPrivateFriendSyncBridge(NSError **error) {
    if (!gMenuController) return NO;
    return [gMenuController syncPrivateFriend:error];
}

__attribute__((constructor)) static void WCRefineMacInitialize(void) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        BOOL selfTest = WCRIsSelfTest();
        if (!WCRHostBundleIdentifierAllowed(bundle.bundleIdentifier, selfTest)) return;

        if (selfTest) {
            pthread_t thread;
            if (pthread_create(&thread, nullptr, WCRSelfTestMain, nullptr) == 0) {
                pthread_detach(thread);
            }
            return;
        }

        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            gMenuController = [[WCRMenuController alloc] init];
            WCRInstallMenuGuard();
            // 防截图钩子要早于 wechat.dylib 建窗。默认开：普通窗口的
            // NSWindowSharingNone 改成 ReadOnly，截图遮罩（状态栏层级）不动。
            WCRScreenCaptureInstall();
            WCRScreenCaptureSetBypassEnabled([gMenuController screenCaptureBypassEnabled]);
            // 更新钩子要早于 Sparkle 的 startUpdater。默认开：
            // 后台检查、自动下载和菜单里的「检查更新」都不执行。
            // 不拦安全模式，也不拦 crashpad 的崩溃日志。
            WCRAutoUpdateSetEnabled([gMenuController autoUpdateDisabled]);
            WCRAutoUpdateInstall();
            // 私密好友冷启动同步加载预登录并集快照，早于 wechat.dylib 首帧渲染挂载观察者。
            WCRPrivateFriendStoreBootstrap();
            WCRPrivateFriendUISetSyncCallback(&WCRPrivateFriendSyncBridge);
            dispatch_async(dispatch_get_main_queue(), ^{
                WCRPrivateFriendUIInstallObservers();
            });
            NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
            NSOperationQueue *mainQueue = [NSOperationQueue mainQueue];
            [center addObserverForName:WCRPrivateFriendStateDidChangeNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                [gMenuController refreshState];
                if (WCRPrivateFriendHooksAreInstalled() != WCRPrivateFriendIsEnabled()) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (WCRPrivateFriendHooksAreInstalled() != WCRPrivateFriendIsEnabled()) {
                            [gMenuController syncPrivateFriend:nil];
                            [gMenuController refreshState];
                        }
                    });
                }
            }];
            [center addObserverForName:WCRRedPacketGroupFilterDidChangeNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                [gMenuController refreshState];
            }];
            [center addObserverForName:WCRTransferGroupFilterDidChangeNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                [gMenuController refreshState];
            }];
            [center addObserverForName:WCRNotifyContactsDidChangeNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                BOOL enabling = WCRRecallNotifyMasterEnabled() && WCRContactNameNotifyEnabled();
                [gMenuController applyRecallNotifyChange:enabling
                                           failureTitle:@"无法开启撤回消息通知"
                                                 revert:nil];
            }];
            [center addObserverForName:WCRConfigDidImportNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                WCRContactNameReloadStyle();
                WCRAutoUpdateSetEnabled([gMenuController autoUpdateDisabled]);
                WCRScreenCaptureSetBypassEnabled([gMenuController screenCaptureBypassEnabled]);
                NSError *error = nil;
                if (!WCRApplyStartupMode(&error)) {
                    os_log_error(WCRLog(), "config import reapply failed: %{public}@",
                                 error.localizedDescription ?: @"unknown");
                }
                if ([gMenuController originalIDEnabled] && [gMenuController floatingIDEnabled] &&
                    [gMenuController currentProfileSupportsOriginalID]) {
                    WCRFloatingIDSetEnabled(YES);
                } else {
                    WCRFloatingIDSetEnabled(NO);
                }
                [gMenuController refreshState];
            }];
            // 原始 ID 记录与退群监控都挂在消息捕获点上（分发器转发）；
            // hook 未安装时观察者不会被调用。
            WCRMessageCaptureSetObjectObserver(WCRMessageCaptureDispatch);
            if ([gMenuController originalIDEnabled] && [gMenuController floatingIDEnabled] &&
                [gMenuController currentProfileSupportsOriginalID]) {
                WCRFloatingIDSetEnabled(YES);
            }
            // wechat.dylib 可能晚于插件。映射后再补装依赖它的功能。
            _dyld_register_func_for_add_image(WCRImageAdded);
            WCRScheduleStartup();
            os_log_info(WCRLog(), "WCRefine Mac loaded for WeChat %{public}@",
                        [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?");
        });
    }
}
