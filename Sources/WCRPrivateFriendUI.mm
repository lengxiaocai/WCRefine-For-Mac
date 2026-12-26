#import "WCRPrivateFriendUI.h"

#import "WCRContactName.h"
#import "WCRFloatingID.h"
#import "WCRGroupName.h"
#import "WCROriginalID.h"
#import "WCRPrivateFriendHooks.h"
#import "WCRPrivateFriendImporter.h"
#import "WCRPrivateFriendStore.h"

#import <AppKit/AppKit.h>
#import <CoreGraphics/CoreGraphics.h>
#import <LocalAuthentication/LocalAuthentication.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cerrno>
#include <cfloat>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fcntl.h>
#include <string>
#include <sys/stat.h>
#include <unistd.h>

static const CGFloat kWCRHUDCornerRadius = 14.0;
static const CGFloat kWCRHUDHeight = 40.0;
static const CGFloat kWCRHUDMinWidth = 148.0;
static const CGFloat kWCRHUDMaxWidth = 460.0;
static const CGFloat kWCRHUDFadeInDuration = 0.15;
static const CGFloat kWCRHUDHoldDuration = 1.4;
static const CGFloat kWCRHUDFadeOutDuration = 0.25;
static const CGFloat kWCRHUDTopOffset = 76.0;
static const NSUInteger kWCRPasswordMinLength = 4;
static const NSUInteger kWCRPasswordMaxLength = 32;

static BOOL gIsRecordingHotkey = NO;

static WCRPrivateFriendHotkeyModifiers WCRHotkeyModifiersFromEventFlags(NSEventModifierFlags flags) {
    WCRPrivateFriendHotkeyModifiers mods = WCRPrivateFriendHotkeyModifierNone;
    if (flags & NSEventModifierFlagControl) mods |= WCRPrivateFriendHotkeyModifierControl;
    if (flags & NSEventModifierFlagOption)  mods |= WCRPrivateFriendHotkeyModifierOption;
    if (flags & NSEventModifierFlagShift)   mods |= WCRPrivateFriendHotkeyModifierShift;
    if (flags & NSEventModifierFlagCommand) mods |= WCRPrivateFriendHotkeyModifierCommand;
    return mods;
}

static NSEventModifierFlags WCREventFlagsFromHotkeyModifiers(WCRPrivateFriendHotkeyModifiers mods) {
    NSEventModifierFlags flags = 0;
    if (mods & WCRPrivateFriendHotkeyModifierControl) flags |= NSEventModifierFlagControl;
    if (mods & WCRPrivateFriendHotkeyModifierOption)  flags |= NSEventModifierFlagOption;
    if (mods & WCRPrivateFriendHotkeyModifierShift)   flags |= NSEventModifierFlagShift;
    if (mods & WCRPrivateFriendHotkeyModifierCommand) flags |= NSEventModifierFlagCommand;
    return flags;
}

static NSString *WCRFormatHotkeyModifiers(WCRPrivateFriendHotkeyModifiers mods) {
    NSMutableString *s = [NSMutableString string];
    if (mods & WCRPrivateFriendHotkeyModifierControl) [s appendString:@"⌃"];
    if (mods & WCRPrivateFriendHotkeyModifierOption)  [s appendString:@"⌥"];
    if (mods & WCRPrivateFriendHotkeyModifierShift)   [s appendString:@"⇧"];
    if (mods & WCRPrivateFriendHotkeyModifierCommand) [s appendString:@"⌘"];
    return s;
}

static NSString *WCRHotkeyKeyName(NSInteger keyCode) {
    switch (keyCode) {
        case 0x00: return @"A";
        case 0x01: return @"S";
        case 0x02: return @"D";
        case 0x03: return @"F";
        case 0x04: return @"H";
        case 0x05: return @"G";
        case 0x06: return @"Z";
        case 0x07: return @"X";
        case 0x08: return @"C";
        case 0x09: return @"V";
        case 0x0B: return @"B";
        case 0x0C: return @"Q";
        case 0x0D: return @"W";
        case 0x0E: return @"E";
        case 0x0F: return @"R";
        case 0x10: return @"Y";
        case 0x11: return @"T";
        case 0x12: return @"1";
        case 0x13: return @"2";
        case 0x14: return @"3";
        case 0x15: return @"4";
        case 0x16: return @"6";
        case 0x17: return @"5";
        case 0x18: return @"=";
        case 0x19: return @"9";
        case 0x1A: return @"7";
        case 0x1B: return @"-";
        case 0x1C: return @"8";
        case 0x1D: return @"0";
        case 0x1E: return @"]";
        case 0x1F: return @"O";
        case 0x20: return @"U";
        case 0x21: return @"[";
        case 0x22: return @"I";
        case 0x23: return @"P";
        case 0x24: return @"↩";
        case 0x25: return @"L";
        case 0x26: return @"J";
        case 0x27: return @"'";
        case 0x28: return @"K";
        case 0x29: return @";";
        case 0x2A: return @"\\";
        case 0x2B: return @",";
        case 0x2C: return @"/";
        case 0x2D: return @"N";
        case 0x2E: return @"M";
        case 0x2F: return @".";
        case 0x30: return @"⇥";
        case 0x31: return @"Space";
        case 0x32: return @"`";
        case 0x33: return @"⌫";
        case 0x35: return @"Esc";
        case 0x40: return @"F17";
        case 0x41: return @"Num.";
        case 0x43: return @"Num*";
        case 0x45: return @"Num+";
        case 0x47: return @"Clear";
        case 0x4B: return @"Num/";
        case 0x4C: return @"Num↩";
        case 0x4E: return @"Num-";
        case 0x4F: return @"F18";
        case 0x50: return @"F19";
        case 0x51: return @"Num=";
        case 0x52: return @"Num0";
        case 0x53: return @"Num1";
        case 0x54: return @"Num2";
        case 0x55: return @"Num3";
        case 0x56: return @"Num4";
        case 0x57: return @"Num5";
        case 0x58: return @"Num6";
        case 0x59: return @"Num7";
        case 0x5A: return @"F20";
        case 0x5B: return @"Num8";
        case 0x5C: return @"Num9";
        case 0x60: return @"F5";
        case 0x61: return @"F6";
        case 0x62: return @"F7";
        case 0x63: return @"F3";
        case 0x64: return @"F8";
        case 0x65: return @"F9";
        case 0x67: return @"F11";
        case 0x69: return @"F13";
        case 0x6A: return @"F16";
        case 0x6B: return @"F14";
        case 0x6D: return @"F10";
        case 0x6F: return @"F12";
        case 0x71: return @"F15";
        case 0x72: return @"Help";
        case 0x73: return @"↖";
        case 0x74: return @"⇞";
        case 0x75: return @"⌦";
        case 0x76: return @"F4";
        case 0x77: return @"↘";
        case 0x78: return @"F2";
        case 0x79: return @"⇟";
        case 0x7A: return @"F1";
        case 0x7B: return @"←";
        case 0x7C: return @"→";
        case 0x7D: return @"↓";
        case 0x7E: return @"↑";
        default: return [NSString stringWithFormat:@"Key#%ld", (long)keyCode];
    }
}

static NSString * _Nullable WCRFormatHotkeyDisplay(NSInteger keyCode,
                                                   WCRPrivateFriendHotkeyModifiers mods) {
    if (keyCode < 0) return nil;
    return [WCRFormatHotkeyModifiers(mods) stringByAppendingString:WCRHotkeyKeyName(keyCode)];
}

static std::atomic<WCRPrivateFriendSyncCallback> gSyncCallback{nullptr};

void WCRPrivateFriendUISetSyncCallback(WCRPrivateFriendSyncCallback _Nullable callback) {
    gSyncCallback.store(callback, std::memory_order_release);
}

static NSString *RateLimitedErrorText(NSTimeInterval retryAfter) {
    NSInteger waitSecs = MAX(1, (NSInteger)llround(std::ceil(retryAfter)));
    return [NSString stringWithFormat:@"尝试次数过多，请等待 %ld 秒后重试", (long)waitSecs];
}

static NSString *Trimmed(NSString * _Nullable value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static BOOL IsGroupID(NSString *userName) {
    return [userName hasSuffix:@"@chatroom"] || [userName hasSuffix:@"@im.chatroom"];
}

static void RunOnMain(dispatch_block_t block) {
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_async(dispatch_get_main_queue(), block);
    }
}

static NSString *PreferredDisplayName(NSString *username) {
    NSString *live = Trimmed(WCRContactShowNameLive(username));
    if (live.length > 0 && ![live isEqualToString:username]) return live;
    NSString *priv = Trimmed(WCRPrivateFriendDisplayNameForUsername(username));
    if (priv.length > 0) return priv;
    NSString *pub = Trimmed(WCRContactNameDisplay(username));
    if (pub.length > 0 && ![pub isEqualToString:username]) return pub;
    return username;
}

static NSString *TierSummaryString(void) {
    const WCRPrivateFriendCapabilities caps = WCRPrivateFriendActiveCapabilities();
    if (caps == WCRPrivateFriendCapabilityNone) {
        return @"未挂载 Hook";
    }
    const WCRPrivateFriendCapabilities tier0Mask =
        WCRPrivateFriendCapabilitySessionList |
        WCRPrivateFriendCapabilitySearchUnlock |
        WCRPrivateFriendCapabilitySearchFilter;
    const WCRPrivateFriendCapabilities tier1Mask =
        WCRPrivateFriendCapabilityContactList |
        WCRPrivateFriendCapabilityActiveChatGuard |
        WCRPrivateFriendCapabilityForwardPicker |
        WCRPrivateFriendCapabilityNotificationFilter;
    BOOL hasT0 = (caps & tier0Mask) != 0;
    BOOL hasT1 = (caps & tier1Mask) != 0;
    BOOL hasT2 = (caps & ~(tier0Mask | tier1Mask)) != 0;
    int activeCount = __builtin_popcount((unsigned int)caps);
    NSMutableArray<NSString *> *tiers = [NSMutableArray array];
    if (hasT0) [tiers addObject:@"T0"];
    if (hasT1) [tiers addObject:@"T1"];
    if (hasT2) [tiers addObject:@"T2"];
    NSString *joined = tiers.count > 0 ? [tiers componentsJoinedByString:@"+"] : @"已启用";
    return [NSString stringWithFormat:@"%@（%d 项）", joined, activeCount];
}

static NSColor *ParseHexARGBColor(NSString * _Nullable hex, NSColor *fallbackColor) {
    NSString *trimmed = Trimmed(hex);
    if ([trimmed hasPrefix:@"#"]) {
        trimmed = [trimmed substringFromIndex:1];
    }
    if (trimmed.length != 6 && trimmed.length != 8) {
        return fallbackColor;
    }
    const char *cstr = trimmed.UTF8String;
    if (!cstr) return fallbackColor;
    const size_t len = static_cast<size_t>(trimmed.length);
    for (size_t i = 0; i < len; ++i) {
        if (!std::isxdigit(static_cast<unsigned char>(cstr[i]))) {
            return fallbackColor;
        }
    }
    char *endPtr = nullptr;
    unsigned long long val = std::strtoull(cstr, &endPtr, 16);
    if (!endPtr || *endPtr != '\0') {
        return fallbackColor;
    }
    unsigned int a = 0xFF;
    unsigned int r = 0;
    unsigned int g = 0;
    unsigned int b = 0;
    if (len == 6) {
        r = static_cast<unsigned int>((val >> 16) & 0xFFu);
        g = static_cast<unsigned int>((val >> 8) & 0xFFu);
        b = static_cast<unsigned int>(val & 0xFFu);
    } else {
        a = static_cast<unsigned int>((val >> 24) & 0xFFu);
        r = static_cast<unsigned int>((val >> 16) & 0xFFu);
        g = static_cast<unsigned int>((val >> 8) & 0xFFu);
        b = static_cast<unsigned int>(val & 0xFFu);
    }
    return [NSColor colorWithSRGBRed:(CGFloat)r / 255.0
                               green:(CGFloat)g / 255.0
                                blue:(CGFloat)b / 255.0
                               alpha:(CGFloat)a / 255.0];
}

static NSString *SerializeColorToHex(NSColor * _Nullable color, NSString * _Nullable fallbackHex) {
    NSColor *srgb = color ? [color colorUsingColorSpace:[NSColorSpace sRGBColorSpace]] : nil;
    if (!srgb) {
        return fallbackHex.length > 0 ? fallbackHex : @"#808080";
    }
    CGFloat r = 0.0;
    CGFloat g = 0.0;
    CGFloat b = 0.0;
    CGFloat a = 1.0;
    [srgb getRed:&r green:&g blue:&b alpha:&a];
    unsigned int ri = static_cast<unsigned int>(llround(std::clamp(static_cast<double>(r), 0.0, 1.0) * 255.0));
    unsigned int gi = static_cast<unsigned int>(llround(std::clamp(static_cast<double>(g), 0.0, 1.0) * 255.0));
    unsigned int bi = static_cast<unsigned int>(llround(std::clamp(static_cast<double>(b), 0.0, 1.0) * 255.0));
    if (a >= 0.999) {
        return [NSString stringWithFormat:@"#%02X%02X%02X", ri, gi, bi];
    }
    unsigned int ai = static_cast<unsigned int>(llround(std::clamp(static_cast<double>(a), 0.0, 1.0) * 255.0));
    return [NSString stringWithFormat:@"#%02X%02X%02X%02X", ai, ri, gi, bi];
}

static void PresentSimpleAlert(NSString *title, NSString *message) {
    WCRPrivateFriendNoteAuthModalBegin();
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title ?: @"";
    alert.informativeText = message ?: @"";
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
    WCRPrivateFriendNoteAuthModalEnd();
}

static NSString * _Nullable PromptSinglePassword(NSString *title,
                                                 NSString *informativeText,
                                                 NSString *placeholder,
                                                 NSString * _Nullable errorText,
                                                 BOOL * _Nullable outCancelled) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title ?: @"";
    if (errorText.length > 0) {
        alert.informativeText = errorText;
    } else {
        alert.informativeText = informativeText ?: @"";
    }
    [alert addButtonWithTitle:@"确定"];
    [alert addButtonWithTitle:@"取消"];

    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 28)];
    NSSecureTextField *secureField = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 2, 300, 24)];
    secureField.placeholderString = placeholder ?: @"密码";
    [accessory addSubview:secureField];
    alert.accessoryView = accessory;
    [alert layout];

    NSWindow *alertWindow = alert.window;
    alertWindow.initialFirstResponder = secureField;

    auto focusSecureField = ^{
        if (!alertWindow || !secureField) return;
        [NSApp activateIgnoringOtherApps:YES];
        if (!alertWindow.isKeyWindow) {
            [alertWindow makeKeyAndOrderFront:nil];
        }
        NSResponder *first = alertWindow.firstResponder;
        NSText *editor = [secureField currentEditor];
        if (first != secureField && (!editor || first != editor)) {
            [alertWindow makeFirstResponder:secureField];
        }
    };

    id keyToken = [[NSNotificationCenter defaultCenter]
        addObserverForName:NSWindowDidBecomeKeyNotification
                    object:alertWindow
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification * _Nonnull note) {
                    (void)note;
                    focusSecureField();
                }];
    [[NSRunLoop currentRunLoop]
        performInModes:@[NSModalPanelRunLoopMode, NSRunLoopCommonModes]
                 block:focusSecureField];

    NSModalResponse response = [alert runModal];
    [[NSNotificationCenter defaultCenter] removeObserver:keyToken];
    NSString *value = secureField.stringValue ?: @"";
    secureField.stringValue = @"";

    if (response != NSAlertFirstButtonReturn) {
        if (outCancelled) *outCancelled = YES;
        return nil;
    }
    if (outCancelled) *outCancelled = NO;
    return value;
}

static BOOL VerifyCurrentPasswordModalLoop(NSString *title, NSString *informativeText) {
    NSString *errorText = nil;
    for (;;) {
        BOOL cancelled = NO;
        NSString *input = PromptSinglePassword(title, informativeText, @"当前密码", errorText, &cancelled);
        if (cancelled) return NO;
        NSString *trimmed = Trimmed(input);
        if (trimmed.length == 0) {
            errorText = @"请输入当前密码";
            continue;
        }
        NSTimeInterval retryAfter = 0;
        if (WCRPrivateFriendVerifyPasswordRateLimited(input, &retryAfter)) {
            return YES;
        }
        errorText = (retryAfter > 0) ? RateLimitedErrorText(retryAfter) : @"密码错误";
    }
}

#pragma mark - Non-Activating HUD Toast

@interface WCRPrivateFriendHUDToastPanel : NSPanel
@property(nonatomic, strong) NSVisualEffectView *effectView;
@property(nonatomic, strong) NSImageView *iconView;
@property(nonatomic, strong) NSTextField *fallbackIconLabel;
@property(nonatomic, strong) NSTextField *messageLabel;
@end

@implementation WCRPrivateFriendHUDToastPanel

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeMainWindow {
    return NO;
}

