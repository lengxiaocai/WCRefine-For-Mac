#import "WCRAutoUpdate.h"

#import <objc/runtime.h>
#import <objc/message.h>
#import <os/lock.h>
#import <os/log.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

#include <atomic>

static os_log_t WCRUpdateLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.wcrefine.mac", "update");
    });
    return log;
}

static NSString *const kSparkleAutomaticChecks = @"SUEnableAutomaticChecks";
static NSString *const kSparkleAutomaticDownload = @"SUAutomaticallyUpdate";
static NSString *const kSparkleBackupPresent = @"WCRefineMacSparkleBackupPresent";
static NSString *const kSparkleChecksBackup = @"WCRefineMacSparkleChecksBackup";
static NSString *const kSparkleDownloadBackup = @"WCRefineMacSparkleDownloadBackup";
static NSString *const kWCRUpdateErrorDomain = @"com.wcrefine.mac.update";

static std::atomic<bool> gBlocked{false};
static std::atomic<bool> gSparkleHooksReady{false};
static std::atomic<bool> gWeChatHooksReady{false};

static os_unfair_lock gStateLock = OS_UNFAIR_LOCK_INIT;
static os_unfair_lock gDefaultsLock = OS_UNFAIR_LOCK_INIT;
static __weak id gUpdater = nil;
static __weak id gLegacyUpdater = nil;
static __weak id gWeChatManager = nil;

// SPUUpdater / SUUpdater / SPUStandardUpdaterController IMP slots
static std::atomic<IMP> gSPUBackground{NULL};
static std::atomic<IMP> gSUBackground{NULL};
static std::atomic<IMP> gSPUTimer{NULL};
static std::atomic<IMP> gSPUInfoCheck{NULL};
static std::atomic<IMP> gSUInfoCheck{NULL};
static std::atomic<IMP> gSPUResetCycle{NULL};
static std::atomic<IMP> gSPUResetCycleShort{NULL};
static std::atomic<IMP> gSUResetCycle{NULL};
static std::atomic<IMP> gSPUChecks{NULL};
static std::atomic<IMP> gSUChecks{NULL};
static std::atomic<IMP> gSPUSetChecks{NULL};
static std::atomic<IMP> gSUSetChecks{NULL};
static std::atomic<IMP> gSPUDownloads{NULL};
static std::atomic<IMP> gSUDownloads{NULL};
static std::atomic<IMP> gSPUSetDownloads{NULL};
static std::atomic<IMP> gSUSetDownloads{NULL};
static std::atomic<IMP> gSPUForceDownload{NULL};
static std::atomic<IMP> gSPUSetForceDownload{NULL};
static std::atomic<IMP> gSPUSetCheckInterval{NULL};
static std::atomic<IMP> gSPUStart{NULL};
static std::atomic<IMP> gSUInstall{NULL};
static std::atomic<IMP> gControllerStart{NULL};
static std::atomic<IMP> gSPUManual{NULL};
static std::atomic<IMP> gSUManual{NULL};
static std::atomic<IMP> gControllerManual{NULL};
static std::atomic<IMP> gSPUManualArg{NULL};
static std::atomic<IMP> gSUManualArg{NULL};
static std::atomic<IMP> gControllerManualArg{NULL};

// Sparkle driver & installer launcher IMP slots
static std::atomic<IMP> gAutoDriverCheck{NULL};
static std::atomic<IMP> gAutoDriverResume{NULL};
static std::atomic<IMP> gAutoDriverResumeInstall{NULL};
static std::atomic<IMP> gAutoDriverFireTimer{NULL};
static std::atomic<IMP> gAutoDriverTimer{NULL};
static std::atomic<IMP> gAutoDriverDidFindValid{NULL};
static std::atomic<IMP> gAutoDriverInstallerReady{NULL};

static std::atomic<IMP> gSchedDriverCheck{NULL};
static std::atomic<IMP> gSchedDriverResume{NULL};
static std::atomic<IMP> gSchedDriverResumeInstall{NULL};

static std::atomic<IMP> gUserDriverCheck{NULL};
static std::atomic<IMP> gUserDriverResume{NULL};
static std::atomic<IMP> gUserDriverResumeInstall{NULL};

static std::atomic<IMP> gProbeDriverCheck{NULL};
static std::atomic<IMP> gProbeDriverResume{NULL};
static std::atomic<IMP> gProbeDriverResumeInstall{NULL};

static std::atomic<IMP> gCoreAutoDidDownload{NULL};
static std::atomic<IMP> gCoreAutoInstallerReady{NULL};
static std::atomic<IMP> gCoreAutoWillFinish{NULL};
static std::atomic<IMP> gCoreBasedDidDownload{NULL};
static std::atomic<IMP> gCoreBasedInstallerReady{NULL};
static std::atomic<IMP> gCoreBasedWillFinish{NULL};
static std::atomic<IMP> gAutoDownloadUIIntallerReady{NULL};
static std::atomic<IMP> gUIBasedInstallerReady{NULL};

static std::atomic<IMP> gDownloaderPersistent{NULL};
static std::atomic<IMP> gDownloaderTemporary{NULL};
static std::atomic<IMP> gSettingsAutoChecks{NULL};
static std::atomic<IMP> gSettingsAutoDownloads{NULL};
static std::atomic<IMP> gSettingsAllowsAuto{NULL};

static std::atomic<IMP> gStdUserShowReady{NULL};
static std::atomic<IMP> gStdUserInstallRestart{NULL};
static std::atomic<IMP> gInstallerLauncherLaunch{NULL};

// WeChat XAppUpdateManager IMP slots
static std::atomic<IMP> gMgrStartUpdater{NULL};
static std::atomic<IMP> gMgrSparkleUpdater{NULL};
static std::atomic<IMP> gMgrFeedURLString{NULL};
static std::atomic<IMP> gMgrDisableReplaceUpdate{NULL};
static std::atomic<IMP> gMgrSetDisableReplaceUpdate{NULL};
static std::atomic<IMP> gMgrWillInstallUpdate{NULL};
static std::atomic<IMP> gMgrWillRelaunch{NULL};
static std::atomic<IMP> gMgrCheckForUpdates{NULL};
static std::atomic<IMP> gMgrStartBgCheck{NULL};
static std::atomic<IMP> gMgrEnableAutoUpdate{NULL};
static std::atomic<IMP> gMgrAutoDownloads{NULL};
static std::atomic<IMP> gMgrSetAutoDownloads{NULL};
static std::atomic<IMP> gMgrSetChecksIfNeeded{NULL};
static std::atomic<IMP> gMgrShouldProceed{NULL};
static std::atomic<IMP> gMgrDidFindValid{NULL};
static std::atomic<IMP> gMgrDidNotFind{NULL};
static std::atomic<IMP> gMgrWillInstallOnQuit{NULL};
static std::atomic<IMP> gMgrShouldReplace{NULL};
static std::atomic<IMP> gMgrBeforeUserCheck{NULL};
static std::atomic<IMP> gMgrShouldResume{NULL};
static std::atomic<IMP> gMgrQuitAndInstall{NULL};
static std::atomic<IMP> gMgrQuitAndInstallExtra{NULL};
static std::atomic<IMP> gMgrIsUpdateReady{NULL};
static std::atomic<IMP> gMgrShouldAlert{NULL};
static std::atomic<IMP> gMgrSetShouldAlert{NULL};
static std::atomic<IMP> gMgrShouldShowBanner{NULL};
static std::atomic<IMP> gMgrSetShouldShowBanner{NULL};
static std::atomic<IMP> gMgrSetShouldShowBannerIfChanged{NULL};
static std::atomic<IMP> gMgrEvaluateBanner{NULL};
static std::atomic<IMP> gMgrAppDidBecomeActive{NULL};
static std::atomic<IMP> gMgrWillInstallItem{NULL};
static std::atomic<IMP> gMgrSetWillInstallItem{NULL};
static std::atomic<IMP> gMgrImmediateHandler{NULL};
static std::atomic<IMP> gMgrSetImmediateHandler{NULL};
static std::atomic<IMP> gMgrIsSilenceRestarting{NULL};
static std::atomic<IMP> gMgrSetIsSilenceRestarting{NULL};

