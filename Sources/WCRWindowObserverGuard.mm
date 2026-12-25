#import "WCRWindowObserverGuard.h"

#import <AppKit/AppKit.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <os/log.h>

#include <atomic>
#include <stdint.h>
#include <string.h>

static os_log_t WCRWindowGuardLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.wcrefine.mac", "window-guard");
    });
    return log;
}

static void WCRWindowGuardAppendLog(NSString *line) {
    @autoreleasepool {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/WCRefine"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"window-guard.log"];
        FILE *fp = fopen(path.fileSystemRepresentation, "a");
        if (!fp) return;
        fprintf(fp, "%s\n", line.UTF8String);
        fclose(fp);
    }
}

// 微信 4.2.1.100（270692）arm64 的 mmui 子窗口：
//   -[WindowObserver subscriber]            ldr x0, [x0, #0x30]; ret
//   -[WindowObserver onCloseButtonClicked]
//       +0x18  ldr x0, [x0, #0xb0]    ; subscriber 的 std::function 可调用对象
//       +0x38  ldr x19, [x19, #0x80]  ; subscriber 的 ObjC 窗口代理
// 只有这几条指令完全一致时才挂钩，避免误伤其它构建。
static const uint32_t kWCRSubscriberGetterWords[2] = {0xF9401800, 0xD65F03C0};
static const uint32_t kWCRCloseActionCallbackLoad = 0xF9405800;
static const uint32_t kWCRCloseActionProxyLoad = 0xF9404273;

static const uintptr_t kWCRSubscriberProxyOffset = 0x80;
static const uintptr_t kWCRSubscriberOwnerFlagOffset = 0x98;
static const uintptr_t kWCRSubscriberCallbackOffset = 0xb0;
static const size_t kWCRSubscriberSize = 0xb8;
static const size_t kWCRCallbackVtableSize = 0x38;
static const size_t kWCRCallbackInvokerIndex = 6;  // vtable + 0x30
static const uintptr_t kWCRUserAddressLimit = 0x00007fffffffffffULL;

static void *(*gWCRSubscriberOriginal)(id, SEL) = NULL;
static void (*gWCRCloseClickedOriginal)(id, SEL) = NULL;

// 失效时返回给 WindowObserver 的假对象：+0x00 指向同样全零的假 owner，
// +0x80（窗口代理）和 +0xb0（回调）都是空，所有代理回调会安全地变成空操作。
alignas(16) static uint8_t gWCRDummyOwner[0x200];
alignas(16) static uint8_t gWCRDummySubscriber[0x200];

static BOOL WCRWindowGuardRangeHasProtection(uintptr_t address, size_t length,
                                             vm_prot_t required) {
    if (length == 0 || address < 0x1000) return NO;
    if (address > kWCRUserAddressLimit - length) return NO;
    mach_vm_address_t region = (mach_vm_address_t)address;
    mach_vm_size_t regionSize = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t objectName = MACH_PORT_NULL;
    kern_return_t kr = mach_vm_region(mach_task_self(), &region, &regionSize,
                                      VM_REGION_BASIC_INFO_64,
                                      (vm_region_info_t)&info, &count, &objectName);
    if (kr != KERN_SUCCESS) return NO;
    if (region > address) return NO;
    if (region + regionSize < address + length) return NO;
    return (info.protection & required) == required;
}

static BOOL WCRWindowGuardPointerReadable(uintptr_t address, size_t length) {
    return WCRWindowGuardRangeHasProtection(address, length, VM_PROT_READ);
}

/// subscriber + 0xb0 是 std::function 的可调用对象指针，vtable + 0x30 是调用器。
/// 空回调原生代码会跳过，视为可用；非空则要求对象、虚表、调用器都确实可读/可执行。
static BOOL WCRWindowGuardCallbackUsable(uintptr_t callback) {
    if (callback == 0) return YES;
    if ((callback & 7) != 0) return NO;
    if (!WCRWindowGuardPointerReadable(callback, sizeof(uintptr_t))) return NO;
    uintptr_t vtable = 0;
    memcpy(&vtable, (const void *)callback, sizeof(vtable));
    if (vtable == 0 || (vtable & 7) != 0) return NO;
    if (!WCRWindowGuardPointerReadable(vtable, kWCRCallbackVtableSize)) return NO;
    uintptr_t invoker = 0;
    memcpy(&invoker,
           (const void *)(vtable + kWCRCallbackInvokerIndex * sizeof(uintptr_t)),
           sizeof(invoker));
    if (invoker == 0) return NO;
    return WCRWindowGuardRangeHasProtection(invoker, 4, VM_PROT_READ | VM_PROT_EXECUTE);
}

