#import "WCRX86Hook.h"
#import "WCRCodePatch.h"

#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <mach-o/dyld.h>
#import <libkern/OSCacheControl.h>
#import <sys/mman.h>

#include <cerrno>
#include <cstdint>
#include <cstring>
#include <unistd.h>

namespace {

constexpr size_t kMaxHookBytes = 16;
constexpr size_t kTrampolineJumpBytes = 14;

NSError *WCRHookError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.X86Hook"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"x86_64 Hook 错误"}];
}

void Put32(uint8_t *out, size_t offset, uint32_t value) {
    memcpy(out + offset, &value, sizeof(value));
}

void Put64(uint8_t *out, size_t offset, uint64_t value) {
    memcpy(out + offset, &value, sizeof(value));
}

void PutAbsoluteJump(uint8_t *out, uint64_t target) {
    // ff 25 00 00 00 00    jmp qword ptr [rip + 0]
    // <8-byte target>
    out[0] = 0xff;
    out[1] = 0x25;
    Put32(out, 2, 0);
    Put64(out, 6, target);
}

bool Rel32InRange(uintptr_t fromAfterJump, uintptr_t target) {
    const int64_t delta = static_cast<int64_t>(target) - static_cast<int64_t>(fromAfterJump);
    return delta >= INT32_MIN && delta <= INT32_MAX;
}

void *AllocateNearbyPage(uintptr_t target, size_t page) {
    const uintptr_t window = 0x7f000000ULL;
    const uintptr_t start = target > window ? target - window : 0;
    const uintptr_t limit = target + window;
    mach_vm_address_t addr = start;

    auto tryHint = [&](uintptr_t hint) -> void * {
        if (hint > target + window || hint + page < start) return nullptr;
        void *mapped = mmap(reinterpret_cast<void *>(hint), page,
                            PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (mapped == MAP_FAILED) return nullptr;
        uintptr_t mappedAddress = reinterpret_cast<uintptr_t>(mapped);
        if (Rel32InRange(target + 5, mappedAddress)) return mapped;
        munmap(mapped, page);
        return nullptr;
    };

    while (addr < limit) {
        mach_vm_address_t region = addr;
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

        uintptr_t gapEnd = result == KERN_SUCCESS ? static_cast<uintptr_t>(region) : limit;
        if (gapEnd > limit) gapEnd = limit;
        if (gapEnd > addr && gapEnd - addr >= page) {
            uintptr_t aligned = (addr + page - 1) & ~(static_cast<uintptr_t>(page) - 1);
            uintptr_t last = (gapEnd - page) & ~(static_cast<uintptr_t>(page) - 1);
            if (aligned <= last) {
                uintptr_t desired = target & ~(static_cast<uintptr_t>(page) - 1);
                if (desired < aligned) desired = aligned;
                if (desired > last) desired = last;
                if (void *mapped = tryHint(desired)) return mapped;
            }
        }
        if (result != KERN_SUCCESS) break;
        uintptr_t next = static_cast<uintptr_t>(region + regionSize);
        if (next <= addr) break;
        addr = next;
    }
    return nullptr;
}

}  // namespace