- (instancetype)init {
    self = [super initWithContentRect:NSMakeRect(0, 0, 220, kWCRHUDHeight)
                            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (!self) return nil;

    self.floatingPanel = YES;
    self.becomesKeyOnlyIfNeeded = YES;
    self.hidesOnDeactivate = YES;
    self.ignoresMouseEvents = YES;
    self.opaque = NO;
    self.backgroundColor = [NSColor clearColor];
    self.hasShadow = YES;
    self.level = NSStatusWindowLevel;
    self.sharingType = NSWindowSharingNone;
    self.releasedWhenClosed = NO;
    self.collectionBehavior =
        NSWindowCollectionBehaviorCanJoinAllSpaces |
        NSWindowCollectionBehaviorTransient |
        NSWindowCollectionBehaviorFullScreenAuxiliary |
        NSWindowCollectionBehaviorIgnoresCycle;

    NSVisualEffectView *effect = [[NSVisualEffectView alloc] initWithFrame:self.contentView.bounds];
    effect.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    effect.material = NSVisualEffectMaterialHUDWindow;
    effect.blendingMode = NSVisualEffectBlendingModeBehindWindow;
    effect.state = NSVisualEffectStateActive;
    effect.wantsLayer = YES;
    effect.layer.cornerRadius = kWCRHUDCornerRadius;
    effect.layer.masksToBounds = YES;
    [self.contentView addSubview:effect];
    self.effectView = effect;

    NSImageView *iconView = [[NSImageView alloc] initWithFrame:NSMakeRect(16, 12, 16, 16)];
    iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
    iconView.contentTintColor = [NSColor labelColor];
    [effect addSubview:iconView];
    self.iconView = iconView;

    NSTextField *fallbackIcon = [NSTextField labelWithString:@""];
    fallbackIcon.frame = NSMakeRect(14, 10, 20, 20);
    fallbackIcon.alignment = NSTextAlignmentCenter;
    fallbackIcon.font = [NSFont systemFontOfSize:13];
    fallbackIcon.textColor = [NSColor labelColor];
    fallbackIcon.hidden = YES;
    [effect addSubview:fallbackIcon];
    self.fallbackIconLabel = fallbackIcon;

    NSTextField *label = [NSTextField labelWithString:@""];
    label.font = [NSFont systemFontOfSize:13.5 weight:NSFontWeightMedium];
    label.textColor = [NSColor labelColor];
    label.lineBreakMode = NSLineBreakByTruncatingTail;
    label.maximumNumberOfLines = 1;
    [effect addSubview:label];
    self.messageLabel = label;

    return self;
}

@end

static WCRPrivateFriendHUDToastPanel *gHUDPanel = nil;
static uint64_t gHUDGeneration = 0;

static NSRect HUDAnchorFrame(void) {
    Class qnsWindowClass = NSClassFromString(@"QNSWindow");
    NSWindow *bestQNS = nil;
    CGFloat bestQNSArea = 0;
    NSWindow *bestNormal = nil;
    CGFloat bestNormalArea = 0;

    for (NSWindow *window in NSApp.windows) {
        if (window == gHUDPanel || !window.visible || window.isMiniaturized) continue;
        if (window.level != NSNormalWindowLevel) continue;
        NSRect frame = window.frame;
        if (frame.size.width < 320.0 || frame.size.height < 240.0) continue;
        CGFloat area = frame.size.width * frame.size.height;
        if (qnsWindowClass && [window isKindOfClass:qnsWindowClass]) {
            if (area > bestQNSArea) {
                bestQNSArea = area;
                bestQNS = window;
            }
        } else if (area > bestNormalArea) {
            bestNormalArea = area;
            bestNormal = window;
        }
    }

    if (bestQNS) return bestQNS.frame;
    if (bestNormal) return bestNormal.frame;
    NSScreen *screen = [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
    return screen ? screen.visibleFrame : NSMakeRect(0, 0, 1280, 800);
}

static NSScreen *ScreenContainingRect(NSRect rect) {
    NSPoint center = NSMakePoint(NSMidX(rect), NSMidY(rect));
    for (NSScreen *screen in NSScreen.screens) {
        if (NSPointInRect(center, screen.frame)) {
            return screen;
        }
    }
    return [NSScreen mainScreen] ?: NSScreen.screens.firstObject;
}

void WCRPrivateFriendShowHUDToast(NSString *message, BOOL unlocked) {
    NSString *text = [message isKindOfClass:[NSString class]] ? [message copy] : @"";
    if (text.length == 0) return;

    RunOnMain(^{
        if (!gHUDPanel) {
            gHUDPanel = [[WCRPrivateFriendHUDToastPanel alloc] init];
        }
        WCRPrivateFriendHUDToastPanel *panel = gHUDPanel;

        NSString *symbolName = unlocked ? @"lock.open.fill" : @"lock.fill";
        NSImage *symbol = [NSImage imageWithSystemSymbolName:symbolName
                                    accessibilityDescription:nil];
        if (symbol) {
            [symbol setTemplate:YES];
            panel.iconView.image = symbol;
            panel.iconView.hidden = NO;
            panel.fallbackIconLabel.hidden = YES;
        } else {
            panel.iconView.hidden = YES;
            panel.fallbackIconLabel.stringValue = unlocked ? @"🔓" : @"🔒";
            panel.fallbackIconLabel.hidden = NO;
        }

        panel.messageLabel.stringValue = text;
        NSRect anchor = HUDAnchorFrame();
        CGFloat maxAllowedWidth = MIN(kWCRHUDMaxWidth, MAX(kWCRHUDMinWidth, anchor.size.width - 48.0));

        NSDictionary *attrs = @{NSFontAttributeName: panel.messageLabel.font};
        CGFloat measuredTextWidth = ceil([text sizeWithAttributes:attrs].width);
        const CGFloat leadingPad = 16.0;
        const CGFloat iconWidth = 16.0;
        const CGFloat iconGap = 8.0;
        const CGFloat trailingPad = 18.0;
        CGFloat width = leadingPad + iconWidth + iconGap + measuredTextWidth + trailingPad;
        width = MAX(kWCRHUDMinWidth, MIN(width, maxAllowedWidth));

        CGFloat x = round(NSMidX(anchor) - width * 0.5);
        CGFloat y = round(NSMaxY(anchor) - kWCRHUDTopOffset - kWCRHUDHeight * 0.5);

        NSScreen *screen = ScreenContainingRect(anchor);
        if (screen) {
            NSRect visible = screen.visibleFrame;
            x = MAX(visible.origin.x + 8.0, MIN(x, NSMaxX(visible) - width - 8.0));
            y = MAX(visible.origin.y + 8.0, MIN(y, NSMaxY(visible) - kWCRHUDHeight - 8.0));
        }

        [panel setFrame:NSMakeRect(x, y, width, kWCRHUDHeight) display:YES];
        panel.effectView.frame = panel.contentView.bounds;
        panel.iconView.frame = NSMakeRect(leadingPad, round((kWCRHUDHeight - 16.0) * 0.5), 16.0, 16.0);
        panel.fallbackIconLabel.frame = NSMakeRect(leadingPad - 2.0, 10.0, 20.0, 20.0);

        CGFloat textX = leadingPad + iconWidth + iconGap;
        CGFloat textW = MAX(40.0, width - textX - trailingPad);
        CGFloat textH = ceil(panel.messageLabel.font.ascender - panel.messageLabel.font.descender) + 4.0;
        panel.messageLabel.frame = NSMakeRect(textX, round((kWCRHUDHeight - textH) * 0.5), textW, textH);

        const uint64_t generation = ++gHUDGeneration;
        if (!panel.visible || panel.alphaValue < 0.05) {
            panel.alphaValue = 0.0;
        }
        [panel orderFrontRegardless];

        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = kWCRHUDFadeInDuration;
            context.allowsImplicitAnimation = YES;
            panel.animator.alphaValue = 1.0;
        } completionHandler:nil];

        dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                     (int64_t)(kWCRHUDHoldDuration * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (generation != gHUDGeneration) return;
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
                context.duration = kWCRHUDFadeOutDuration;
                context.allowsImplicitAnimation = YES;
                panel.animator.alphaValue = 0.0;
            } completionHandler:^{
                if (generation == gHUDGeneration) {
                    [panel orderOut:nil];
                }
            }];
        });
    });
}

#pragma mark - Manager Forward Declaration

@class WCRPrivateFriendManagerController;
static WCRPrivateFriendManagerController *gManagerController = nil;
static NSWindow * _Nullable ManagerWindowIfCreated(void);
static void RefreshManagerIfVisible(void);
static void UpdateManagerStatusIfVisible(void);

#pragma mark - Subtle Unread Dot Indicator

@interface WCRUnreadDotView : NSView
@property(nonatomic, strong, nullable) NSColor *dotColor;
@property(nonatomic, assign) CGFloat dotDiameter;
@property(nonatomic, copy, nullable) void (^onEffectiveAppearanceChanged)(void);
@end

@implementation WCRUnreadDotView

- (BOOL)isOpaque {
    return NO;
}

- (NSView *)hitTest:(NSPoint)point {
    (void)point;
    return nil;
}

- (void)viewDidChangeEffectiveAppearance {
    [super viewDidChangeEffectiveAppearance];
    if (self.onEffectiveAppearanceChanged) {
        self.onEffectiveAppearanceChanged();
    }
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    if (!self.dotColor) return;
    CGFloat diameter = MAX(self.dotDiameter, 3.0);
    NSRect bounds = self.bounds;
    CGFloat x = (bounds.size.width - diameter) * 0.5;
    CGFloat y = (bounds.size.height - diameter) * 0.5;
    NSRect ovalRect = NSMakeRect(x, y, diameter, diameter);
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext currentContext].shouldAntialias = YES;
    [self.dotColor setFill];
    [[NSBezierPath bezierPathWithOvalInRect:ovalRect] fill];
    [NSGraphicsContext restoreGraphicsState];
}

@end

@interface WCRPrivateFriendUnreadDotPanel : NSPanel
@property(nonatomic, strong) WCRUnreadDotView *dotView;
@end

@implementation WCRPrivateFriendUnreadDotPanel

- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeMainWindow {
    return NO;
}

- (instancetype)init {
    self = [super initWithContentRect:NSMakeRect(0, 0, 8, 8)
                            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                              backing:NSBackingStoreBuffered
                                defer:NO];
    if (!self) return nil;

    self.floatingPanel = NO;
    self.becomesKeyOnlyIfNeeded = YES;
    self.hidesOnDeactivate = YES;
    self.canHide = YES;
    self.movable = NO;
    self.ignoresMouseEvents = YES;
    self.opaque = NO;
    self.backgroundColor = [NSColor clearColor];
    self.hasShadow = NO;
    self.level = NSNormalWindowLevel;
    self.sharingType = NSWindowSharingNone;
    self.releasedWhenClosed = NO;
    self.collectionBehavior =
        NSWindowCollectionBehaviorFullScreenAuxiliary |
        NSWindowCollectionBehaviorTransient |
        NSWindowCollectionBehaviorIgnoresCycle;

    WCRUnreadDotView *dotView = [[WCRUnreadDotView alloc] initWithFrame:self.contentView.bounds];
    dotView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.contentView addSubview:dotView];
    self.dotView = dotView;
    return self;
}

@end

static WCRPrivateFriendUnreadDotPanel *gUnreadDotPanel = nil;
static __weak NSWindow *gUnreadDotAttachedWindow = nil;
static std::atomic<uint32_t> gCachedConcealedUnreadCount{0};

static NSWindow * _Nullable FindMainWeChatWindow(void) {
    if (!NSApp || NSApp.isHidden || !NSApp.isActive) return nil;

    NSWindow *managerWindow = ManagerWindowIfCreated();
    Class qnsWindowClass = NSClassFromString(@"QNSWindow");
    Class windowObserverClass = NSClassFromString(@"WindowObserver");

    NSWindow *bestMainTitleObserver = nil;
    CGFloat bestMainTitleObserverArea = 0.0;
    NSWindow *bestMainTitle = nil;
    CGFloat bestMainTitleArea = 0.0;
    NSWindow *bestFallbackQNS = nil;
    CGFloat bestFallbackQNSArea = 0.0;

    for (NSWindow *window in NSApp.windows) {
        if (window == gUnreadDotPanel || window == gHUDPanel || window == managerWindow) continue;
        if (!window.visible || window.isMiniaturized) continue;
        if (window.isSheet || window.sheetParent != nil) continue;
        if ((window.occlusionState & NSWindowOcclusionStateVisible) == 0) continue;
        if (window.level != NSNormalWindowLevel) continue;
        NSRect frame = window.frame;
        if (frame.size.width < 520.0 || frame.size.height < 420.0) continue;

        BOOL isQNS = qnsWindowClass ? [window isKindOfClass:qnsWindowClass] : YES;
        if (!isQNS) continue;

        BOOL hasObserver = (windowObserverClass != nil &&
                            window.delegate != nil &&
                            [window.delegate isKindOfClass:windowObserverClass]);
        NSString *title = window.title ?: @"";
        BOOL isMainTitle = [title isEqualToString:@"微信"] || [title isEqualToString:@"WeChat"];
        CGFloat area = frame.size.width * frame.size.height;

        if (isMainTitle) {
            if (hasObserver) {
                if (area > bestMainTitleObserverArea) {
                    bestMainTitleObserverArea = area;
                    bestMainTitleObserver = window;
                }
            } else if (area > bestMainTitleArea) {
                bestMainTitleArea = area;
                bestMainTitle = window;
            }
        } else if (hasObserver &&
                   (window == NSApp.mainWindow || window.isKeyWindow) &&
                   frame.size.width >= 700.0 &&
                   frame.size.height >= 500.0) {
            if (area > bestFallbackQNSArea) {
                bestFallbackQNSArea = area;
                bestFallbackQNS = window;
            }
        }
    }

    if (bestMainTitleObserver) return bestMainTitleObserver;
    if (bestMainTitle) return bestMainTitle;
    return bestFallbackQNS;
}

static NSColor *ResolvedUnreadDotColor(NSWindow *targetWindow, NSView *dotView) {
    NSAppearance *appearance = targetWindow.effectiveAppearance
        ?: dotView.effectiveAppearance
        ?: [NSApp effectiveAppearance];
    BOOL isDark = NO;
    if (appearance) {
        NSAppearanceName match = [appearance bestMatchFromAppearancesWithNames:@[
            NSAppearanceNameAqua,
            NSAppearanceNameDarkAqua,
        ]];
        isDark = [match isEqualToString:NSAppearanceNameDarkAqua];
    }
    NSString *hex = isDark ? WCRPrivateFriendUnreadDotColorDark()
                           : WCRPrivateFriendUnreadDotColorLight();
    NSColor *fallback = isDark
        ? [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.4]
        : [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:0.3];
    return ParseHexARGBColor(hex, fallback);
}

static void HideAndDetachUnreadDot(void) {
    if (!gUnreadDotPanel) {
        gUnreadDotAttachedWindow = nil;
        return;
    }
    NSWindow *parent = gUnreadDotAttachedWindow ?: gUnreadDotPanel.parentWindow;
    if (parent && [parent.childWindows containsObject:gUnreadDotPanel]) {
        [parent removeChildWindow:gUnreadDotPanel];
    }
    gUnreadDotAttachedWindow = nil;
    if (gUnreadDotPanel.visible) {
        [gUnreadDotPanel orderOut:nil];
    }
}

static void UpdateUnreadDotIndicator(void) {
    if (![NSThread isMainThread]) {
        RunOnMain(^{
            UpdateUnreadDotIndicator();
        });
        return;
    }

    static BOOL inUpdate = NO;
    if (inUpdate) return;
    inUpdate = YES;
    struct ScopedFlagReset {
        BOOL *flag;
        ~ScopedFlagReset() { *flag = NO; }
    } resetGuard{&inUpdate};

    if (!WCRPrivateFriendAreHidden() ||
        !WCRPrivateFriendUnreadDotEnabled() ||
        gCachedConcealedUnreadCount.load(std::memory_order_acquire) == 0) {
        HideAndDetachUnreadDot();
        return;
    }

    NSWindow *targetWindow = FindMainWeChatWindow();
    if (!targetWindow) {
        HideAndDetachUnreadDot();
        return;
    }

    if (!gUnreadDotPanel) {
        gUnreadDotPanel = [[WCRPrivateFriendUnreadDotPanel alloc] init];
        gUnreadDotPanel.dotView.onEffectiveAppearanceChanged = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                UpdateUnreadDotIndicator();
            });
        };
    }

    WCRPrivateFriendUnreadDotPanel *panel = gUnreadDotPanel;
    const double dotSize = std::clamp(static_cast<double>(WCRPrivateFriendUnreadDotSize()), 1.0, 15.0);
    const CGFloat renderSize = (CGFloat)MAX(dotSize, 3.0);
    const CGFloat panelSide = renderSize + 2.0;
    const NSRect winFrame = targetWindow.frame;
    const BOOL isFullScreen = (targetWindow.styleMask & NSWindowStyleMaskFullScreen) != 0;

    BOOL anchoredToZoom = NO;
    CGFloat centerX = 0.0;
    CGFloat centerY = 0.0;
    if (!isFullScreen) {
        NSButton *zoomBtn = [targetWindow standardWindowButton:NSWindowZoomButton];
        if (zoomBtn && zoomBtn.window == targetWindow && !zoomBtn.isHidden && zoomBtn.superview) {
            NSRect zoomInWindow = [zoomBtn convertRect:zoomBtn.bounds toView:nil];
            NSRect zoomScreen = [targetWindow convertRectToScreen:zoomInWindow];
            if (NSWidth(zoomScreen) > 0.0 && NSHeight(zoomScreen) > 0.0) {
                centerX = NSMaxX(zoomScreen) + 8.0 + renderSize * 0.5;
                centerY = NSMidY(zoomScreen);
                anchoredToZoom = YES;
            }
        }
    }
    if (!anchoredToZoom) {
        centerX = NSMinX(winFrame) + 20.0 + renderSize * 0.5;
        centerY = NSMaxY(winFrame) - 18.0;
    }

    CGFloat x = round(centerX - panelSide * 0.5);
    CGFloat y = round(centerY - panelSide * 0.5);
    const CGFloat minX = NSMinX(winFrame) + 4.0;
    const CGFloat maxX = NSMaxX(winFrame) - panelSide - 4.0;
    const CGFloat minY = NSMinY(winFrame) + 4.0;
    const CGFloat maxY = NSMaxY(winFrame) - panelSide - 4.0;
    if (maxX >= minX) x = MAX(minX, MIN(x, maxX));
    if (maxY >= minY) y = MAX(minY, MIN(y, maxY));

    NSWindow *prevParent = gUnreadDotAttachedWindow ?: panel.parentWindow;
    if (prevParent && prevParent != targetWindow) {
        if ([prevParent.childWindows containsObject:panel]) {
            [prevParent removeChildWindow:panel];
        }
        gUnreadDotAttachedWindow = nil;
    }

    if ([panel respondsToSelector:@selector(setAppearanceSource:)]) {
        panel.appearanceSource = targetWindow;
    }

    NSRect targetFrame = NSMakeRect(x, y, panelSide, panelSide);
    if (!NSEqualRects(panel.frame, targetFrame)) {
        [panel setFrame:targetFrame display:YES];
    }
    panel.dotView.frame = panel.contentView.bounds;
    panel.dotView.dotDiameter = renderSize;
    panel.dotView.dotColor = ResolvedUnreadDotColor(targetWindow, panel.dotView);
    [panel.dotView setNeedsDisplay:YES];

    if (panel.level != targetWindow.level) {
        panel.level = targetWindow.level;
    }
    if (gUnreadDotAttachedWindow != targetWindow ||
        ![targetWindow.childWindows containsObject:panel]) {
        [targetWindow addChildWindow:panel ordered:NSWindowAbove];
        gUnreadDotAttachedWindow = targetWindow;
    }
    if (!panel.visible) {
        [panel orderWindow:NSWindowAbove relativeTo:targetWindow.windowNumber];
    }
}

static void UpdateUnreadPetColorIndicator(void) {
    if (![NSThread isMainThread]) {
        RunOnMain(^{
            UpdateUnreadPetColorIndicator();
        });
        return;
    }

    BOOL active = WCRPrivateFriendAreHidden() &&
                  WCRPrivateFriendUnreadPetColorEnabled() &&
                  gCachedConcealedUnreadCount.load(std::memory_order_acquire) > 0;
    CGFloat alertHue = active ? (CGFloat)WCRPrivateFriendUnreadPetAlertHue() : -1.0;
    WCRFloatingIDSetPrivateUnreadAlert(active, alertHue);
}

static void UpdateAllUnreadIndicators(void) {
    UpdateUnreadDotIndicator();
    UpdateUnreadPetColorIndicator();
}

static std::atomic<bool> gPendingUnreadIndicatorUpdate{false};

static void HandleConcealedUnreadCountChanged(uint32_t concealedUnreadCount) {
    gCachedConcealedUnreadCount.store(concealedUnreadCount, std::memory_order_release);
    bool expected = false;
    if (!gPendingUnreadIndicatorUpdate.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        gPendingUnreadIndicatorUpdate.store(false, std::memory_order_release);
        UpdateAllUnreadIndicators();
    });
}

#pragma mark - Authentication Gate

static BOOL gUnlockPromptInFlight = NO;

