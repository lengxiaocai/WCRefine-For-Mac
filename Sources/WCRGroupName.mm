#import "WCRGroupName.h"

#import "WCRContactName.h"
#import "WCRLibcppString.h"

#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <mach-o/dyld.h>

#include <atomic>
#include <cstdint>
#include <cstring>
#include <string>

namespace {

NSString *ValidatedUserName(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || trimmed.length > 128) return nil;
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location
        != NSNotFound) return nil;
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location
        != NSNotFound) return nil;
    return trimmed;
}

bool IsGroupID(NSString *value) {
    NSString *trimmed = ValidatedUserName(value);
    if (!trimmed) return false;
    if ([trimmed hasSuffix:@"@im.chatroom"]) return trimmed.length > 12;
    if ([trimmed hasSuffix:@"@chatroom"]) return trimmed.length > 9;
    if ([trimmed hasSuffix:@"@openim"]) return trimmed.length > 7;
    return false;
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

// 非平凡析构函数保证 Clang 按 Itanium ABI 用隐藏 sret（arm64: x8, x86_64: rdi）
// 接收返回值，与微信内部 std::shared_ptr 的调用约定一致。
struct WCRSharedPtr {
    void *ptr = nullptr;
    void *control = nullptr;
    WCRSharedPtr() = default;
    ~WCRSharedPtr() {}
};

bool WeChatSlide(uintptr_t *slide) {
    static const char kSuffix[] = "/Contents/Resources/wechat.dylib";
    const size_t suffixLength = sizeof(kSuffix) - 1;
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        const char *name = _dyld_get_image_name(index);
        if (!name) continue;
        size_t length = strlen(name);
        if (length < suffixLength) continue;
        if (memcmp(name + length - suffixLength, kSuffix, suffixLength) != 0) continue;
        *slide = static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(index));
        return true;
    }
    return false;
}

void ReleaseSharedPtr(WCRSharedPtr &value, uintptr_t slide, uint64_t releaseControl) {
    void *control = value.control;
    value.ptr = nullptr;
    value.control = nullptr;
    if (!slide || !control || !releaseControl) return;
    if (!IsAddressRangeReadable(control, 24)) return;
    auto *ref = reinterpret_cast<std::atomic<long> *>(control) + 1;
    if (ref->fetch_sub(1, std::memory_order_acq_rel) != 0) return;
    void *vtable = *reinterpret_cast<void **>(control);
    if (!vtable ||
        !IsAddressRangeReadable(reinterpret_cast<const char *>(vtable) + 16, sizeof(void *))) {
        return;
    }
    auto destroy = *reinterpret_cast<void (**)(void *)>(
        reinterpret_cast<char *>(vtable) + 16);
    if (destroy) destroy(control);
    reinterpret_cast<void (*)(void *)>(slide + releaseControl)(control);
}

struct SharedPtrReleaseGuard {
    WCRSharedPtr &target;
    uintptr_t slide;
    uint64_t releaseControl;
    SharedPtrReleaseGuard(WCRSharedPtr &t, uintptr_t s, uint64_t rc)
        : target(t), slide(s), releaseControl(rc) {}
    ~SharedPtrReleaseGuard() { ReleaseSharedPtr(target, slide, releaseControl); }
    SharedPtrReleaseGuard(const SharedPtrReleaseGuard &) = delete;
    SharedPtrReleaseGuard &operator=(const SharedPtrReleaseGuard &) = delete;
};

#if defined(__arm64__)
bool MatchesWords(uintptr_t slide, uintptr_t offset, const uint32_t *words, size_t count) {
    uintptr_t address = slide + offset;
    const size_t byteLength = count * sizeof(uint32_t);
    if (address < 0x1000 || !IsAddressRangeReadable(reinterpret_cast<const void *>(address), byteLength)) {
        return false;
    }
    return memcmp(reinterpret_cast<const void *>(address), words, byteLength) == 0;
}
#elif defined(__x86_64__)
bool MatchesBytes(uintptr_t slide, uintptr_t offset, const uint8_t *bytes, size_t count) {
    uintptr_t address = slide + offset;
    if (address < 0x1000 || !IsAddressRangeReadable(reinterpret_cast<const void *>(address), count)) {
        return false;
    }
    return memcmp(reinterpret_cast<const void *>(address), bytes, count) == 0;
}
#endif

struct ContactCacheSites {
    uint64_t rootGlobal;
    uint64_t getRoot;
    uint64_t getCache;
    uint64_t contactCacheKey;
    uint64_t contactCacheGet;
    uint64_t releaseControl;
};