static BOOL WCRWindowGuardSubscriberUsable(void *raw) {
    uintptr_t subscriber = (uintptr_t)raw;
    if (subscriber == 0 || (subscriber & 7) != 0) return NO;
    if (!WCRWindowGuardPointerReadable(subscriber, kWCRSubscriberSize)) return NO;

    uintptr_t callback = 0;
    uintptr_t proxy = 0;
    uintptr_t owner = 0;
    memcpy(&callback, (const void *)(subscriber + kWCRSubscriberCallbackOffset),
           sizeof(callback));
    memcpy(&proxy, (const void *)(subscriber + kWCRSubscriberProxyOffset), sizeof(proxy));
    memcpy(&owner, (const void *)subscriber, sizeof(owner));
    if (!WCRWindowGuardCallbackUsable(callback)) return NO;

    // screenParametersNotification: 会读 owner + 0x98，owner 为空会读 0x98。
    if (owner == 0 || (owner & 7) != 0) return NO;
    if (owner > kWCRUserAddressLimit - kWCRSubscriberOwnerFlagOffset) return NO;
    if (!WCRWindowGuardPointerReadable(owner + kWCRSubscriberOwnerFlagOffset, 1)) return NO;

    // onCloseButtonClicked: 等回调之后还会 retain 并 [proxy window]。
    if (proxy != 0) {
        // ObjC 小对象/带标记指针（低位为 1）不做解引用检查。
        if ((proxy & 1) == 0) {
            if ((proxy & 7) != 0) return NO;
            if (!WCRWindowGuardPointerReadable(proxy, sizeof(uintptr_t))) return NO;
            uintptr_t isa = 0;
            memcpy(&isa, (const void *)proxy, sizeof(isa));
            if (isa == 0) return NO;
            // arm64 的 isa 可能是 non-pointer isa（低位带 nonpointer 等标志），
            // 先按掩码取出真正的类指针再检查可读性。
            uintptr_t classPtr = isa & 0x00007ffffffffff8ULL;
            if (classPtr == 0) return NO;
            if (!WCRWindowGuardPointerReadable(classPtr, sizeof(uintptr_t))) return NO;
        }
    }
    return YES;
}

static void WCRWindowGuardNoteRejected(void *subscriber) {
    static std::atomic<int> rejected{0};
    int count = rejected.fetch_add(1, std::memory_order_relaxed);
    if (count < 8) {
        os_log_error(WCRWindowGuardLog(),
                     "stale WindowObserver subscriber blocked (%{public}d): %{public}p",
                     count + 1, subscriber);
        WCRWindowGuardAppendLog([NSString stringWithFormat:
            @"reject stale subscriber (%d): %p", count + 1, subscriber]);
    }
}

static void *WCRWindowGuardSubscriber(id self, SEL _cmd) {
    void *subscriber = gWCRSubscriberOriginal ? gWCRSubscriberOriginal(self, _cmd) : NULL;
    if (WCRWindowGuardSubscriberUsable(subscriber)) return subscriber;
    WCRWindowGuardNoteRejected(subscriber);
    return (void *)gWCRDummySubscriber;
}

static void WCRWindowGuardOnCloseButtonClicked(id self, SEL _cmd) {
    void *subscriber = gWCRSubscriberOriginal
        ? gWCRSubscriberOriginal(self, @selector(subscriber))
        : NULL;
    if (WCRWindowGuardSubscriberUsable(subscriber)) {
        if (gWCRCloseClickedOriginal) gWCRCloseClickedOriginal(self, _cmd);
        return;
    }
    WCRWindowGuardNoteRejected(subscriber);
    // subscriber 已经失效，原生关闭回调无法执行；直接关掉 NSWindow。
    // windowWillClose: 会经过带防护的 subscriber getter，安全地跳过回调。
    NSWindow *window = ((id (*)(id, SEL))objc_msgSend)(self, sel_registerName("window"));
    if (window) {
        [window close];
    }
}

void WCRWindowObserverGuardInstall(void) {
    if (gWCRSubscriberOriginal || gWCRCloseClickedOriginal) return;

    Class cls = objc_getClass("WindowObserver");
    if (!cls) return;
    SEL subscriberSel = sel_registerName("subscriber");
    SEL closeSel = sel_registerName("onCloseButtonClicked");
    Method getter = class_getInstanceMethod(cls, subscriberSel);
    Method action = class_getInstanceMethod(cls, closeSel);
    if (!getter || !action) return;

    IMP getterIMP = method_getImplementation(getter);
    IMP actionIMP = method_getImplementation(action);
    if (!getterIMP || !actionIMP) return;

    const uint32_t *getterWords = (const uint32_t *)getterIMP;
    const uint8_t *actionBytes = (const uint8_t *)actionIMP;
    uint32_t callbackLoad = 0;
    uint32_t proxyLoad = 0;
    memcpy(&callbackLoad, actionBytes + 0x18, sizeof(callbackLoad));
    memcpy(&proxyLoad, actionBytes + 0x38, sizeof(proxyLoad));
    if (getterWords[0] != kWCRSubscriberGetterWords[0] ||
        getterWords[1] != kWCRSubscriberGetterWords[1] ||
        callbackLoad != kWCRCloseActionCallbackLoad ||
        proxyLoad != kWCRCloseActionProxyLoad) {
        os_log_error(WCRWindowGuardLog(),
                     "WindowObserver layout mismatch, guard not installed");
        WCRWindowGuardAppendLog(@"layout mismatch, guard not installed");
        return;
    }

    *(uintptr_t *)gWCRDummySubscriber = (uintptr_t)gWCRDummyOwner;
    gWCRSubscriberOriginal =
        (void *(*)(id, SEL))method_setImplementation(getter, (IMP)WCRWindowGuardSubscriber);
    gWCRCloseClickedOriginal =
        (void (*)(id, SEL))method_setImplementation(action, (IMP)WCRWindowGuardOnCloseButtonClicked);
    os_log_info(WCRWindowGuardLog(), "WindowObserver guard installed");
    WCRWindowGuardAppendLog([NSString stringWithFormat:
        @"install: ok class=%s getter=%p action=%p",
        class_getName(cls), (void *)getterIMP, (void *)actionIMP]);
}