static void RunPasswordUnlockLoop(NSString * _Nullable reason,
                                  BOOL unlockOnSuccess,
                                  BOOL hasCompletion,
                                  void (^finish)(BOOL authenticated)) {
    NSString *title = reason.length > 0
        ? reason
        : (unlockOnSuccess ? @"输入特殊功能密码" : @"验证身份");
    NSString *defaultInfo = (unlockOnSuccess && WCRPrivateFriendIsLocked())
        ? @"请输入密码以继续"
        : @"请输入当前密码以继续";
    NSString *errorText = nil;

    for (;;) {
        BOOL cancelled = NO;
        NSString *input = PromptSinglePassword(title, defaultInfo, @"密码", errorText, &cancelled);
        if (cancelled) {
            finish(NO);
            return;
        }
        if (Trimmed(input).length == 0) {
            errorText = @"请输入密码";
            continue;
        }

        if (unlockOnSuccess && WCRPrivateFriendIsLocked()) {
            NSTimeInterval retryAfter = 0;
            WCRPrivateFriendUnlockResult result = WCRPrivateFriendTryUnlockWithPassword(input, &retryAfter);
            switch (result) {
                case WCRPrivateFriendUnlockResultUnlocked:
                    WCRPrivateFriendRefreshAllUI(NO);
                    if (!hasCompletion) {
                        WCRPrivateFriendShowHUDToast(@"私密好友已解锁", YES);
                    }
                    finish(YES);
                    return;
                case WCRPrivateFriendUnlockResultDisabled:
                    WCRPrivateFriendRefreshAllUI(NO);
                    WCRPrivateFriendShowHUDToast(@"已禁用私密好友", YES);
                    finish(NO);
                    return;
                case WCRPrivateFriendUnlockResultRateLimited:
                    errorText = RateLimitedErrorText(retryAfter);
                    continue;
                case WCRPrivateFriendUnlockResultNoMatch:
                default:
                    errorText = @"密码错误，请重试";
                    continue;
            }
        } else {
            NSTimeInterval retryAfter = 0;
            if (WCRPrivateFriendVerifyPasswordRateLimited(input, &retryAfter)) {
                finish(YES);
                return;
            }
            errorText = (retryAfter > 0) ? RateLimitedErrorText(retryAfter) : @"密码错误，请重试";
        }
    }
}

static void PresentAuthPromptInternal(NSString * _Nullable reason,
                                      BOOL unlockOnSuccess,
                                      void (^ _Nullable completion)(BOOL authenticated)) {
    NSString *reasonCopy = [reason copy];
    void (^completionCopy)(BOOL) = [completion copy];

    RunOnMain(^{
        if (!WCRPrivateFriendHasPassword()) {
            if (completionCopy) completionCopy(YES);
            return;
        }
        if (gUnlockPromptInFlight) {
            if (completionCopy) completionCopy(NO);
            return;
        }

        gUnlockPromptInFlight = YES;
        const BOOL hasCompletion = (completionCopy != nil);
        __block BOOL finished = NO;

        WCRPrivateFriendNoteAuthModalBegin();
        void (^finish)(BOOL) = ^(BOOL authenticated) {
            if (finished) return;
            finished = YES;
            gUnlockPromptInFlight = NO;
            WCRPrivateFriendNoteAuthModalEnd();
            if (completionCopy) {
                completionCopy(authenticated);
            }
        };

        if (WCRPrivateFriendTouchIDEnabled()) {
            LAContext *context = [[LAContext alloc] init];
            NSError *canEvalError = nil;
            if ([context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics
                                     error:&canEvalError]) {
                context.localizedFallbackTitle = @"使用密码";
                NSString *bioReason = reasonCopy.length > 0
                    ? reasonCopy
                    : (unlockOnSuccess ? @"输入特殊功能密码" : @"验证身份");
                [context evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics
                        localizedReason:bioReason
                                  reply:^(BOOL success, NSError * _Nullable error) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (success) {
                            if (unlockOnSuccess &&
                                WCRPrivateFriendIsEnabled() &&
                                WCRPrivateFriendIsLocked()) {
                                WCRPrivateFriendUnlockAuthenticated();
                                WCRPrivateFriendRefreshAllUI(NO);
                                if (!hasCompletion) {
                                    WCRPrivateFriendShowHUDToast(@"私密好友已解锁", YES);
                                }
                            }
                            finish(YES);
                            return;
                        }
                        if (error) {
                            switch (error.code) {
                                case LAErrorUserFallback:
                                case LAErrorBiometryNotAvailable:
                                case LAErrorBiometryNotEnrolled:
                                case LAErrorBiometryLockout:
                                case LAErrorAuthenticationFailed:
                                    RunPasswordUnlockLoop(reasonCopy, unlockOnSuccess, hasCompletion, finish);
                                    return;
                                case LAErrorUserCancel:
                                case LAErrorSystemCancel:
                                case LAErrorAppCancel:
                                default:
                                    finish(NO);
                                    return;
                            }
                        }
                        finish(NO);
                    });
                }];
                return;
            }
        }

        RunPasswordUnlockLoop(reasonCopy, unlockOnSuccess, hasCompletion, finish);
    });
}

void WCRPrivateFriendPresentUnlockPrompt(NSString * _Nullable reason,
                                         void (^ _Nullable completion)(BOOL authenticated)) {
    PresentAuthPromptInternal(reason, YES, completion);
}

void WCRPrivateFriendPresentAuthPrompt(NSString * _Nullable reason,
                                       void (^ _Nullable completion)(BOOL authenticated)) {
    PresentAuthPromptInternal(reason, NO, completion);
}

static void RunAuthenticatedIfLocked(NSString *reason, dispatch_block_t action) {
    if (WCRPrivateFriendHasPassword() && WCRPrivateFriendIsLocked()) {
        WCRPrivateFriendPresentAuthPrompt(reason, ^(BOOL authenticated) {
            if (authenticated) action();
        });
    } else {
        action();
    }
}

#pragma mark - Manager Window

@interface WCRPrivateFriendManagerWindow : NSWindow
@end

@implementation WCRPrivateFriendManagerWindow
@end

@interface WCRAlphaColorWell : NSColorWell
@property(nonatomic, copy, nullable) void (^onActivate)(void);
@end

@implementation WCRAlphaColorWell

- (void)activate:(BOOL)exclusive {
    [NSColorPanel sharedColorPanel].showsAlpha = YES;
    if (self.onActivate) {
        self.onActivate();
    }
    [super activate:exclusive];
}

@end

@interface WCRPrivateFriendManagerController : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate, NSWindowDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSTextField *statusLabel;
@property(nonatomic, strong) NSButton *enabledCheckbox;
@property(nonatomic, strong) NSButton *passwordButton;
@property(nonatomic, strong) NSButton *lockNowButton;
@property(nonatomic, strong) NSSegmentedControl *tabSwitcher;
@property(nonatomic, strong) NSTabView *tabView;
@property(nonatomic, strong) NSSearchField *searchField;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) NSTextField *addField;
@property(nonatomic, strong) NSButton *blockVoipCheckbox;
@property(nonatomic, strong) NSButton *hideMomentsCheckbox;
@property(nonatomic, strong) NSButton *hideMenuCheckbox;
@property(nonatomic, strong) NSButton *unreadDotCheckbox;
@property(nonatomic, strong) NSTextField *unreadDotSizeLabel;
@property(nonatomic, strong) NSPopUpButton *unreadDotSizePopup;
@property(nonatomic, strong) NSTextField *unreadDotLightLabel;
@property(nonatomic, strong) WCRAlphaColorWell *unreadDotLightColorWell;
@property(nonatomic, strong) NSTextField *unreadDotDarkLabel;
@property(nonatomic, strong) WCRAlphaColorWell *unreadDotDarkColorWell;
@property(nonatomic, strong) NSTextField *unreadDotHintLabel;
@property(nonatomic, strong) NSButton *unreadPetColorCheckbox;
@property(nonatomic, strong) NSTextField *unreadPetColorLabel;
@property(nonatomic, strong) NSPopUpButton *unreadPetColorPopup;
@property(nonatomic, strong) NSBox *unreadPetColorSwatch;
@property(nonatomic, strong) NSTextField *unreadPetColorHintLabel;
@property(nonatomic, strong) NSButton *searchUnlockCheckbox;
@property(nonatomic, strong) NSButton *chatUnlockCheckbox;
@property(nonatomic, strong) NSButton *returnHomeCheckbox;
@property(nonatomic, strong) NSButton *touchIDCheckbox;
@property(nonatomic, strong) NSButton *quickRemoveCheckbox;
@property(nonatomic, strong) NSButton *hotkeyRecordButton;
@property(nonatomic, strong) NSButton *hotkeyResetButton;
@property(nonatomic, strong) NSButton *hotkeyClearButton;
@property(nonatomic, strong) NSTextField *hotkeyHintLabel;
@property(nonatomic, strong) NSTextField *shortcutHintLabel;
@property(nonatomic, strong) NSPopUpButton *notifyModePopup;
@property(nonatomic, strong) NSButton *disguiseButton;
@property(nonatomic, strong) NSPopUpButton *resignPopup;
@property(nonatomic, strong) NSPopUpButton *idlePopup;
@property(nonatomic, strong) NSButton *lockOnScreenLockCheckbox;
@property(nonatomic, strong) NSButton *lockOnMinimizeCheckbox;
@property(nonatomic, copy) NSString *draftDisguiseTitle;
@property(nonatomic, copy) NSString *draftDisguiseBody;
@property(nonatomic, assign) NSInteger draftHotkeyKeyCode;
@property(nonatomic, assign) WCRPrivateFriendHotkeyModifiers draftHotkeyModifiers;
@property(nonatomic, assign) BOOL isRecordingHotkey;
@property(nonatomic, strong) id hotkeyRecorderMonitor;
@property(nonatomic, assign) BOOL colorPanelShownByManager;
@property(nonatomic, assign) BOOL isApplyingSave;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary<NSString *, id> *> *rows;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary<NSString *, id> *> *visible;
@end

static void AddManagerRow(NSMutableArray<NSMutableDictionary<NSString *, id> *> *rows,
                          NSMutableSet<NSString *> *seen,
                          NSString * _Nullable userName,
                          NSSet<NSString *> *selected) {
    NSString *who = Trimmed(userName);
    if (!WCRPrivateFriendValidUsername(who) || [seen containsObject:who]) return;
    NSString *title = PreferredDisplayName(who);
    [rows addObject:[@{
        @"userName": who,
        @"title": title.length > 0 ? title : who,
        @"kind": IsGroupID(who) ? @"群" : @"联系人",
        @"selected": @([selected containsObject:who]),
    } mutableCopy]];
    [seen addObject:who];
}

static void SelectPopupItemByTag(NSPopUpButton *popup, NSInteger tag, NSString * _Nullable customTitle) {
    NSInteger idx = [popup indexOfItemWithTag:tag];
    if (idx >= 0) {
        [popup selectItemAtIndex:idx];
        return;
    }
    if (customTitle.length > 0) {
        [popup addItemWithTitle:customTitle];
        popup.lastItem.tag = tag;
        [popup selectItem:popup.lastItem];
    } else if (popup.numberOfItems > 0) {
        [popup selectItemAtIndex:0];
    }
}

static void ResetUnreadDotSizePopupPresets(NSPopUpButton *popup) {
    [popup removeAllItems];
    static const NSInteger kPresets[] = {4, 6, 8, 10, 12, 14};
    for (NSInteger size : kPresets) {
        NSString *title = (size == 6)
            ? @"6 px（默认）"
            : [NSString stringWithFormat:@"%ld px", (long)size];
        [popup addItemWithTitle:title];
        popup.lastItem.tag = size;
    }
}

static void ResetUnreadPetColorPopupPresets(NSPopUpButton *popup) {
    [popup removeAllItems];
    struct PetHuePreset {
        NSInteger hue;
        NSString *title;
    };
    static const PetHuePreset kPresets[] = {
        {-1, @"自动对比色（默认）"},
        {350, @"绯红"},
        {28, @"暖橙"},
        {50, @"琥珀金"},
        {145, @"翠绿"},
        {190, @"湖青"},
        {280, @"紫罗兰"},
        {325, @"樱粉"},
    };
    for (const PetHuePreset &preset : kPresets) {
        [popup addItemWithTitle:preset.title];
        popup.lastItem.tag = preset.hue;
    }
}

static void ResetResignPopupPresets(NSPopUpButton *popup) {
    [popup removeAllItems];
    [popup addItemWithTitle:@"关闭"];
    popup.lastItem.tag = -1;
    [popup addItemWithTitle:@"立即"];
    popup.lastItem.tag = 0;
    [popup addItemWithTitle:@"5 秒"];
    popup.lastItem.tag = 5;
    [popup addItemWithTitle:@"15 秒"];
    popup.lastItem.tag = 15;
    [popup addItemWithTitle:@"30 秒"];
    popup.lastItem.tag = 30;
    [popup addItemWithTitle:@"1 分钟"];
    popup.lastItem.tag = 60;
}

static void ResetIdlePopupPresets(NSPopUpButton *popup) {
    [popup removeAllItems];
    [popup addItemWithTitle:@"关闭"];
    popup.lastItem.tag = 0;
    [popup addItemWithTitle:@"1 分钟"];
    popup.lastItem.tag = 1;
    [popup addItemWithTitle:@"3 分钟"];
    popup.lastItem.tag = 3;
    [popup addItemWithTitle:@"5 分钟"];
    popup.lastItem.tag = 5;
    [popup addItemWithTitle:@"15 分钟"];
    popup.lastItem.tag = 15;
}

@implementation WCRPrivateFriendManagerController

- (void)deactivateColorWells {
    BOOL wasActive = self.unreadDotLightColorWell.isActive || self.unreadDotDarkColorWell.isActive;
    [self.unreadDotLightColorWell deactivate];
    [self.unreadDotDarkColorWell deactivate];
    if ((wasActive || self.colorPanelShownByManager) && [NSColorPanel sharedColorPanelExists]) {
        [[NSColorPanel sharedColorPanel] orderOut:nil];
    }
    self.colorPanelShownByManager = NO;
}

- (void)windowWillClose:(NSNotification *)note {
    (void)note;
    [self stopRecordingHotkey];
    [self deactivateColorWells];
}

- (void)stopRecordingHotkey {
    if (self.hotkeyRecorderMonitor) {
        [NSEvent removeMonitor:self.hotkeyRecorderMonitor];
        self.hotkeyRecorderMonitor = nil;
    }
    self.isRecordingHotkey = NO;
    gIsRecordingHotkey = NO;
    [self refreshHotkeyUI];
}

- (void)refreshHotkeyUI {
    NSString *display = WCRFormatHotkeyDisplay(self.draftHotkeyKeyCode, self.draftHotkeyModifiers);
    if (self.isRecordingHotkey) {
        self.hotkeyRecordButton.title = @"请按下快捷键…（Esc 取消）";
        self.hotkeyHintLabel.stringValue = @"按 Esc 取消，⌫ 禁用";
    } else if (display.length > 0) {
        self.hotkeyRecordButton.title = [NSString stringWithFormat:@"%@（点击修改）", display];
        self.hotkeyHintLabel.stringValue = @"支持组合键或 F1–F12";
    } else {
        self.hotkeyRecordButton.title = @"已禁用（点击设置）";
        self.hotkeyHintLabel.stringValue = @"支持组合键或 F1–F12";
    }

    BOOL isDefault = (self.draftHotkeyKeyCode == WCRPrivateFriendDefaultHotkeyKeyCode &&
                      self.draftHotkeyModifiers == WCRPrivateFriendDefaultHotkeyModifiers);
    self.hotkeyResetButton.enabled = !isDefault;
    self.hotkeyClearButton.enabled = (self.draftHotkeyKeyCode >= 0);

    if (display.length > 0) {
        self.shortcutHintLabel.stringValue =
            [NSString stringWithFormat:@"快捷键：%@ 快速锁定 / 解锁", display];
        self.hideMenuCheckbox.toolTip =
            [NSString stringWithFormat:
                @"锁定时从 WCRefine 菜单隐藏「私密好友」，在首页搜索框输密码、聊天输 #wcrmy、按 %@ 或按住 Option 打开菜单可恢复",
                display];
    } else {
        self.shortcutHintLabel.stringValue = @"快捷键：已禁用";
        self.hideMenuCheckbox.toolTip =
            @"锁定时从 WCRefine 菜单隐藏「私密好友」，在首页搜索框输密码、聊天输 #wcrmy 或按住 Option 打开菜单可恢复";
    }
}

- (void)toggleRecordHotkey:(id)sender {
    (void)sender;
    if (self.isRecordingHotkey) {
        [self stopRecordingHotkey];
        return;
    }
    self.isRecordingHotkey = YES;
    gIsRecordingHotkey = YES;
    [self refreshHotkeyUI];

    __weak typeof(self) weakSelf = self;
    const NSEventMask mask = NSEventMaskKeyDown | NSEventMaskFlagsChanged |
                             NSEventMaskLeftMouseDown | NSEventMaskRightMouseDown;
    self.hotkeyRecorderMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:mask
                                                                       handler:^NSEvent * _Nullable(NSEvent * _Nonnull event) {
        WCRPrivateFriendManagerController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.isRecordingHotkey) return event;

        if (event.type == NSEventTypeLeftMouseDown || event.type == NSEventTypeRightMouseDown) {
            if (event.window == strongSelf.window) {
                NSPoint pt = [strongSelf.hotkeyRecordButton convertPoint:event.locationInWindow fromView:nil];
                if (NSPointInRect(pt, strongSelf.hotkeyRecordButton.bounds)) {
                    return event;
                }
            }
            [strongSelf stopRecordingHotkey];
            return event;
        }

        if (event.type == NSEventTypeFlagsChanged) {
            WCRPrivateFriendHotkeyModifiers mods = WCRHotkeyModifiersFromEventFlags(event.modifierFlags);
            if (mods != WCRPrivateFriendHotkeyModifierNone) {
                strongSelf.hotkeyRecordButton.title =
                    [NSString stringWithFormat:@"%@…", WCRFormatHotkeyModifiers(mods)];
            } else {
                strongSelf.hotkeyRecordButton.title = @"请按下快捷键…（Esc 取消）";
            }
            return event;
        }

        if (event.type == NSEventTypeKeyDown) {
            NSInteger code = (NSInteger)event.keyCode;
            WCRPrivateFriendHotkeyModifiers mods = WCRHotkeyModifiersFromEventFlags(event.modifierFlags);
            if (code == 0x35 && mods == WCRPrivateFriendHotkeyModifierNone) {
                [strongSelf stopRecordingHotkey];
                return nil;
            }
            if ((code == 0x33 || code == 0x75) && mods == WCRPrivateFriendHotkeyModifierNone) {
                strongSelf.draftHotkeyKeyCode = WCRPrivateFriendHotkeyDisabledKeyCode;
                strongSelf.draftHotkeyModifiers = WCRPrivateFriendHotkeyModifierNone;
                [strongSelf stopRecordingHotkey];
                return nil;
            }
            if (WCRPrivateFriendIsValidHotkey(code, mods)) {
                strongSelf.draftHotkeyKeyCode = code;
                strongSelf.draftHotkeyModifiers = mods;
                [strongSelf stopRecordingHotkey];
                return nil;
            }
            NSBeep();
            strongSelf.hotkeyHintLabel.stringValue = @"需配合 ⌘ / ⌥ / ⌃ 使用";
            return nil;
        }
        return event;
    }];
}

