#import <Foundation/Foundation.h>
#import "WCRPatchProfiles.h"
#include <atomic>

NS_ASSUME_NONNULL_BEGIN

/// State for a small x86_64 inline hook.
///
/// The first `length` bytes at `entry` must be whole instructions with no
/// RIP-relative operands. They are copied into a trampoline that jumps back to
/// `entry + length`, and `entry` is patched with a 5-byte relative jump.
struct WCRX86Hook {
    uint8_t *entry;
    uint8_t saved[16];
    size_t length;
    std::atomic<void *> trampoline;
    void *island;
    void *callback;
    BOOL installed;

    template <typename Function>
    Function original() const {
        return reinterpret_cast<Function>(trampoline.load(std::memory_order_acquire));
    }
};

/// Installs a hook at `entry`. `expected` is compared over `expectedLength`
/// bytes before writing. `length` must be between 5 and 16 and must end on an
/// instruction boundary with no RIP-relative instructions in the copied bytes.
BOOL WCRX86HookInstall(WCRX86Hook *hook,
                       void *entry,
                       const uint8_t *expected,
                       size_t expectedLength,
                       size_t length,
                       void *hookFunction,
                       NSError **error);

/// Restores the original entry bytes. The trampoline and island stay mapped
/// for threads that already entered the hook.
BOOL WCRX86HookUninstall(WCRX86Hook *hook, NSError **error);

BOOL WCRX86HookIsInstalled(const WCRX86Hook *hook);

typedef struct {
    uint8_t *address;
    uint8_t original[12];
    uint8_t length;
} WCRX86SavedPatch;

/// Applies all simple byte patches in `profile->x86Patches` matching `feature`.
/// `slide` is the runtime load slide of wechat.dylib. On failure, any patches
/// already written are rolled back.
BOOL WCRX86ApplyFeaturePatches(uintptr_t slide,
                               const WCRPatchProfile *profile,
                               uint32_t feature,
                               WCRX86SavedPatch *saved,
                               size_t capacity,
                               size_t *savedCount,
                               NSError **error);

/// Restores patches previously applied by WCRX86ApplyFeaturePatches.
BOOL WCRX86RestorePatches(WCRX86SavedPatch *saved,
                          size_t savedCount,
                          NSError **error);

NS_ASSUME_NONNULL_END