const ContactCacheSites *ContactCacheSitesFor(uintptr_t slide) {
#if defined(__arm64__)
    static const ContactCacheSites k270692 = {
        0x8D8B8C0, 0x3D35CD8, 0x3BEB738, 0x86B9DF0, 0x3BF30A0, 0x680AD80,
    };
    static const ContactCacheSites k270860 = {
        0x96A0880, 0x437CC18, 0x422FF38, 0x8F8AC28, 0x42378A0, 0x6ECEEC4,
    };
    static const ContactCacheSites k270861 = {
        0x9688720, 0x4380718, 0x4233A38, 0x8F72C28, 0x423B3A0, 0x6EBED44,
    };
    static const uint32_t kGetCacheWords[] = {
        0xD102C3FF, 0xA90667FA, 0xA9075FF8, 0xA90857F6,
        0xA9094FF4, 0xA90A7BFD, 0x910283FD, 0xAA0103F4,
    };
    static const uint32_t kContactCacheGetWords[] = {
        0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD,
        0x910103FD, 0xAA0103F5, 0xAA0003F3, 0xAA0803F4,
    };
    static const uint32_t kRoot270692[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0xD00282A8, 0xF9446100, 0xF9400008,
    };
    static const uint32_t kRelease270692[] = {0xD00116D0, 0xF943C210, 0xD61F0200};
    if (MatchesWords(slide, k270692.getRoot, kRoot270692, 8) &&
        MatchesWords(slide, k270692.getCache, kGetCacheWords, 8) &&
        MatchesWords(slide, k270692.contactCacheGet, kContactCacheGetWords, 8) &&
        MatchesWords(slide, k270692.releaseControl, kRelease270692, 3) &&
        IsAddressRangeReadable(reinterpret_cast<const void *>(slide + k270692.contactCacheKey),
                               sizeof(void *))) {
        return &k270692;
    }
    static const uint32_t kRoot270860[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0x90029928, 0xF9444100, 0xF9400008,
    };
    static const uint32_t kRelease270860[] = {0xD00128D0, 0xF943C210, 0xD61F0200};
    if (MatchesWords(slide, k270860.getRoot, kRoot270860, 8) &&
        MatchesWords(slide, k270860.getCache, kGetCacheWords, 8) &&
        MatchesWords(slide, k270860.contactCacheGet, kContactCacheGetWords, 8) &&
        MatchesWords(slide, k270860.releaseControl, kRelease270860, 3) &&
        IsAddressRangeReadable(reinterpret_cast<const void *>(slide + k270860.contactCacheKey),
                               sizeof(void *))) {
        return &k270860;
    }
    static const uint32_t kRoot270861[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0x90029848, 0xF9439100, 0xF9400008,
    };
    static const uint32_t kRelease270861[] = {0xD0012890, 0xF943C210, 0xD61F0200};
    if (MatchesWords(slide, k270861.getRoot, kRoot270861, 8) &&
        MatchesWords(slide, k270861.getCache, kGetCacheWords, 8) &&
        MatchesWords(slide, k270861.contactCacheGet, kContactCacheGetWords, 8) &&
        MatchesWords(slide, k270861.releaseControl, kRelease270861, 3) &&
        IsAddressRangeReadable(reinterpret_cast<const void *>(slide + k270861.contactCacheKey),
                               sizeof(void *))) {
        return &k270861;
    }
#elif defined(__x86_64__)
    static const ContactCacheSites k270692 = {
        0x8892790, 0x43E65E0, 0x4270300, 0x81BEF98, 0x42790C0, 0x7182CE0,
    };
    static const ContactCacheSites k270860 = {
        0x9144E30, 0x4AF9340, 0x497F7E0, 0x8A2BDB0, 0x49885A0, 0x78F8390,
    };
    static const ContactCacheSites k270861 = {
        0x9131CD0, 0x4AFE660, 0x4984B00, 0x8A19DB0, 0x498D8C0, 0x78E7230,
    };
    static const uint8_t kGetCacheBytes[] = {
        0x55, 0x48, 0x89, 0xE5, 0x41, 0x57, 0x41, 0x56,
        0x41, 0x55, 0x41, 0x54, 0x53, 0x48, 0x81, 0xEC,
        0x88, 0x00, 0x00, 0x00, 0x48, 0x89, 0xD3, 0x49,
    };
    static const uint8_t kContactCacheGetBytes[] = {
        0x55, 0x48, 0x89, 0xE5, 0x41, 0x57, 0x41, 0x56,
        0x41, 0x55, 0x41, 0x54, 0x53, 0x48, 0x83, 0xEC,
        0x18, 0x49, 0x89, 0xD4, 0x49, 0x89, 0xF6, 0x48,
    };
    static const uint8_t kRoot270692[] = {
        0x55, 0x48, 0x89, 0xE5, 0x53, 0x48, 0x83, 0xEC,
        0x18, 0x48, 0x89, 0xFB, 0x48, 0x8B, 0x35, 0x9D,
        0xC1, 0x4A, 0x04, 0x48, 0x8B, 0x06, 0x48, 0x8D,
    };
    static const uint8_t kRelease270692[] = {0xFF, 0x25, 0x9A, 0x3A, 0x46, 0x01};
    if (MatchesBytes(slide, k270692.getRoot, kRoot270692, sizeof(kRoot270692)) &&
        MatchesBytes(slide, k270692.getCache, kGetCacheBytes, sizeof(kGetCacheBytes)) &&
        MatchesBytes(slide, k270692.contactCacheGet, kContactCacheGetBytes,
                     sizeof(kContactCacheGetBytes)) &&
        MatchesBytes(slide, k270692.releaseControl, kRelease270692, sizeof(kRelease270692)) &&
        IsAddressRangeReadable(reinterpret_cast<const void *>(slide + k270692.contactCacheKey),
                               sizeof(void *))) {
        return &k270692;
    }
    static const uint8_t kRoot270860[] = {
        0x55, 0x48, 0x89, 0xE5, 0x53, 0x48, 0x83, 0xEC,
        0x18, 0x48, 0x89, 0xFB, 0x48, 0x8B, 0x35, 0xDD,
        0xBA, 0x64, 0x04, 0x48, 0x8B, 0x06, 0x48, 0x8D,
    };
    static const uint8_t kRelease270860[] = {0xFF, 0x25, 0xEA, 0xF3, 0x58, 0x01};
    if (MatchesBytes(slide, k270860.getRoot, kRoot270860, sizeof(kRoot270860)) &&
        MatchesBytes(slide, k270860.getCache, kGetCacheBytes, sizeof(kGetCacheBytes)) &&
        MatchesBytes(slide, k270860.contactCacheGet, kContactCacheGetBytes,
                     sizeof(kContactCacheGetBytes)) &&
        MatchesBytes(slide, k270860.releaseControl, kRelease270860, sizeof(kRelease270860)) &&
        IsAddressRangeReadable(reinterpret_cast<const void *>(slide + k270860.contactCacheKey),
                               sizeof(void *))) {
        return &k270860;
    }
    static const uint8_t kRoot270861[] = {
        0x55, 0x48, 0x89, 0xE5, 0x53, 0x48, 0x83, 0xEC,
        0x18, 0x48, 0x89, 0xFB, 0x48, 0x8B, 0x35, 0x5D,
        0x36, 0x63, 0x04, 0x48, 0x8B, 0x06, 0x48, 0x8D,
    };
    static const uint8_t kRelease270861[] = {0xFF, 0x25, 0x4A, 0xD5, 0x58, 0x01};
    if (MatchesBytes(slide, k270861.getRoot, kRoot270861, sizeof(kRoot270861)) &&
        MatchesBytes(slide, k270861.getCache, kGetCacheBytes, sizeof(kGetCacheBytes)) &&
        MatchesBytes(slide, k270861.contactCacheGet, kContactCacheGetBytes,
                     sizeof(kContactCacheGetBytes)) &&
        MatchesBytes(slide, k270861.releaseControl, kRelease270861, sizeof(kRelease270861)) &&
        IsAddressRangeReadable(reinterpret_cast<const void *>(slide + k270861.contactCacheKey),
                               sizeof(void *))) {
        return &k270861;
    }
#else
    (void)slide;
#endif
    return nullptr;
}

