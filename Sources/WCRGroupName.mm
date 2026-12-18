#import "WCRGroupName.h"

#import "WCRContactName.h"

#include <atomic>
#include <cstdint>
#include <cstring>
#include <mach-o/dyld.h>
#include <string>

namespace {

struct SharedPtr {
    void *ptr = nullptr;
    void *control = nullptr;
    ~SharedPtr() {}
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

bool IsGroupID(NSString *value) {
    if (![value isKindOfClass:[NSString class]]) return false;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0 || trimmed.length > 128) return false;
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location
        != NSNotFound) return false;
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location
        != NSNotFound) return false;
    if ([trimmed hasSuffix:@"@im.chatroom"]) return trimmed.length > 12;
    if ([trimmed hasSuffix:@"@chatroom"]) return trimmed.length > 9;
    if ([trimmed hasSuffix:@"@openim"]) return trimmed.length > 7;
    return false;
}

bool Matches(uintptr_t slide, uintptr_t offset, const uint64_t *words, size_t count) {
    uintptr_t address = slide + offset;
    if (address < 0x1000) return false;
    return memcmp(reinterpret_cast<const void *>(address), words, count * sizeof(uint64_t)) == 0;
}

bool Matches32(uintptr_t slide, uintptr_t offset, uint32_t value) {
    uintptr_t address = slide + offset;
    if (address < 0x1000) return false;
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
    void *control = value.control;
    value.ptr = nullptr;
    value.control = nullptr;
    if (!slide || !control) return;
    auto *ref = reinterpret_cast<std::atomic<long> *>(control) + 1;
    if (ref->fetch_sub(1, std::memory_order_acq_rel) != 0) return;
    void *vtable = *reinterpret_cast<void **>(control);
    if (!vtable) return;
    auto destroy = *reinterpret_cast<void (**)(void *)>(
        reinterpret_cast<char *>(vtable) + 16);
    if (destroy) destroy(control);
    reinterpret_cast<void (*)(void *)>(slide + releaseControl)(control);
}

bool MatchesWords(uintptr_t slide, uintptr_t offset, const uint32_t *words, size_t count) {
    uintptr_t address = slide + offset;
    if (address < 0x1000) return false;
    return memcmp(reinterpret_cast<const void *>(address), words, count * sizeof(uint32_t)) == 0;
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
    if (Matches270390(slide)) return &k270390;
    if (Matches270604(slide)) return &k270604;
    if (Matches270627(slide)) return &k270627;
    if (Matches270690(slide)) return &k270690;
    if (Matches270691(slide)) return &k270691;
    if (Matches270692(slide)) return &k270692;
    return nullptr;
}

NSString *GroupLabelLive(NSString *sessionID) {
    uintptr_t slide = 0;
    if (!WeChatSlide(&slide)) return nil;
    const GroupNameSites *sites = SitesFor(slide);
    if (!sites) return nil;
    if (*reinterpret_cast<void **>(slide + sites->rootGlobal) == nullptr) return nil;

    uintptr_t tlsGetter = *reinterpret_cast<uintptr_t *>(slide + sites->tlsSlot);
    if (tlsGetter < 0x1000 || (tlsGetter >> 48) != 0) return nil;
    auto getTls = reinterpret_cast<void **(*)(void *)>(tlsGetter);
    void **tls = getTls(reinterpret_cast<void *>(slide + sites->tlsSlot));
    if (!tls || !*tls) return nil;
    if (sites->tlsSlot == 0x89DED68 || sites->tlsSlot == 0x8D5C130 || sites->tlsSlot == 0x8D58130) {
        // 270691 / 270692：TLS 里是 {对象指针, 引用计数指针}，登录同步阶段可能还没填上。
        // getContact 内部直接解引用，这里先确认两项都不为空再调用。
        void **block = reinterpret_cast<void **>(*tls);
        if (!block[0] || !block[1]) return nil;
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
}

}  // namespace

void WCRGroupNameLearn(NSString *sessionID) {
    if (!IsGroupID(sessionID)) return;
    NSString *known = WCRContactNameDisplay(sessionID);
    if (known.length > 0 && ![known isEqualToString:sessionID]) return;
    NSString *label = GroupLabelLive(sessionID);
    if (label.length == 0 || [label isEqualToString:sessionID] ||
        [label rangeOfString:@"@"].location != NSNotFound) {
        return;
    }
    if ([label isEqualToString:WCRContactNameDisplay(sessionID)]) return;
    WCRContactNameRemember(sessionID, nil, label, nil, nil);
}

NSString *WCRGroupNameTitle(NSString *sessionID) {
    if (!IsGroupID(sessionID)) return nil;
    WCRGroupNameLearn(sessionID);
    NSString *label = WCRContactNameDisplay(sessionID);
    if (label.length == 0 || [label isEqualToString:sessionID]) return nil;
    if ([label rangeOfString:@"@"].location != NSNotFound) return nil;
    return label;
}
