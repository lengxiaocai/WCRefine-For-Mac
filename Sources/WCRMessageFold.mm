#import "WCRMessageFold.h"

#import "WCRCodePatch.h"
#import "WCRX86Hook.h"

#import <atomic>
#import <cstring>
#import <mach-o/dyld.h>

namespace {

#if defined(__arm64__)
// 老构建 0x59b350 的 b.ge：字数达到 8 时跳去截成前 7 个字并接上「…更多」。
// 改成 nop 后落到旁边的 mov x21, #-1，按全文排版。
// 270604 改成 csetm x21,lt + b.lt：还要先把 csetm 改成 mov x21, #-1，
// 再把 b.lt 改成跳同一目标的无条件跳转。
constexpr uint32_t kFoldBranch = 0x54000B2Au;
constexpr uint32_t kFoldBranchNop = 0xD503201Fu;
constexpr uint32_t kFoldCsetm = 0xDA9FA3F5u;
constexpr uint32_t kFoldMovMinusOne = 0x92800000u;
constexpr size_t kPatchIndex = 1;
constexpr size_t kWindowCount = 6;
constexpr size_t kMaxSavedWords = 2;
#endif

std::atomic_bool gInstalled(false);

#if defined(__arm64__)
struct SavedWord {
    uint8_t *address;
    uint32_t original;
};

SavedWord gSaved[kMaxSavedWords];
size_t gSavedCount = 0;
#endif
#if defined(__x86_64__)
WCRX86SavedPatch gSavedX86[4] = {};
size_t gSavedX86Count = 0;
#endif

NSError *WCRMessageFoldError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.MessageFold"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"消息折叠错误"}];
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
NSString *WCRHexBytes(const uint8_t *bytes, size_t length) {
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < length; ++i) [text appendFormat:@"%02x", bytes[i]];
    return text;
}
#endif

}  // namespace

BOOL WCRMessageFoldSupportsProfile(const WCRPatchProfile *profile) {
#if defined(__x86_64__)
    if (!profile || !profile->x86Patches) return NO;
    for (uint32_t index = 0; index < profile->x86PatchCount; ++index) {
        if (profile->x86Patches[index].feature == WCRX86PatchFeatureMessageFold) {
            return YES;
        }
    }
    return NO;
#else
    return profile && profile->messageFoldGateAddress != 0;
#endif
}

BOOL WCRMessageFoldInstall(const WCRPatchProfile *profile, NSError **error) {
    if (gInstalled.load()) return YES;
    if (!WCRMessageFoldSupportsProfile(profile)) {
        if (error) *error = WCRMessageFoldError(@"当前微信构建尚未登记禁用消息折叠");
        return NO;
    }

    uintptr_t slide = 0;
    if (!WCRFindWeChatSlide(&slide)) {
        if (error) *error = WCRMessageFoldError(@"wechat.dylib 尚未加载");
        return NO;
    }

#if defined(__x86_64__)
    if (!WCRX86ApplyFeaturePatches(slide, profile, WCRX86PatchFeatureMessageFold,
                                   gSavedX86, 4, &gSavedX86Count, error)) {
        return NO;
    }
    gInstalled.store(true);
    return YES;
#else
    uint8_t *entry = reinterpret_cast<uint8_t *>(slide + profile->messageFoldGateAddress);
    const size_t length = kWindowCount * sizeof(uint32_t);
    const uint32_t *window = profile->messageFoldGateWindow;
    if (memcmp(entry, window, length) != 0 ||
        (window[kPatchIndex] != kFoldBranch && window[kPatchIndex] != kFoldCsetm)) {
        if (error) {
            *error = WCRMessageFoldError([NSString stringWithFormat:
                @"消息折叠入口字节不匹配（当前 %@）", WCRHexBytes(entry, length)]);
        }
        return NO;
    }

    if (window[kPatchIndex] == kFoldBranch) {
        uint8_t *site = entry + kPatchIndex * sizeof(uint32_t);
        uint32_t replacement = kFoldBranchNop;
        NSError *patchError = nil;
        if (!WCRPatchCodeBytes(site, &replacement, sizeof(replacement), &patchError)) {
            if (error) *error = patchError;
            return NO;
        }
        gSaved[0] = {site, kFoldBranch};
        gSavedCount = 1;
    } else {
        const uint32_t branch = window[2];
        if ((branch & 0xFF000010u) != 0x54000000u) {
            if (error) *error = WCRMessageFoldError(@"消息折叠条件跳转格式不认识，拒绝安装");
            return NO;
        }
        // b.cond 的 imm19 是有符号相对字数，符号扩展到 b 的 imm26 后保持同一跳转目标。
        int32_t imm19 = static_cast<int32_t>((branch >> 5) & 0x7FFFFu);
        if (imm19 & 0x40000) imm19 |= ~0x7FFFF;
        uint32_t unconditional = 0x14000000u | (static_cast<uint32_t>(imm19) & 0x3FFFFFFu);
        uint32_t movMinusOne = kFoldMovMinusOne | (window[kPatchIndex] & 31u);

        uint8_t *site = entry + kPatchIndex * sizeof(uint32_t);
        uint8_t *branchSite = entry + 2 * sizeof(uint32_t);
        NSError *patchError = nil;
        if (!WCRPatchCodeBytes(site, &movMinusOne, sizeof(movMinusOne), &patchError)) {
            if (error) *error = patchError;
            return NO;
        }
        if (!WCRPatchCodeBytes(branchSite, &unconditional, sizeof(unconditional), &patchError)) {
            uint32_t original = window[kPatchIndex];
            WCRPatchCodeBytes(site, &original, sizeof(original), nullptr);
            if (error) *error = patchError;
            return NO;
        }
        gSaved[0] = {site, window[kPatchIndex]};
        gSaved[1] = {branchSite, branch};
        gSavedCount = 2;
    }
    gInstalled.store(true);
    return YES;
#endif
}

BOOL WCRMessageFoldUninstall(NSError **error) {
#if defined(__x86_64__)
    gInstalled.store(false);
    if (!WCRX86RestorePatches(gSavedX86, gSavedX86Count, error)) return NO;
    gSavedX86Count = 0;
    return YES;
#else
    if (!gInstalled.load()) return YES;
    for (size_t index = gSavedCount; index > 0; --index) {
        SavedWord &saved = gSaved[index - 1];
        NSError *patchError = nil;
        if (!WCRPatchCodeBytes(saved.address, &saved.original,
                               sizeof(saved.original), &patchError)) {
            if (error) *error = patchError;
            return NO;
        }
    }
    gSavedCount = 0;
    gInstalled.store(false);
    return YES;
#endif
}

BOOL WCRMessageFoldIsInstalled(void) {
    return gInstalled.load();
}