bool ResolveContactCacheSites(uintptr_t *outSlide, const ContactCacheSites **outSites) {
    static std::atomic<int> state{0};
    static uintptr_t cachedSlide = 0;
    static const ContactCacheSites *cachedSites = nullptr;
    if (state.load(std::memory_order_acquire) == 2) {
        *outSlide = cachedSlide;
        *outSites = cachedSites;
        return cachedSites != nullptr;
    }
    uintptr_t slide = 0;
    if (!WeChatSlide(&slide)) return false;
    const ContactCacheSites *sites = ContactCacheSitesFor(slide);
    int expected = 0;
    if (state.compare_exchange_strong(expected, 1, std::memory_order_acq_rel)) {
        cachedSlide = slide;
        cachedSites = sites;
        state.store(2, std::memory_order_release);
    }
    *outSlide = slide;
    *outSites = sites;
    return sites != nullptr;
}

NSString *ReadContactField(const uint8_t *contactBase, size_t offset, NSString *userName) {
    WCRLibcppStringView view = WCRInspectLibcppString(contactBase + offset);
    if (!view.valid || !view.data || view.length == 0 || view.length > 1024) return nil;
    if (view.isLong && !IsAddressRangeReadable(view.data, view.length)) return nil;
    NSString *raw = [[NSString alloc] initWithBytes:view.data
                                             length:view.length
                                           encoding:NSUTF8StringEncoding];
    if (!raw) return nil;
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || [trimmed isEqualToString:userName]) return nil;
    return trimmed;
}