static BOOL WCRBlocked(void) {
    return gBlocked.load(std::memory_order_acquire);
}

static IMP WCRLoadIMP(const std::atomic<IMP> &slot) {
    return slot.load(std::memory_order_acquire);
}

static NSError *WCRBlockedError(void) {
    return [NSError errorWithDomain:kWCRUpdateErrorDomain
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: @"update blocked"}];
}

static id WCRGetUpdater(void) {
    os_unfair_lock_lock(&gStateLock);
    id updater = gUpdater;
    os_unfair_lock_unlock(&gStateLock);
    return updater;
}

static id WCRGetLegacyUpdater(void) {
    os_unfair_lock_lock(&gStateLock);
    id updater = gLegacyUpdater;
    os_unfair_lock_unlock(&gStateLock);
    return updater;
}

static id WCRGetWeChatManager(void) {
    os_unfair_lock_lock(&gStateLock);
    id mgr = gWeChatManager;
    os_unfair_lock_unlock(&gStateLock);
    return mgr;
}

static void WCRRemember(id object) {
    if (!object) return;
    Class updaterClass = NSClassFromString(@"SPUUpdater");
    if (updaterClass && [object isKindOfClass:updaterClass]) {
        os_unfair_lock_lock(&gStateLock);
        gUpdater = object;
        os_unfair_lock_unlock(&gStateLock);
        return;
    }
    Class legacyClass = NSClassFromString(@"SUUpdater");
    if (legacyClass && [object isKindOfClass:legacyClass]) {
        os_unfair_lock_lock(&gStateLock);
        gLegacyUpdater = object;
        os_unfair_lock_unlock(&gStateLock);
        return;
    }
    Class managerClass = NSClassFromString(@"XAppUpdateManager");
    if (managerClass && [object isKindOfClass:managerClass]) {
        os_unfair_lock_lock(&gStateLock);
        gWeChatManager = object;
        os_unfair_lock_unlock(&gStateLock);
    }
}

static BOOL WCRIsClass(id object, NSString *className) {
    Class cls = NSClassFromString(className);
    return cls && [object isKindOfClass:cls];
}

static BOOL WCRIsLegacyUpdater(id object) {
    return WCRIsClass(object, @"SUUpdater");
}

static BOOL WCRIsController(id object) {
    return WCRIsClass(object, @"SPUStandardUpdaterController");
}

static void WCRHookImpl(Class cls, SEL sel, IMP replacement, std::atomic<IMP> *slot, BOOL logMissing) {
    if (!cls || !sel || !slot) return;
    if (slot->load(std::memory_order_acquire) != NULL) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) {
        if (logMissing) {
            os_log_error(WCRUpdateLog(), "missing %{public}s %{public}s",
                         class_getName(cls), sel_getName(sel));
        }
        return;
    }
    IMP current = method_getImplementation(method);
    if (!current || current == replacement) return;
    // 先发布原 IMP 再替换方法，避免并发调用方在极短窗口读到 NULL。
    slot->store(current, std::memory_order_release);
    IMP previous = method_setImplementation(method, replacement);
    if (previous && previous != replacement && previous != current) {
        slot->store(previous, std::memory_order_release);
    }
}

static void WCRHook(Class cls, SEL sel, IMP replacement, std::atomic<IMP> *slot) {
    WCRHookImpl(cls, sel, replacement, slot, YES);
}

/// SUUpdater、控制器、驱动与微信包装类的方法在不同版本里不一定齐全。缺了就跳过，不打错误日志。
static void WCRHookOptional(Class cls, SEL sel, IMP replacement, std::atomic<IMP> *slot) {
    WCRHookImpl(cls, sel, replacement, slot, NO);
}

static void WCRSendVoid(id target, SEL sel) {
    if (!target || !sel || ![target respondsToSelector:sel]) return;
    ((void (*)(id, SEL))objc_msgSend)(target, sel);
}

static void WCRSendBool(id target, SEL sel, BOOL value) {
    if (!target || !sel || ![target respondsToSelector:sel]) return;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(target, sel, value);
}

static BOOL WCRSendGetBool(id target, SEL sel) {
    if (!target || !sel || ![target respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL))objc_msgSend)(target, sel);
}

static void WCRSendObj(id target, SEL sel, id arg) {
    if (!target || !sel || ![target respondsToSelector:sel]) return;
    ((void (*)(id, SEL, id))objc_msgSend)(target, sel, arg);
}

static id WCRSendId(id target, SEL sel) {
    if (!target || !sel || ![target respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

static void WCRRunOnMain(dispatch_block_t block) {
    if (!block) return;
    if ([NSThread isMainThread]) {
        block();
        return;
    }
    dispatch_async(dispatch_get_main_queue(), block);
}

static id WCRReadObjectIvar(id object, const char *ivarName) {
    if (!object || !ivarName) return nil;
    Ivar ivar = class_getInstanceVariable([object class], ivarName);
    if (!ivar) return nil;
    const char *encoding = ivar_getTypeEncoding(ivar);
    if (!encoding || encoding[0] != '@') return nil;
    return object_getIvar(object, ivar);
}

static void WCRAbortDriver(id driver) {
    if (!driver) return;
    // SPUAutomaticUpdateDriver 传入非空 error 时会强制 resumable=NO，
    // 取消内部 SPUUpdaterTimer 并通过 SPUInstallerDriver 通知后台安装进程退出，且无弹窗。
    // 带 UI 的驱动传入 abortUpdate（error=nil），避免触发 Sparkle 错误提示框。
    if (WCRIsClass(driver, @"SPUAutomaticUpdateDriver")) {
        SEL abortWithError = NSSelectorFromString(@"abortUpdateWithError:");
        if ([driver respondsToSelector:abortWithError]) {
            WCRSendObj(driver, abortWithError, WCRBlockedError());
            return;
        }
    }
    WCRSendVoid(driver, NSSelectorFromString(@"abortUpdate"));
}

static void WCRAbortCoreDriver(id driver) {
    if (!driver) return;
    SEL abortSel = NSSelectorFromString(@"coreDriverIsRequestingAbortUpdateWithError:");
    id delegate = WCRReadObjectIvar(driver, "_delegate");
    if (delegate && [delegate respondsToSelector:abortSel]) {
        WCRSendObj(delegate, abortSel, WCRBlockedError());
        return;
    }
    if ([driver respondsToSelector:abortSel]) {
        WCRSendObj(driver, abortSel, WCRBlockedError());
        return;
    }
    WCRAbortDriver(driver);
}

static void WCRAbortActiveUpdaterDriver(id updater) {
    if (!updater) return;
    id activeDriver = WCRReadObjectIvar(updater, "_driver");
    if (activeDriver) {
        WCRAbortDriver(activeDriver);
    }
}

static BOOL WCRUpdaterHasStarted(id updater) {
    if (!updater) return NO;
    Ivar startedIvar = class_getInstanceVariable([updater class], "_startedUpdater");
    if (!startedIvar) return YES;
    const char *encoding = ivar_getTypeEncoding(startedIvar);
    if (!encoding || (encoding[0] != 'B' && encoding[0] != 'c')) return YES;
    const uint8_t *base = reinterpret_cast<const uint8_t *>((__bridge const void *)updater);
    return base[ivar_getOffset(startedIvar)] != 0;
}

static void WCRCancelCycle(id updater) {
    WCRSendVoid(updater, @selector(cancelNextUpdateCycle));
}

static void WCRPushOffNow(id updater) {
    static thread_local bool tInPushOff = false;
    if (tInPushOff) return;
    tInPushOff = true;

    id targetUpdater = updater ?: WCRGetUpdater();
    if (targetUpdater) {
        WCRRemember(targetUpdater);
        WCRSendBool(targetUpdater, @selector(setAutomaticallyChecksForUpdates:), NO);
        WCRSendBool(targetUpdater, @selector(setAutomaticallyDownloadsUpdates:), NO);
        WCRSendBool(targetUpdater, NSSelectorFromString(@"setForceDownloadSameVersion:"), NO);
        WCRCancelCycle(targetUpdater);
        WCRAbortActiveUpdaterDriver(targetUpdater);
    }

    id legacy = WCRGetLegacyUpdater();
    if (legacy && legacy != targetUpdater) {
        WCRSendBool(legacy, @selector(setAutomaticallyChecksForUpdates:), NO);
        WCRSendBool(legacy, @selector(setAutomaticallyDownloadsUpdates:), NO);
    }

    id mgr = WCRGetWeChatManager();
    if (mgr) {
        WCRSendBool(mgr, NSSelectorFromString(@"setDisableReplaceUpdate:"), YES);
        WCRSendBool(mgr, NSSelectorFromString(@"setAutomaticallyDownloadsUpdates:"), NO);
        // 直接走 setter 强制触发 KVO 隐藏已显示的横幅与提醒，
        // 避免 setShouldShowTipsBannerIfChanged: 因 getter 已返回 NO 而短路。
        WCRSendBool(mgr, NSSelectorFromString(@"setShouldShowTipsBanner:"), NO);
        WCRSendBool(mgr, NSSelectorFromString(@"setShouldShowTipsBannerIfChanged:"), NO);
        WCRSendBool(mgr, NSSelectorFromString(@"setShouldAlertUserForUpdate:"), NO);
        WCRSendObj(mgr, NSSelectorFromString(@"setWillInstallItem:"), nil);
        WCRSendObj(mgr, NSSelectorFromString(@"setImmediateInstallHandler:"), nil);
        WCRSendBool(mgr, NSSelectorFromString(@"setIsSilenceRestarting:"), NO);
    }

    tInPushOff = false;
}

static void WCRPushOff(id updater) {
    if (updater) WCRRemember(updater);
    __weak id weakUpdater = updater;
    WCRRunOnMain(^{
        if (!WCRBlocked()) return;
        WCRPushOffNow(weakUpdater);
    });
}

// MARK: - Sparkle SPUUpdater / SUUpdater / SPUStandardUpdaterController hooks

static void WCRManual(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "manual update check blocked");
        return;
    }
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUManual)
        : (WCRIsController(self) ? WCRLoadIMP(gControllerManual) : WCRLoadIMP(gSPUManual));
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRManualArg(id self, SEL _cmd, id sender) {
    WCRRemember(self);
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "manual update check blocked");
        return;
    }
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUManualArg)
        : (WCRIsController(self) ? WCRLoadIMP(gControllerManualArg) : WCRLoadIMP(gSPUManualArg));
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, sender);
}

