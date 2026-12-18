#import "WCRForwardLimit.h"

#import "WCRCodePatch.h"
#import "WCRX86Hook.h"

#import <atomic>
#import <cstring>
#import <mach-o/dyld.h>

namespace {

#if defined(__arm64__)
// movz wR, #9 的编码为 0x52800000 | (9 << 5) | R = 0x52800120 | R。
// 改成 movz wR, #0（0x52800000 | R）后，SessionPickerConfig.maxSelectCount 变为 0。
// 微信 SessionPicker 内部在读取 maxSelectCount 时若为 0 直接 cbz 跳过校验，即不设上限。
// 270690 紧跟 csinc w9, w9, wzr, eq：多选走 eq 得到 0，单选走 ne 得到 wzr+1 = 1。
constexpr uint32_t kMovLimit9Mask = 0xFFFFFFE0u;
constexpr uint32_t kMovLimit9Base = 0x52800120u;
constexpr uint32_t kMovLimit0Base = 0x52800000u;
constexpr uint32_t kStrSpMask = 0xFFC003FFu;
constexpr uint32_t kStrSpBase = 0xB90003E0u;
constexpr uint32_t kCsincEqBase = 0x1A9F0400u;

static_assert((kMovLimit9Base | 8u) == 0x52800128u, "mov w8, #9 编码错误");
static_assert((kMovLimit9Base | 9u) == 0x52800129u, "mov w9, #9 编码错误");
static_assert((kMovLimit0Base | 8u) == 0x52800008u, "mov w8, #0 编码错误");
static_assert((kMovLimit0Base | 9u) == 0x52800009u, "mov w9, #0 编码错误");
static_assert((kCsincEqBase | (9u << 5) | 9u) == 0x1A9F0529u, "csinc w9, w9, wzr, eq 编码错误");

constexpr size_t kWindowCount = 4;
constexpr int kSiteCount = 2;
#endif

std::atomic_bool gInstalled(false);

#if defined(__arm64__)
struct SavedWord {
    uint8_t *address;
    uint32_t original;
};

SavedWord gSaved[kSiteCount];
#endif
#if defined(__x86_64__)
WCRX86SavedPatch gSavedX86[8] = {};
size_t gSavedX86Count = 0;
#endif

NSError *WCRForwardLimitError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.ForwardLimit"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"转发突破上限错误"}];
}

bool WCRFindWeChatSlide(uintptr_t *slide) {
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "/Contents/Resources/wechat.dylib")) {
            *slide = static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(i));
            return true;
        }
    }
    return false;
}

#if defined(__arm64__)
struct Site {
    uint64_t address;
    const uint32_t *window;
    const char *name;
};

NSString *WCRHexBytes(const uint8_t *bytes, size_t length) {
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < length; ++i) [text appendFormat:@"%02x", bytes[i]];
    return text;
}

bool WCRValidateForwardLimitWindow(const uint32_t *window, uint32_t *replacement) {
    const uint32_t w0 = window[0];
    if ((w0 & kMovLimit9Mask) != kMovLimit9Base) return false;
    const uint32_t reg = w0 & 0x1Fu;
    if (reg == 31u) return false;

    const uint32_t strExpect = kStrSpBase | reg;
    const uint32_t csincExpect = kCsincEqBase | (reg << 5) | reg;
    const bool directStore = (window[1] & kStrSpMask) == strExpect;
    const bool singleSelectCsinc = window[1] == csincExpect &&
                                   (window[2] & kStrSpMask) == strExpect;
    if (!directStore && !singleSelectCsinc) return false;

    *replacement = kMovLimit0Base | reg;
    return true;
}
#endif

}  // namespace