#if defined(__arm64__)

using SharedPtr = WCRSharedPtr;

bool Matches(uintptr_t slide, uintptr_t offset, const uint64_t *words, size_t count) {
    uintptr_t address = slide + offset;
    const size_t byteLength = count * sizeof(uint64_t);
    if (address < 0x1000 || !IsAddressRangeReadable(reinterpret_cast<const void *>(address), byteLength)) {
        return false;
    }
    return memcmp(reinterpret_cast<const void *>(address), words, byteLength) == 0;
}

bool Matches32(uintptr_t slide, uintptr_t offset, uint32_t value) {
    uintptr_t address = slide + offset;
    if (address < 0x1000 || !IsAddressRangeReadable(reinterpret_cast<const void *>(address), sizeof(value))) {
        return false;
    }
    return memcmp(reinterpret_cast<const void *>(address), &value, sizeof(value)) == 0;
}

void Retain(SharedPtr &value) {
    if (!value.control) return;
    auto *ref = reinterpret_cast<std::atomic<long> *>(value.control) + 1;
    ref->fetch_add(1, std::memory_order_relaxed);
}

struct GroupNameSites {
    uint64_t showName;
    uint64_t getRoot;
    uint64_t getContact;
    uint64_t releaseControl;
    uint64_t rootGlobal;
    uint64_t tlsSlot;
};

void Release(SharedPtr &value, uintptr_t slide, uint64_t releaseControl) {
    ReleaseSharedPtr(value, slide, releaseControl);
}

bool Matches270390(uintptr_t slide) {
    static const uint64_t kShowNameHead[] = {
        0xA90AA3E8B201F3E8ULL,
        0x97FFBD139102A3E8ULL,
        0xB40000E1F94057E1ULL,
        0xAA1503E2AA1303E8ULL,
        0xF9405BF397FFFF40ULL,
        0x14000073B5000D53ULL,
    };
    static const uint64_t kGroupLabelHead[] = {
        0xAA0103E0AA1303E8ULL,
        0x34000EB597FF625FULL,
    };
    static const uint64_t kGetContact[] = {
        0x17FCEB5D91018000ULL,
    };
    static const uint64_t kLookup[] = {
        0x37F8022839C2FE88ULL,
        0x3CCA8280340002C8ULL,
    };
    static const uint64_t kRootGetter[] = {
        0xA9014FF4D100C3FFULL,
        0x910083FDA9027BFDULL,
    };
    static const uint64_t kCopyField[] = {
        0xA900250AA942A40AULL,
        0x91002128B4000089ULL,
    };
    static const uint64_t kContactGetter[] = {
        0xA9054FF4D101C3FFULL,
        0x910183FDA9067BFDULL,
    };
    static const uint64_t kTlsGetter[] = {
        0x9118C0009001DAA0ULL,
        0xD63F0100F9400008ULL,
        0xB4000288F9400008ULL,
    };
    return Matches(slide, 0x28689F4, kShowNameHead, 6) &&
           Matches32(slide, 0x2868A24, 0x52800060) &&
           Matches(slide, 0x2868740, kGroupLabelHead, 2) &&
           Matches(slide, 0x4545C94, kGetContact, 1) &&
           Matches(slide, 0x284114C, kLookup, 2) &&
           Matches(slide, 0x4033790, kRootGetter, 2) &&
           Matches(slide, 0x119499C, kCopyField, 2) &&
           Matches(slide, 0x2150570, kContactGetter, 2) &&
           Matches(slide, 0x5FEE198, kTlsGetter, 3);
}

// 270604：展示名 0x2564ebc，根对象 0x3c313e8，联系人 0x203726c。
// 根指针在 0x8a1d330，TLS 槽在 0x89eadb8。
// 强引用归零后调用 __release_weak（0x653b148）。
bool Matches270604(uintptr_t slide) {
    static const uint32_t kShowName[] = {
        0x9002E928, 0xF9417908, 0xF9400108, 0xF81C83A8,
        0x4F05E540, 0x3D8002C0, 0x9102C3E8, 0x97FFC78C,
    };
    static const uint32_t kRoot[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0x90026F68, 0xF9419900, 0xF9400008,
    };
    static const uint32_t kContact[] = {
        0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
        0xAA0003F4, 0xAA0803F3, 0xF0032688, 0x91338108,
    };
    static const uint32_t kRelease[] = {0xB00111F0, 0xF943C210, 0xD61F0200};
    return MatchesWords(slide, 0x2564EE4, kShowName, 8) &&
           MatchesWords(slide, 0x3C313E8, kRoot, 8) &&
           MatchesWords(slide, 0x203726C, kContact, 8) &&
           MatchesWords(slide, 0x653B148, kRelease, 3);
}