- (void)resetHotkeyToDefault:(id)sender {
    (void)sender;
    self.draftHotkeyKeyCode = WCRPrivateFriendDefaultHotkeyKeyCode;
    self.draftHotkeyModifiers = WCRPrivateFriendDefaultHotkeyModifiers;
    [self stopRecordingHotkey];
}

- (void)clearHotkey:(id)sender {
    (void)sender;
    self.draftHotkeyKeyCode = WCRPrivateFriendHotkeyDisabledKeyCode;
    self.draftHotkeyModifiers = WCRPrivateFriendHotkeyModifierNone;
    [self stopRecordingHotkey];
}

- (void)present {
    if (!self.window) [self build];
    [self reloadAllFromStore];
    self.tabSwitcher.selectedSegment = 0;
    [self.tabView selectTabViewItemAtIndex:0];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)closeIfLocked {
    if (self.isApplyingSave) return;
    if (!self.window || !self.window.visible) return;
    if (WCRPrivateFriendIsLocked()) {
        [self stopRecordingHotkey];
        [self deactivateColorWells];
        self.rows = [NSMutableArray array];
        self.visible = [NSMutableArray array];
        [self.table reloadData];
        [self.window orderOut:nil];
    }
}

- (void)reloadIfVisible {
    if (!self.window || !self.window.visible) return;
    if (WCRPrivateFriendIsLocked()) {
        [self closeIfLocked];
        return;
    }
    [self reloadAllFromStore];
}

- (void)updateStatusOnly {
    if (!self.window) return;
    NSUInteger selectedCount = 0;
    if (self.rows.count > 0 && self.window.visible) {
        for (NSDictionary *row in self.rows) {
            if ([row[@"selected"] boolValue]) selectedCount++;
        }
    } else {
        selectedCount = WCRPrivateFriendSelectedUsernames().count;
    }

    NSString *stateText;
    if (!WCRPrivateFriendIsEnabled()) {
        stateText = WCRPrivateFriendHasPassword() ? @"未启用" : @"未启用（未设密码）";
    } else if (WCRPrivateFriendIsLocked()) {
        stateText = @"已启用（已锁定）";
    } else {
        stateText = @"已启用（已解锁）";
    }

    NSString *suffix = WCRPrivateFriendIsDefaultPassword() ? @" · 默认密码" : @"";
    self.statusLabel.stringValue = [NSString stringWithFormat:
        @"当前状态：%@ · 密友 %lu 位 · 保护层级 %@%@",
        stateText,
        (unsigned long)selectedCount,
        TierSummaryString(),
        suffix];

    BOOL supportsProfile = WCRPrivateFriendSupportsProfile(WCRCurrentProcessProfile(nil));
    BOOL isEnabled = WCRPrivateFriendIsEnabled();
    self.enabledCheckbox.enabled = supportsProfile || isEnabled;
    self.passwordButton.title = WCRPrivateFriendHasPassword() ? @"修改密码…" : @"设置密码…";
    self.lockNowButton.enabled = isEnabled && !WCRPrivateFriendIsLocked();
}

- (void)reloadAllFromStore {
    NSMutableArray<NSMutableDictionary<NSString *, id> *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSArray<NSString *> *selectedList = WCRPrivateFriendSelectedUsernames();
    NSSet<NSString *> *selectedSet = [NSSet setWithArray:selectedList];

    for (NSString *userName in selectedList) {
        AddManagerRow(rows, seen, userName, selectedSet);
    }
    for (NSDictionary<NSString *, NSString *> *session in WCROriginalIDRecentSessions()) {
        AddManagerRow(rows, seen, session[@"value"], selectedSet);
    }
    for (NSDictionary<NSString *, NSString *> *record in WCRContactNameRecords()) {
        AddManagerRow(rows, seen, record[@"userName"], selectedSet);
    }

    self.rows = rows;
    self.searchField.stringValue = @"";
    self.addField.stringValue = @"";

    BOOL supportsProfile = WCRPrivateFriendSupportsProfile(WCRCurrentProcessProfile(nil));
    BOOL isEnabled = WCRPrivateFriendIsEnabled();
    self.enabledCheckbox.state = isEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.enabledCheckbox.enabled = supportsProfile || isEnabled;

    // Tab 1 Section 1: Hide & Protect
    self.blockVoipCheckbox.state = WCRPrivateFriendBlockVoipEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.hideMomentsCheckbox.state = WCRPrivateFriendHideMomentsEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.hideMenuCheckbox.state = WCRPrivateFriendHideMenuWhenLocked() ? NSControlStateValueOn : NSControlStateValueOff;
    self.unreadDotCheckbox.state = WCRPrivateFriendUnreadDotEnabled() ? NSControlStateValueOn : NSControlStateValueOff;

    ResetUnreadDotSizePopupPresets(self.unreadDotSizePopup);
    NSInteger dotSize = std::clamp(WCRPrivateFriendUnreadDotSize(), (NSInteger)1, (NSInteger)15);
    NSString *dotSizeCustom = [NSString stringWithFormat:@"%ld px", (long)dotSize];
    SelectPopupItemByTag(self.unreadDotSizePopup, dotSize, dotSizeCustom);

    self.unreadDotLightColorWell.color = ParseHexARGBColor(
        WCRPrivateFriendUnreadDotColorLight(),
        [NSColor colorWithSRGBRed:0.0 green:0.0 blue:0.0 alpha:0.3]);
    self.unreadDotDarkColorWell.color = ParseHexARGBColor(
        WCRPrivateFriendUnreadDotColorDark(),
        [NSColor colorWithSRGBRed:1.0 green:1.0 blue:1.0 alpha:0.4]);
    [self updateUnreadDotControlsEnabled];

    self.unreadPetColorCheckbox.state =
        WCRPrivateFriendUnreadPetColorEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    ResetUnreadPetColorPopupPresets(self.unreadPetColorPopup);
    NSInteger alertHue = WCRPrivateFriendUnreadPetAlertHue();
    NSString *customHueTitle =
        (alertHue >= 0) ? [NSString stringWithFormat:@"自定义（%ld°）", (long)alertHue] : nil;
    SelectPopupItemByTag(self.unreadPetColorPopup, alertHue, customHueTitle);
    [self updateUnreadPetColorControlsEnabled];

    // Tab 1 Section 2: Unlock & Quick Actions
    self.searchUnlockCheckbox.state = WCRPrivateFriendSearchUnlockEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.chatUnlockCheckbox.state = WCRPrivateFriendChatCommandUnlockEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.returnHomeCheckbox.state = WCRPrivateFriendReturnHomeAfterSearchUnlock() ? NSControlStateValueOn : NSControlStateValueOff;
    self.touchIDCheckbox.state = WCRPrivateFriendTouchIDEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.quickRemoveCheckbox.state = WCRPrivateFriendQuickRemoveByWxidEnabled() ? NSControlStateValueOn : NSControlStateValueOff;

    NSInteger hkCode = WCRPrivateFriendDefaultHotkeyKeyCode;
    WCRPrivateFriendHotkeyModifiers hkMods = WCRPrivateFriendDefaultHotkeyModifiers;
    (void)WCRPrivateFriendGetHotkey(&hkCode, &hkMods);
    self.draftHotkeyKeyCode = hkCode;
    self.draftHotkeyModifiers = hkMods;
    [self stopRecordingHotkey];

    // Tab 1 Section 3: Notification & Auto-Lock
    self.lockOnScreenLockCheckbox.state = WCRPrivateFriendLockOnScreenLockEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.lockOnMinimizeCheckbox.state = WCRPrivateFriendLockOnMinimizeEnabled() ? NSControlStateValueOn : NSControlStateValueOff;

    self.draftDisguiseTitle = WCRPrivateFriendDisguiseTitle() ?: @"";
    self.draftDisguiseBody = WCRPrivateFriendDisguiseBody() ?: @"";

    WCRPrivateFriendNotifyMode notifyMode = WCRPrivateFriendNotifyModeCurrent();
    SelectPopupItemByTag(self.notifyModePopup, (NSInteger)notifyMode, nil);
    [self updateDisguiseButtonVisibility];

    ResetResignPopupPresets(self.resignPopup);
    NSInteger resignDelay = WCRPrivateFriendLockOnResignDelaySeconds();
    NSString *resignCustom = (resignDelay > 0) ? [NSString stringWithFormat:@"%ld 秒", (long)resignDelay] : nil;
    SelectPopupItemByTag(self.resignPopup, resignDelay < 0 ? -1 : resignDelay, resignCustom);

    ResetIdlePopupPresets(self.idlePopup);
    NSInteger idleMinutes = WCRPrivateFriendIdleLockMinutes();
    NSString *idleCustom = (idleMinutes > 0) ? [NSString stringWithFormat:@"%ld 分钟", (long)idleMinutes] : nil;
    SelectPopupItemByTag(self.idlePopup, idleMinutes <= 0 ? 0 : idleMinutes, idleCustom);

    [self applyFilter];
    [self updateStatusOnly];
}