static void WCRBackground(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return;
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUBackground) : WCRLoadIMP(gSPUBackground);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRInfoCheck(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "update information check blocked");
        return;
    }
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUInfoCheck) : WCRLoadIMP(gSPUInfoCheck);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRResetCycle(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return;
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUResetCycle) : WCRLoadIMP(gSPUResetCycle);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRResetCycleShort(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return;
    IMP original = WCRLoadIMP(gSPUResetCycleShort);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRTimer(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return;
    IMP original = WCRLoadIMP(gSPUTimer);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static BOOL WCRChecks(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUChecks) : WCRLoadIMP(gSPUChecks);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRSetChecks(id self, SEL _cmd, BOOL value) {
    WCRRemember(self);
    if (WCRBlocked()) value = NO;
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUSetChecks) : WCRLoadIMP(gSPUSetChecks);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, value);
}

static BOOL WCRDownloads(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUDownloads) : WCRLoadIMP(gSPUDownloads);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRSetDownloads(id self, SEL _cmd, BOOL value) {
    WCRRemember(self);
    if (WCRBlocked()) value = NO;
    IMP original = WCRIsLegacyUpdater(self) ? WCRLoadIMP(gSUSetDownloads) : WCRLoadIMP(gSPUSetDownloads);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, value);
}

static BOOL WCRForceDownload(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gSPUForceDownload);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRSetForceDownload(id self, SEL _cmd, BOOL value) {
    WCRRemember(self);
    if (WCRBlocked()) value = NO;
    IMP original = WCRLoadIMP(gSPUSetForceDownload);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, value);
}

static void WCRSetCheckInterval(id self, SEL _cmd, NSTimeInterval interval) {
    WCRRemember(self);
    IMP original = WCRLoadIMP(gSPUSetCheckInterval);
    if (original) ((void (*)(id, SEL, NSTimeInterval))original)(self, _cmd, interval);
    if (WCRBlocked()) {
        WCRSendBool(self, @selector(setAutomaticallyChecksForUpdates:), NO);
        WCRCancelCycle(self);
    }
}

static BOOL WCRStart(id self, SEL _cmd, NSError **error) {
    WCRRemember(self);
    if (WCRBlocked()) WCRPushOff(self);
    BOOL ok = YES;
    IMP original = WCRLoadIMP(gSPUStart);
    if (original) ok = ((BOOL (*)(id, SEL, NSError **))original)(self, _cmd, error);
    if (WCRBlocked()) WCRPushOff(self);
    return ok;
}

static void WCRInstallIfAvailable(id self, SEL _cmd) {
    (void)_cmd;
    WCRRemember(self);
    os_log_info(WCRUpdateLog(), "legacy sparkle installUpdatesIfAvailable blocked (overwrite guard)");
}

static void WCRControllerStart(id self, SEL _cmd) {
    id updater = WCRSendId(self, @selector(updater));
    if (WCRBlocked()) WCRPushOff(updater);
    IMP original = WCRLoadIMP(gControllerStart);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
    updater = WCRSendId(self, @selector(updater));
    WCRRemember(updater);
    if (WCRBlocked()) WCRPushOff(updater);
}

// MARK: - Sparkle Driver & Installer Launcher hooks

static IMP WCRDriverCheckOriginal(id self) {
    if (WCRIsClass(self, @"SPUAutomaticUpdateDriver")) return WCRLoadIMP(gAutoDriverCheck);
    if (WCRIsClass(self, @"SPUScheduledUpdateDriver")) return WCRLoadIMP(gSchedDriverCheck);
    if (WCRIsClass(self, @"SPUUserInitiatedUpdateDriver")) return WCRLoadIMP(gUserDriverCheck);
    if (WCRIsClass(self, @"SPUProbingUpdateDriver")) return WCRLoadIMP(gProbeDriverCheck);
    return NULL;
}

static IMP WCRDriverResumeOriginal(id self) {
    if (WCRIsClass(self, @"SPUAutomaticUpdateDriver")) return WCRLoadIMP(gAutoDriverResume);
    if (WCRIsClass(self, @"SPUScheduledUpdateDriver")) return WCRLoadIMP(gSchedDriverResume);
    if (WCRIsClass(self, @"SPUUserInitiatedUpdateDriver")) return WCRLoadIMP(gUserDriverResume);
    if (WCRIsClass(self, @"SPUProbingUpdateDriver")) return WCRLoadIMP(gProbeDriverResume);
    return NULL;
}

static void WCRDriverCheckAppcast(id self, SEL _cmd, id url, id userAgent, id headers) {
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "sparkle driver appcast check blocked");
        WCRAbortDriver(self);
        return;
    }
    IMP original = WCRDriverCheckOriginal(self);
    if (original) ((void (*)(id, SEL, id, id, id))original)(self, _cmd, url, userAgent, headers);
}