bool Matches270627(uintptr_t slide) {
    static const uint32_t kShowName[] = {
        0x9002E908, 0xF9417908, 0xF9400108, 0xF81C83A8,
        0x4F05E540, 0x3D8002C0, 0x9102C3E8, 0x97FFC78C,
    };
    static const uint32_t kRoot[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0xD0026F48, 0xF9414100, 0xF9400008,
    };
    static const uint32_t kContact[] = {
        0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
        0xAA0003F4, 0xAA0803F3, 0x90032688, 0x91050108,
    };
    static const uint32_t kRelease[] = {0xB00111D0, 0xF943C210, 0xD61F0200};
    return MatchesWords(slide, 0x255C024, kShowName, 8) &&
           MatchesWords(slide, 0x3C275E8, kRoot, 8) &&
           MatchesWords(slide, 0x202E3AC, kContact, 8) &&
           MatchesWords(slide, 0x6533148, kRelease, 3);
}

// 270690（4.2.1.98）：展示名 0x26227fc，根对象 0x3d302d8，联系人 0x20ee0ac。
// 根指针在 0x8d83860，TLS 槽在 0x8d500f0，__release_weak 在 0x6805688。
bool Matches270690(uintptr_t slide) {
    static const uint32_t kShowName[] = {
        0xD002FD88, 0xF9417908, 0xF9400108, 0xF81C83A8,
        0x4F05E540, 0x3D8002C0, 0x9102C3E8, 0x97FFC78C,
    };
    static const uint32_t kRoot[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0xF0028288, 0xF9443100, 0xF9400008,
    };
    static const uint32_t kContact[] = {
        0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
        0xAA0003F4, 0xAA0803F3, 0x90033B88, 0x9111E108,
    };
    static const uint32_t kRelease[] = {0xF00116B0, 0xF943C210, 0xD61F0200};
    return MatchesWords(slide, 0x2622824, kShowName, 8) &&
           MatchesWords(slide, 0x3D302D8, kRoot, 8) &&
           MatchesWords(slide, 0x20EE0AC, kContact, 8) &&
           MatchesWords(slide, 0x6805688, kRelease, 3);
}

// 270691（4.2.1.99）：展示名 0x262747c，根对象 0x3d35958，联系人 0x20f226c。
// 根指针在 0x8d8f8c0。0x85e02f0 是 __stack_chk_guard 的 GOT，不是 TLS。
// 联系人函数内部走 __thread_vars 0x8d5c130（__tlv_bootstrap）取线程上下文，
// 消息线程没有该上下文时弱引用为空，直接调用会空指针崩溃，必须先检查。
// __release_weak 在 0x680b688。
bool Matches270691(uintptr_t slide) {
    static const uint32_t kShowName[] = {
        0xB002FDC8, 0xF9417908, 0xF9400108, 0xF81C83A8,
        0x4F05E540, 0x3D8002C0, 0x9102C3E8, 0x97FFC78C,
    };
    static const uint32_t kRoot[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0xD00282C8, 0xF9446100, 0xF9400008,
    };
    static const uint32_t kContact[] = {
        0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
        0xAA0003F4, 0xAA0803F3, 0x90033BC8, 0x91202108,
    };
    static const uint32_t kRelease[] = {0xB00116F0, 0xF943C210, 0xD61F0200};
    return MatchesWords(slide, 0x26274A4, kShowName, 8) &&
           MatchesWords(slide, 0x3D35958, kRoot, 8) &&
           MatchesWords(slide, 0x20F226C, kContact, 8) &&
           MatchesWords(slide, 0x680B688, kRelease, 3);
}

// 270692（4.2.1.100）：展示名 0x26277fc，根对象 0x3d35cd8，联系人 0x20f25ec。
// 根指针在 0x8d8b8c0，TLS 槽在 0x8d58130（__thread_vars，__tlv_bootstrap），
// __release_weak 在 0x680ad80。联系人函数内部同样直接解引用线程上下文，需先检查。
bool Matches270692(uintptr_t slide) {
    static const uint32_t kShowName[] = {
        0xB002FDA8, 0xF9417908, 0xF9400108, 0xF81C83A8,
        0x4F05E540, 0x3D8002C0, 0x9102C3E8, 0x97FFC78C,
    };
    static const uint32_t kRoot[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0xD00282A8, 0xF9446100, 0xF9400008,
    };
    static const uint32_t kContact[] = {
        0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
        0xAA0003F4, 0xAA0803F3, 0x90033BA8, 0x91202108,
    };
    static const uint32_t kRelease[] = {0xD00116D0, 0xF943C210, 0xD61F0200};
    return MatchesWords(slide, 0x2627824, kShowName, 8) &&
           MatchesWords(slide, 0x3D35CD8, kRoot, 8) &&
           MatchesWords(slide, 0x20F25EC, kContact, 8) &&
           MatchesWords(slide, 0x680AD80, kRelease, 3);
}