- (void)build {
    NSWindow *window = [[WCRPrivateFriendManagerWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 640, 628)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.title = @"私密好友管理";
    window.releasedWhenClosed = NO;
    window.level = NSFloatingWindowLevel;
    window.sharingType = NSWindowSharingNone;
    window.delegate = self;
    self.window = window;

    NSView *content = window.contentView;

    // Top status banner + enable toggle
    self.statusLabel = [NSTextField labelWithString:@""];
    self.statusLabel.frame = NSMakeRect(20, 592, 480, 22);
    self.statusLabel.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
    self.statusLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    self.enabledCheckbox = [NSButton checkboxWithTitle:@"启用私密好友" target:self action:@selector(enabledToggled:)];
    self.enabledCheckbox.frame = NSMakeRect(508, 593, 112, 20);
    self.enabledCheckbox.font = [NSFont systemFontOfSize:12];

    // Action buttons row
    NSButton *importFileBtn = [NSButton buttonWithTitle:@"导入 WCRefine-S 配置…" target:self action:@selector(importFromFile:)];
    importFileBtn.frame = NSMakeRect(20, 558, 156, 28);
    importFileBtn.controlSize = NSControlSizeSmall;

    NSButton *importTextBtn = [NSButton buttonWithTitle:@"粘贴导入…" target:self action:@selector(importFromText:)];
    importTextBtn.frame = NSMakeRect(181, 558, 80, 28);
    importTextBtn.controlSize = NSControlSizeSmall;

    NSButton *exportBtn = [NSButton buttonWithTitle:@"导出密友配置…" target:self action:@selector(exportConfig:)];
    exportBtn.frame = NSMakeRect(266, 558, 102, 28);
    exportBtn.controlSize = NSControlSizeSmall;

    self.passwordButton = [NSButton buttonWithTitle:@"修改密码…" target:self action:@selector(changePassword:)];
    self.passwordButton.frame = NSMakeRect(373, 558, 80, 28);
    self.passwordButton.controlSize = NSControlSizeSmall;

    NSButton *statusBtn = [NSButton buttonWithTitle:@"保护状态…" target:self action:@selector(showStatus:)];
    statusBtn.frame = NSMakeRect(458, 558, 80, 28);
    statusBtn.controlSize = NSControlSizeSmall;

    self.lockNowButton = [NSButton buttonWithTitle:@"立即锁定" target:self action:@selector(lockNow:)];
    self.lockNowButton.frame = NSMakeRect(543, 558, 77, 28);
    self.lockNowButton.controlSize = NSControlSizeSmall;

    // Tab switcher + header separator
    self.tabSwitcher = [NSSegmentedControl segmentedControlWithLabels:@[@"密友名单", @"保护与高级设置"]
                                                         trackingMode:NSSegmentSwitchTrackingSelectOne
                                                               target:self
                                                               action:@selector(tabSwitched:)];
    self.tabSwitcher.frame = NSMakeRect(190, 520, 260, 24);
    self.tabSwitcher.segmentDistribution = NSSegmentDistributionFillEqually;
    self.tabSwitcher.selectedSegment = 0;

    NSBox *sepHeader = [[NSBox alloc] initWithFrame:NSMakeRect(20, 512, 600, 1)];
    sepHeader.boxType = NSBoxSeparator;

    // Tab view container (640 x 463 between sep2 at y=48 and sepHeader at y=512)
    self.tabView = [[NSTabView alloc] initWithFrame:NSMakeRect(0, 49, 640, 463)];
    self.tabView.tabViewType = NSNoTabsNoBorder;
    self.tabView.drawsBackground = NO;

    // ---- Tab 0: 密友名单 ----
    NSTabViewItem *listTabItem = [[NSTabViewItem alloc] initWithIdentifier:@"friends"];
    NSView *listView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 640, 463)];
    listTabItem.view = listView;

    self.searchField = [[NSSearchField alloc] initWithFrame:NSMakeRect(20, 425, 600, 26)];
    self.searchField.placeholderString = @"搜索名称、备注或 wxid / 群聊 ID";
    self.searchField.delegate = self;
    self.searchField.target = self;
    self.searchField.action = @selector(searchChanged:);

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 52, 600, 365)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;

    NSTableView *table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    NSTableColumn *checkCol = [[NSTableColumn alloc] initWithIdentifier:@"selected"];
    checkCol.title = @"密友";
    checkCol.width = 46;
    NSButtonCell *checkCell = [[NSButtonCell alloc] init];
    checkCell.buttonType = NSButtonTypeSwitch;
    checkCell.title = @"";
    checkCol.dataCell = checkCell;
    [table addTableColumn:checkCol];

    NSTableColumn *kindCol = [[NSTableColumn alloc] initWithIdentifier:@"kind"];
    kindCol.title = @"类型";
    kindCol.width = 52;
    [table addTableColumn:kindCol];

    NSTableColumn *nameCol = [[NSTableColumn alloc] initWithIdentifier:@"title"];
    nameCol.title = @"名称";
    nameCol.width = 204;
    [table addTableColumn:nameCol];

    NSTableColumn *idCol = [[NSTableColumn alloc] initWithIdentifier:@"userName"];
    idCol.title = @"wxid / 群聊 ID";
    idCol.width = 272;
    [table addTableColumn:idCol];

    table.dataSource = self;
    table.delegate = self;
    table.headerView = [[NSTableHeaderView alloc] init];
    scroll.documentView = table;
    self.table = table;

    self.addField = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 15, 404, 24)];
    self.addField.placeholderString = @"手动输入 wxid 或群聊 ID";
    self.addField.target = self;
    self.addField.action = @selector(addManualUser:);
    self.addField.cell.sendsActionOnEndEditing = NO;

    NSButton *addBtn = [NSButton buttonWithTitle:@"添加" target:self action:@selector(addManualUser:)];
    addBtn.frame = NSMakeRect(432, 12, 88, 30);

    NSButton *clearBtn = [NSButton buttonWithTitle:@"清空名单" target:self action:@selector(clearList:)];
    clearBtn.frame = NSMakeRect(528, 12, 92, 30);

    for (NSView *view in @[self.searchField, scroll, self.addField, addBtn, clearBtn]) {
        [listView addSubview:view];
    }
    [self.tabView addTabViewItem:listTabItem];

    // ---- Tab 1: 保护与高级设置 ----
    NSTabViewItem *settingsTabItem = [[NSTabViewItem alloc] initWithIdentifier:@"settings"];
    NSView *settingsView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 640, 463)];
    settingsTabItem.view = settingsView;

    auto makeSectionTitle = ^NSTextField *(NSString *title, CGFloat y) {
        NSTextField *lbl = [NSTextField labelWithString:title];
        lbl.frame = NSMakeRect(20, y, 240, 18);
        lbl.font = [NSFont systemFontOfSize:12 weight:NSFontWeightSemibold];
        lbl.textColor = [NSColor secondaryLabelColor];
        return lbl;
    };

    // Section 1: 隐藏与保护
    NSTextField *sec1Title = makeSectionTitle(@"隐藏与保护", 435);

    self.blockVoipCheckbox = [NSButton checkboxWithTitle:@"屏蔽密友来电弹窗" target:nil action:nil];
    self.blockVoipCheckbox.frame = NSMakeRect(28, 406, 276, 20);

    self.hideMomentsCheckbox = [NSButton checkboxWithTitle:@"隐藏密友朋友圈" target:nil action:nil];
    self.hideMomentsCheckbox.frame = NSMakeRect(326, 406, 294, 20);

    self.hideMenuCheckbox = [NSButton checkboxWithTitle:@"锁定时隐藏 WCRefine 菜单入口" target:nil action:nil];
    self.hideMenuCheckbox.frame = NSMakeRect(28, 380, 276, 20);
    self.hideMenuCheckbox.toolTip = @"锁定时从 WCRefine 菜单隐藏「私密好友」，在首页搜索框输密码、聊天输 #wcrmy、按 ⌃⌥⌘L 或按住 Option 打开菜单可恢复";

    self.unreadDotCheckbox = [NSButton checkboxWithTitle:@"隐藏密友未读圆点提醒"
                                                  target:self
                                                  action:@selector(unreadDotToggled:)];
    self.unreadDotCheckbox.frame = NSMakeRect(326, 380, 294, 20);

    self.unreadDotSizeLabel = [NSTextField labelWithString:@"大小"];
    self.unreadDotSizeLabel.frame = NSMakeRect(46, 351, 32, 18);
    self.unreadDotSizeLabel.font = [NSFont systemFontOfSize:12];

    self.unreadDotSizePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(82, 347, 118, 26) pullsDown:NO];
    ResetUnreadDotSizePopupPresets(self.unreadDotSizePopup);

    self.unreadDotLightLabel = [NSTextField labelWithString:@"浅色"];
    self.unreadDotLightLabel.frame = NSMakeRect(216, 351, 32, 18);
    self.unreadDotLightLabel.font = [NSFont systemFontOfSize:12];

    __weak typeof(self) weakSelf = self;
    void (^noteColorPanelShown)(void) = ^{
        weakSelf.colorPanelShownByManager = YES;
    };

    self.unreadDotLightColorWell = [[WCRAlphaColorWell alloc] initWithFrame:NSMakeRect(250, 348, 44, 24)];
    self.unreadDotLightColorWell.onActivate = noteColorPanelShown;
    self.unreadDotLightColorWell.target = self;
    self.unreadDotLightColorWell.action = @selector(unreadDotColorChanged:);

    self.unreadDotDarkLabel = [NSTextField labelWithString:@"深色"];
    self.unreadDotDarkLabel.frame = NSMakeRect(306, 351, 32, 18);
    self.unreadDotDarkLabel.font = [NSFont systemFontOfSize:12];

    self.unreadDotDarkColorWell = [[WCRAlphaColorWell alloc] initWithFrame:NSMakeRect(340, 348, 44, 24)];
    self.unreadDotDarkColorWell.onActivate = noteColorPanelShown;
    self.unreadDotDarkColorWell.target = self;
    self.unreadDotDarkColorWell.action = @selector(unreadDotColorChanged:);

    self.unreadDotHintLabel = [NSTextField labelWithString:@"点击色块可调颜色与透明度"];
    self.unreadDotHintLabel.frame = NSMakeRect(396, 352, 224, 16);
    self.unreadDotHintLabel.font = [NSFont systemFontOfSize:11];
    self.unreadDotHintLabel.textColor = [NSColor secondaryLabelColor];

    self.unreadPetColorCheckbox = [NSButton checkboxWithTitle:@"未读时桌宠自动变色"
                                                       target:self
                                                       action:@selector(unreadPetColorToggled:)];
    self.unreadPetColorCheckbox.frame = NSMakeRect(28, 316, 164, 20);

    self.unreadPetColorLabel = [NSTextField labelWithString:@"提醒颜色"];
    self.unreadPetColorLabel.frame = NSMakeRect(200, 317, 54, 18);
    self.unreadPetColorLabel.font = [NSFont systemFontOfSize:12];

    self.unreadPetColorPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(256, 313, 142, 26) pullsDown:NO];
    ResetUnreadPetColorPopupPresets(self.unreadPetColorPopup);
    self.unreadPetColorPopup.target = self;
    self.unreadPetColorPopup.action = @selector(unreadPetColorSelectionChanged:);

    NSBox *petSwatch = [[NSBox alloc] initWithFrame:NSMakeRect(404, 317, 18, 18)];
    petSwatch.boxType = NSBoxCustom;
    petSwatch.titlePosition = NSNoTitle;
    petSwatch.borderWidth = 1.0;
    petSwatch.cornerRadius = 4.0;
    petSwatch.contentViewMargins = NSMakeSize(0, 0);
    petSwatch.borderColor = [NSColor separatorColor];
    petSwatch.fillColor = WCRFloatingIDHueColor(WCRFloatingIDAutoContrastHue(WCRFloatingIDHue()));
    self.unreadPetColorSwatch = petSwatch;

    self.unreadPetColorHintLabel = [NSTextField labelWithString:@"解锁或已读后自动恢复原色"];
    self.unreadPetColorHintLabel.frame = NSMakeRect(428, 318, 192, 16);
    self.unreadPetColorHintLabel.font = [NSFont systemFontOfSize:11];
    self.unreadPetColorHintLabel.textColor = [NSColor secondaryLabelColor];
    self.unreadPetColorHintLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    NSBox *secSep1 = [[NSBox alloc] initWithFrame:NSMakeRect(20, 300, 600, 1)];
    secSep1.boxType = NSBoxSeparator;

    // Section 2: 解锁与快捷操作
    NSTextField *sec2Title = makeSectionTitle(@"解锁与快捷操作", 274);

    self.searchUnlockCheckbox = [NSButton checkboxWithTitle:@"搜索框输入密码解锁" target:nil action:nil];
    self.searchUnlockCheckbox.frame = NSMakeRect(28, 246, 276, 20);

    self.chatUnlockCheckbox = [NSButton checkboxWithTitle:@"聊天输入 #wcrmy 解锁" target:nil action:nil];
    self.chatUnlockCheckbox.frame = NSMakeRect(326, 246, 294, 20);

    self.returnHomeCheckbox = [NSButton checkboxWithTitle:@"解锁后自动关闭搜索" target:nil action:nil];
    self.returnHomeCheckbox.frame = NSMakeRect(28, 220, 276, 20);

    self.touchIDCheckbox = [NSButton checkboxWithTitle:@"支持 Touch ID 解锁" target:nil action:nil];
    self.touchIDCheckbox.frame = NSMakeRect(326, 220, 294, 20);

    self.quickRemoveCheckbox = [NSButton checkboxWithTitle:@"便捷移除密友（搜索完整 wxid）" target:nil action:nil];
    self.quickRemoveCheckbox.frame = NSMakeRect(28, 194, 360, 20);

    NSTextField *hotkeyLabel = [NSTextField labelWithString:@"锁定 / 解锁快捷键"];
    hotkeyLabel.frame = NSMakeRect(28, 164, 112, 18);
    hotkeyLabel.font = [NSFont systemFontOfSize:12];

    self.hotkeyRecordButton = [NSButton buttonWithTitle:@"⌃⌥⌘L（点击修改）"
                                                 target:self
                                                 action:@selector(toggleRecordHotkey:)];
    self.hotkeyRecordButton.frame = NSMakeRect(144, 159, 188, 26);
    self.hotkeyRecordButton.controlSize = NSControlSizeSmall;

    self.hotkeyResetButton = [NSButton buttonWithTitle:@"恢复默认"
                                                target:self
                                                action:@selector(resetHotkeyToDefault:)];
    self.hotkeyResetButton.frame = NSMakeRect(338, 159, 76, 26);
    self.hotkeyResetButton.controlSize = NSControlSizeSmall;

    self.hotkeyClearButton = [NSButton buttonWithTitle:@"禁用"
                                                target:self
                                                action:@selector(clearHotkey:)];
    self.hotkeyClearButton.frame = NSMakeRect(420, 159, 54, 26);
    self.hotkeyClearButton.controlSize = NSControlSizeSmall;

    self.hotkeyHintLabel = [NSTextField labelWithString:@"支持组合键或 F1–F12"];
    self.hotkeyHintLabel.frame = NSMakeRect(482, 165, 138, 16);
    self.hotkeyHintLabel.font = [NSFont systemFontOfSize:11];
    self.hotkeyHintLabel.textColor = [NSColor secondaryLabelColor];
    self.hotkeyHintLabel.lineBreakMode = NSLineBreakByTruncatingTail;

    NSBox *secSep2 = [[NSBox alloc] initWithFrame:NSMakeRect(20, 148, 600, 1)];
    secSep2.boxType = NSBoxSeparator;

    // Section 3: 通知与自动锁定
    NSTextField *sec3Title = makeSectionTitle(@"通知与自动锁定", 122);

    NSTextField *notifyLabel = [NSTextField labelWithString:@"通知策略"];
    notifyLabel.frame = NSMakeRect(28, 89, 58, 18);
    notifyLabel.font = [NSFont systemFontOfSize:12];

    self.notifyModePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(90, 84, 162, 26) pullsDown:NO];
    [self.notifyModePopup addItemWithTitle:@"静默隐藏（默认）"];
    self.notifyModePopup.lastItem.tag = (NSInteger)WCRPrivateFriendNotifyModeSuppress;
    [self.notifyModePopup addItemWithTitle:@"伪装通知"];
    self.notifyModePopup.lastItem.tag = (NSInteger)WCRPrivateFriendNotifyModeDisguise;
    self.notifyModePopup.target = self;
    self.notifyModePopup.action = @selector(notifyModeChanged:);

    self.disguiseButton = [NSButton buttonWithTitle:@"伪装文案…" target:self action:@selector(editDisguiseText:)];
    self.disguiseButton.frame = NSMakeRect(258, 84, 92, 26);
    self.disguiseButton.controlSize = NSControlSizeSmall;

    NSButton *disablePwdBtn = [NSButton buttonWithTitle:@"设置关闭密码…" target:self action:@selector(setDisablePassword:)];
    disablePwdBtn.frame = NSMakeRect(496, 84, 124, 26);
    disablePwdBtn.controlSize = NSControlSizeSmall;

    NSTextField *resignLabel = [NSTextField labelWithString:@"切后台自动锁定"];
    resignLabel.frame = NSMakeRect(28, 54, 96, 18);
    resignLabel.font = [NSFont systemFontOfSize:12];

    self.resignPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(126, 49, 114, 26) pullsDown:NO];
    ResetResignPopupPresets(self.resignPopup);

    NSTextField *idleLabel = [NSTextField labelWithString:@"空闲自动锁定"];
    idleLabel.frame = NSMakeRect(272, 54, 86, 18);
    idleLabel.font = [NSFont systemFontOfSize:12];

    self.idlePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(360, 49, 116, 26) pullsDown:NO];
    ResetIdlePopupPresets(self.idlePopup);

    self.lockOnScreenLockCheckbox = [NSButton checkboxWithTitle:@"锁屏/休眠自动锁定" target:nil action:nil];
    self.lockOnScreenLockCheckbox.frame = NSMakeRect(28, 20, 276, 20);

    self.lockOnMinimizeCheckbox = [NSButton checkboxWithTitle:@"最小化/隐藏微信时自动锁定" target:nil action:nil];
    self.lockOnMinimizeCheckbox.frame = NSMakeRect(326, 20, 294, 20);

    NSArray<NSView *> *settingsViews = @[
        sec1Title,
        self.blockVoipCheckbox, self.hideMomentsCheckbox,
        self.hideMenuCheckbox, self.unreadDotCheckbox,
        self.unreadDotSizeLabel, self.unreadDotSizePopup,
        self.unreadDotLightLabel, self.unreadDotLightColorWell,
        self.unreadDotDarkLabel, self.unreadDotDarkColorWell,
        self.unreadDotHintLabel,
        self.unreadPetColorCheckbox, self.unreadPetColorLabel,
        self.unreadPetColorPopup, self.unreadPetColorSwatch,
        self.unreadPetColorHintLabel,
        secSep1,
        sec2Title,
        self.searchUnlockCheckbox, self.chatUnlockCheckbox,
        self.returnHomeCheckbox, self.touchIDCheckbox,
        self.quickRemoveCheckbox,
        hotkeyLabel, self.hotkeyRecordButton, self.hotkeyResetButton, self.hotkeyClearButton, self.hotkeyHintLabel,
        secSep2,
        sec3Title,
        notifyLabel, self.notifyModePopup, self.disguiseButton, disablePwdBtn,
        resignLabel, self.resignPopup, idleLabel, self.idlePopup,
        self.lockOnScreenLockCheckbox, self.lockOnMinimizeCheckbox,
    ];
    for (NSView *view in settingsViews) {
        [settingsView addSubview:view];
    }
    [self.tabView addTabViewItem:settingsTabItem];

    // Lower separator
    NSBox *sep2 = [[NSBox alloc] initWithFrame:NSMakeRect(20, 48, 600, 1)];
    sep2.boxType = NSBoxSeparator;

    // Footer
    self.shortcutHintLabel = [NSTextField labelWithString:@"快捷键：⌃⌥⌘L 快速锁定 / 解锁"];
    self.shortcutHintLabel.frame = NSMakeRect(20, 19, 320, 18);
    self.shortcutHintLabel.font = [NSFont systemFontOfSize:11];
    self.shortcutHintLabel.textColor = [NSColor secondaryLabelColor];

    NSButton *cancelBtn = [NSButton buttonWithTitle:@"取消" target:self action:@selector(cancel:)];
    cancelBtn.frame = NSMakeRect(416, 13, 88, 30);
    cancelBtn.keyEquivalent = @"\033";

    NSButton *saveBtn = [NSButton buttonWithTitle:@"保存并生效" target:self action:@selector(saveAndApply:)];
    saveBtn.frame = NSMakeRect(512, 13, 108, 30);
    saveBtn.keyEquivalent = @"\r";

    NSArray<NSView *> *chromeViews = @[
        self.statusLabel, self.enabledCheckbox,
        importFileBtn, importTextBtn, exportBtn, self.passwordButton, statusBtn, self.lockNowButton,
        self.tabSwitcher, sepHeader,
        self.tabView,
        sep2,
        self.shortcutHintLabel, cancelBtn, saveBtn,
    ];
    for (NSView *view in chromeViews) {
        [content addSubview:view];
    }
}

- (void)tabSwitched:(id)sender {
    (void)sender;
    [self stopRecordingHotkey];
    NSInteger idx = self.tabSwitcher.selectedSegment;
    if (idx < 0 || idx >= (NSInteger)self.tabView.numberOfTabViewItems) idx = 0;
    if (idx == 0) {
        [self deactivateColorWells];
    } else if (idx == 1) {
        [self updateUnreadPetColorControlsEnabled];
    }
    [self.tabView selectTabViewItemAtIndex:idx];
}

- (void)updateUnreadDotControlsEnabled {
    BOOL enabled = (self.unreadDotCheckbox.state == NSControlStateValueOn);
    self.unreadDotSizePopup.enabled = enabled;
    self.unreadDotLightColorWell.enabled = enabled;
    self.unreadDotDarkColorWell.enabled = enabled;
    NSColor *lblColor = enabled ? [NSColor labelColor] : [NSColor disabledControlTextColor];
    self.unreadDotSizeLabel.textColor = lblColor;
    self.unreadDotLightLabel.textColor = lblColor;
    self.unreadDotDarkLabel.textColor = lblColor;
    self.unreadDotHintLabel.textColor = enabled ? [NSColor secondaryLabelColor] : [NSColor disabledControlTextColor];
    if (!enabled) {
        [self deactivateColorWells];
    }
}

- (void)unreadDotToggled:(id)sender {
    (void)sender;
    [self updateUnreadDotControlsEnabled];
}

- (void)unreadDotColorChanged:(id)sender {
    (void)sender;
    self.colorPanelShownByManager = YES;
    [NSColorPanel sharedColorPanel].showsAlpha = YES;
}

- (void)updateUnreadPetColorControlsEnabled {
    BOOL enabled = (self.unreadPetColorCheckbox.state == NSControlStateValueOn);
    self.unreadPetColorPopup.enabled = enabled;
    NSColor *lblColor = enabled ? [NSColor labelColor] : [NSColor disabledControlTextColor];
    self.unreadPetColorLabel.textColor = lblColor;
    NSInteger tag = self.unreadPetColorPopup.selectedTag;
    CGFloat previewHue = (tag < 0)
        ? WCRFloatingIDAutoContrastHue(WCRFloatingIDHue())
        : (CGFloat)std::clamp<NSInteger>(tag, 0, 359);
    self.unreadPetColorSwatch.fillColor = WCRFloatingIDHueColor(previewHue);
    self.unreadPetColorSwatch.alphaValue = enabled ? 1.0 : 0.45;
    BOOL petOn = WCRFloatingIDIsEnabled();
    self.unreadPetColorHintLabel.stringValue = petOn
        ? @"解锁或已读后自动恢复原色"
        : @"需先开启「原始账号查询」桌宠";
    self.unreadPetColorHintLabel.textColor =
        enabled ? [NSColor secondaryLabelColor] : [NSColor disabledControlTextColor];
}

- (void)unreadPetColorToggled:(id)sender {
    (void)sender;
    [self updateUnreadPetColorControlsEnabled];
}

- (void)unreadPetColorSelectionChanged:(id)sender {
    (void)sender;
    [self updateUnreadPetColorControlsEnabled];
}

- (void)updateDisguiseButtonVisibility {
    BOOL isDisguise = (self.notifyModePopup.selectedTag == (NSInteger)WCRPrivateFriendNotifyModeDisguise);
    self.disguiseButton.hidden = !isDisguise;
}

- (void)applyFilter {
    NSString *query = Trimmed(self.searchField.stringValue).lowercaseString;
    self.visible = [NSMutableArray array];
    for (NSMutableDictionary<NSString *, id> *row in self.rows) {
        if (query.length == 0) {
            [self.visible addObject:row];
            continue;
        }
        NSString *title = [row[@"title"] lowercaseString] ?: @"";
        NSString *who = [row[@"userName"] lowercaseString] ?: @"";
        if ([title containsString:query] || [who containsString:query]) {
            [self.visible addObject:row];
        }
    }
    [self.table reloadData];
}

#pragma mark - Table DataSource / Delegate

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return (NSInteger)self.visible.count;
}

- (id)tableView:(NSTableView *)tableView
objectValueForTableColumn:(NSTableColumn *)tableColumn
            row:(NSInteger)row {
    (void)tableView;
    if (row < 0 || row >= (NSInteger)self.visible.count) return nil;
    return self.visible[(NSUInteger)row][tableColumn.identifier];
}

- (void)tableView:(NSTableView *)tableView
   setObjectValue:(id)object
   forTableColumn:(NSTableColumn *)tableColumn
              row:(NSInteger)row {
    (void)tableView;
    if (row < 0 || row >= (NSInteger)self.visible.count) return;
    if (![tableColumn.identifier isEqualToString:@"selected"]) return;
    self.visible[(NSUInteger)row][@"selected"] = @([object boolValue]);
    [self updateStatusOnly];
}

- (BOOL)tableView:(NSTableView *)tableView
shouldEditTableColumn:(NSTableColumn *)tableColumn
              row:(NSInteger)row {
    (void)tableView;
    (void)row;
    return [tableColumn.identifier isEqualToString:@"selected"];
}

#pragma mark - Search Field

- (void)searchChanged:(id)sender {
    (void)sender;
    [self applyFilter];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == self.searchField) {
        [self applyFilter];
    }
}

#pragma mark - Actions

- (void)enabledToggled:(id)sender {
    (void)sender;
    if (self.enabledCheckbox.state == NSControlStateValueOn) {
        if (!WCRPrivateFriendSupportsProfile(WCRCurrentProcessProfile(nil))) {
            self.enabledCheckbox.state = NSControlStateValueOff;
            PresentSimpleAlert(@"当前版本未适配", @"当前微信构建尚未适配私密好友隐藏钩子，暂无法启用。");
            return;
        }
        if (!WCRPrivateFriendHasPassword()) {
            self.enabledCheckbox.state = NSControlStateValueOff;
            WCRPrivateFriendNoteAuthModalBegin();
            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"请先设置密码";
            alert.informativeText = @"启用私密好友前需要先设置解锁密码。";
            [alert addButtonWithTitle:@"立即设置密码…"];
            [alert addButtonWithTitle:@"取消"];
            NSModalResponse resp = [alert runModal];
            WCRPrivateFriendNoteAuthModalEnd();
            if (resp == NSAlertFirstButtonReturn) {
                WCRPrivateFriendPresentSetPasswordFlowWithCompletion(^(BOOL saved) {
                    if (saved && WCRPrivateFriendSupportsProfile(WCRCurrentProcessProfile(nil))) {
                        self.enabledCheckbox.state = NSControlStateValueOn;
                    }
                    [self updateStatusOnly];
                });
            }
        }
    }
}

- (void)importFromFile:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentImportFromFile();
}

- (void)importFromText:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentImportFromText();
}

- (void)exportConfig:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentExportToFile();
}

- (void)changePassword:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentSetPasswordFlow();
}

- (void)setDisablePassword:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentSetDisablePasswordFlow();
}

- (void)showStatus:(id)sender {
    (void)sender;
    WCRPrivateFriendPresentStatusReport();
}

- (void)lockNow:(id)sender {
    (void)sender;
    if (!WCRPrivateFriendIsEnabled()) return;
    [self stopRecordingHotkey];
    [self deactivateColorWells];
    WCRPrivateFriendLockNow();
    WCRPrivateFriendRefreshAllUI(YES);
    [self.window orderOut:nil];
}

- (void)notifyModeChanged:(id)sender {
    (void)sender;
    [self updateDisguiseButtonVisibility];
}

- (void)editDisguiseText:(id)sender {
    (void)sender;
    WCRPrivateFriendNoteAuthModalBegin();
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"自定义伪装通知文案";
    alert.informativeText = @"收到密友消息通知时，用以下标题与正文替代原内容（点击主窗口「保存并生效」后生效）。";
    [alert addButtonWithTitle:@"确定"];
    [alert addButtonWithTitle:@"取消"];

    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 74)];
    NSTextField *titleLbl = [NSTextField labelWithString:@"标题"];
    titleLbl.frame = NSMakeRect(0, 48, 44, 18);
    NSTextField *titleField = [[NSTextField alloc] initWithFrame:NSMakeRect(48, 44, 272, 24)];
    titleField.stringValue = self.draftDisguiseTitle ?: @"";
    titleField.placeholderString = @"例如：微信";

    NSTextField *bodyLbl = [NSTextField labelWithString:@"正文"];
    bodyLbl.frame = NSMakeRect(0, 14, 44, 18);
    NSTextField *bodyField = [[NSTextField alloc] initWithFrame:NSMakeRect(48, 10, 272, 24)];
    bodyField.stringValue = self.draftDisguiseBody ?: @"";
    bodyField.placeholderString = @"例如：你收到一条新消息";

    [view addSubview:titleLbl];
    [view addSubview:titleField];
    [view addSubview:bodyLbl];
    [view addSubview:bodyField];
    alert.accessoryView = view;
    [alert layout];
    alert.window.initialFirstResponder = titleField;

    NSModalResponse resp = [alert runModal];
    WCRPrivateFriendNoteAuthModalEnd();
    if (resp == NSAlertFirstButtonReturn) {
        self.draftDisguiseTitle = Trimmed(titleField.stringValue);
        self.draftDisguiseBody = Trimmed(bodyField.stringValue);
    }
}