BOOL WCRX86HookInstall(WCRX86Hook *hook,
                       void *entry,
                       const uint8_t *expected,
                       size_t expectedLength,
                       size_t length,
                       void *hookFunction,
                       NSError **error) {
    if (!hook || !entry || !expected || !hookFunction) {
        if (error) *error = WCRHookError(@"Hook 参数不完整");
        return NO;
    }
    if (length < 5 || length > kMaxHookBytes) {
        if (error) *error = WCRHookError(@"Hook 覆盖长度必须在 5 到 16 字节之间");
        return NO;
    }
    if (expectedLength < length) {
        if (error) *error = WCRHookError(@"Hook 期望字节长度不足");
        return NO;
    }
    if (hook->installed) return YES;
    if (memcmp(entry, expected, expectedLength) != 0) {
        if (error) *error = WCRHookError(@"Hook 入口字节不匹配");
        return NO;
    }

    void *previous = hook->trampoline.load(std::memory_order_acquire);
    if (previous && (hook->entry != entry || hook->callback != hookFunction || hook->length != length ||
                     memcmp(hook->saved, expected, length) != 0)) {
        if (error) *error = WCRHookError(@"已保存的 x86_64 入口信息不匹配");
        return NO;
    }
    const size_t pageSize = static_cast<size_t>(getpagesize());
    const size_t trampolineSize = pageSize;
    void *trampoline = previous;
    if (!trampoline) {
        trampoline = mmap(nullptr, trampolineSize, PROT_READ | PROT_WRITE,
                          MAP_PRIVATE | MAP_ANON, -1, 0);
        if (trampoline == MAP_FAILED) {
            if (error) *error = WCRHookError(@"无法分配 x86_64 跳板");
            return NO;
        }
        uint8_t *trampolineBytes = static_cast<uint8_t *>(trampoline);
        memcpy(trampolineBytes, entry, length);
        PutAbsoluteJump(trampolineBytes + length,
                        reinterpret_cast<uint64_t>(static_cast<uint8_t *>(entry) + length));
        sys_icache_invalidate(trampolineBytes, length + kTrampolineJumpBytes);
        if (mprotect(trampoline, trampolineSize, PROT_READ | PROT_EXEC) != 0) {
            munmap(trampoline, trampolineSize);
            if (error) *error = WCRHookError(@"无法设置 x86_64 跳板权限");
            return NO;
        }
    }

    void *island = hook->island;
    uintptr_t jumpTarget = reinterpret_cast<uintptr_t>(hookFunction);
    if (island) {
        jumpTarget = reinterpret_cast<uintptr_t>(island);
    } else if (!Rel32InRange(reinterpret_cast<uintptr_t>(entry) + 5, jumpTarget)) {
        island = AllocateNearbyPage(reinterpret_cast<uintptr_t>(entry), pageSize);
        if (!island) {
            if (!previous) munmap(trampoline, trampolineSize);
            if (error) *error = WCRHookError(@"无法在入口附近分配跳转岛");
            return NO;
        }
        uint8_t *islandBytes = static_cast<uint8_t *>(island);
        PutAbsoluteJump(islandBytes, reinterpret_cast<uint64_t>(hookFunction));
        sys_icache_invalidate(islandBytes, kTrampolineJumpBytes);
        if (mprotect(island, pageSize, PROT_READ | PROT_EXEC) != 0) {
            munmap(island, pageSize);
            if (!previous) munmap(trampoline, trampolineSize);
            if (error) *error = WCRHookError(@"无法设置跳转岛权限");
            return NO;
        }
        jumpTarget = reinterpret_cast<uintptr_t>(island);
    }

    uint8_t patch[kMaxHookBytes] = {};
    const int64_t delta = static_cast<int64_t>(jumpTarget) -
                          static_cast<int64_t>(reinterpret_cast<uintptr_t>(entry) + 5);
    patch[0] = 0xe9;
    Put32(patch, 1, static_cast<uint32_t>(static_cast<int32_t>(delta)));
    for (size_t index = 5; index < length; ++index) patch[index] = 0x90;

    hook->trampoline.store(trampoline, std::memory_order_release);
    if (!WCRPatchCodeBytes(entry, patch, length, error)) {
        hook->trampoline.store(previous, std::memory_order_release);
        if (island && island != hook->island) munmap(island, pageSize);
        if (!previous) munmap(trampoline, trampolineSize);
        return NO;
    }

    hook->entry = static_cast<uint8_t *>(entry);
    memcpy(hook->saved, expected, length);
    hook->length = length;
    hook->island = island;
    hook->callback = hookFunction;
    hook->installed = YES;
    return YES;
}

BOOL WCRX86HookUninstall(WCRX86Hook *hook, NSError **error) {
    if (!hook || !hook->installed) return YES;
    if (!WCRPatchCodeBytes(hook->entry, hook->saved, hook->length, error)) return NO;
    hook->installed = NO;
    // Keep the trampoline and island mapped: a thread may already have entered
    // the hook and still need to return through them.
    return YES;
}

BOOL WCRX86HookIsInstalled(const WCRX86Hook *hook) {
    return hook && hook->installed;
}