static void WCRDriverResumeUpdate(id self, SEL _cmd, id update, id url, id userAgent, id headers) {
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "sparkle driver resume update blocked");
        WCRAbortDriver(self);
        return;
    }
    IMP original = WCRDriverResumeOriginal(self);
    if (original) {
        ((void (*)(id, SEL, id, id, id, id))original)(self, _cmd, update, url, userAgent, headers);
    }
}

static void WCRDriverResumeInstall(id self, SEL _cmd) {
    (void)_cmd;
    os_log_info(WCRUpdateLog(), "sparkle driver resume install blocked (overwrite guard)");
    WCRAbortDriver(self);
}

static void WCRAutoDriverFireTimer(id self, SEL _cmd) {
    if (WCRBlocked()) return;
    IMP original = WCRLoadIMP(gAutoDriverFireTimer);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRAutoDriverTimer(id self, SEL _cmd) {
    if (WCRBlocked()) return;
    IMP original = WCRLoadIMP(gAutoDriverTimer);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRAutoDriverDidFindValid(id self, SEL _cmd, id updater, id item) {
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) {
        WCRAbortDriver(self);
        return;
    }
    IMP original = WCRLoadIMP(gAutoDriverDidFindValid);
    if (original) ((void (*)(id, SEL, id, id))original)(self, _cmd, updater, item);
}

static void WCRAutoDriverInstallerReady(id self, SEL _cmd, BOOL immediately, BOOL silently) {
    (void)_cmd;
    (void)immediately;
    (void)silently;
    // 无条件覆盖保护：增强版副本绝不允许 Sparkle 安装器原地覆盖。
    os_log_info(WCRUpdateLog(), "sparkle automatic installer preparation blocked (overwrite guard)");
    WCRAbortDriver(self);
}

static void WCRCoreDidDownload(id self, SEL _cmd, id downloaded) {
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "sparkle core driver post-download install blocked");
        WCRAbortCoreDriver(self);
        return;
    }
    IMP original = WCRIsClass(self, @"SPUCoreAutoUpdateDriver")
        ? WCRLoadIMP(gCoreAutoDidDownload) : WCRLoadIMP(gCoreBasedDidDownload);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, downloaded);
}

static void WCRCoreInstallerReady(id self, SEL _cmd, BOOL immediately, BOOL silently) {
    (void)_cmd;
    (void)immediately;
    (void)silently;
    // 无条件覆盖保护：覆盖 SPUCoreAutoUpdateDriver / SPUCoreBasedUpdateDriver /
    // SUAutoDownloadUIBaseUpdateDriver / SPUUIBasedUpdateDriver 准备安装阶段。
    os_log_info(WCRUpdateLog(), "sparkle core installer preparation blocked (overwrite guard)");
    WCRAbortCoreDriver(self);
}

static void WCRCoreWillFinish(id self, SEL _cmd, BOOL relaunch) {
    (void)_cmd;
    (void)relaunch;
    os_log_info(WCRUpdateLog(), "sparkle core installer relaunch blocked (overwrite guard)");
    WCRAbortCoreDriver(self);
}

static void WCRFailDownloader(id downloader) {
    id delegate = WCRReadObjectIvar(downloader, "_delegate");
    SEL failSel = NSSelectorFromString(@"downloaderDidFailWithError:");
    if (delegate && [delegate respondsToSelector:failSel]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            WCRSendObj(delegate, failSel, WCRBlockedError());
        });
    }
}

static void WCRDownloaderStartPersistent(id self, SEL _cmd,
                                         id request,
                                         id bundleIdentifier,
                                         id desiredFilename) {
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "sparkle persistent download blocked");
        WCRFailDownloader(self);
        return;
    }
    IMP original = WCRLoadIMP(gDownloaderPersistent);
    if (original) {
        ((void (*)(id, SEL, id, id, id))original)(
            self, _cmd, request, bundleIdentifier, desiredFilename);
    }
}

static void WCRDownloaderStartTemporary(id self, SEL _cmd, id request) {
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "sparkle temporary download blocked");
        WCRFailDownloader(self);
        return;
    }
    IMP original = WCRLoadIMP(gDownloaderTemporary);
    if (original) {
        ((void (*)(id, SEL, id))original)(self, _cmd, request);
    }
}

static BOOL WCRSettingsAutoChecks(id self, SEL _cmd) {
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gSettingsAutoChecks);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static BOOL WCRSettingsAutoDownloads(id self, SEL _cmd) {
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gSettingsAutoDownloads);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static BOOL WCRSettingsAllowsAuto(id self, SEL _cmd) {
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gSettingsAllowsAuto);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRStdUserShowReady(id self, SEL _cmd, id installHandler) {
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "sparkle ready-to-install prompt blocked");
        return;
    }
    IMP original = WCRLoadIMP(gStdUserShowReady);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, installHandler);
}

static void WCRStdUserInstallRestart(id self, SEL _cmd, id sender) {
    (void)self;
    (void)_cmd;
    (void)sender;
    os_log_info(WCRUpdateLog(), "sparkle install-and-restart action blocked (overwrite guard)");
}

static void WCRInstallerLauncherLaunch(id self, SEL _cmd,
                                       id hostBundlePath,
                                       id updaterIdentifier,
                                       id authorizationPrompt,
                                       id installationType,
                                       BOOL allowingDriverInteraction,
                                       void (^completion)(NSInteger, BOOL)) {
    (void)self;
    (void)_cmd;
    (void)hostBundlePath;
    (void)updaterIdentifier;
    (void)authorizationPrompt;
    (void)installationType;
    (void)allowingDriverInteraction;
    // 无条件覆盖保护：禁止拉起 Sparkle 安装器覆盖当前增强版应用包。
    os_log_info(WCRUpdateLog(), "sparkle installer launcher blocked (overwrite guard)");
    if (completion) {
        // SUInstallerLauncherCanceled = 1 -> SPUInstallerDriver 静默中止，不弹窗。
        completion(1, NO);
    }
}

// MARK: - WeChat XAppUpdateManager hooks

static void WCRMgrStartUpdater(id self, SEL _cmd) {
    WCRRemember(self);
    WCRSendBool(self, NSSelectorFromString(@"setDisableReplaceUpdate:"), YES);
    IMP original = WCRLoadIMP(gMgrStartUpdater);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
    WCRSendBool(self, NSSelectorFromString(@"setDisableReplaceUpdate:"), YES);
    id updater = WCRSendId(self, NSSelectorFromString(@"sparkleUpdater"));
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) WCRPushOff(updater ?: WCRGetUpdater());
}

static id WCRMgrSparkleUpdater(id self, SEL _cmd) {
    WCRRemember(self);
    IMP original = WCRLoadIMP(gMgrSparkleUpdater);
    id updater = original ? ((id (*)(id, SEL))original)(self, _cmd) : nil;
    if (updater) WCRRemember(updater);
    return updater;
}

static id WCRMgrFeedURLString(id self, SEL _cmd, id updater) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) return nil;
    IMP original = WCRLoadIMP(gMgrFeedURLString);
    if (!original) return nil;
    return ((id (*)(id, SEL, id))original)(self, _cmd, updater);
}

static BOOL WCRMgrDisableReplaceUpdate(id self, SEL _cmd) {
    (void)_cmd;
    WCRRemember(self);
    return YES;
}

static void WCRMgrSetDisableReplaceUpdate(id self, SEL _cmd, BOOL value) {
    (void)value;
    WCRRemember(self);
    IMP original = WCRLoadIMP(gMgrSetDisableReplaceUpdate);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, YES);
}

static void WCRMgrWillInstallUpdate(id self, SEL _cmd, id updater, id item) {
    (void)_cmd;
    (void)item;
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    os_log_info(WCRUpdateLog(), "wechat updater:willInstallUpdate: blocked (overwrite guard)");
    if (updater) {
        WCRAbortActiveUpdaterDriver(updater);
    }
}