- (void)addManualUser:(id)sender {
    (void)sender;
    NSString *who = Trimmed(self.addField.stringValue);
    if (!WCRPrivateFriendValidUsername(who)) {
        PresentSimpleAlert(@"ID 格式无效", @"请输入有效的 wxid 或群聊 ID（不含空白字符）。");
        return;
    }
    auto clearFilterIfHidden = ^(NSString *userName, NSString *rowTitle) {
        if (self.searchField.stringValue.length == 0) return;
        NSString *query = Trimmed(self.searchField.stringValue).lowercaseString;
        if (query.length == 0) return;
        NSString *lowerWho = [userName lowercaseString] ?: @"";
        NSString *lowerTitle = [rowTitle lowercaseString] ?: @"";
        if (![lowerWho containsString:query] && ![lowerTitle containsString:query]) {
            self.searchField.stringValue = @"";
        }
    };
    for (NSMutableDictionary<NSString *, id> *row in self.rows) {
        if ([row[@"userName"] isEqualToString:who]) {
            row[@"selected"] = @YES;
            self.addField.stringValue = @"";
            clearFilterIfHidden(who, [row[@"title"] isKindOfClass:[NSString class]] ? row[@"title"] : @"");
            [self applyFilter];
            [self updateStatusOnly];
            return;
        }
    }
    NSString *title = PreferredDisplayName(who);
    NSString *resolvedTitle = title.length > 0 ? title : who;
    [self.rows insertObject:[@{
        @"userName": who,
        @"title": resolvedTitle,
        @"kind": IsGroupID(who) ? @"群" : @"联系人",
        @"selected": @YES,
    } mutableCopy] atIndex:0];
    self.addField.stringValue = @"";
    clearFilterIfHidden(who, resolvedTitle);
    [self applyFilter];
    [self updateStatusOnly];
}

- (void)clearList:(id)sender {
    (void)sender;
    WCRPrivateFriendNoteAuthModalBegin();
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"确定清空私密好友名单吗？";
    alert.informativeText = @"只会在点击「保存并生效」后清空私密好友设置，不会删除任何会话或消息。";
    [alert addButtonWithTitle:@"清空名单"];
    [alert addButtonWithTitle:@"取消"];
    NSModalResponse resp = [alert runModal];
    WCRPrivateFriendNoteAuthModalEnd();
    if (resp != NSAlertFirstButtonReturn) return;

    for (NSMutableDictionary<NSString *, id> *row in self.rows) {
        row[@"selected"] = @NO;
    }
    [self.table reloadData];
    [self updateStatusOnly];
}

- (void)cancel:(id)sender {
    (void)sender;
    [self stopRecordingHotkey];
    [self deactivateColorWells];
    [self.window orderOut:nil];
}

- (void)saveAndApply:(id)sender {
    (void)sender;
    [self stopRecordingHotkey];
    BOOL wantsEnabled = (self.enabledCheckbox.state == NSControlStateValueOn);
    BOOL wasEnabled = WCRPrivateFriendIsEnabled();
    if (wantsEnabled && !wasEnabled &&
        !WCRPrivateFriendSupportsProfile(WCRCurrentProcessProfile(nil))) {
        self.enabledCheckbox.state = NSControlStateValueOff;
        [self updateStatusOnly];
        PresentSimpleAlert(@"当前版本未适配", @"当前微信构建尚未适配私密好友隐藏钩子，暂无法启用。");
        return;
    }
    if (wantsEnabled && !WCRPrivateFriendHasPassword()) {
        WCRPrivateFriendNoteAuthModalBegin();
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"请先设置密码";
        alert.informativeText = @"启用私密好友前需要先设置解锁密码。";
        [alert addButtonWithTitle:@"立即设置密码…"];
        [alert addButtonWithTitle:@"取消"];
        NSModalResponse resp = [alert runModal];
        WCRPrivateFriendNoteAuthModalEnd();
        if (resp == NSAlertFirstButtonReturn) {
            WCRPrivateFriendPresentSetPasswordFlowWithCompletion(^(BOOL saved) {
                if (saved) {
                    [self saveAndApply:nil];
                } else {
                    [self updateStatusOnly];
                }
            });
        }
        return;
    }

    NSMutableArray<NSString *> *chosen = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSString *> *chosenNames = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (NSDictionary<NSString *, id> *row in self.rows) {
        if (![row[@"selected"] boolValue]) continue;
        NSString *who = Trimmed(row[@"userName"]);
        if (!WCRPrivateFriendValidUsername(who) || [seen containsObject:who]) continue;
        [seen addObject:who];
        [chosen addObject:who];
        NSString *title = Trimmed(row[@"title"]);
        if (title.length > 0 && ![title isEqualToString:who]) {
            chosenNames[who] = title;
        }
    }

    WCRPrivateFriendNotifyMode notifyMode =
        (self.notifyModePopup.selectedTag == (NSInteger)WCRPrivateFriendNotifyModeDisguise)
            ? WCRPrivateFriendNotifyModeDisguise
            : WCRPrivateFriendNotifyModeSuppress;
    NSInteger dotSize = std::clamp((NSInteger)self.unreadDotSizePopup.selectedTag,
                                   (NSInteger)1,
                                   (NSInteger)15);
    NSString *lightHex = SerializeColorToHex(self.unreadDotLightColorWell.color,
                                             WCRPrivateFriendUnreadDotColorLight());
    NSString *darkHex = SerializeColorToHex(self.unreadDotDarkColorWell.color,
                                            WCRPrivateFriendUnreadDotColorDark());

    NSMutableDictionary<NSString *, id> *batch = [@{
        WCRPrivateFriendBatchKeyUsernames: chosen,
        WCRPrivateFriendBatchKeyDisplayNames: chosenNames,
        WCRPrivateFriendBatchKeyNotifyMode: @((NSInteger)notifyMode),
        WCRPrivateFriendBatchKeyDisguiseTitle: self.draftDisguiseTitle ?: @"",
        WCRPrivateFriendBatchKeyDisguiseBody: self.draftDisguiseBody ?: @"",
        WCRPrivateFriendBatchKeySearchUnlockEnabled: @(self.searchUnlockCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyReturnHomeAfterSearchUnlock: @(self.returnHomeCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyQuickRemoveByWxid: @(self.quickRemoveCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyLockOnScreenLock: @(self.lockOnScreenLockCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyLockOnMinimize: @(self.lockOnMinimizeCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyLockOnResignDelaySeconds: @(self.resignPopup.selectedTag),
        WCRPrivateFriendBatchKeyIdleLockMinutes: @(self.idlePopup.selectedTag),
        WCRPrivateFriendBatchKeyHideMenuWhenLocked: @(self.hideMenuCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyTouchIDEnabled: @(self.touchIDCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyBlockVoipEnabled: @(self.blockVoipCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyHideMomentsEnabled: @(self.hideMomentsCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyChatCommandUnlockEnabled: @(self.chatUnlockCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyUnreadDotEnabled: @(self.unreadDotCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyUnreadDotSize: @(dotSize),
        WCRPrivateFriendBatchKeyUnreadDotColorLight: lightHex,
        WCRPrivateFriendBatchKeyUnreadDotColorDark: darkHex,
        WCRPrivateFriendBatchKeyUnreadPetColorEnabled: @(self.unreadPetColorCheckbox.state == NSControlStateValueOn),
        WCRPrivateFriendBatchKeyUnreadPetAlertHue: @(self.unreadPetColorPopup.selectedTag),
        WCRPrivateFriendBatchKeyHotkeyKeyCode: @(self.draftHotkeyKeyCode),
        WCRPrivateFriendBatchKeyHotkeyModifiers: @(static_cast<NSUInteger>(self.draftHotkeyModifiers)),
    } mutableCopy];
    if (wantsEnabled != wasEnabled) {
        batch[WCRPrivateFriendBatchKeyEnabled] = @(wantsEnabled);
    }

    self.isApplyingSave = YES;
    struct ScopedApplyingSave {
        WCRPrivateFriendManagerController * __weak controller;
        ~ScopedApplyingSave() {
            if (controller) controller.isApplyingSave = NO;
        }
    } applyingSaveGuard{self};

    NSError *batchError = nil;
    if (!WCRPrivateFriendApplyManagerBatch(batch, &batchError)) {
        self.isApplyingSave = NO;
        [self updateStatusOnly];
        PresentSimpleAlert(@"保存失败",
                           batchError.localizedDescription ?: @"无法保存私密好友设置，请重试。");
        return;
    }

    BOOL refreshedBeforeDisableSync = NO;
    if (wantsEnabled != wasEnabled) {
        WCRPrivateFriendSyncCallback syncCB = gSyncCallback.load(std::memory_order_acquire);
        if (!wantsEnabled) {
            WCRPrivateFriendRefreshAllUI(NO);
            refreshedBeforeDisableSync = YES;
            if (syncCB) {
                NSError *syncError = nil;
                (void)syncCB(&syncError);
            }
        } else if (syncCB) {
            NSError *syncError = nil;
            if (!syncCB(&syncError)) {
                WCRPrivateFriendSetEnabled(NO, nil);
                syncCB(nil);
                self.isApplyingSave = NO;
                self.enabledCheckbox.state = NSControlStateValueOff;
                [self updateStatusOnly];
                PresentSimpleAlert(@"无法启用私密好友",
                                   syncError.localizedDescription ?: @"未能挂载私密好友保护钩子，已恢复关闭状态。");
                return;
            }
        }
    }

    self.isApplyingSave = NO;
    if (!refreshedBeforeDisableSync) {
        WCRPrivateFriendRefreshAllUI(WCRPrivateFriendAreHidden());
    }
    gCachedConcealedUnreadCount.store(WCRPrivateFriendConcealedUnreadCount(),
                                      std::memory_order_release);
    UpdateAllUnreadIndicators();
    [self deactivateColorWells];
    [self.window orderOut:nil];
}

@end

static NSWindow * _Nullable ManagerWindowIfCreated(void) {
    return gManagerController ? gManagerController.window : nil;
}

static void RefreshManagerIfVisible(void) {
    if (gManagerController) {
        [gManagerController reloadIfVisible];
    }
}

static void UpdateManagerStatusIfVisible(void) {
    if (gManagerController && gManagerController.window.visible) {
        if (WCRPrivateFriendIsLocked()) {
            [gManagerController closeIfLocked];
        } else {
            [gManagerController updateStatusOnly];
        }
    }
}

void WCRPrivateFriendPresentManagerWindow(void) {
    RunOnMain(^{
        if (!gManagerController) {
            gManagerController = [[WCRPrivateFriendManagerController alloc] init];
        }
        if (WCRPrivateFriendHasPassword() && WCRPrivateFriendIsLocked()) {
            WCRPrivateFriendPresentUnlockPrompt(@"输入特殊功能密码", ^(BOOL authenticated) {
                if (authenticated) {
                    [gManagerController present];
                }
            });
        } else {
            [gManagerController present];
        }
    });
}

#pragma mark - Import & Export Wizards

@interface WCRImportTextHelper : NSObject
@property(nonatomic, weak) NSTextView *textView;
@property(nonatomic, assign) BOOL readFromClipboard;
- (void)readClipboard:(id)sender;
@end

@implementation WCRImportTextHelper

- (void)readClipboard:(id)sender {
    (void)sender;
    NSString *clip = [[NSPasteboard generalPasteboard] stringForType:NSPasteboardTypeString];
    if (clip.length > 0 && self.textView) {
        self.textView.string = clip;
        self.readFromClipboard = YES;
    } else {
        NSBeep();
    }
}

@end

@interface WCRImportPreviewController : NSObject
@property(nonatomic, strong) WCRPrivateFriendImportPreview *preview;
@property(nonatomic, strong) NSPopUpButton *accountPopup;
@property(nonatomic, strong) NSTextField *accountDetailLabel;
@property(nonatomic, strong) NSPopUpButton *passwordPolicyPopup;
- (void)accountChanged:(id)sender;
- (WCRPrivateFriendImportAccount *)selectedAccount;
@end

@implementation WCRImportPreviewController

- (WCRPrivateFriendImportAccount *)selectedAccount {
    if (self.preview.accounts.count == 0) return nil;
    NSInteger idx = 0;
    if (self.accountPopup) {
        idx = self.accountPopup.indexOfSelectedItem;
    } else {
        idx = self.preview.recommendedAccountIndex;
    }
    if (idx < 0 || idx >= (NSInteger)self.preview.accounts.count) idx = 0;
    return self.preview.accounts[(NSUInteger)idx];
}

- (void)updateDetails {
    WCRPrivateFriendImportAccount *account = [self selectedAccount];
    if (!account) return;

    NSString *pwdStatus = account.hasAnyPassword
        ? (account.isDefaultPassword ? @"含同步密码（默认密码）" : @"含同步密码")
        : @"无密码";
    NSMutableString *detail = [NSMutableString stringWithFormat:
        @"密友数量：%lu 位 · %@", (unsigned long)account.usernames.count, pwdStatus];
    if (account.skippedInvalidCount > 0) {
        [detail appendFormat:@" · 跳过无效 %lu 条", (unsigned long)account.skippedInvalidCount];
    }
    if (account.ignoredIOSKeyCount > 0) {
        [detail appendFormat:@" · 忽略 iOS 项 %lu 个", (unsigned long)account.ignoredIOSKeyCount];
    }
    self.accountDetailLabel.stringValue = detail;

    if (self.passwordPolicyPopup) {
        BOOL conflict = WCRPrivateFriendHasPassword() && account.hasAnyPassword;
        self.passwordPolicyPopup.enabled = conflict;
        if (!conflict) {
            NSInteger keepIdx = [self.passwordPolicyPopup
                indexOfItemWithTag:(NSInteger)WCRPrivateFriendPasswordImportPolicyKeepExisting];
            if (keepIdx >= 0) [self.passwordPolicyPopup selectItemAtIndex:keepIdx];
        }
    }
}

- (void)accountChanged:(id)sender {
    (void)sender;
    [self updateDetails];
}

@end

static BOOL PresentImportPreviewAndApply(WCRPrivateFriendImportPreview *preview,
                                         BOOL readFromClipboard) {
    if (!preview || preview.accounts.count == 0) {
        PresentSimpleAlert(@"没有可导入的内容", @"未找到有效的私密好友账号配置。");
        return NO;
    }

    const BOOL hasMultipleAccounts = (preview.accounts.count > 1);
    const BOOL hasLocalFriends = (WCRPrivateFriendSelectedUsernames().count > 0);
    const BOOL hasLocalPassword = WCRPrivateFriendHasPassword();
    BOOL anyAccountHasPassword = NO;
    for (WCRPrivateFriendImportAccount *acc in preview.accounts) {
        if (acc.hasAnyPassword) {
            anyAccountHasPassword = YES;
            break;
        }
    }
    const BOOL showPasswordConflict = (hasLocalPassword && anyAccountHasPassword);
    const BOOL showClearClipboard = (readFromClipboard && preview.containsSensitivePasswordFields);

    const CGFloat viewWidth = 410.0;
    CGFloat cursorY = 0.0;
    NSMutableArray<NSView *> *subviews = [NSMutableArray array];

    NSButton *clearClipboardCheckbox = nil;
    if (showClearClipboard) {
        clearClipboardCheckbox = [NSButton checkboxWithTitle:@"导入后清空剪贴板" target:nil action:nil];
        clearClipboardCheckbox.frame = NSMakeRect(0, cursorY, viewWidth, 20);
        clearClipboardCheckbox.state = NSControlStateValueOn;
        [subviews addObject:clearClipboardCheckbox];
        cursorY += 28.0;
    }

    WCRImportPreviewController *controller = [[WCRImportPreviewController alloc] init];
    controller.preview = preview;

    NSPopUpButton *passwordPolicyPopup = nil;
    if (showPasswordConflict) {
        NSTextField *pwdLbl = [NSTextField labelWithString:@"密码冲突处理"];
        pwdLbl.frame = NSMakeRect(0, cursorY + 4, 96, 18);
        pwdLbl.font = [NSFont systemFontOfSize:12];
        passwordPolicyPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(100, cursorY, viewWidth - 100, 26)
                                                         pullsDown:NO];
        [passwordPolicyPopup addItemWithTitle:@"保留当前 Mac 密码（默认）"];
        passwordPolicyPopup.lastItem.tag = (NSInteger)WCRPrivateFriendPasswordImportPolicyKeepExisting;
        [passwordPolicyPopup addItemWithTitle:@"使用导入文件中的密码覆盖"];
        passwordPolicyPopup.lastItem.tag = (NSInteger)WCRPrivateFriendPasswordImportPolicyAlwaysOverwrite;
        [subviews addObject:pwdLbl];
        [subviews addObject:passwordPolicyPopup];
        controller.passwordPolicyPopup = passwordPolicyPopup;
        cursorY += 34.0;
    }

    NSPopUpButton *modePopup = nil;
    if (hasLocalFriends) {
        NSTextField *modeLbl = [NSTextField labelWithString:@"现有名单处理"];
        modeLbl.frame = NSMakeRect(0, cursorY + 4, 96, 18);
        modeLbl.font = [NSFont systemFontOfSize:12];
        modePopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(100, cursorY, viewWidth - 100, 26)
                                               pullsDown:NO];
        [modePopup addItemWithTitle:@"合并名单（默认）"];
        modePopup.lastItem.tag = (NSInteger)WCRPrivateFriendImportModeMerge;
        [modePopup addItemWithTitle:@"覆盖现有名单"];
        modePopup.lastItem.tag = (NSInteger)WCRPrivateFriendImportModeReplace;
        [subviews addObject:modeLbl];
        [subviews addObject:modePopup];
        cursorY += 34.0;
    }

    NSTextField *detailLabel = [NSTextField labelWithString:@""];
    detailLabel.frame = NSMakeRect(0, cursorY, viewWidth, 20);
    detailLabel.font = [NSFont systemFontOfSize:12];
    detailLabel.textColor = [NSColor secondaryLabelColor];
    detailLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [subviews addObject:detailLabel];
    controller.accountDetailLabel = detailLabel;
    cursorY += 26.0;

    if (hasMultipleAccounts) {
        NSTextField *accLbl = [NSTextField labelWithString:@"选择账号槽位"];
        accLbl.frame = NSMakeRect(0, cursorY + 4, 96, 18);
        accLbl.font = [NSFont systemFontOfSize:12];
        NSPopUpButton *accPopup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(100, cursorY, viewWidth - 100, 26)
                                                             pullsDown:NO];
        for (WCRPrivateFriendImportAccount *acc in preview.accounts) {
            NSString *owner = acc.maskedOwner.length > 0 ? acc.maskedOwner : @"未知账号";
            NSString *itemTitle = [NSString stringWithFormat:@"%@（%lu 位密友%@）",
                                   owner,
                                   (unsigned long)acc.usernames.count,
                                   acc.hasAnyPassword ? @" · 含密码" : @""];
            [accPopup addItemWithTitle:itemTitle];
        }
        NSInteger preselect = preview.recommendedAccountIndex;
        if (preselect < 0 || preselect >= (NSInteger)preview.accounts.count) preselect = 0;
        [accPopup selectItemAtIndex:preselect];
        accPopup.target = controller;
        accPopup.action = @selector(accountChanged:);
        [subviews addObject:accLbl];
        [subviews addObject:accPopup];
        controller.accountPopup = accPopup;
        cursorY += 34.0;
    }

    NSString *sourceDesc = preview.sourceDescription.length > 0 ? preview.sourceDescription : @"未知来源";
    NSTextField *sourceLabel = [NSTextField labelWithString:[NSString stringWithFormat:@"识别来源：%@", sourceDesc]];
    sourceLabel.frame = NSMakeRect(0, cursorY, viewWidth, 20);
    sourceLabel.font = [NSFont systemFontOfSize:12.5 weight:NSFontWeightMedium];
    sourceLabel.lineBreakMode = NSLineBreakByTruncatingTail;
    [subviews addObject:sourceLabel];
    cursorY += 24.0;

    [controller updateDetails];

    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, viewWidth, cursorY)];
    for (NSView *view in subviews) {
        [accessory addSubview:view];
    }

    NSAlert *previewAlert = [[NSAlert alloc] init];
    previewAlert.messageText = @"确认导入私密好友配置";
    previewAlert.informativeText = @"导入前会自动备份当前 Mac 配置文件；导入后若已启用将自动保持锁定状态。";
    previewAlert.accessoryView = accessory;
    [previewAlert addButtonWithTitle:@"确认导入"];
    [previewAlert addButtonWithTitle:@"取消"];

    if ([previewAlert runModal] != NSAlertFirstButtonReturn) {
        return NO;
    }

    WCRPrivateFriendImportAccount *selectedAccount = [controller selectedAccount];
    if (!selectedAccount) return NO;

    WCRPrivateFriendImportMode mode = WCRPrivateFriendImportModeMerge;
    if (modePopup) {
        mode = (modePopup.selectedTag == (NSInteger)WCRPrivateFriendImportModeReplace)
            ? WCRPrivateFriendImportModeReplace
            : WCRPrivateFriendImportModeMerge;
    }

    WCRPrivateFriendPasswordImportPolicy passwordPolicy = WCRPrivateFriendPasswordImportPolicyImportIfMissing;
    if (hasLocalPassword) {
        if (passwordPolicyPopup && passwordPolicyPopup.enabled &&
            passwordPolicyPopup.selectedTag == (NSInteger)WCRPrivateFriendPasswordImportPolicyAlwaysOverwrite) {
            passwordPolicy = WCRPrivateFriendPasswordImportPolicyAlwaysOverwrite;
        } else {
            passwordPolicy = WCRPrivateFriendPasswordImportPolicyKeepExisting;
        }
    }

    NSString *summary = nil;
    NSError *applyError = nil;
    BOOL applied = WCRPrivateFriendApplyImportAccount(selectedAccount,
                                                      mode,
                                                      passwordPolicy,
                                                      YES,
                                                      &summary,
                                                      &applyError);
    if (!applied) {
        PresentSimpleAlert(@"导入失败",
                           applyError.localizedDescription ?: @"未能应用导入配置，原配置保持不变。");
        return NO;
    }

    if (clearClipboardCheckbox && clearClipboardCheckbox.state == NSControlStateValueOn) {
        [[NSPasteboard generalPasteboard] clearContents];
    }

    WCRPrivateFriendRefreshAllUI(WCRPrivateFriendAreHidden());
    RefreshManagerIfVisible();

    NSAlert *doneAlert = [[NSAlert alloc] init];
    doneAlert.messageText = @"导入完成";
    doneAlert.informativeText = summary.length > 0 ? summary : @"已更新私密好友配置。";
    BOOL offerPasswordSetup = !WCRPrivateFriendHasPassword();
    if (offerPasswordSetup) {
        [doneAlert addButtonWithTitle:@"立即设置密码…"];
        [doneAlert addButtonWithTitle:@"稍后"];
    } else {
        [doneAlert addButtonWithTitle:@"好"];
    }
    NSModalResponse doneResp = [doneAlert runModal];
    return offerPasswordSetup && (doneResp == NSAlertFirstButtonReturn);
}

void WCRPrivateFriendPresentImportFromFile(void) {
    RunOnMain(^{
        RunAuthenticatedIfLocked(@"验证身份以导入配置", ^{
            WCRPrivateFriendNoteAuthModalBegin();
            NSOpenPanel *panel = [NSOpenPanel openPanel];
            panel.title = @"导入私密好友配置";
            panel.message = @"选择 WCRefineBackup.zip、com.qimiao.WCRefine.plist、JSON 或文本名单";
            panel.canChooseFiles = YES;
            panel.canChooseDirectories = NO;
            panel.allowsMultipleSelection = NO;
            NSModalResponse resp = [panel runModal];
            if (resp != NSModalResponseOK) {
                WCRPrivateFriendNoteAuthModalEnd();
                return;
            }
            NSString *path = panel.URL.path;
            NSError *parseError = nil;
            WCRPrivateFriendImportPreview *preview =
                WCRPrivateFriendParseImportFile(path, WCROriginalIDSelfWXID(), &parseError);
            if (!preview || preview.accounts.count == 0) {
                WCRPrivateFriendNoteAuthModalEnd();
                PresentSimpleAlert(@"无法解析导入文件",
                                   parseError.localizedDescription ?: @"未在所选文件中识别出私密好友配置。");
                return;
            }
            BOOL openPasswordSetup = PresentImportPreviewAndApply(preview, NO);
            WCRPrivateFriendNoteAuthModalEnd();
            if (openPasswordSetup) {
                WCRPrivateFriendPresentSetPasswordFlow();
            }
        });
    });
}

void WCRPrivateFriendPresentImportFromText(void) {
    RunOnMain(^{
        RunAuthenticatedIfLocked(@"验证身份以导入配置", ^{
            WCRPrivateFriendNoteAuthModalBegin();

            NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 390, 180)];
            NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 34, 390, 146)];
            scroll.hasVerticalScroller = YES;
            scroll.borderType = NSBezelBorder;

            NSTextView *textView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 380, 140)];
            textView.minSize = NSMakeSize(0.0, 140.0);
            textView.maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
            textView.verticallyResizable = YES;
            textView.horizontallyResizable = NO;
            textView.textContainer.widthTracksTextView = YES;
            textView.textContainer.containerSize = NSMakeSize(380.0, FLT_MAX);
            textView.richText = NO;
            textView.automaticQuoteSubstitutionEnabled = NO;
            textView.automaticDashSubstitutionEnabled = NO;
            textView.automaticSpellingCorrectionEnabled = NO;
            textView.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
            scroll.documentView = textView;

            WCRImportTextHelper *helper = [[WCRImportTextHelper alloc] init];
            helper.textView = textView;

            NSButton *pasteBtn = [NSButton buttonWithTitle:@"从剪贴板读取" target:helper action:@selector(readClipboard:)];
            pasteBtn.frame = NSMakeRect(0, 0, 122, 28);

            NSTextField *hint = [NSTextField labelWithString:@"打开弹窗不会自动读取剪贴板"];
            hint.frame = NSMakeRect(130, 5, 260, 18);
            hint.font = [NSFont systemFontOfSize:11];
            hint.textColor = [NSColor secondaryLabelColor];

            [accessory addSubview:scroll];
            [accessory addSubview:pasteBtn];
            [accessory addSubview:hint];

            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"粘贴导入私密好友配置";
            alert.informativeText = @"可粘贴 JSON、Mac 导出内容，或每行一个 wxid / 群聊 ID。";
            alert.accessoryView = accessory;
            [alert addButtonWithTitle:@"解析并预览"];
            [alert addButtonWithTitle:@"取消"];
            [alert.buttons.firstObject setKeyEquivalent:@""];
            [alert layout];
            alert.window.initialFirstResponder = textView;

            NSModalResponse resp = [alert runModal];
            NSString *rawText = [textView.string copy] ?: @"";
            textView.string = @"";
            if (resp != NSAlertFirstButtonReturn) {
                WCRPrivateFriendNoteAuthModalEnd();
                return;
            }
            if (Trimmed(rawText).length == 0) {
                WCRPrivateFriendNoteAuthModalEnd();
                PresentSimpleAlert(@"内容为空", @"请先粘贴配置文本或点击「从剪贴板读取」。");
                return;
            }

            NSError *parseError = nil;
            WCRPrivateFriendImportPreview *preview =
                WCRPrivateFriendParseImportText(rawText, WCROriginalIDSelfWXID(), &parseError);
            if (!preview || preview.accounts.count == 0) {
                WCRPrivateFriendNoteAuthModalEnd();
                PresentSimpleAlert(@"无法解析粘贴内容",
                                   parseError.localizedDescription ?: @"未在输入内容中识别出私密好友配置。");
                return;
            }

            BOOL openPasswordSetup = PresentImportPreviewAndApply(preview, helper.readFromClipboard);
            WCRPrivateFriendNoteAuthModalEnd();
            if (openPasswordSetup) {
                WCRPrivateFriendPresentSetPasswordFlow();
            }
        });
    });
}