// 270860（4.2.2.12）：展示名 0x2b2797c，根对象 0x437cc18，联系人 0x25542bc。
// 根指针在 0x96a0880，TLS 槽在 0x966ac68（__thread_vars，__tlv_bootstrap），
// __release_weak 在 0x6eceec4。联系人函数内部同样通过 TLS 弱引用直接解引用线程上下文，需先检查。
bool Matches270860(uintptr_t slide) {
    static const uint32_t kShowName[] = {
        0xB0031B28, 0xF941CD08, 0xF9400108, 0xF81C83A8,
        0x4F05E540, 0x3D8002C0, 0x9102C3E8, 0x97FFC78C,
    };
    static const uint32_t kRoot[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0x90029928, 0xF9444100, 0xF9400008,
    };
    static const uint32_t kContact[] = {
        0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
        0xAA0003F4, 0xAA0803F3, 0xF0036028, 0x912DA108,
    };
    static const uint32_t kRelease[] = {0xD00128D0, 0xF943C210, 0xD61F0200};
    return MatchesWords(slide, 0x2B279A4, kShowName, 8) &&
           MatchesWords(slide, 0x437CC18, kRoot, 8) &&
           MatchesWords(slide, 0x25542BC, kContact, 8) &&
           MatchesWords(slide, 0x6ECEEC4, kRelease, 3);
}

// 270861（4.2.2.13）：展示名 0x2b2a9fc，根对象 0x4380718，联系人 0x255733c。
// 根指针在 0x9688720，TLS 槽在 0x9652b00（__thread_vars，__tlv_bootstrap），
// __release_weak 在 0x6ebed44。
bool Matches270861(uintptr_t slide) {
    static const uint32_t kShowName[] = {
        0xD0031A48, 0xF941CD08, 0xF9400108, 0xF81C83A8,
        0x4F05E540, 0x3D8002C0, 0x9102C3E8, 0x97FFC78C,
    };
    static const uint32_t kRoot[] = {
        0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
        0xAA0803F3, 0x90029848, 0xF9439100, 0xF9400008,
    };
    static const uint32_t kContact[] = {
        0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
        0xAA0003F4, 0xAA0803F3, 0x90035F68, 0x912AE108,
    };
    static const uint32_t kRelease[] = {0xD0012890, 0xF943C210, 0xD61F0200};
    return MatchesWords(slide, 0x2B2AA24, kShowName, 8) &&
           MatchesWords(slide, 0x4380718, kRoot, 8) &&
           MatchesWords(slide, 0x255733C, kContact, 8) &&
           MatchesWords(slide, 0x6EBED44, kRelease, 3);
}

const GroupNameSites *SitesFor(uintptr_t slide) {
    static const GroupNameSites k270390 = {
        0x28689C4, 0x4033790, 0x2150570, 0x6ABD2B4, 0x9D596E8, 0x9B42630,
    };
    static const GroupNameSites k270604 = {
        0x2564EBC, 0x3C313E8, 0x203726C, 0x653B148, 0x8A1D330, 0x89EADB8,
    };
    static const GroupNameSites k270627 = {
        0x255BFFC, 0x3C275E8, 0x202E3AC, 0x6533148, 0x8A11280, 0x89DED68,
    };
    static const GroupNameSites k270690 = {
        0x26227FC, 0x3D302D8, 0x20EE0AC, 0x6805688, 0x8D83860, 0x8D500F0,
    };
    // tlsSlot 0x8d5c130 是 __thread_vars，运行时首格是 __tlv_bootstrap。
    static const GroupNameSites k270691 = {
        0x262747C, 0x3D35958, 0x20F226C, 0x680B688, 0x8D8F8C0, 0x8D5C130,
    };
    static const GroupNameSites k270692 = {
        0x26277FC, 0x3D35CD8, 0x20F25EC, 0x680AD80, 0x8D8B8C0, 0x8D58130,
    };
    static const GroupNameSites k270860 = {
        0x2B2797C, 0x437CC18, 0x25542BC, 0x6ECEEC4, 0x96A0880, 0x966AC68,
    };
    static const GroupNameSites k270861 = {
        0x2B2A9FC, 0x4380718, 0x255733C, 0x6EBED44, 0x9688720, 0x9652B00,
    };
    if (Matches270390(slide)) return &k270390;
    if (Matches270604(slide)) return &k270604;
    if (Matches270627(slide)) return &k270627;
    if (Matches270690(slide)) return &k270690;
    if (Matches270691(slide)) return &k270691;
    if (Matches270692(slide)) return &k270692;
    if (Matches270860(slide)) return &k270860;
    if (Matches270861(slide)) return &k270861;
    return nullptr;
}