BOOL WCRForwardLimitSupportsProfile(const WCRPatchProfile *profile) {
#if defined(__x86_64__)
    if (!profile || !profile->x86Patches) return NO;
    for (uint32_t index = 0; index < profile->x86PatchCount; ++index) {
        if (profile->x86Patches[index].feature == WCRX86PatchFeatureForwardLimit) {
            return YES;
        }
    }
    return NO;
#else
    return profile &&
           profile->forwardLimitPrimaryAddress != 0 &&
           profile->forwardLimitSecondaryAddress != 0;
#endif
}

BOOL WCRForwardLimitInstall(const WCRPatchProfile *profile, NSError **error) {
    if (gInstalled.load()) return YES;
    if (!WCRForwardLimitSupportsProfile(profile)) {
        if (error) *error = WCRForwardLimitError(@"当前微信构建尚未登记转发突破上限");
        return NO;
    }

    uintptr_t slide = 0;
    if (!WCRFindWeChatSlide(&slide)) {
        if (error) *error = WCRForwardLimitError(@"wechat.dylib 尚未加载");
        return NO;
    }

#if defined(__x86_64__)
    if (!WCRX86ApplyFeaturePatches(slide, profile, WCRX86PatchFeatureForwardLimit,
                                   gSavedX86, 8, &gSavedX86Count, error)) {
        return NO;
    }
    gInstalled.store(true);
    return YES;
#else
    const Site sites[kSiteCount] = {
        {profile->forwardLimitPrimaryAddress, profile->forwardLimitPrimaryWindow, "转发弹窗主入口"},
        {profile->forwardLimitSecondaryAddress, profile->forwardLimitSecondaryWindow, "转发弹窗子选择页"},
    };

    uint8_t *entries[kSiteCount] = {};
    uint32_t replacements[kSiteCount] = {};
    uint32_t originals[kSiteCount] = {};
    const size_t length = kWindowCount * sizeof(uint32_t);
    for (int i = 0; i < kSiteCount; ++i) {
        const Site &site = sites[i];
        uint8_t *entry = reinterpret_cast<uint8_t *>(slide + site.address);
        uint32_t replacement = 0;
        if (memcmp(entry, site.window, length) != 0 ||
            !WCRValidateForwardLimitWindow(site.window, &replacement)) {
            if (error) {
                *error = WCRForwardLimitError([NSString stringWithFormat:
                    @"%s入口字节不匹配（当前 %@）",
                    site.name, WCRHexBytes(entry, length)]);
            }
            return NO;
        }
        entries[i] = entry;
        replacements[i] = replacement;
        originals[i] = site.window[0];
    }

    SavedWord applied[kSiteCount];
    int appliedCount = 0;
    for (int i = 0; i < kSiteCount; ++i) {
        NSError *patchError = nil;
        if (!WCRPatchCodeBytes(entries[i], &replacements[i], sizeof(uint32_t), &patchError)) {
            for (int j = appliedCount - 1; j >= 0; --j) {
                WCRPatchCodeBytes(applied[j].address, &applied[j].original, sizeof(uint32_t), nullptr);
            }
            if (error) *error = patchError;
            return NO;
        }
        applied[appliedCount++] = {entries[i], originals[i]};
    }

    for (int i = 0; i < kSiteCount; ++i) gSaved[i] = applied[i];
    gInstalled.store(true);
    return YES;
#endif
}

BOOL WCRForwardLimitUninstall(NSError **error) {
#if defined(__x86_64__)
    gInstalled.store(false);
    if (!WCRX86RestorePatches(gSavedX86, gSavedX86Count, error)) return NO;
    gSavedX86Count = 0;
    return YES;
#else
    if (!gInstalled.load()) return YES;
    for (int i = kSiteCount - 1; i >= 0; --i) {
        const SavedWord &site = gSaved[i];
        NSError *patchError = nil;
        if (!WCRPatchCodeBytes(site.address, &site.original, sizeof(site.original), &patchError)) {
            if (error) *error = patchError;
            return NO;
        }
    }
    gInstalled.store(false);
    return YES;
#endif
}

BOOL WCRForwardLimitIsInstalled(void) {
    return gInstalled.load();
}