static BOOL WriteDataAtomicallyPrivate(NSData *data,
                                       NSString *destPath,
                                       NSError * _Nullable * _Nullable error) {
    if (destPath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:EINVAL
                                     userInfo:@{NSLocalizedDescriptionKey: @"目标路径无效。"}];
        }
        return NO;
    }
    NSString *dir = [destPath stringByDeletingLastPathComponent];
    NSString *name = [destPath lastPathComponent];
    if (dir.length == 0) dir = @".";
    NSString *templateStr = [dir stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.tmp.XXXXXX", name.length > 0 ? name : @"export"]];
    const char *templateCStr = templateStr.fileSystemRepresentation;
    if (!templateCStr) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:EINVAL
                                     userInfo:@{NSLocalizedDescriptionKey: @"目标路径无效。"}];
        }
        return NO;
    }
    std::string mutableTemplate(templateCStr, std::strlen(templateCStr));
    int fd = mkstemp(mutableTemplate.data());
    if (fd < 0) {
        int err = errno;
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:err
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"无法创建临时文件（%s）。",
                                                                    std::strerror(err)]}];
        }
        return NO;
    }
    auto failWithErrno = [&](int err, NSString *prefix) -> BOOL {
        close(fd);
        unlink(mutableTemplate.c_str());
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:err
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"%@（%s）。",
                                                                    prefix, std::strerror(err)]}];
        }
        return NO;
    };
    if (fchmod(fd, 0600) != 0) {
        return failWithErrno(errno, @"无法设置导出文件权限");
    }
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    size_t remaining = static_cast<size_t>(data.length);
    size_t offset = 0;
    while (remaining > 0) {
        ssize_t written = write(fd, bytes + offset, remaining);
        if (written < 0) {
            if (errno == EINTR) continue;
            return failWithErrno(errno, @"写入导出文件失败");
        }
        if (written == 0) {
            return failWithErrno(EIO, @"写入导出文件失败");
        }
        offset += static_cast<size_t>(written);
        remaining -= static_cast<size_t>(written);
    }
    if (fsync(fd) != 0) {
        return failWithErrno(errno, @"刷新导出文件失败");
    }
    if (close(fd) != 0) {
        int err = errno;
        unlink(mutableTemplate.c_str());
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:err
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"关闭导出文件失败（%s）。",
                                                                    std::strerror(err)]}];
        }
        return NO;
    }
    if (rename(mutableTemplate.c_str(), destPath.fileSystemRepresentation) != 0) {
        int err = errno;
        unlink(mutableTemplate.c_str());
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:err
                                     userInfo:@{NSLocalizedDescriptionKey:
                                         [NSString stringWithFormat:@"替换目标文件失败（%s）。",
                                                                    std::strerror(err)]}];
        }
        return NO;
    }
    return YES;
}

void WCRPrivateFriendPresentExportToFile(void) {
    RunOnMain(^{
        void (^doExport)(void) = ^{
            WCRPrivateFriendNoteAuthModalBegin();
            NSSavePanel *panel = [NSSavePanel savePanel];
            panel.title = @"导出私密好友配置";
            panel.nameFieldStringValue = @"private-friends-export.plist";
            panel.canCreateDirectories = YES;

            NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 340, 28)];
            NSButton *includePwdCheckbox =
                [NSButton checkboxWithTitle:@"包含密码校验信息（用于迁移到另一台 Mac）"
                                     target:nil
                                     action:nil];
            includePwdCheckbox.frame = NSMakeRect(10, 4, 320, 20);
            includePwdCheckbox.state = NSControlStateValueOff;
            [accessory addSubview:includePwdCheckbox];
            panel.accessoryView = accessory;

            if ([panel runModal] != NSModalResponseOK) {
                WCRPrivateFriendNoteAuthModalEnd();
                return;
            }

            BOOL includePwd = (includePwdCheckbox.state == NSControlStateValueOn);
            NSDictionary *dict = WCRPrivateFriendExportDictionary(includePwd);
            NSError *error = nil;
            NSData *data = [NSPropertyListSerialization dataWithPropertyList:dict
                                                                      format:NSPropertyListXMLFormat_v1_0
                                                                     options:0
                                                                       error:&error];
            if (!data) {
                WCRPrivateFriendNoteAuthModalEnd();
                PresentSimpleAlert(@"导出失败", error.localizedDescription ?: @"序列化配置失败。");
                return;
            }

            NSString *path = panel.URL.path;
            if (!WriteDataAtomicallyPrivate(data, path, &error)) {
                WCRPrivateFriendNoteAuthModalEnd();
                PresentSimpleAlert(@"导出失败", error.localizedDescription ?: @"无法写入目标文件。");
                return;
            }
            WCRPrivateFriendNoteAuthModalEnd();
            PresentSimpleAlert(@"导出成功", @"已导出私密好友配置（文件权限已设为仅当前用户可读写）。");
        };

        if (WCRPrivateFriendHasPassword()) {
            WCRPrivateFriendPresentAuthPrompt(@"验证身份以导出密友配置", ^(BOOL authenticated) {
                if (authenticated) doExport();
            });
        } else {
            doExport();
        }
    });
}

#pragma mark - Password Setup & Disable Password Flows

void WCRPrivateFriendPresentSetPasswordFlow(void) {
    WCRPrivateFriendPresentSetPasswordFlowWithCompletion(nil);
}

void WCRPrivateFriendPresentSetPasswordFlowWithCompletion(void (^ _Nullable completion)(BOOL saved)) {
    void (^completionCopy)(BOOL) = [completion copy];
    RunOnMain(^{
        WCRPrivateFriendNoteAuthModalBegin();
        BOOL hadPassword = WCRPrivateFriendHasPassword();
        if (hadPassword) {
            if (!VerifyCurrentPasswordModalLoop(@"验证当前密码", @"修改密码前请先输入当前解锁密码。")) {
                WCRPrivateFriendNoteAuthModalEnd();
                if (completionCopy) completionCopy(NO);
                return;
            }
        }

        NSString *newPasswordErrorText = nil;
        for (;;) {
            NSString *newPassword = nil;
            NSString *errorText = newPasswordErrorText;
            for (;;) {
                BOOL cancelled = NO;
                NSString *input = PromptSinglePassword(hadPassword ? @"输入新密码" : @"设置解锁密码",
                                                       @"请输入 4–32 位字符作为私密好友解锁密码。",
                                                       @"新密码",
                                                       errorText,
                                                       &cancelled);
                if (cancelled) {
                    WCRPrivateFriendNoteAuthModalEnd();
                    if (completionCopy) completionCopy(NO);
                    return;
                }
                NSString *trimmed = Trimmed(input);
                if (trimmed.length < kWCRPasswordMinLength || trimmed.length > kWCRPasswordMaxLength) {
                    errorText = @"密码长度需为 4–32 个字符";
                    continue;
                }
                newPassword = trimmed;
                break;
            }

            errorText = nil;
            for (;;) {
                BOOL cancelled = NO;
                NSString *confirm = PromptSinglePassword(@"确认新密码",
                                                         @"请再次输入刚才设置的新密码。",
                                                         @"再次输入新密码",
                                                         errorText,
                                                         &cancelled);
                if (cancelled) {
                    WCRPrivateFriendNoteAuthModalEnd();
                    if (completionCopy) completionCopy(NO);
                    return;
                }
                NSString *trimmedConfirm = Trimmed(confirm);
                if (![trimmedConfirm isEqualToString:newPassword]) {
                    errorText = @"两次输入的密码不一致，请重试";
                    continue;
                }
                break;
            }

            NSError *saveError = nil;
            if (WCRPrivateFriendSetPassword(newPassword, &saveError)) {
                WCRPrivateFriendNoteAuthModalEnd();
                UpdateManagerStatusIfVisible();
                WCRPrivateFriendShowHUDToast(hadPassword ? @"私密好友密码已修改" : @"私密好友密码已设置", YES);
                if (completionCopy) completionCopy(YES);
                return;
            }

            if ([saveError.domain isEqualToString:WCRPrivateFriendErrorDomain] &&
                saveError.code == WCRPrivateFriendErrorPasswordConflict) {
                newPasswordErrorText = saveError.localizedDescription.length > 0
                    ? saveError.localizedDescription
                    : @"解锁密码不能与关闭密码相同";
                continue;
            }

            WCRPrivateFriendNoteAuthModalEnd();
            PresentSimpleAlert(@"密码设置失败", saveError.localizedDescription ?: @"未能保存新密码。");
            if (completionCopy) completionCopy(NO);
            return;
        }
    });
}