static void WCRMgrWillRelaunch(id self, SEL _cmd, id updater) {
    (void)_cmd;
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    os_log_info(WCRUpdateLog(), "wechat updaterWillRelaunchApplication: blocked (overwrite guard)");
    if (updater) {
        WCRAbortActiveUpdaterDriver(updater);
    }
}

static void WCRMgrCheckForUpdates(id self, SEL _cmd, id sender) {
    WCRRemember(self);
    if (WCRBlocked()) {
        os_log_info(WCRUpdateLog(), "manual update check blocked");
        return;
    }
    IMP original = WCRLoadIMP(gMgrCheckForUpdates);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, sender);
}

static void WCRMgrStartBgCheck(id self, SEL _cmd, BOOL flag) {
    WCRRemember(self);
    if (WCRBlocked()) return;
    IMP original = WCRLoadIMP(gMgrStartBgCheck);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, flag);
}

static void WCRMgrEnableAutoUpdate(id self, SEL _cmd, BOOL enable) {
    WCRRemember(self);
    if (WCRBlocked()) enable = NO;
    IMP original = WCRLoadIMP(gMgrEnableAutoUpdate);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, enable);
}

static BOOL WCRMgrAutoDownloads(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gMgrAutoDownloads);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRMgrSetAutoDownloads(id self, SEL _cmd, BOOL value) {
    WCRRemember(self);
    if (WCRBlocked()) value = NO;
    IMP original = WCRLoadIMP(gMgrSetAutoDownloads);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, value);
}

static void WCRMgrSetChecksIfNeeded(id self, SEL _cmd, id updater) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) {
        WCRPushOff(updater ?: WCRGetUpdater());
        return;
    }
    IMP original = WCRLoadIMP(gMgrSetChecksIfNeeded);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, updater);
}

static BOOL WCRMgrShouldProceed(id self, SEL _cmd, id updater, id item, NSInteger check, NSError **error) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) {
        if (error) *error = WCRBlockedError();
        return NO;
    }
    IMP original = WCRLoadIMP(gMgrShouldProceed);
    if (!original) return YES;
    return ((BOOL (*)(id, SEL, id, id, NSInteger, NSError **))original)(
        self, _cmd, updater, item, check, error);
}

static void WCRMgrDidFindValid(id self, SEL _cmd, id updater, id item) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) {
        WCRPushOff(updater ?: WCRGetUpdater());
        return;
    }
    IMP original = WCRLoadIMP(gMgrDidFindValid);
    if (original) ((void (*)(id, SEL, id, id))original)(self, _cmd, updater, item);
}

static void WCRMgrDidNotFind(id self, SEL _cmd, id updater, id errorObj) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) return;
    IMP original = WCRLoadIMP(gMgrDidNotFind);
    if (original) ((void (*)(id, SEL, id, id))original)(self, _cmd, updater, errorObj);
}

static BOOL WCRMgrWillInstallOnQuit(id self, SEL _cmd, id updater, id item, id block) {
    (void)_cmd;
    (void)item;
    (void)block;
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    os_log_info(WCRUpdateLog(), "wechat willInstallUpdateOnQuit blocked (overwrite guard)");
    return NO;
}

static BOOL WCRMgrShouldReplace(id self, SEL _cmd, id updater, id currentItem, id newItem) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gMgrShouldReplace);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL, id, id, id))original)(self, _cmd, updater, currentItem, newItem);
}

static void WCRMgrBeforeUserCheck(id self, SEL _cmd, id updater, id completion) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) return;
    IMP original = WCRLoadIMP(gMgrBeforeUserCheck);
    if (original) ((void (*)(id, SEL, id, id))original)(self, _cmd, updater, completion);
}

static BOOL WCRMgrShouldResume(id self, SEL _cmd, id updater, id item) {
    WCRRemember(self);
    if (updater) WCRRemember(updater);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gMgrShouldResume);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL, id, id))original)(self, _cmd, updater, item);
}

static BOOL WCRMgrQuitAndInstall(id self, SEL _cmd, int reason) {
    (void)_cmd;
    (void)reason;
    WCRRemember(self);
    os_log_info(WCRUpdateLog(), "wechat quitAndInstallIfNeeded: blocked (overwrite guard)");
    return NO;
}

static BOOL WCRMgrQuitAndInstallExtra(id self, SEL _cmd, int reason, id extraInfo) {
    (void)_cmd;
    (void)reason;
    (void)extraInfo;
    WCRRemember(self);
    os_log_info(WCRUpdateLog(), "wechat quitAndInstallIfNeeded:extraInfo: blocked (overwrite guard)");
    return NO;
}

static BOOL WCRMgrIsUpdateReady(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gMgrIsUpdateReady);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static BOOL WCRMgrShouldAlert(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gMgrShouldAlert);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRMgrSetShouldAlert(id self, SEL _cmd, BOOL show) {
    WCRRemember(self);
    if (WCRBlocked()) show = NO;
    IMP original = WCRLoadIMP(gMgrSetShouldAlert);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, show);
}

static BOOL WCRMgrShouldShowBanner(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gMgrShouldShowBanner);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRMgrSetShouldShowBanner(id self, SEL _cmd, BOOL show) {
    WCRRemember(self);
    if (WCRBlocked()) show = NO;
    IMP original = WCRLoadIMP(gMgrSetShouldShowBanner);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, show);
}

static void WCRMgrSetShouldShowBannerIfChanged(id self, SEL _cmd, BOOL show) {
    WCRRemember(self);
    if (WCRBlocked()) {
        WCRSendBool(self, NSSelectorFromString(@"setShouldShowTipsBanner:"), NO);
        return;
    }
    IMP original = WCRLoadIMP(gMgrSetShouldShowBannerIfChanged);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, show);
}

static void WCRMgrEvaluateBanner(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) {
        WCRSendBool(self, NSSelectorFromString(@"setShouldShowTipsBanner:"), NO);
        return;
    }
    IMP original = WCRLoadIMP(gMgrEvaluateBanner);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void WCRMgrAppDidBecomeActive(id self, SEL _cmd, id note) {
    WCRRemember(self);
    if (WCRBlocked()) {
        WCRSendBool(self, NSSelectorFromString(@"setShouldAlertUserForUpdate:"), NO);
        WCRSendBool(self, NSSelectorFromString(@"setShouldShowTipsBanner:"), NO);
        return;
    }
    IMP original = WCRLoadIMP(gMgrAppDidBecomeActive);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, note);
}

static id WCRMgrWillInstallItem(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return nil;
    IMP original = WCRLoadIMP(gMgrWillInstallItem);
    if (!original) return nil;
    return ((id (*)(id, SEL))original)(self, _cmd);
}

static void WCRMgrSetWillInstallItem(id self, SEL _cmd, id item) {
    WCRRemember(self);
    if (WCRBlocked()) item = nil;
    IMP original = WCRLoadIMP(gMgrSetWillInstallItem);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, item);
}

static id WCRMgrImmediateHandler(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return nil;
    IMP original = WCRLoadIMP(gMgrImmediateHandler);
    if (!original) return nil;
    return ((id (*)(id, SEL))original)(self, _cmd);
}

static void WCRMgrSetImmediateHandler(id self, SEL _cmd, id handler) {
    WCRRemember(self);
    if (WCRBlocked()) handler = nil;
    IMP original = WCRLoadIMP(gMgrSetImmediateHandler);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, handler);
}

static BOOL WCRMgrIsSilenceRestarting(id self, SEL _cmd) {
    WCRRemember(self);
    if (WCRBlocked()) return NO;
    IMP original = WCRLoadIMP(gMgrIsSilenceRestarting);
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void WCRMgrSetIsSilenceRestarting(id self, SEL _cmd, BOOL value) {
    WCRRemember(self);
    if (WCRBlocked()) value = NO;
    IMP original = WCRLoadIMP(gMgrSetIsSilenceRestarting);
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, value);
}