bool ResolveSites(uintptr_t *outSlide, const GroupNameSites **outSites) {
    static std::atomic<int> state{0};
    static uintptr_t cachedSlide = 0;
    static const GroupNameSites *cachedSites = nullptr;
    if (state.load(std::memory_order_acquire) == 2) {
        *outSlide = cachedSlide;
        *outSites = cachedSites;
        return cachedSites != nullptr;
    }
    uintptr_t slide = 0;
    if (!WeChatSlide(&slide)) return false;
    const GroupNameSites *sites = SitesFor(slide);
    int expected = 0;
    if (state.compare_exchange_strong(expected, 1, std::memory_order_acq_rel)) {
        cachedSlide = slide;
        cachedSites = sites;
        state.store(2, std::memory_order_release);
    }
    *outSlide = slide;
    *outSites = sites;
    return sites != nullptr;
}

#endif  // defined(__arm64__)

NSString *GroupLabelLive(NSString *sessionID) {
#if !defined(__arm64__)
    (void)sessionID;
    return nil;
#else
    uintptr_t slide = 0;
    const GroupNameSites *sites = nullptr;
    if (!ResolveSites(&slide, &sites)) return nil;
    if (*reinterpret_cast<void **>(slide + sites->rootGlobal) == nullptr) return nil;

    uintptr_t tlsGetter = *reinterpret_cast<uintptr_t *>(slide + sites->tlsSlot);
    if (tlsGetter < 0x1000 || (tlsGetter >> 48) != 0) return nil;
    auto getTls = reinterpret_cast<void **(*)(void *)>(tlsGetter);
    void **tls = getTls(reinterpret_cast<void *>(slide + sites->tlsSlot));
    if (!tls || !*tls) return nil;
    if (sites->tlsSlot == 0x89DED68 || sites->tlsSlot == 0x8D5C130 ||
        sites->tlsSlot == 0x8D58130 || sites->tlsSlot == 0x966AC68 ||
        sites->tlsSlot == 0x9652B00) {
        // 270627 / 270691 / 270692 / 270860 / 270861：TLS 里是 {对象指针, 引用计数指针}，
        // 登录同步或退出阶段可能为空或弱引用已过期。
        // getContact 内部直接解引用或抛 bad_weak_ptr，这里先确认两项非空且强引用未归零。
        void **block = reinterpret_cast<void **>(*tls);
        if (!block[0] || !block[1]) return nil;
        auto *ref = reinterpret_cast<std::atomic<long> *>(block[1]) + 1;
        if (ref->load(std::memory_order_acquire) < 0) return nil;
    }

    auto getRoot = reinterpret_cast<SharedPtr (*)()>(slide + sites->getRoot);
    SharedPtr root = getRoot();
    if (!root.ptr) {
        Release(root, slide, sites->releaseControl);
        return nil;
    }
    SharedPtr table = *reinterpret_cast<SharedPtr *>(
        reinterpret_cast<char *>(root.ptr) + 0x28);
    Retain(table);
    Release(root, slide, sites->releaseControl);
    if (!table.ptr) {
        Release(table, slide, sites->releaseControl);
        return nil;
    }

    auto getContact = reinterpret_cast<SharedPtr (*)(void *)>(slide + sites->getContact);
    SharedPtr contact = getContact(table.ptr);
    Release(table, slide, sites->releaseControl);
    if (!contact.ptr) {
        Release(contact, slide, sites->releaseControl);
        return nil;
    }

    std::string session(sessionID.UTF8String ?: "");
    auto showName = reinterpret_cast<std::string (*)(void *, const std::string &, bool)>(
        slide + sites->showName);
    std::string label = showName(contact.ptr, session, false);
    Release(contact, slide, sites->releaseControl);
    if (label.empty()) return nil;
    return [[NSString alloc] initWithBytes:label.data()
                                    length:label.size()
                                  encoding:NSUTF8StringEncoding];
#endif
}

}  // namespace