void WCRPrivateFriendPresentSetDisablePasswordFlow(void) {
    RunOnMain(^{
        if (!WCRPrivateFriendHasPassword()) {
            WCRPrivateFriendNoteAuthModalBegin();
            NSAlert *alert = [[NSAlert alloc] init];
            alert.messageText = @"请先设置解锁密码";
            alert.informativeText = @"设置关闭密码前，需要先设置主解锁密码。";
            [alert addButtonWithTitle:@"立即设置密码…"];
            [alert addButtonWithTitle:@"取消"];
            NSModalResponse resp = [alert runModal];
            WCRPrivateFriendNoteAuthModalEnd();
            if (resp == NSAlertFirstButtonReturn) {
                WCRPrivateFriendPresentSetPasswordFlowWithCompletion(^(BOOL saved) {
                    if (saved) {
                        WCRPrivateFriendPresentSetDisablePasswordFlow();
                    }
                });
            }
            return;
        }

        WCRPrivateFriendNoteAuthModalBegin();
        NSString *verifiedCurrent = nil;
        NSString *errorText = nil;
        for (;;) {
            BOOL cancelled = NO;
            NSString *input = PromptSinglePassword(@"验证解锁密码",
                                                   @"设置或清除关闭密码前，请先输入当前解锁密码。",
                                                   @"当前解锁密码",
                                                   errorText,
                                                   &cancelled);
            if (cancelled) {
                WCRPrivateFriendNoteAuthModalEnd();
                return;
            }
            if (Trimmed(input).length == 0) {
                errorText = @"请输入当前解锁密码";
                continue;
            }
            NSTimeInterval retryAfter = 0;
            if (!WCRPrivateFriendVerifyPasswordRateLimited(input, &retryAfter)) {
                errorText = (retryAfter > 0) ? RateLimitedErrorText(retryAfter) : @"密码错误";
                continue;
            }
            verifiedCurrent = Trimmed(input);
            break;
        }

        errorText = nil;
        for (;;) {
            BOOL cancelled = NO;
            NSString *input = PromptSinglePassword(@"设置关闭密码",
                                                   @"输入关闭密码将立即禁用私密好友功能。\n请输入 4–32 位且不同于解锁密码的密码；留空确定可清除关闭密码。",
                                                   @"关闭密码（留空清除）",
                                                   errorText,
                                                   &cancelled);
            if (cancelled) {
                WCRPrivateFriendNoteAuthModalEnd();
                return;
            }
            NSString *trimmed = Trimmed(input);
            if (trimmed.length == 0) {
                NSError *clearError = nil;
                BOOL cleared = WCRPrivateFriendSetDisablePassword(nil, &clearError);
                WCRPrivateFriendNoteAuthModalEnd();
                if (!cleared) {
                    PresentSimpleAlert(@"清除失败", clearError.localizedDescription ?: @"未能清除关闭密码。");
                    return;
                }
                UpdateManagerStatusIfVisible();
                WCRPrivateFriendShowHUDToast(@"已清除关闭密码", YES);
                return;
            }
            if (trimmed.length < kWCRPasswordMinLength || trimmed.length > kWCRPasswordMaxLength) {
                errorText = @"关闭密码长度需为 4–32 个字符";
                continue;
            }
            if ([trimmed isEqualToString:verifiedCurrent]) {
                errorText = @"关闭密码不能与解锁密码相同";
                continue;
            }

            NSError *setError = nil;
            BOOL ok = WCRPrivateFriendSetDisablePassword(trimmed, &setError);
            if (!ok) {
                errorText = setError.localizedDescription ?: @"未能保存关闭密码";
                continue;
            }
            WCRPrivateFriendNoteAuthModalEnd();
            UpdateManagerStatusIfVisible();
            WCRPrivateFriendShowHUDToast(@"关闭密码已设置", YES);
            return;
        }
    });
}

#pragma mark - Status Report

void WCRPrivateFriendPresentStatusReport(void) {
    RunOnMain(^{
        WCRPrivateFriendNoteAuthModalBegin();
        NSString *report = WCRPrivateFriendCapabilityReport() ?: @"暂无保护层级状态信息。";

        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 440, 220)];
        scroll.hasVerticalScroller = YES;
        scroll.borderType = NSBezelBorder;

        NSTextView *textView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 424, 214)];
        textView.editable = NO;
        textView.selectable = YES;
        textView.richText = NO;
        textView.minSize = NSMakeSize(0.0, 214.0);
        textView.maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
        textView.verticallyResizable = YES;
        textView.horizontallyResizable = NO;
        textView.textContainer.widthTracksTextView = YES;
        textView.textContainer.containerSize = NSMakeSize(424.0, FLT_MAX);
        textView.font = [NSFont monospacedSystemFontOfSize:11.5 weight:NSFontWeightRegular];
        textView.string = report;
        scroll.documentView = textView;

        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"私密好友保护状态";
        alert.informativeText = [NSString stringWithFormat:@"当前生效层级：%@", TierSummaryString()];
        alert.accessoryView = scroll;
        [alert addButtonWithTitle:@"好"];
        [alert runModal];
        WCRPrivateFriendNoteAuthModalEnd();
    });
}

#pragma mark - Auto-Lock Observers, Idle Timer & Hotkey

static BOOL gObserversInstalled = NO;
static dispatch_source_t gResignLockTimer = nil;
static dispatch_source_t gIdleTimer = nil;
static id gHotkeyMonitor = nil;
static NSMutableArray<id> *gDefaultTokens = nil;
static NSMutableArray<id> *gWorkspaceTokens = nil;
static NSMutableArray<id> *gDistributedTokens = nil;

static void CancelResignLockTimer(void) {
    if (gResignLockTimer) {
        dispatch_source_cancel(gResignLockTimer);
        gResignLockTimer = nil;
    }
}

static void LockForSystemEvent(void) {
    CancelResignLockTimer();
    if (!WCRPrivateFriendIsEnabled() || WCRPrivateFriendIsLocked()) return;
    if (!WCRPrivateFriendLockOnScreenLockEnabled()) return;
    WCRPrivateFriendLockNow();
    WCRPrivateFriendRefreshAllUI(YES);
}

static BOOL IsMainWeChatWindowForAutoLock(NSWindow * _Nullable win) {
    if (!win) return NO;
    if (win == gHUDPanel || win == gUnreadDotPanel || win == ManagerWindowIfCreated()) {
        return NO;
    }
    if (win.level != NSNormalWindowLevel) return NO;
    if (win.isSheet || win.sheetParent != nil) return NO;
    if (win.alphaValue <= 0.01) return NO;

    NSRect frame = win.frame;
    if (frame.size.width < 520.0 || frame.size.height < 420.0) {
        return NO;
    }

    Class qnsWindowClass = NSClassFromString(@"QNSWindow");
    if (qnsWindowClass && ![win isKindOfClass:qnsWindowClass]) {
        return NO;
    }

    NSString *title = win.title ?: @"";
    if ([title isEqualToString:@"微信"] ||
        [title isEqualToString:@"WeChat"] ||
        [title hasPrefix:@"微信"] ||
        [title hasPrefix:@"WeChat"] ||
        title.length == 0) {
        return YES;
    }

    Class windowObserverClass = NSClassFromString(@"WindowObserver");
    BOOL hasObserver = (windowObserverClass != nil &&
                        win.delegate != nil &&
                        [win.delegate isKindOfClass:windowObserverClass]);
    if (hasObserver) {
        return YES;
    }
    return NO;
}

static BOOL HasOtherVisibleMainWeChatWindow(NSWindow * _Nullable excluding) {
    for (NSWindow *win in NSApp.windows) {
        if (win == excluding) continue;
        if (!win.visible || win.isMiniaturized || win.alphaValue <= 0.01) continue;
        if (IsMainWeChatWindowForAutoLock(win)) {
            return YES;
        }
    }
    return NO;
}

static void LockForMinimizeOrHide(void) {
    if (!WCRPrivateFriendIsEnabled() || WCRPrivateFriendIsLocked()) return;
    if (!WCRPrivateFriendLockOnMinimizeEnabled()) return;
    if (NSApp.modalWindow != nil) return;
    CancelResignLockTimer();
    WCRPrivateFriendLockNow();
    WCRPrivateFriendRefreshAllUI(YES);
}

static void ScheduleResignLockIfNeeded(void) {
    CancelResignLockTimer();
    if (!WCRPrivateFriendIsEnabled() || WCRPrivateFriendIsLocked()) return;
    if (WCRPrivateFriendShouldIgnoreResignActive() || NSApp.modalWindow != nil) return;

    const NSInteger delay = WCRPrivateFriendLockOnResignDelaySeconds();
    if (delay < 0) return;
    if (delay == 0) {
        WCRPrivateFriendLockNow();
        WCRPrivateFriendRefreshAllUI(YES);
        return;
    }

    dispatch_source_t timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    if (!timer) return;
    gResignLockTimer = timer;
    dispatch_source_set_timer(timer,
                              dispatch_time(DISPATCH_TIME_NOW, (int64_t)delay * (int64_t)NSEC_PER_SEC),
                              DISPATCH_TIME_FOREVER,
                              200 * NSEC_PER_MSEC);
    dispatch_source_set_event_handler(timer, ^{
        CancelResignLockTimer();
        if ([NSApp isActive]) return;
        if (!WCRPrivateFriendIsEnabled() || WCRPrivateFriendIsLocked()) return;
        if (WCRPrivateFriendShouldIgnoreResignActive() || NSApp.modalWindow != nil) return;
        if (WCRPrivateFriendLockOnResignDelaySeconds() < 0) return;
        WCRPrivateFriendLockNow();
        WCRPrivateFriendRefreshAllUI(YES);
    });
    dispatch_resume(timer);
}

static void HandleLockToggleHotkey(void) {
    if (WCRPrivateFriendShouldIgnoreResignActive() || NSApp.modalWindow != nil) return;
    if (!WCRPrivateFriendIsEnabled()) return;
    if (!WCRPrivateFriendIsLocked()) {
        CancelResignLockTimer();
        WCRPrivateFriendLockNow();
        WCRPrivateFriendRefreshAllUI(YES);
        return;
    }

    WCRPrivateFriendPresentUnlockPrompt(@"输入特殊功能密码", ^(BOOL authenticated) {
        if (!authenticated || !WCRPrivateFriendIsEnabled()) return;
        if (WCRPrivateFriendIsLocked()) {
            WCRPrivateFriendUnlockAuthenticated();
            WCRPrivateFriendRefreshAllUI(NO);
        }
        WCRPrivateFriendShowHUDToast(@"私密好友已解锁", YES);
    });
}

void WCRPrivateFriendUIInstallObservers(void) {
    WCRPrivateFriendSetHUDCallback(&WCRPrivateFriendShowHUDToast);
    WCRPrivateFriendSetUnreadDotCallback(&HandleConcealedUnreadCountChanged);
    gCachedConcealedUnreadCount.store(WCRPrivateFriendConcealedUnreadCount(),
                                      std::memory_order_release);

    RunOnMain(^{
        if (gObserversInstalled) return;
        gObserversInstalled = YES;

        gDefaultTokens = [NSMutableArray array];
        gWorkspaceTokens = [NSMutableArray array];
        gDistributedTokens = [NSMutableArray array];

        NSNotificationCenter *defaultNC = [NSNotificationCenter defaultCenter];
        NSNotificationCenter *workspaceNC = [NSWorkspace sharedWorkspace].notificationCenter;
        NSDistributedNotificationCenter *distNC = [NSDistributedNotificationCenter defaultCenter];

        // State change listener: keep manager window and unread dot indicator in sync.
        [gDefaultTokens addObject:
            [defaultNC addObserverForName:WCRPrivateFriendStateDidChangeNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                (void)note;
                if (!WCRPrivateFriendIsEnabled() || WCRPrivateFriendIsLocked()) {
                    CancelResignLockTimer();
                }
                if (gManagerController) {
                    if (WCRPrivateFriendIsLocked()) {
                        [gManagerController closeIfLocked];
                    } else {
                        [gManagerController updateStatusOnly];
                    }
                }
                gCachedConcealedUnreadCount.store(WCRPrivateFriendConcealedUnreadCount(),
                                                  std::memory_order_release);
                UpdateAllUnreadIndicators();
            }]];

        // System lock / sleep / fast user switch / terminate
        [gDistributedTokens addObject:
            [distNC addObserverForName:@"com.apple.screenIsLocked"
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification * _Nonnull note) {
                (void)note;
                LockForSystemEvent();
            }]];

        for (NSNotificationName name in @[
            NSWorkspaceWillSleepNotification,
            NSWorkspaceScreensDidSleepNotification,
            NSWorkspaceSessionDidResignActiveNotification,
        ]) {
            [gWorkspaceTokens addObject:
                [workspaceNC addObserverForName:name
                                         object:nil
                                          queue:[NSOperationQueue mainQueue]
                                     usingBlock:^(NSNotification * _Nonnull note) {
                    (void)note;
                    LockForSystemEvent();
                }]];
        }

        [gDefaultTokens addObject:
            [defaultNC addObserverForName:NSApplicationWillTerminateNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                (void)note;
                HideAndDetachUnreadDot();
                WCRFloatingIDSetPrivateUnreadAlert(NO, -1.0);
                LockForSystemEvent();
            }]];

        // Resign / become active delayed auto-lock + unread dot visibility
        [gDefaultTokens addObject:
            [defaultNC addObserverForName:NSApplicationDidResignActiveNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                (void)note;
                ScheduleResignLockIfNeeded();
                HideAndDetachUnreadDot();
            }]];

        [gDefaultTokens addObject:
            [defaultNC addObserverForName:NSApplicationDidBecomeActiveNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                (void)note;
                CancelResignLockTimer();
                UpdateAllUnreadIndicators();
            }]];

        for (NSNotificationName hideName in @[
            NSApplicationWillHideNotification,
            NSApplicationDidHideNotification,
        ]) {
            [gDefaultTokens addObject:
                [defaultNC addObserverForName:hideName
                                       object:nil
                                        queue:[NSOperationQueue mainQueue]
                                   usingBlock:^(NSNotification * _Nonnull note) {
                    (void)note;
                    HideAndDetachUnreadDot();
                    LockForMinimizeOrHide();
                }]];
        }

        [gDefaultTokens addObject:
            [defaultNC addObserverForName:NSApplicationDidUnhideNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                (void)note;
                UpdateUnreadDotIndicator();
            }]];

        // Window lifecycle notifications for subtle unread dot anchoring & auto-lock
        [gDefaultTokens addObject:
            [defaultNC addObserverForName:NSWindowWillCloseNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                NSWindow *closing = [note.object isKindOfClass:[NSWindow class]] ? note.object : nil;
                if (closing && closing == gUnreadDotAttachedWindow) {
                    HideAndDetachUnreadDot();
                    dispatch_async(dispatch_get_main_queue(), ^{
                        UpdateUnreadDotIndicator();
                    });
                }
                if (closing &&
                    IsMainWeChatWindowForAutoLock(closing) &&
                    !HasOtherVisibleMainWeChatWindow(closing)) {
                    LockForMinimizeOrHide();
                }
            }]];

        for (NSNotificationName miniName in @[
            NSWindowWillMiniaturizeNotification,
            NSWindowDidMiniaturizeNotification,
        ]) {
            [gDefaultTokens addObject:
                [defaultNC addObserverForName:miniName
                                       object:nil
                                        queue:[NSOperationQueue mainQueue]
                                   usingBlock:^(NSNotification * _Nonnull note) {
                    NSWindow *win = [note.object isKindOfClass:[NSWindow class]] ? note.object : nil;
                    if (win && win == gUnreadDotAttachedWindow) {
                        HideAndDetachUnreadDot();
                        dispatch_async(dispatch_get_main_queue(), ^{
                            UpdateUnreadDotIndicator();
                        });
                    }
                    if (win &&
                        IsMainWeChatWindowForAutoLock(win) &&
                        !HasOtherVisibleMainWeChatWindow(win)) {
                        LockForMinimizeOrHide();
                    }
                }]];
        }

        [gDefaultTokens addObject:
            [defaultNC addObserverForName:NSWindowDidResignMainNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                NSWindow *win = [note.object isKindOfClass:[NSWindow class]] ? note.object : nil;
                if (win == gUnreadDotPanel || win == gHUDPanel) return;
                UpdateUnreadDotIndicator();
                if (win && IsMainWeChatWindowForAutoLock(win)) {
                    __weak NSWindow *weakWin = win;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        NSWindow *strongWin = weakWin;
                        if (strongWin &&
                            IsMainWeChatWindowForAutoLock(strongWin) &&
                            (!strongWin.visible || strongWin.isMiniaturized) &&
                            !HasOtherVisibleMainWeChatWindow(strongWin)) {
                            LockForMinimizeOrHide();
                        }
                    });
                }
            }]];

        [gDefaultTokens addObject:
            [defaultNC addObserverForName:NSWindowDidChangeOcclusionStateNotification
                                   object:nil
                                    queue:[NSOperationQueue mainQueue]
                               usingBlock:^(NSNotification * _Nonnull note) {
                NSWindow *win = [note.object isKindOfClass:[NSWindow class]] ? note.object : nil;
                if (win == gUnreadDotPanel || win == gHUDPanel) return;
                UpdateUnreadDotIndicator();
                if (win &&
                    IsMainWeChatWindowForAutoLock(win) &&
                    (!win.visible || win.isMiniaturized) &&
                    !HasOtherVisibleMainWeChatWindow(win)) {
                    LockForMinimizeOrHide();
                }
            }]];

        for (NSNotificationName name in @[
            NSWindowDidMoveNotification,
            NSWindowDidResizeNotification,
            NSWindowDidEnterFullScreenNotification,
            NSWindowDidExitFullScreenNotification,
            NSWindowDidDeminiaturizeNotification,
            NSWindowDidBecomeMainNotification,
            NSWindowDidBecomeKeyNotification,
        ]) {
            [gDefaultTokens addObject:
                [defaultNC addObserverForName:name
                                       object:nil
                                        queue:[NSOperationQueue mainQueue]
                                   usingBlock:^(NSNotification * _Nonnull note) {
                    NSWindow *win = [note.object isKindOfClass:[NSWindow class]] ? note.object : nil;
                    if (win == gUnreadDotPanel || win == gHUDPanel) return;
                    UpdateUnreadDotIndicator();
                }]];
        }

        UpdateAllUnreadIndicators();

        // 10-second idle auto-lock timer
        gIdleTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
        if (gIdleTimer) {
            dispatch_source_set_timer(gIdleTimer,
                                      dispatch_time(DISPATCH_TIME_NOW, 10 * (int64_t)NSEC_PER_SEC),
                                      10 * (int64_t)NSEC_PER_SEC,
                                      1 * (int64_t)NSEC_PER_SEC);
            dispatch_source_set_event_handler(gIdleTimer, ^{
                if (!WCRPrivateFriendIsEnabled() || WCRPrivateFriendIsLocked()) return;
                const NSInteger minutes = WCRPrivateFriendIdleLockMinutes();
                if (minutes <= 0) return;
                CFTimeInterval idleSeconds =
                    CGEventSourceSecondsSinceLastEventType(kCGEventSourceStateCombinedSessionState,
                                                           kCGAnyInputEventType);
                if (idleSeconds >= 0 && idleSeconds >= (CFTimeInterval)minutes * 60.0) {
                    CancelResignLockTimer();
                    WCRPrivateFriendLockNow();
                    WCRPrivateFriendRefreshAllUI(YES);
                }
            });
            dispatch_resume(gIdleTimer);
        }

        // Local hotkey (customizable; default Ctrl + Opt + Cmd + L)
        gHotkeyMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                               handler:^NSEvent * _Nullable(NSEvent * _Nonnull event) {
            if (gIsRecordingHotkey) return event;
            if (!WCRPrivateFriendIsEnabled()) return event;
            NSInteger targetKeyCode = WCRPrivateFriendHotkeyDisabledKeyCode;
            WCRPrivateFriendHotkeyModifiers targetMods = WCRPrivateFriendHotkeyModifierNone;
            if (!WCRPrivateFriendGetHotkey(&targetKeyCode, &targetMods)) {
                return event;
            }
            const NSEventModifierFlags mods = event.modifierFlags &
                (NSEventModifierFlagControl | NSEventModifierFlagOption |
                 NSEventModifierFlagCommand | NSEventModifierFlagShift);
            const NSEventModifierFlags target = WCREventFlagsFromHotkeyModifiers(targetMods);
            if (mods == target && (NSInteger)event.keyCode == targetKeyCode) {
                if (!event.isARepeat) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        HandleLockToggleHotkey();
                    });
                }
                return nil;
            }
            return event;
        }];
    });
}