// MARK: - NSUserDefaults backup / restore

static void WCRBackupAndBlockSparkleDefaults(void) {
    os_unfair_lock_lock(&gDefaultsLock);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![defaults objectForKey:kSparkleBackupPresent]) {
        id checks = [defaults objectForKey:kSparkleAutomaticChecks];
        id downloads = [defaults objectForKey:kSparkleAutomaticDownload];
        [defaults setBool:YES forKey:kSparkleBackupPresent];
        if (checks) [defaults setObject:checks forKey:kSparkleChecksBackup];
        else [defaults removeObjectForKey:kSparkleChecksBackup];
        if (downloads) [defaults setObject:downloads forKey:kSparkleDownloadBackup];
        else [defaults removeObjectForKey:kSparkleDownloadBackup];
    }
    [defaults setBool:NO forKey:kSparkleAutomaticChecks];
    [defaults setBool:NO forKey:kSparkleAutomaticDownload];
    os_unfair_lock_unlock(&gDefaultsLock);
}

static void WCRRestoreSparkleDefaults(void) {
    os_unfair_lock_lock(&gDefaultsLock);
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:kSparkleBackupPresent]) {
        id checks = [defaults objectForKey:kSparkleChecksBackup];
        id downloads = [defaults objectForKey:kSparkleDownloadBackup];
        if (checks) [defaults setObject:checks forKey:kSparkleAutomaticChecks];
        else [defaults removeObjectForKey:kSparkleAutomaticChecks];
        if (downloads) [defaults setObject:downloads forKey:kSparkleAutomaticDownload];
        else [defaults removeObjectForKey:kSparkleAutomaticDownload];
        [defaults removeObjectForKey:kSparkleChecksBackup];
        [defaults removeObjectForKey:kSparkleDownloadBackup];
        [defaults removeObjectForKey:kSparkleBackupPresent];
    }
    os_unfair_lock_unlock(&gDefaultsLock);
}

// MARK: - Hook installation

static void WCRInstallSparkleHooks(void) {
    if (gSparkleHooksReady.load(std::memory_order_acquire)) return;
    Class updater = NSClassFromString(@"SPUUpdater");
    if (!updater) return;
    bool expected = false;
    if (!gSparkleHooksReady.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        return;
    }

    SEL background = @selector(checkForUpdatesInBackground);
    SEL timer = @selector(updaterTimerDidFire);
    SEL infoCheck = NSSelectorFromString(@"checkForUpdateInformation");
    SEL resetCycle = NSSelectorFromString(@"resetUpdateCycle");
    SEL resetCycleShort = NSSelectorFromString(@"resetUpdateCycleAfterShortDelay");
    SEL checks = @selector(automaticallyChecksForUpdates);
    SEL setChecks = @selector(setAutomaticallyChecksForUpdates:);
    SEL downloads = @selector(automaticallyDownloadsUpdates);
    SEL setDownloads = @selector(setAutomaticallyDownloadsUpdates:);
    SEL forceDownload = NSSelectorFromString(@"forceDownloadSameVersion");
    SEL setForceDownload = NSSelectorFromString(@"setForceDownloadSameVersion:");
    SEL setCheckInterval = NSSelectorFromString(@"setUpdateCheckInterval:");
    SEL start = @selector(startUpdater:);
    SEL install = @selector(installUpdatesIfAvailable);
    SEL controllerStart = @selector(startUpdater);

    WCRHook(updater, background, (IMP)WCRBackground, &gSPUBackground);
    WCRHook(updater, timer, (IMP)WCRTimer, &gSPUTimer);
    WCRHookOptional(updater, infoCheck, (IMP)WCRInfoCheck, &gSPUInfoCheck);
    WCRHookOptional(updater, resetCycle, (IMP)WCRResetCycle, &gSPUResetCycle);
    WCRHookOptional(updater, resetCycleShort, (IMP)WCRResetCycleShort, &gSPUResetCycleShort);
    WCRHook(updater, checks, (IMP)WCRChecks, &gSPUChecks);
    WCRHook(updater, setChecks, (IMP)WCRSetChecks, &gSPUSetChecks);
    WCRHook(updater, downloads, (IMP)WCRDownloads, &gSPUDownloads);
    WCRHook(updater, setDownloads, (IMP)WCRSetDownloads, &gSPUSetDownloads);
    WCRHookOptional(updater, forceDownload, (IMP)WCRForceDownload, &gSPUForceDownload);
    WCRHookOptional(updater, setForceDownload, (IMP)WCRSetForceDownload, &gSPUSetForceDownload);
    WCRHookOptional(updater, setCheckInterval, (IMP)WCRSetCheckInterval, &gSPUSetCheckInterval);
    WCRHook(updater, start, (IMP)WCRStart, &gSPUStart);

    Class legacy = NSClassFromString(@"SUUpdater");
    WCRHookOptional(legacy, background, (IMP)WCRBackground, &gSUBackground);
    WCRHookOptional(legacy, infoCheck, (IMP)WCRInfoCheck, &gSUInfoCheck);
    WCRHookOptional(legacy, resetCycle, (IMP)WCRResetCycle, &gSUResetCycle);
    WCRHookOptional(legacy, checks, (IMP)WCRChecks, &gSUChecks);
    WCRHookOptional(legacy, setChecks, (IMP)WCRSetChecks, &gSUSetChecks);
    WCRHookOptional(legacy, downloads, (IMP)WCRDownloads, &gSUDownloads);
    WCRHookOptional(legacy, setDownloads, (IMP)WCRSetDownloads, &gSUSetDownloads);
    WCRHookOptional(legacy, install, (IMP)WCRInstallIfAvailable, &gSUInstall);

    Class controller = NSClassFromString(@"SPUStandardUpdaterController");
    WCRHookOptional(controller, controllerStart, (IMP)WCRControllerStart, &gControllerStart);

    SEL manual = @selector(checkForUpdates);
    SEL manualArg = @selector(checkForUpdates:);
    WCRHookOptional(updater, manual, (IMP)WCRManual, &gSPUManual);
    WCRHookOptional(updater, manualArg, (IMP)WCRManualArg, &gSPUManualArg);
    WCRHookOptional(legacy, manual, (IMP)WCRManual, &gSUManual);
    WCRHookOptional(legacy, manualArg, (IMP)WCRManualArg, &gSUManualArg);
    WCRHookOptional(controller, manual, (IMP)WCRManual, &gControllerManual);
    WCRHookOptional(controller, manualArg, (IMP)WCRManualArg, &gControllerManualArg);

    // 驱动层兜底：拦住独立定时器、探针驱动、后台恢复与安装器拉起路径。
    SEL drvCheck = NSSelectorFromString(@"checkForUpdatesAtAppcastURL:withUserAgent:httpHeaders:");
    SEL drvResume = NSSelectorFromString(@"resumeUpdate:appcastURL:withUserAgent:httpHeaders:");
    SEL drvResumeInstall = NSSelectorFromString(@"resumeInstallingUpdate");
    SEL drvInstallerReady = NSSelectorFromString(@"installerDidFinishPreparationAndWillInstallImmediately:silently:");
    SEL drvDidDownload = NSSelectorFromString(@"downloadDriverDidDownloadUpdate:");
    SEL drvWillFinish = NSSelectorFromString(@"installerWillFinishInstallationAndRelaunch:");

    Class autoDriver = NSClassFromString(@"SPUAutomaticUpdateDriver");
    WCRHookOptional(autoDriver, drvCheck, (IMP)WCRDriverCheckAppcast, &gAutoDriverCheck);
    WCRHookOptional(autoDriver, drvResume, (IMP)WCRDriverResumeUpdate, &gAutoDriverResume);
    WCRHookOptional(autoDriver, drvResumeInstall, (IMP)WCRDriverResumeInstall, &gAutoDriverResumeInstall);
    WCRHookOptional(autoDriver, NSSelectorFromString(@"fireCheckUpdateTimer"),
                    (IMP)WCRAutoDriverFireTimer, &gAutoDriverFireTimer);
    WCRHookOptional(autoDriver, timer, (IMP)WCRAutoDriverTimer, &gAutoDriverTimer);
    WCRHookOptional(autoDriver, NSSelectorFromString(@"updater:didFindValidUpdate:"),
                    (IMP)WCRAutoDriverDidFindValid, &gAutoDriverDidFindValid);
    WCRHookOptional(autoDriver, drvInstallerReady,
                    (IMP)WCRAutoDriverInstallerReady, &gAutoDriverInstallerReady);

    Class schedDriver = NSClassFromString(@"SPUScheduledUpdateDriver");
    WCRHookOptional(schedDriver, drvCheck, (IMP)WCRDriverCheckAppcast, &gSchedDriverCheck);
    WCRHookOptional(schedDriver, drvResume, (IMP)WCRDriverResumeUpdate, &gSchedDriverResume);
    WCRHookOptional(schedDriver, drvResumeInstall, (IMP)WCRDriverResumeInstall, &gSchedDriverResumeInstall);

    Class userDriver = NSClassFromString(@"SPUUserInitiatedUpdateDriver");
    WCRHookOptional(userDriver, drvCheck, (IMP)WCRDriverCheckAppcast, &gUserDriverCheck);
    WCRHookOptional(userDriver, drvResume, (IMP)WCRDriverResumeUpdate, &gUserDriverResume);
    WCRHookOptional(userDriver, drvResumeInstall, (IMP)WCRDriverResumeInstall, &gUserDriverResumeInstall);

    Class probeDriver = NSClassFromString(@"SPUProbingUpdateDriver");
    WCRHookOptional(probeDriver, drvCheck, (IMP)WCRDriverCheckAppcast, &gProbeDriverCheck);
    WCRHookOptional(probeDriver, drvResume, (IMP)WCRDriverResumeUpdate, &gProbeDriverResume);
    WCRHookOptional(probeDriver, drvResumeInstall, (IMP)WCRDriverResumeInstall, &gProbeDriverResumeInstall);

    Class coreAutoDriver = NSClassFromString(@"SPUCoreAutoUpdateDriver");
    WCRHookOptional(coreAutoDriver, drvDidDownload, (IMP)WCRCoreDidDownload, &gCoreAutoDidDownload);
    WCRHookOptional(coreAutoDriver, drvInstallerReady, (IMP)WCRCoreInstallerReady, &gCoreAutoInstallerReady);
    WCRHookOptional(coreAutoDriver, drvWillFinish, (IMP)WCRCoreWillFinish, &gCoreAutoWillFinish);

    Class coreBasedDriver = NSClassFromString(@"SPUCoreBasedUpdateDriver");
    WCRHookOptional(coreBasedDriver, drvDidDownload, (IMP)WCRCoreDidDownload, &gCoreBasedDidDownload);
    WCRHookOptional(coreBasedDriver, drvInstallerReady, (IMP)WCRCoreInstallerReady, &gCoreBasedInstallerReady);
    WCRHookOptional(coreBasedDriver, drvWillFinish, (IMP)WCRCoreWillFinish, &gCoreBasedWillFinish);

    Class autoDownloadUI = NSClassFromString(@"SUAutoDownloadUIBaseUpdateDriver");
    WCRHookOptional(autoDownloadUI, drvInstallerReady, (IMP)WCRCoreInstallerReady, &gAutoDownloadUIIntallerReady);

    Class uiBasedDriver = NSClassFromString(@"SPUUIBasedUpdateDriver");
    WCRHookOptional(uiBasedDriver, drvInstallerReady, (IMP)WCRCoreInstallerReady, &gUIBasedInstallerReady);

    Class downloader = NSClassFromString(@"SPUDownloader");
    WCRHookOptional(downloader,
                    NSSelectorFromString(@"startPersistentDownloadWithRequest:bundleIdentifier:desiredFilename:"),
                    (IMP)WCRDownloaderStartPersistent, &gDownloaderPersistent);
    WCRHookOptional(downloader,
                    NSSelectorFromString(@"startTemporaryDownloadWithRequest:"),
                    (IMP)WCRDownloaderStartTemporary, &gDownloaderTemporary);

    Class settings = NSClassFromString(@"SPUUpdaterSettings");
    WCRHookOptional(settings, checks, (IMP)WCRSettingsAutoChecks, &gSettingsAutoChecks);
    WCRHookOptional(settings, downloads, (IMP)WCRSettingsAutoDownloads, &gSettingsAutoDownloads);
    WCRHookOptional(settings, NSSelectorFromString(@"allowsAutomaticUpdates"),
                    (IMP)WCRSettingsAllowsAuto, &gSettingsAllowsAuto);

    Class stdUserDriver = NSClassFromString(@"SPUStandardUserDriver");
    WCRHookOptional(stdUserDriver, NSSelectorFromString(@"showReadyToInstallAndRelaunch:"),
                    (IMP)WCRStdUserShowReady, &gStdUserShowReady);
    WCRHookOptional(stdUserDriver, NSSelectorFromString(@"installAndRestart:"),
                    (IMP)WCRStdUserInstallRestart, &gStdUserInstallRestart);

    Class installerLauncher = NSClassFromString(@"SUInstallerLauncher");
    WCRHookOptional(installerLauncher,
                    NSSelectorFromString(@"launchInstallerWithHostBundlePath:updaterIdentifier:authorizationPrompt:installationType:allowingDriverInteraction:completion:"),
                    (IMP)WCRInstallerLauncherLaunch, &gInstallerLauncherLaunch);

    os_log_info(WCRUpdateLog(), "sparkle auto-update hooks installed");
}

