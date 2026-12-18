#import "WCRAutoMerge.h"

#import "WCRCodePatch.h"
#import "WCRX86Hook.h"

#import <atomic>
#import <cstring>
#import <mach-o/dyld.h>

namespace {

#if defined(__arm64__)
// cmp wR, #imm 是 subs wzr, wR, #imm，shift=0。Rn 在 bit[9:5]。
// cmp wR, #2 = 0x7100081F | (R << 5)，改成 cmp wR, #1 = 0x7100041F | (R << 5)。
// cset w1, gt 之后，count >= 2 时条件为真（原来要 count >= 3）。
constexpr uint32_t kCmpRegMask = 0xFFFFFC1Fu;
constexpr uint32_t kCmpImm2Base = 0x7100081Fu;
constexpr uint32_t kCmpImm1Base = 0x7100041Fu;
constexpr uint32_t kCsetW1Gt = 0x1A9FD7E1u;

// movz wR, #0 = 0x52800000 | R，改成 movz wR, #1 = 0x52800020 | R。
// 紧跟 and w1, wR, #1，把未写入 m_sessionMergeMap 的会话默认勾上。
constexpr uint32_t kMovzRegMask = 0xFFFFFFE0u;
constexpr uint32_t kMovz0Base = 0x52800000u;
constexpr uint32_t kMovz1Base = 0x52800020u;
constexpr uint32_t kAndW1Imm1Base = 0x12000001u;

// csel w8, wzr, w0, le：w0 是 IsMergePhotoChecked()。cmp 改成 #1 后，
// count >= 2 且已勾选才进入合并分组发送。
constexpr uint32_t kCselW8WzrW0Le = 0x1A80D3E8u;

static_assert((kCmpImm2Base | (21u << 5)) == 0x71000ABFu, "cmp w21, #2 编码错误");
static_assert((kCmpImm1Base | (21u << 5)) == 0x710006BFu, "cmp w21, #1 编码错误");
static_assert((kCmpImm2Base | (20u << 5)) == 0x71000A9Fu, "cmp w20, #2 编码错误");
static_assert((kCmpImm1Base | (20u << 5)) == 0x7100069Fu, "cmp w20, #1 编码错误");
static_assert((kMovz0Base | 8u) == 0x52800008u, "movz w8, #0 编码错误");
static_assert((kMovz1Base | 8u) == 0x52800028u, "movz w8, #1 编码错误");
static_assert((kAndW1Imm1Base | (8u << 5)) == 0x12000101u, "and w1, w8, #1 编码错误");

constexpr size_t kWindowCount = 4;
constexpr int kSiteCount = 3;
#endif

std::atomic_bool gInstalled(false);

#if defined(__arm64__)
enum class SiteKind {
    Visibility,
    DefaultChecked,
    SendGate,
};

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

NSError *WCRAutoMergeError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.AutoMerge"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"自动勾选合并错误"}];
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
    SiteKind kind;
};

NSString *WCRHexBytes(const uint8_t *bytes, size_t length) {
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < length; ++i) [text appendFormat:@"%02x", bytes[i]];
    return text;
}

bool WCRValidateAutoMergeWindow(SiteKind kind, const uint32_t *window, uint32_t *replacement) {
    const uint32_t w0 = window[0];
    const uint32_t w1 = window[1];
    switch (kind) {
    case SiteKind::DefaultChecked: {
        if ((w0 & kMovzRegMask) != kMovz0Base) return false;
        const uint32_t reg = w0 & 0x1Fu;
        if (reg == 31u) return false;
        if (w1 != (kAndW1Imm1Base | (reg << 5))) return false;
        *replacement = kMovz1Base | reg;
        return true;
    }
    case SiteKind::Visibility:
    case SiteKind::SendGate: {
        if ((w0 & kCmpRegMask) != kCmpImm2Base) return false;
        const uint32_t reg = (w0 >> 5) & 0x1Fu;
        if (reg == 31u) return false;
        // 显示看 cset w1, gt；发送看 csel w8, wzr, w0, le。寄存器必须对上，不能只认 cmp。
        const uint32_t expectNext = kind == SiteKind::Visibility ? kCsetW1Gt : kCselW8WzrW0Le;
        if (w1 != expectNext) return false;
        *replacement = kCmpImm1Base | (reg << 5);
        return true;
    }
    }
    return false;
}
#endif

}  // namespace

BOOL WCRAutoMergeSupportsProfile(const WCRPatchProfile *profile) {
#if defined(__x86_64__)
    if (!profile || !profile->x86Patches) return NO;
    for (uint32_t index = 0; index < profile->x86PatchCount; ++index) {
        if (profile->x86Patches[index].feature == WCRX86PatchFeatureAutoMerge) {
            return YES;
        }
    }
    return NO;
#else
    return profile &&
           profile->autoMergeVisibilityAddress != 0 &&
           profile->autoMergeDefaultCheckedAddress != 0 &&
           profile->autoMergeSendGateAddress != 0;
#endif
}

BOOL WCRAutoMergeInstall(const WCRPatchProfile *profile, NSError **error) {
    if (gInstalled.load()) return YES;
    if (!WCRAutoMergeSupportsProfile(profile)) {
        if (error) *error = WCRAutoMergeError(@"当前微信构建尚未登记自动勾选合并");
        return NO;
    }

    uintptr_t slide = 0;
    if (!WCRFindWeChatSlide(&slide)) {
        if (error) *error = WCRAutoMergeError(@"wechat.dylib 尚未加载");
        return NO;
    }

#if defined(__x86_64__)
    if (!WCRX86ApplyFeaturePatches(slide, profile, WCRX86PatchFeatureAutoMerge,
                                   gSavedX86, 8, &gSavedX86Count, error)) {
        return NO;
    }
    gInstalled.store(true);
    return YES;
#else
    const Site sites[kSiteCount] = {
        {profile->autoMergeVisibilityAddress, profile->autoMergeVisibilityWindow,
         "合并照片显示阈值", SiteKind::Visibility},
        {profile->autoMergeDefaultCheckedAddress, profile->autoMergeDefaultCheckedWindow,
         "合并照片默认勾选", SiteKind::DefaultChecked},
        {profile->autoMergeSendGateAddress, profile->autoMergeSendGateWindow,
         "合并照片发送校验", SiteKind::SendGate},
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
            !WCRValidateAutoMergeWindow(site.kind, site.window, &replacement)) {
            if (error) {
                *error = WCRAutoMergeError([NSString stringWithFormat:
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

BOOL WCRAutoMergeUninstall(NSError **error) {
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

BOOL WCRAutoMergeIsInstalled(void) {
    return gInstalled.load();
}