NSString *WCRContactShowNameLive(NSString *userName) {
    NSString *trimmed = ValidatedUserName(userName);
    if (!trimmed) return nil;
    try {
        uintptr_t slide = 0;
        const ContactCacheSites *sites = nullptr;
        if (!ResolveContactCacheSites(&slide, &sites)) return nil;

        const void *rootSlot = reinterpret_cast<const void *>(slide + sites->rootGlobal);
        if (!IsAddressRangeReadable(rootSlot, sizeof(void *))) return nil;
        void *rootRaw = nullptr;
        memcpy(&rootRaw, rootSlot, sizeof(rootRaw));
        if (!rootRaw) return nil;

        auto getRoot = reinterpret_cast<WCRSharedPtr (*)()>(slide + sites->getRoot);
        WCRSharedPtr root = getRoot();
        SharedPtrReleaseGuard rootGuard{root, slide, sites->releaseControl};
        if (!root.ptr || !IsAddressRangeReadable(root.ptr, sizeof(void *))) return nil;

        void *vtable = nullptr;
        memcpy(&vtable, root.ptr, sizeof(vtable));
        if (!vtable ||
            !IsAddressRangeReadable(static_cast<const char *>(vtable) + 0x38, sizeof(void *))) {
            return nil;
        }
        void *getCacheMgrAddr = nullptr;
        memcpy(&getCacheMgrAddr, static_cast<const char *>(vtable) + 0x38, sizeof(getCacheMgrAddr));
        if (!getCacheMgrAddr) return nil;

        auto getCacheMgr = reinterpret_cast<WCRSharedPtr (*)(void *)>(getCacheMgrAddr);
        WCRSharedPtr cacheMgr = getCacheMgr(root.ptr);
        SharedPtrReleaseGuard cacheMgrGuard{cacheMgr, slide, sites->releaseControl};
        if (!cacheMgr.ptr) return nil;

        void *keyPtr = reinterpret_cast<void *>(slide + sites->contactCacheKey);
        auto getCache = reinterpret_cast<WCRSharedPtr (*)(void *, void **)>(slide + sites->getCache);
        WCRSharedPtr cache = getCache(cacheMgr.ptr, &keyPtr);
        SharedPtrReleaseGuard cacheGuard{cache, slide, sites->releaseControl};
        if (!cache.ptr) return nil;

        const char *utf8 = trimmed.UTF8String;
        if (!utf8 || utf8[0] == '\0') return nil;
        std::string key(utf8);

        auto contactCacheGet = reinterpret_cast<WCRSharedPtr (*)(void *, const std::string &)>(
            slide + sites->contactCacheGet);
        WCRSharedPtr contact = contactCacheGet(cache.ptr, key);
        SharedPtrReleaseGuard contactGuard{contact, slide, sites->releaseControl};
        if (!contact.ptr || !IsAddressRangeReadable(contact.ptr, 0x3E0)) return nil;

        const auto *c = static_cast<const uint8_t *>(contact.ptr);
        uint32_t flags = 0;
        memcpy(&flags, c + 0x50, sizeof(flags));
        if ((flags & 1u) != 0) return nil;

        if (NSString *remark = ReadContactField(c, 0x60, trimmed)) return remark;
        if (NSString *nickName = ReadContactField(c, 0xA8, trimmed)) return nickName;

        uint32_t contactFlags = 0;
        memcpy(&contactFlags, c + 0x54, sizeof(contactFlags));
        if ((contactFlags & 1u) != 0) {
            if (NSString *alias = ReadContactField(c, 0x20, trimmed)) return alias;
        }
        return nil;
    } catch (...) {
        return nil;
    }
}

void WCRGroupNameLearn(NSString *sessionID) {
    if (!IsGroupID(sessionID)) return;
    NSString *known = WCRContactNameDisplay(sessionID);
    if (known.length > 0 && ![known isEqualToString:sessionID]) return;
    NSString *label = WCRContactShowNameLive(sessionID);
    if (label.length == 0) label = GroupLabelLive(sessionID);
    if (label.length == 0 || [label isEqualToString:sessionID] ||
        [label rangeOfString:@"@"].location != NSNotFound) {
        return;
    }
    if ([label isEqualToString:WCRContactNameDisplay(sessionID)]) return;
    WCRContactNameRemember(sessionID, nil, label, nil, nil);
}

NSString *WCRGroupNameTitle(NSString *sessionID) {
    if (!IsGroupID(sessionID)) return nil;
    NSString *live = WCRContactShowNameLive(sessionID);
    if (live.length > 0 && ![live isEqualToString:sessionID] &&
        [live rangeOfString:@"@"].location == NSNotFound) {
        NSString *known = WCRContactNameDisplay(sessionID);
        if (known.length == 0 || [known isEqualToString:sessionID]) {
            WCRContactNameRemember(sessionID, nil, live, nil, nil);
        }
        return live;
    }
    WCRGroupNameLearn(sessionID);
    NSString *label = WCRContactNameDisplay(sessionID);
    if (label.length == 0 || [label isEqualToString:sessionID]) return nil;
    if ([label rangeOfString:@"@"].location != NSNotFound) return nil;
    return label;
}