static void WCRInstallWeChatManagerHooks(void) {
    if (gWeChatHooksReady.load(std::memory_order_acquire)) return;
    Class manager = NSClassFromString(@"XAppUpdateManager");
    if (!manager) return;
    bool expected = false;
    if (!gWeChatHooksReady.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        return;
    }

    WCRHookOptional(manager, NSSelectorFromString(@"startUpdater"),
                    (IMP)WCRMgrStartUpdater, &gMgrStartUpdater);
    WCRHookOptional(manager, NSSelectorFromString(@"sparkleUpdater"),
                    (IMP)WCRMgrSparkleUpdater, &gMgrSparkleUpdater);
    WCRHookOptional(manager, NSSelectorFromString(@"feedURLStringForUpdater:"),
                    (IMP)WCRMgrFeedURLString, &gMgrFeedURLString);
    WCRHookOptional(manager, NSSelectorFromString(@"disableReplaceUpdate"),
                    (IMP)WCRMgrDisableReplaceUpdate, &gMgrDisableReplaceUpdate);
    WCRHookOptional(manager, NSSelectorFromString(@"setDisableReplaceUpdate:"),
                    (IMP)WCRMgrSetDisableReplaceUpdate, &gMgrSetDisableReplaceUpdate);
    WCRHookOptional(manager, NSSelectorFromString(@"updater:willInstallUpdate:"),
                    (IMP)WCRMgrWillInstallUpdate, &gMgrWillInstallUpdate);
    WCRHookOptional(manager, NSSelectorFromString(@"updaterWillRelaunchApplication:"),
                    (IMP)WCRMgrWillRelaunch, &gMgrWillRelaunch);
    WCRHookOptional(manager, @selector(checkForUpdates:),
                    (IMP)WCRMgrCheckForUpdates, &gMgrCheckForUpdates);
    WCRHookOptional(manager, NSSelectorFromString(@"startBackgroundUpdatesCheck:"),
                    (IMP)WCRMgrStartBgCheck, &gMgrStartBgCheck);
    WCRHookOptional(manager, NSSelectorFromString(@"enableAutoUpdate:"),
                    (IMP)WCRMgrEnableAutoUpdate, &gMgrEnableAutoUpdate);
    WCRHookOptional(manager, @selector(automaticallyDownloadsUpdates),
                    (IMP)WCRMgrAutoDownloads, &gMgrAutoDownloads);
    WCRHookOptional(manager, @selector(setAutomaticallyDownloadsUpdates:),
                    (IMP)WCRMgrSetAutoDownloads, &gMgrSetAutoDownloads);
    WCRHookOptional(manager, NSSelectorFromString(@"setAutomaticallyChecksForUpdatesIfNeeded:"),
                    (IMP)WCRMgrSetChecksIfNeeded, &gMgrSetChecksIfNeeded);
    WCRHookOptional(manager, NSSelectorFromString(@"updater:shouldProceedWithUpdate:updateCheck:error:"),
                    (IMP)WCRMgrShouldProceed, &gMgrShouldProceed);
    WCRHookOptional(manager, NSSelectorFromString(@"updater:didFindValidUpdate:"),
                    (IMP)WCRMgrDidFindValid, &gMgrDidFindValid);
    WCRHookOptional(manager, NSSelectorFromString(@"updaterDidNotFindUpdate:error:"),
                    (IMP)WCRMgrDidNotFind, &gMgrDidNotFind);
    WCRHookOptional(manager, NSSelectorFromString(@"updater:willInstallUpdateOnQuit:immediateInstallationBlock:"),
                    (IMP)WCRMgrWillInstallOnQuit, &gMgrWillInstallOnQuit);
    WCRHookOptional(manager, NSSelectorFromString(@"updater:shouldReplaceCurrentInstallUpdate:newItem:"),
                    (IMP)WCRMgrShouldReplace, &gMgrShouldReplace);
    WCRHookOptional(manager, NSSelectorFromString(@"updater:beforeUserCheckForUpdate:"),
                    (IMP)WCRMgrBeforeUserCheck, &gMgrBeforeUserCheck);
    WCRHookOptional(manager, NSSelectorFromString(@"updater:shouldResumeScheduledUpdate:"),
                    (IMP)WCRMgrShouldResume, &gMgrShouldResume);
    WCRHookOptional(manager, NSSelectorFromString(@"quitAndInstallIfNeeded:"),
                    (IMP)WCRMgrQuitAndInstall, &gMgrQuitAndInstall);
    WCRHookOptional(manager, NSSelectorFromString(@"quitAndInstallIfNeeded:extraInfo:"),
                    (IMP)WCRMgrQuitAndInstallExtra, &gMgrQuitAndInstallExtra);
    WCRHookOptional(manager, NSSelectorFromString(@"isUpdateReady"),
                    (IMP)WCRMgrIsUpdateReady, &gMgrIsUpdateReady);
    WCRHookOptional(manager, NSSelectorFromString(@"shouldAlertUserForUpdate"),
                    (IMP)WCRMgrShouldAlert, &gMgrShouldAlert);
    WCRHookOptional(manager, NSSelectorFromString(@"setShouldAlertUserForUpdate:"),
                    (IMP)WCRMgrSetShouldAlert, &gMgrSetShouldAlert);
    WCRHookOptional(manager, NSSelectorFromString(@"shouldShowTipsBanner"),
                    (IMP)WCRMgrShouldShowBanner, &gMgrShouldShowBanner);
    WCRHookOptional(manager, NSSelectorFromString(@"setShouldShowTipsBanner:"),
                    (IMP)WCRMgrSetShouldShowBanner, &gMgrSetShouldShowBanner);
    WCRHookOptional(manager, NSSelectorFromString(@"setShouldShowTipsBannerIfChanged:"),
                    (IMP)WCRMgrSetShouldShowBannerIfChanged, &gMgrSetShouldShowBannerIfChanged);
    WCRHookOptional(manager, NSSelectorFromString(@"evaluateShouldShowTipsBanner"),
                    (IMP)WCRMgrEvaluateBanner, &gMgrEvaluateBanner);
    WCRHookOptional(manager, NSSelectorFromString(@"appDidBecomeActive:"),
                    (IMP)WCRMgrAppDidBecomeActive, &gMgrAppDidBecomeActive);
    WCRHookOptional(manager, NSSelectorFromString(@"willInstallItem"),
                    (IMP)WCRMgrWillInstallItem, &gMgrWillInstallItem);
    WCRHookOptional(manager, NSSelectorFromString(@"setWillInstallItem:"),
                    (IMP)WCRMgrSetWillInstallItem, &gMgrSetWillInstallItem);
    WCRHookOptional(manager, NSSelectorFromString(@"immediateInstallHandler"),
                    (IMP)WCRMgrImmediateHandler, &gMgrImmediateHandler);
    WCRHookOptional(manager, NSSelectorFromString(@"setImmediateInstallHandler:"),
                    (IMP)WCRMgrSetImmediateHandler, &gMgrSetImmediateHandler);
    WCRHookOptional(manager, NSSelectorFromString(@"isSilenceRestarting"),
                    (IMP)WCRMgrIsSilenceRestarting, &gMgrIsSilenceRestarting);
    WCRHookOptional(manager, NSSelectorFromString(@"setIsSilenceRestarting:"),
                    (IMP)WCRMgrSetIsSilenceRestarting, &gMgrSetIsSilenceRestarting);

    os_log_info(WCRUpdateLog(), "wechat XAppUpdateManager hooks installed");
}