BOOL WCRX86ApplyFeaturePatches(uintptr_t slide,
                               const WCRPatchProfile *profile,
                               uint32_t feature,
                               WCRX86SavedPatch *saved,
                               size_t capacity,
                               size_t *savedCount,
                               NSError **error) {
    if (!profile || !profile->x86Patches || !saved || !savedCount || capacity == 0) {
        if (error) *error = WCRHookError(@"x86_64 补丁参数不完整");
        return NO;
    }
    if (*savedCount > capacity) {
        if (error) *error = WCRHookError(@"x86_64 补丁恢复记录数异常");
        return NO;
    }
    if (*savedCount && !WCRX86RestorePatches(saved, *savedCount, error)) return NO;
    *savedCount = 0;
    size_t needed = 0;
    for (uint32_t index = 0; index < profile->x86PatchCount; ++index) {
        const WCRX86Patch &patch = profile->x86Patches[index];
        if (patch.feature != feature) continue;
        if (patch.address == 0 || patch.length == 0 ||
            patch.length > sizeof(patch.expected) ||
            patch.length > sizeof(saved[0].original)) {
            if (error) *error = WCRHookError(@"x86_64 补丁描述非法");
            return NO;
        }
        uint8_t *address = reinterpret_cast<uint8_t *>(slide + patch.address);
        if (memcmp(address, patch.replacement, patch.length) == 0) {
            continue;
        }
        if (memcmp(address, patch.expected, patch.length) != 0) {
            if (error) {
                *error = WCRHookError([NSString stringWithFormat:
                    @"x86_64 补丁 0x%llX 入口字节不匹配",
                    (unsigned long long)patch.address]);
            }
            return NO;
        }
        if (++needed > capacity) {
            if (error) *error = WCRHookError(@"x86_64 补丁保存槽位不足");
            return NO;
        }
    }
    if (!needed) {
        if (error) *error = WCRHookError(@"当前微信构建没有可应用的 x86_64 补丁");
        return NO;
    }
    for (uint32_t index = 0; index < profile->x86PatchCount; ++index) {
        const WCRX86Patch &patch = profile->x86Patches[index];
        if (patch.feature != feature) continue;
        uint8_t *address = reinterpret_cast<uint8_t *>(slide + patch.address);
        if (memcmp(address, patch.replacement, patch.length) == 0) continue;
        NSError *patchError = nil;
        if (*savedCount >= capacity || memcmp(address, patch.expected, patch.length) != 0 ||
            !WCRPatchCodeBytes(address, patch.replacement, patch.length, &patchError)) {
            NSError *restoreError = nil;
            if (WCRX86RestorePatches(saved, *savedCount, &restoreError)) {
                *savedCount = 0;
            } else {
                size_t remaining = 0;
                for (size_t slot = 0; slot < *savedCount; ++slot) {
                    if (saved[slot].address) saved[remaining++] = saved[slot];
                }
                *savedCount = remaining;
            }
            if (error) *error = restoreError ?: patchError ?: WCRHookError(@"x86_64 补丁写入前状态已变化");
            return NO;
        }
        WCRX86SavedPatch &slot = saved[*savedCount];
        memset(&slot, 0, sizeof(slot));
        slot.address = address;
        memcpy(slot.original, patch.expected, patch.length);
        slot.length = patch.length;
        *savedCount += 1;
    }
    return *savedCount != 0;
}

BOOL WCRX86RestorePatches(WCRX86SavedPatch *saved,
                          size_t savedCount,
                          NSError **error) {
    if (savedCount == 0) return YES;
    if (!saved) {
        if (error) *error = WCRHookError(@"缺少 x86_64 补丁恢复记录");
        return NO;
    }
    NSError *failure = nil;
    for (size_t index = savedCount; index > 0; --index) {
        WCRX86SavedPatch &patch = saved[index - 1];
        if (!patch.address || patch.length == 0) continue;
        NSError *restoreError = nil;
        if (patch.length > sizeof(patch.original) ||
            !WCRPatchCodeBytes(patch.address, patch.original, patch.length, &restoreError)) {
            if (!failure) failure = restoreError ?: WCRHookError(@"部分 x86_64 补丁尚未恢复");
            continue;
        }
        patch = {};
    }
    if (failure && error) *error = failure;
    return failure == nil;
}