static void WCRInstallHooksNow(void) {
    WCRInstallSparkleHooks();
    WCRInstallWeChatManagerHooks();
}

static void WCROnImage(const struct mach_header *header, intptr_t slide) {
    (void)slide;
    Dl_info info;
    if (dladdr(header, &info) && info.dli_fname &&
        !strstr(info.dli_fname, "Sparkle") &&
        !strstr(info.dli_fname, "/wechat.dylib")) {
        return;
    }
    // 同步挂钩，避免 Sparkle/wechat.dylib 加载后在首轮主队列前已经发起检查。
    WCRInstallHooksNow();
    dispatch_async(dispatch_get_main_queue(), ^{
        WCRInstallHooksNow();
        if (WCRBlocked()) WCRAutoUpdateApply();
    });
}

void WCRAutoUpdateInstall(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        WCRInstallHooksNow();
        _dyld_register_func_for_add_image(WCROnImage);
    });
}

static void WCRResumeUpdater(void) {
    WCRRunOnMain(^{
        if (WCRBlocked()) return;
        id updater = WCRGetUpdater();
        if (updater && WCRUpdaterHasStarted(updater)) {
            WCRSendVoid(updater, @selector(resetUpdateCycle));
        }
        id legacy = WCRGetLegacyUpdater();
        if (legacy && legacy != updater) {
            WCRSendVoid(legacy, @selector(resetUpdateCycle));
        }
        id mgr = WCRGetWeChatManager();
        if (mgr && updater) {
            BOOL downloads = WCRSendGetBool(updater, @selector(automaticallyDownloadsUpdates));
            WCRSendBool(mgr, @selector(setAutomaticallyDownloadsUpdates:), downloads);
        }
    });
}

void WCRAutoUpdateSetEnabled(BOOL enabled) {
    gBlocked.store(enabled, std::memory_order_release);
    if (enabled) {
        WCRBackupAndBlockSparkleDefaults();
        WCRPushOff(WCRGetUpdater());
        os_log_info(WCRUpdateLog(), "auto-update blocked=1");
        return;
    }
    WCRRestoreSparkleDefaults();
    WCRResumeUpdater();
    os_log_info(WCRUpdateLog(), "auto-update blocked=0");
}

BOOL WCRAutoUpdateIsEnabled(void) {
    return WCRBlocked();
}

void WCRAutoUpdateApply(void) {
    WCRInstallHooksNow();
    if (!WCRBlocked()) return;
    WCRBackupAndBlockSparkleDefaults();
    WCRPushOff(WCRGetUpdater());
}
