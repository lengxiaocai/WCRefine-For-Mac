#import "WCRAutoReceive.h"
#import "WCRLibcppString.h"
#import "WCRMessageBlock.h"
#import "WCRMessageCapture.h"

#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cmath>
#include <cstddef>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <type_traits>

NSString *const kWCRRedPacketPrivateKey = @"WCRefineMacAutoRedPacketPrivate";
NSString *const kWCRRedPacketGroupKey = @"WCRefineMacAutoRedPacketGroup";
NSString *const kWCRTransferAccountKey = @"WCRefineMacAutoTransferAccount";
NSString *const kWCRTransferPrivateAccountKey = @"WCRefineMacAutoTransferPrivateAccount";
NSString *const kWCRTransferGroupAccountKey = @"WCRefineMacAutoTransferGroupAccount";

namespace {

constexpr uint32_t kDisplayBytes = 0x350;
constexpr size_t kMaxXMLBytes = 64 * 1024;
constexpr size_t kMaxSeen = 4096;
constexpr int64_t kSeenRetentionSeconds = 600;
constexpr size_t kMaxPendingPackets = 32;
constexpr size_t kMaxPendingTransfers = 16;
constexpr int64_t kFreshSeconds = 60;
constexpr int64_t kRequestTimeoutSeconds = 20;
constexpr int64_t kFirstRequestDelayMilliseconds = 200;
constexpr uint32_t kMaxServiceRetries = 50;
constexpr int64_t kServiceRetryDelayMilliseconds = 100;

struct ImageInfo {
    uintptr_t slide = 0;
    uintptr_t textStart = 0;
    uintptr_t textEnd = 0;
};

#if defined(__arm64__)
struct NativeCheck {
    uintptr_t address;
    uint32_t words[3];
};
#else
struct NativeCheck {
    uintptr_t address;
    uint8_t bytes[12];
};
#endif

struct NativeProfile {
    const char *build;
    uintptr_t appContext;
    uintptr_t getService;
    uintptr_t serviceDescriptor;
    uintptr_t serviceDescriptorKey;
    uintptr_t receiveService;
    uintptr_t openService;
    uintptr_t subscribe;
    uintptr_t messageToDisplay;
    uintptr_t displayDestroy;
    uintptr_t rttiBase;
    uintptr_t rttiReceive;
    uintptr_t rttiOpen;
    uintptr_t messageVtable;
    uintptr_t displayVtable;
    uintptr_t transferTask;
    uintptr_t transferSubscribe;
    uint32_t transferAttachOffset;
    uint32_t transferInvalidTimeOffset;
    uint32_t transferTransactionIDOffset;
    uint32_t transferTransferIDOffset;
    uint32_t transferResultCgiCodeOffset;
    uint32_t transferResultRetcodeOffset;
    uint32_t transferObjectSize;
    NativeCheck checks[11];
};

#if defined(__arm64__)
constexpr NativeProfile kNativeProfiles[] = {
    {
        "270390",
        0x4032264, 0x3f72a2c, 0x9516938, 0x4f732c,
        0x3e456c8, 0x3e456d0, 0x53b61c,
        0x45c46ac, 0x378e0c,
        0x951b7d0, 0x976ca78, 0x976caf8,
        0x9799028, 0x979f158, 0x3e45630, 0x53f430,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x45c46ac, {0xd10203ff, 0xa9045ff8, 0xa90557f6}},
            {0x378e0c, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x4032264, {0xf002e928, 0xf9437500, 0xd65f03c0}},
            {0x3f72a2c, {0xd107c3ff, 0xa91a67fa, 0xa91b5ff8}},
            {0x3e456c8, {0xf9401c00, 0x17ff8dcd, 0xf9401c00}},
            {0x3e456d0, {0xf9401c00, 0x17ff8ec9, 0xf9401c00}},
            {0x53b61c, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3e3ee90, {0xd104c3ff, 0xa90f6ffc, 0xa91057f6}},
            {0x3e3e660, {0xa9bc6ffc, 0xa90157f6, 0xa9024ff4}},
            {0x3e45630, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x53f430, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        "270604",
        0x3c30574, 0x3b7b748, 0x8371c60, 0x47657c,
        0x3a26460, 0x3a26468, 0x593748,
        0x40e9e5c, 0x414eff4,
        0x8383800, 0x85e9cb8, 0x85e9d38,
        0x8624160, 0x862aac0, 0x3a263c4, 0x590740,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x40e9e5c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x414eff4, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3c30574, {0xb0026f68, 0xf9419900, 0xd65f03c0}},
            {0x3b7b748, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3a26460, {0xf9401c00, 0x17ffaae0, 0xf9401c00}},
            {0x3a26468, {0xf9401c00, 0x17ffaba4, 0xf9401c00}},
            {0x593748, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3a0c068, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3a0bb4c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3a263c4, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x590740, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        "270690",
        0x3d2f464, 0x3c6c550, 0x86c18b0, 0x48c77c,
        0x3b136fc, 0x3b13704, 0x5a7cc8,
        0x41fed1c, 0x4264508,
        0x86d3450, 0x893e770, 0x893e7f0,
        0x8979668, 0x897ffc8, 0x3b13660, 0x5a4cc0,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x41fed1c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x4264508, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3d2f464, {0x900282a8, 0xf9443100, 0xd65f03c0}},
            {0x3c6c550, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3b136fc, {0xf9401c00, 0x17ffaaa9, 0xf9401c00}},
            {0x3b13704, {0xf9401c00, 0x17ffab6d, 0xf9401c00}},
            {0x5a7cc8, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3af9228, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3af8d0c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3b13660, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x5a4cc0, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
};
#else
constexpr NativeProfile kNativeProfiles[] = {
    {
        "270416",
        0x4783790, 0x46ab310, 0x9fb2988, 0x56a850,
        0x455a630, 0x455a650, 0x5b4fa0,
        0x4dce750, 0x3ca810,
        0x9fb7820, 0xa207b38, 0xa207bb8,
        0xa234380, 0xa23a4b0, 0x455a580, 0x5b8fb0,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x4dce750, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54}},
            {0x3ca810, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x89, 0xfb, 0x48, 0x8b}},
            {0x4783790, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x05, 0xc5, 0xad, 0x06, 0x06, 0x5d}},
            {0x46ab310, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54}},
            {0x455a630, {0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x89, 0xfb, 0x48, 0x8b, 0x76}},
            {0x455a650, {0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x89, 0xfb, 0x48, 0x8b, 0x76}},
            {0x5b4fa0, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54}},
            {0x4552ee0, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x48, 0x81, 0xec}},
            {0x4553790, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54}},
            {0x455a580, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x10, 0x48}},
            {0x5b8fb0, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54}},
        },
    },
};
#endif

struct Runtime {
    const NativeProfile *profile = nullptr;
    ImageInfo image;
};

std::atomic<const WCRPatchProfile *> gPatchProfile{nullptr};
std::atomic<const NativeProfile *> gNativeProfile{nullptr};
std::atomic<uintptr_t> gSlide{0};
std::atomic<uint64_t> gGeneration{0};
std::atomic<uint64_t> gPrivatePacketsEpoch{1};
std::atomic<uint64_t> gGroupPacketsEpoch{1};
std::atomic<uint64_t> gPrivateTransfersEpoch{1};
std::atomic<uint64_t> gGroupTransfersEpoch{1};
std::atomic<int64_t> gEnabledAt{0};
std::atomic_bool gPrivateChats{false};
std::atomic_bool gGroupChats{false};
std::atomic_bool gPrivateTransfers{false};
std::atomic_bool gGroupTransfers{false};
std::mutex gTransferAccountMutex;
NSData *gPrivateTransferAccount;
NSData *gGroupTransferAccount;
NSString *gPacketStatus;
NSString *gTransferStatus;
NSString *gInitFailure;
NSMutableOrderedSet<NSString *> *gSeen;
NSMutableDictionary<NSString *, NSNumber *> *gSeenTimes;
std::deque<std::shared_ptr<struct Attempt>> gPending;
std::shared_ptr<struct Attempt> gCurrent;
std::deque<std::shared_ptr<struct Attempt>> gTransferPending;
std::shared_ptr<struct Attempt> gTransferCurrent;
std::deque<std::shared_ptr<struct Attempt>> gRetiredAttempts;
std::atomic_bool gRuntimePrepared{false};
std::string gConfiguredAccount;
bool gAccountBlocked = false;
dispatch_source_t gAccountTimer = nil;

struct alignas(16) DisplayBytes {
    uint8_t bytes[kDisplayBytes];
};
static_assert(std::is_trivial_v<DisplayBytes>);

struct DisplayStorage {
    alignas(16) uint8_t bytes[kDisplayBytes] = {};
    uintptr_t destroy = 0;
    bool live = false;

    DisplayStorage() = default;
    DisplayStorage(const DisplayStorage &) = delete;
    DisplayStorage &operator=(const DisplayStorage &) = delete;
    ~DisplayStorage();
};

struct NativeTask {
    std::function<void(void *)> callable;
    std::weak_ptr<void> weak;
    uintptr_t extra = 0;
};

struct Subscription {
    uint64_t identifier = 0;
    std::shared_ptr<void> receiver;
    std::shared_ptr<void> auxiliary;
};

struct SourceLocation {
    const char *function;
    const char *file;
    int32_t line;
    uint32_t padding;
    uintptr_t pc;
};

using SuccessCallback = std::function<void(const std::shared_ptr<void> &)>;
using ErrorCallback = std::function<void()>;
using CompleteCallback = std::function<void()>;
using AppContextFn = void *(*)(void);
using AccountFn = const std::string *(*)(void *);
using SharedRetFn = std::shared_ptr<void> (*)(void *);
using GetServiceFn = std::shared_ptr<void> (*)(void *, void *);
using ConvertFn = DisplayBytes (*)(const void *);
using DestroyDisplayFn = void (*)(void *);
using ReceiveFn = NativeTask (*)(void *, const void *);
using OpenFn = NativeTask (*)(void *, const void *, const std::string *);
using SubscribeFn = Subscription (*)(NativeTask *, SuccessCallback *, ErrorCallback *,
                                     CompleteCallback *, SourceLocation *);
using DynamicCastFn = void *(*)(const void *, const void *, const void *, ptrdiff_t);
using TransferTaskFn = NativeTask (*)(void *, const std::shared_ptr<void> *,
                                      const std::string *);

static_assert(sizeof(Subscription) == 0x28);
static_assert(sizeof(SourceLocation) == 0x20);
#if defined(__x86_64__)
static_assert(sizeof(std::function<void()>) == 0x30);
static_assert(alignof(std::function<void()>) == 16);
static_assert(sizeof(NativeTask) == 0x50);
static_assert(alignof(NativeTask) == 16);
static_assert(offsetof(NativeTask, weak) == 0x30);
static_assert(offsetof(NativeTask, extra) == 0x40);
#else
static_assert(sizeof(std::function<void()>) == 0x20);
static_assert(sizeof(NativeTask) == 0x38);
static_assert(offsetof(NativeTask, weak) == 0x20);
static_assert(offsetof(NativeTask, extra) == 0x30);
#endif

struct MessageSnapshot {
    uint64_t generation = 0;
    uint64_t serverID = 0;
    uint32_t wireType = 0;
    uint32_t created = 0;
    std::string from;
    std::string to;
    std::string sender;
    std::string session;
    std::string content;
    uint64_t privatePacketEpoch = 1;
    uint64_t groupPacketEpoch = 1;
    uint64_t privateTransferEpoch = 1;
    uint64_t groupTransferEpoch = 1;
};

enum class ReceiptKind {
    Invalid,
    RedPacket,
    Transfer,
};

struct Receipt {
    ReceiptKind kind = ReceiptKind::Invalid;
    std::string account;
    std::string session;
    std::string sender;
    std::string sendID;
    std::string transferID;
    std::string attach;
    uint64_t serverID = 0;
    int64_t amountCents = 0;
    int64_t expiresAt = 0;
    int32_t invalidTime = 0;
    uint32_t beginTime = 0;
    bool group = false;
};

enum class PacketStage {
    Idle,
    Receiving,
    Opening,
    Done,
};

enum class TransferStage {
    Idle,
    Running,
    Done,
};

struct Attempt {
    Receipt receipt;
    uint64_t generation = 0;
    uint32_t created = 0;
    std::shared_ptr<DisplayStorage> display;
    std::shared_ptr<void> service;
    Subscription subscription;
    PacketStage stage = PacketStage::Idle;
    TransferStage transferStage = TransferStage::Idle;
    std::shared_ptr<void> transferInfo;
    uint32_t serviceRetries = 0;
};

struct TransferInfoObject {
    alignas(16) uint8_t bytes[0x240] = {};
    uint32_t attachOffset = 0;
    uint32_t transactionIDOffset = 0;
    uint32_t transferIDOffset = 0;

    TransferInfoObject(const NativeProfile &profile, const Receipt &receipt)
        : attachOffset(profile.transferAttachOffset),
          transactionIDOffset(profile.transferTransactionIDOffset),
          transferIDOffset(profile.transferTransferIDOffset) {
        if (profile.transferInvalidTimeOffset + sizeof(int32_t) > sizeof(bytes)) {
            return;
        }
        std::memcpy(bytes + profile.transferInvalidTimeOffset,
                    &receipt.invalidTime, sizeof(receipt.invalidTime));
        if (attachOffset + sizeof(std::string) <= sizeof(bytes)) {
            new (bytes + attachOffset) std::string(receipt.attach);
        }
        if (transactionIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            new (bytes + transactionIDOffset) std::string();
        }
        if (transferIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            new (bytes + transferIDOffset) std::string(receipt.transferID);
        }
    }

    TransferInfoObject(const TransferInfoObject &) = delete;
    TransferInfoObject &operator=(const TransferInfoObject &) = delete;

    ~TransferInfoObject() {
        if (attachOffset + sizeof(std::string) <= sizeof(bytes)) {
            reinterpret_cast<std::string *>(bytes + attachOffset)->~basic_string();
        }
        if (transactionIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            reinterpret_cast<std::string *>(bytes + transactionIDOffset)->~basic_string();
        }
        if (transferIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            reinterpret_cast<std::string *>(bytes + transferIDOffset)->~basic_string();
        }
    }
};

NSError *ReceiveError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.AutoReceive"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"自动收款错误"}];
}

NSString *StringValue(const std::string &value) {
    return [[NSString alloc] initWithBytes:value.data() length:value.size()
                                   encoding:NSUTF8StringEncoding] ?: @"";
}

bool ReadBytes(const void *address, void *output, size_t size) {
    vm_size_t copied = 0;
    return address && output && size &&
        vm_read_overwrite(mach_task_self(), reinterpret_cast<vm_address_t>(address),
                          size, reinterpret_cast<vm_address_t>(output), &copied) == KERN_SUCCESS &&
        copied == size;
}

template <typename T>
bool ReadValue(const void *address, T &value) {
    return ReadBytes(address, &value, sizeof(value));
}

bool ReadLibcppString(const uint8_t *slot, size_t limit, std::string &out) {
    uint8_t raw[24] = {};
    if (!ReadBytes(slot, raw, sizeof(raw))) return false;
    WCRLibcppStringView view = WCRInspectLibcppString(raw);
    if (!view.valid || view.length > limit || (view.length && !view.data)) return false;
    if (view.length == 0) {
        out.clear();
        return true;
    }
    out.resize(view.length);
    if (!ReadBytes(view.data, out.data(), view.length)) {
        out.clear();
        return false;
    }
    return true;
}

bool FindWeChatImage(ImageInfo &image) {
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        const char *name = _dyld_get_image_name(index);
        if (!name) continue;
        const char *suffix = "/Contents/Resources/wechat.dylib";
        const size_t length = std::strlen(name);
        const size_t suffixLength = std::strlen(suffix);
        if (length < suffixLength ||
            std::strcmp(name + length - suffixLength, suffix) != 0) continue;
        const auto *header =
            reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(index));
        if (!header || header->magic != MH_MAGIC_64) continue;
        image.slide = static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(index));
        const uint8_t *cursor = reinterpret_cast<const uint8_t *>(header + 1);
        for (uint32_t commandIndex = 0; commandIndex < header->ncmds; ++commandIndex) {
            const auto *command = reinterpret_cast<const load_command *>(cursor);
            if (command->cmd == LC_SEGMENT_64) {
                const auto *segment = reinterpret_cast<const segment_command_64 *>(command);
                if (std::strncmp(segment->segname, "__TEXT", 16) == 0) {
                    image.textStart = image.slide + static_cast<uintptr_t>(segment->vmaddr);
                    image.textEnd = image.textStart + static_cast<uintptr_t>(segment->vmsize);
                    return image.textStart < image.textEnd;
                }
            }
            if (command->cmdsize < sizeof(load_command)) break;
            cursor += command->cmdsize;
        }
        return false;
    }
    return false;
}

bool InText(const ImageInfo &image, uintptr_t address) {
    return address >= image.textStart && address < image.textEnd;
}

bool VerifyCheck(const ImageInfo &image, const NativeCheck &check) {
    const uintptr_t address = image.slide + check.address;
    if (!InText(image, address)) return false;
#if defined(__arm64__)
    uint32_t actual[3] = {};
    return ReadBytes(reinterpret_cast<const void *>(address), actual, sizeof(actual)) &&
        std::memcmp(actual, check.words, sizeof(actual)) == 0;
#else
    uint8_t actual[12] = {};
    return ReadBytes(reinterpret_cast<const void *>(address), actual, sizeof(actual)) &&
        std::memcmp(actual, check.bytes, sizeof(actual)) == 0;
#endif
}

const NativeProfile *ProfileForBuild(const char *build) {
    if (!build) return nullptr;
    for (const auto &profile : kNativeProfiles) {
        if (std::strcmp(build, profile.build) == 0) return &profile;
    }
    return nullptr;
}

bool VerifyRuntime(const NativeProfile &profile, ImageInfo &image) {
    if (!FindWeChatImage(image)) return false;
    for (const auto &check : profile.checks) {
        if (check.address == 0) continue;
        if (!VerifyCheck(image, check)) return false;
    }
    uintptr_t descriptorKey = 0;
    const uintptr_t descriptor = image.slide + profile.serviceDescriptor;
    if (!ReadBytes(reinterpret_cast<const void *>(descriptor + 0x10),
                   &descriptorKey, sizeof(descriptorKey)) ||
        descriptorKey != image.slide + profile.serviceDescriptorKey ||
        !InText(image, descriptorKey)) {
        return false;
    }
    const uintptr_t rttiAddresses[] = {
        profile.rttiBase, profile.rttiReceive, profile.rttiOpen,
        profile.messageVtable, profile.displayVtable,
    };
    for (uintptr_t offset : rttiAddresses) {
        uintptr_t value = 0;
        if (!offset ||
            !ReadBytes(reinterpret_cast<const void *>(image.slide + offset),
                       &value, sizeof(value)) || value == 0) {
            return false;
        }
    }
    return true;
}

bool PrepareRuntime(const char *build, const WCRPatchProfile *patchProfile,
                    NSError **error) {
    const NativeProfile *profile = ProfileForBuild(build);
    if (!profile || !patchProfile) {
        if (error) *error = ReceiveError(@"当前微信构建尚未登记原生后台收款接口");
        return NO;
    }
    ImageInfo image;
    if (!VerifyRuntime(*profile, image)) {
        if (error) *error = ReceiveError(@"原生后台收款接口指纹不一致，已拒绝调用");
        return NO;
    }
    if (profile->transferTask || profile->transferSubscribe) {
        if (!profile->transferTask || !profile->transferSubscribe) {
            if (error) *error = ReceiveError(@"转账任务入口配置不完整，已拒绝调用");
            return NO;
        }
        const uint32_t stringSize = static_cast<uint32_t>(sizeof(std::string));
        const uint32_t objectSize = profile->transferObjectSize;
        if (!objectSize || objectSize > sizeof(TransferInfoObject::bytes) ||
            profile->transferAttachOffset + stringSize > objectSize ||
            profile->transferInvalidTimeOffset + sizeof(int32_t) > objectSize ||
            profile->transferTransactionIDOffset + stringSize > objectSize ||
            profile->transferTransferIDOffset + stringSize > objectSize) {
            if (error) *error = ReceiveError(@"转账对象 ABI 配置无效，已拒绝调用");
            return NO;
        }
    }
    if (!gRuntimePrepared.load(std::memory_order_acquire)) {
        gSlide.store(image.slide, std::memory_order_release);
        gPatchProfile.store(patchProfile, std::memory_order_release);
        gNativeProfile.store(profile, std::memory_order_release);
        gRuntimePrepared.store(true, std::memory_order_release);
    } else if (gNativeProfile.load(std::memory_order_acquire) != profile ||
               gSlide.load(std::memory_order_acquire) != image.slide) {
        if (error) *error = ReceiveError(@"微信进程的原生后台收款配置发生变化");
        return NO;
    }
    return YES;
}

const NativeProfile *ActiveNativeProfile() {
    if (!gRuntimePrepared.load(std::memory_order_acquire)) return nullptr;
    return gNativeProfile.load(std::memory_order_acquire);
}

uintptr_t ActiveSlide() {
    return gSlide.load(std::memory_order_acquire);
}

uintptr_t MethodAt(const void *object, size_t offset) {
    const NativeProfile *profile = ActiveNativeProfile();
    uintptr_t table = 0;
    uintptr_t function = 0;
    if (!profile || !object ||
        !ReadValue(object, table) || !table ||
        !ReadValue(reinterpret_cast<const void *>(table + offset), function) || !function) {
        return 0;
    }
    ImageInfo currentImage;
    if (!FindWeChatImage(currentImage) || !InText(currentImage, function)) return 0;
    return function;
}

void *AppContext() {
    const NativeProfile *profile = ActiveNativeProfile();
    if (!profile) return nullptr;
    using Fn = void *(*)(void);
    auto function = reinterpret_cast<Fn>(ActiveSlide() + profile->appContext);
    return function ? function() : nullptr;
}

std::string CurrentAccount() {
    void *context = AppContext();
    uintptr_t function = MethodAt(context, 0x28);
    if (!function) return {};
    const std::string *account =
        reinterpret_cast<const std::string *(*)(void *)>(function)(context);
    std::string result;
    if (!account || !ReadLibcppString(reinterpret_cast<const uint8_t *>(account),
                                      256, result)) {
        return {};
    }
    return result;
}

std::shared_ptr<void> CurrentService() {
    const NativeProfile *profile = ActiveNativeProfile();
    uintptr_t slide = ActiveSlide();
    void *context = AppContext();
    uintptr_t accountMethod = MethodAt(context, 0x68);
    if (!profile || !context || !accountMethod) return {};
    auto accountCall = reinterpret_cast<SharedRetFn>(accountMethod);
    std::shared_ptr<void> accountContext = accountCall(context);
    if (!accountContext) return {};
    uintptr_t centerMethod = MethodAt(accountContext.get(), 0x30);
    if (!centerMethod) return {};
    auto centerCall = reinterpret_cast<SharedRetFn>(centerMethod);
    std::shared_ptr<void> center = centerCall(accountContext.get());
    if (!center) return {};
    uintptr_t descriptor = slide + profile->serviceDescriptor;
    auto getService = reinterpret_cast<GetServiceFn>(slide + profile->getService);
    std::shared_ptr<void> service = getService(center.get(), &descriptor);
    return service;
}

bool ConvertMessage(const void *message, std::shared_ptr<DisplayStorage> &out) {
    const NativeProfile *profile = ActiveNativeProfile();
    const WCRPatchProfile *patch = gPatchProfile.load(std::memory_order_acquire);
    uintptr_t slide = ActiveSlide();
    if (!profile || !patch || !message) return false;
    uintptr_t vtable = 0;
    if (!ReadValue(message, vtable) || vtable != slide + profile->messageVtable) return false;
    auto storage = std::make_shared<DisplayStorage>();
    auto convert = reinterpret_cast<ConvertFn>(slide + profile->messageToDisplay);
    DisplayBytes bytes{};
    @try {
        bytes = convert(message);
    } @catch (id) {
        return false;
    }
    uintptr_t outputVtable = 0;
    std::memcpy(&outputVtable, bytes.bytes, sizeof(outputVtable));
    if (outputVtable != slide + profile->displayVtable) return false;
    std::memcpy(storage->bytes, bytes.bytes, sizeof(bytes.bytes));
    storage->destroy = slide + profile->displayDestroy;
    storage->live = true;
    out = std::move(storage);
    return true;
}

DisplayStorage::~DisplayStorage() {
    if (!live || !destroy) return;
    live = false;
    auto function = reinterpret_cast<DestroyDisplayFn>(destroy);
    function(bytes);
}

bool CopySnapshot(const void *object, MessageSnapshot &out) {
    const NativeProfile *profile = ActiveNativeProfile();
    const WCRPatchProfile *patch = gPatchProfile.load(std::memory_order_acquire);
    uintptr_t slide = ActiveSlide();
    if (!profile || !patch || !object) return false;
    uintptr_t vtable = 0;
    if (!ReadValue(object, vtable) || vtable != slide + profile->messageVtable) return false;
    const auto *base = reinterpret_cast<const uint8_t *>(object);
    out.generation = gGeneration.load(std::memory_order_acquire);
    out.privatePacketEpoch = gPrivatePacketsEpoch.load(std::memory_order_acquire);
    out.groupPacketEpoch = gGroupPacketsEpoch.load(std::memory_order_acquire);
    out.privateTransferEpoch = gPrivateTransfersEpoch.load(std::memory_order_acquire);
    out.groupTransferEpoch = gGroupTransfersEpoch.load(std::memory_order_acquire);
    if (!ReadValue(base + patch->messageTypeOffset, out.wireType)) return false;
    if (!ReadValue(base + patch->messageServerIDOffset, out.serverID) ||
        !ReadValue(base + patch->messageCreateTimeSecOffset, out.created) ||
        !out.serverID || !out.created) {
        return false;
    }
    if (out.wireType != 49 && out.wireType != 2000 && out.wireType != 2001 &&
        out.wireType != 419430449 && out.wireType != 436207665 &&
        out.wireType != 469762097) {
        return false;
    }
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    const int64_t enabled = gEnabledAt.load(std::memory_order_acquire);
    if (out.created > now + 2 || now - static_cast<int64_t>(out.created) > kFreshSeconds ||
        static_cast<int64_t>(out.created) < enabled) {
        return false;
    }
    if (!ReadLibcppString(base + 0x18, 256, out.from) ||
        !ReadLibcppString(base + 0x30, 256, out.to) ||
        !ReadLibcppString(base + 0x48, 256, out.sender) ||
        !ReadLibcppString(base + patch->messageContentOffset, kMaxXMLBytes, out.content)) {
        return false;
    }
    out.session = out.from;
    return !out.session.empty() && !out.to.empty() && !out.content.empty() &&
        out.content.find('\0') == std::string::npos;
}

NSString *Trim(id value) {
    if (![value isKindOfClass:NSString.class]) return @"";
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

BOOL IsGroupSession(NSString *session) {
    return [session hasSuffix:@"@chatroom"] || [session hasSuffix:@"@im.chatroom"];
}

NSXMLElement *SingleChild(NSXMLElement *element, NSString *name) {
    if (!element) return nil;
    NSArray<NSXMLElement *> *items = [element elementsForName:name];
    return items.count == 1 ? items.firstObject : nil;
}

NSString *Field(NSXMLElement *element, NSString *name) {
    NSXMLElement *child = SingleChild(element, name);
    if (!child) return nil;
    for (NSXMLNode *part in child.children) {
        if (part.kind != NSXMLTextKind) return nil;
    }
    return Trim(child.stringValue);
}

BOOL Digits(NSString *text, NSUInteger minimum, NSUInteger maximum) {
    if (text.length < minimum || text.length > maximum) return NO;
    for (NSUInteger index = 0; index < text.length; ++index) {
        unichar digit = [text characterAtIndex:index];
        if (digit < '0' || digit > '9') return NO;
    }
    return YES;
}

int64_t AmountInCents(NSString *text) {
    if (!text.length || text.length > 32) return 0;
    static NSRegularExpression *money;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        money = [NSRegularExpression regularExpressionWithPattern:
            @"\\A(?:([¥￥]|CNY|RMB)\\h*)?(0|[1-9][0-9]{0,8}|[1-9][0-9]{0,2}(?:,[0-9]{3}){1,2})"
             "(?:\\.([0-9]{1,2}))?\\h*(元)?\\z" options:0 error:nil];
    });
    NSTextCheckingResult *match =
        [money firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!match) return 0;
    NSString *whole = [[text substringWithRange:[match rangeAtIndex:2]]
        stringByReplacingOccurrencesOfString:@"," withString:@""];
    NSRange fraction = [match rangeAtIndex:3];
    int64_t cents = whole.longLongValue * 100;
    if (fraction.location != NSNotFound) {
        cents += [text substringWithRange:fraction].integerValue *
            (fraction.length == 1 ? 10 : 1);
    }
    return cents;
}

bool ValidateTree(NSXMLNode *node, NSUInteger depth, NSUInteger &count) {
    if (!node || depth > 20 || ++count > 256) return false;
    if (node.kind == NSXMLTextKind) return true;
    if (node.kind != NSXMLElementKind) return false;
    for (NSXMLNode *child in node.children) {
        if (!ValidateTree(child, depth + 1, count)) return false;
    }
    return true;
}

bool ParseRedPacketURL(NSString *urlString, std::string &sendID) {
    NSURLComponents *url = [NSURLComponents componentsWithString:urlString ?: @""];
    if (![url.scheme isEqualToString:@"wxpay"] ||
        ![url.host isEqualToString:@"c2cbizmessagehandler"] ||
        ![url.path isEqualToString:@"/hongbao/receivehongbao"] ||
        url.user || url.password || url.port || url.fragment ||
        url.queryItems.count == 0 || url.queryItems.count > 16) {
        return false;
    }
    NSMutableDictionary<NSString *, NSString *> *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in url.queryItems) {
        if (!item.name.length || !item.value || query[item.name]) return false;
        query[item.name] = item.value;
    }
    NSString *send = query[@"sendid"];
    NSString *channel = query[@"channelid"];
    if (!Digits(send, 1, 256) || !Digits(channel, 1, 8) ||
        ![query[@"msgtype"] isEqualToString:@"1"]) {
        return false;
    }
    sendID = [send UTF8String] ?: "";
    return !sendID.empty();
}

BOOL ParseTransfer(NSXMLElement *packet, const MessageSnapshot &snapshot,
                   NSString *account, NSString *session, NSString *payerName,
                   Receipt &receipt) {
    if ([packet elementsForName:@"newaa"].count ||
        ![Field(packet, @"paysubtype") isEqualToString:@"1"]) return NO;
    NSXMLElement *receiver = SingleChild(packet, @"receiver_username");
    NSXMLElement *payer = SingleChild(packet, @"payer_username");
    NSString *receiverName = Field(packet, @"receiver_username");
    NSString *payerField = Field(packet, @"payer_username");
    if (!receiver || !payer ||
        ![receiverName isEqualToString:account] ||
        !payerName.length ||
        (payerField.length && ![payerField isEqualToString:payerName])) return NO;
    NSString *identifier = Field(packet, @"transferid");
    if (!Digits(identifier, 10, 64) || [identifier hasPrefix:@"0"]) return NO;
    NSXMLElement *invalid = SingleChild(packet, @"invalidtime");
    NSXMLElement *begin = SingleChild(packet, @"begintransfertime");
    if (!invalid || !begin) return NO;
    NSString *expiry = Field(packet, @"invalidtime");
    NSString *start = Field(packet, @"begintransfertime");
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    if (!Digits(expiry, 10, 10) || expiry.longLongValue <= now + 2 ||
        expiry.longLongValue > 0x7fffffffLL ||
        !Digits(start, 10, 10) ||
        std::llabs(start.longLongValue - static_cast<int64_t>(snapshot.created)) > 12) {
        return NO;
    }
    int64_t cents = AmountInCents(Field(packet, @"feedesc"));
    if (!cents) return NO;
    NSString *attach = Field(packet, @"attach");
    if (attach.length > 4096) return NO;
    receipt.kind = ReceiptKind::Transfer;
    receipt.account = [account UTF8String] ?: "";
    receipt.session = [session UTF8String] ?: "";
    receipt.sender = [payerName UTF8String] ?: "";
    receipt.transferID = [identifier UTF8String] ?: "";
    receipt.invalidTime = static_cast<int32_t>(expiry.longLongValue);
    receipt.expiresAt = expiry.longLongValue;
    receipt.beginTime = static_cast<uint32_t>(start.longLongValue);
    receipt.amountCents = cents;
    receipt.attach = attach ? ([attach UTF8String] ?: "") : "";
    return !receipt.transferID.empty();
}

BOOL ParseReceipt(const MessageSnapshot &snapshot, NSString *account,
                  Receipt &receipt) {
    if (!account.length || snapshot.content.empty() || snapshot.content.size() > kMaxXMLBytes ||
        snapshot.content.find("<wcpayinfo") == std::string::npos) return NO;
    NSString *session = StringValue(snapshot.session);
    NSString *from = StringValue(snapshot.from);
    NSString *to = StringValue(snapshot.to);
    NSString *messageSender = StringValue(snapshot.sender);
    if (!session.length || [session isEqualToString:account] ||
        ![to isEqualToString:account]) return NO;
    const BOOL group = IsGroupSession(session);
    if ([from isEqualToString:account] || [messageSender isEqualToString:account]) return NO;
    if (!group && [messageSender length] && ![messageSender isEqualToString:session]) return NO;

    NSString *content = StringValue(snapshot.content);
    if (!content.length || [content containsString:@"\0"] ||
        [content containsString:@"<!DOCTYPE"] || [content containsString:@"<!ENTITY"] ||
        [content containsString:@"<refermsg"]) return NO;
    NSRange prefix = [content rangeOfString:@":\n"];
    NSRange firstAngle = [content rangeOfString:@"<"];
    BOOL hasPrefix = prefix.location != NSNotFound && prefix.location < 128 &&
        (firstAngle.location == NSNotFound || prefix.location < firstAngle.location);
    NSString *actualSender = group ? nil : session;
    if (hasPrefix) {
        actualSender = Trim([content substringToIndex:prefix.location]);
        content = [content substringFromIndex:NSMaxRange(prefix)];
        if (!actualSender.length || [actualSender isEqualToString:account] ||
            ([messageSender length] && ![actualSender isEqualToString:messageSender]) ||
            (!group && ![actualSender isEqualToString:session])) {
            return NO;
        }
    } else if (group) {
        actualSender = messageSender;
    }
    if (!actualSender.length || [actualSender isEqualToString:account]) {
        return NO;
    }
    NSError *error = nil;
    NSXMLDocument *document = [[NSXMLDocument alloc] initWithXMLString:Trim(content)
        options:NSXMLNodeLoadExternalEntitiesNever error:&error];
    if (error || !document || document.DTD) return NO;
    NSXMLElement *root = document.rootElement;
    if (![root.name isEqualToString:@"msg"]) return NO;
    NSArray<NSXMLElement *> *fromElements = [root elementsForName:@"fromusername"];
    NSArray<NSXMLElement *> *toElements = [root elementsForName:@"tousername"];
    if (fromElements.count > 1 || toElements.count > 1) return NO;
    if (toElements.count == 1 && ![Field(root, @"tousername") isEqualToString:account]) {
        return NO;
    }
    if (fromElements.count == 1) {
        NSString *xmlSender = Field(root, @"fromusername");
        if (!xmlSender.length) return NO;
        if (!group) {
            if (![xmlSender isEqualToString:session]) return NO;
        } else if (![xmlSender isEqualToString:actualSender] &&
                   ![xmlSender isEqualToString:session]) {
            return NO;
        }
    }
    NSUInteger count = 0;
    if (!ValidateTree(root, 0, count)) return NO;
    NSXMLElement *app = SingleChild(root, @"appmsg");
    NSXMLElement *packet = SingleChild(app, @"wcpayinfo");
    if (!app || !packet ||
        ([packet elementsForName:@"newaa"].count &&
         ![Field(SingleChild(packet, @"newaa"), @"newaatype") isEqualToString:@"0"])) {
        return NO;
    }
    NSString *inner = Field(app, @"type");
    receipt.group = group;
    receipt.account = [account UTF8String] ?: "";
    receipt.session = [session UTF8String] ?: "";
    receipt.serverID = snapshot.serverID;
    if ([inner isEqualToString:@"2000"]) {
        if ((snapshot.wireType != 49 && snapshot.wireType != 2000 &&
             snapshot.wireType != 419430449) ||
            !ParseTransfer(packet, snapshot, account, session, actualSender, receipt)) {
            receipt.kind = ReceiptKind::Invalid;
            return NO;
        }
        receipt.sender = [actualSender UTF8String] ?: "";
        return YES;
    }
    if (![inner isEqualToString:@"2001"] ||
        (snapshot.wireType != 49 && snapshot.wireType != 2001 &&
         snapshot.wireType != 436207665 && snapshot.wireType != 469762097) ||
        [packet elementsForName:@"transferid"].count > 1 ||
        [packet elementsForName:@"redenvelopereceiveamount"].count > 1) {
        return NO;
    }
    NSString *link = Field(packet, @"nativeurl");
    std::string sendID;
    if (!ParseRedPacketURL(link, sendID)) return NO;
    receipt.kind = ReceiptKind::RedPacket;
    receipt.sendID = sendID;
    receipt.sender = [actualSender UTF8String] ?: "";
    return !receipt.sendID.empty() && !receipt.sender.empty();
}

NSData *AccountToken(NSString *account) {
    NSData *bytes = [account dataUsingEncoding:NSUTF8StringEncoding];
    if (!bytes.length || bytes.length > 128) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH] = {};
    CC_SHA256(bytes.bytes, static_cast<CC_LONG>(bytes.length), digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

BOOL ConstantTimeEqual(NSData *first, NSData *second) {
    if (first.length != CC_SHA256_DIGEST_LENGTH ||
        second.length != CC_SHA256_DIGEST_LENGTH) return NO;
    const uint8_t *left = static_cast<const uint8_t *>(first.bytes);
    const uint8_t *right = static_cast<const uint8_t *>(second.bytes);
    uint8_t difference = 0;
    for (NSUInteger index = 0; index < CC_SHA256_DIGEST_LENGTH; ++index) {
        difference |= left[index] ^ right[index];
    }
    return difference == 0;
}

bool Blocked(const Receipt &receipt) {
    NSString *session = StringValue(receipt.session);
    return WCRMessageBlockEnabled() && WCRMessageBlockIsSessionBlocked(session) &&
        WCRMessageBlockTypeIsSelectedForSession(session,
            receipt.kind == ReceiptKind::Transfer
                ? kWCRMessageBlockTypeTransfer : kWCRMessageBlockTypeRedPacket);
}

BOOL Fresh(const MessageSnapshot &snapshot) {
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    const int64_t enabled = gEnabledAt.load(std::memory_order_acquire);
    return snapshot.created > 0 && snapshot.created <= now + 2 &&
        now - static_cast<int64_t>(snapshot.created) <= kFreshSeconds &&
        static_cast<int64_t>(snapshot.created) >= enabled;
}

int64_t MonotonicSeconds() {
    return std::chrono::duration_cast<std::chrono::seconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}

void ResetSeen() {
    gSeen = nil;
    gSeenTimes = nil;
}

void PruneSeen() {
    if (!gSeen) return;
    const int64_t now = MonotonicSeconds();
    while (gSeen.count > 0) {
        NSString *oldest = gSeen.firstObject;
        NSNumber *added = oldest ? gSeenTimes[oldest] : nil;
        if (added && now - added.longLongValue < kSeenRetentionSeconds) break;
        if (!oldest) break;
        [gSeen removeObjectAtIndex:0];
        [gSeenTimes removeObjectForKey:oldest];
    }
}

bool Remember(NSString *key) {
    if (!gSeen) {
        gSeen = [NSMutableOrderedSet orderedSet];
        gSeenTimes = [NSMutableDictionary dictionary];
    }
    PruneSeen();
    if ([gSeen containsObject:key]) return false;
    if (gSeen.count >= kMaxSeen) return false;
    [gSeen addObject:key];
    gSeenTimes[key] = @(MonotonicSeconds());
    return true;
}

NSString *SeenKey(const Receipt &receipt) {
    NSString *account = StringValue(receipt.account);
    NSString *session = StringValue(receipt.session);
    if (receipt.kind == ReceiptKind::Transfer) {
        return [NSString stringWithFormat:@"t:%@:%@:%@", account, session,
            StringValue(receipt.transferID)];
    }
    return [NSString stringWithFormat:@"r:%@:%@:%@", account, session,
        StringValue(receipt.sendID)];
}

void SetPacketStatus(const char *status) {
    gPacketStatus = status ? StringValue(status) : nil;
}

void SetTransferStatus(const char *status) {
    gTransferStatus = status ? StringValue(status) : nil;
}

void RetireAttempt(const std::shared_ptr<Attempt> &attempt) {
    if (!attempt) return;
    std::shared_ptr<Attempt> held = attempt;
    gRetiredAttempts.push_back(held);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        auto found = std::find(gRetiredAttempts.begin(), gRetiredAttempts.end(), held);
        if (found != gRetiredAttempts.end()) gRetiredAttempts.erase(found);
    });
}

bool AnyTransfersEnabled() {
    return gPrivateTransfers.load(std::memory_order_acquire) ||
           gGroupTransfers.load(std::memory_order_acquire);
}

bool TransferEnabled(const Receipt &receipt) {
    return receipt.group ? gGroupTransfers.load(std::memory_order_acquire)
                         : gPrivateTransfers.load(std::memory_order_acquire);
}

bool TransferBindingMatches(NSString *account, bool group) {
    std::lock_guard<std::mutex> lock(gTransferAccountMutex);
    NSData *bound = group ? gGroupTransferAccount : gPrivateTransferAccount;
    return bound.length && ConstantTimeEqual(bound, AccountToken(account));
}

bool AnyTransferBindingMatches(NSString *account) {
    std::lock_guard<std::mutex> lock(gTransferAccountMutex);
    NSData *token = AccountToken(account);
    if (!token.length) return false;
    return (gPrivateTransfers.load(std::memory_order_acquire) &&
            gPrivateTransferAccount.length &&
            ConstantTimeEqual(gPrivateTransferAccount, token)) ||
           (gGroupTransfers.load(std::memory_order_acquire) &&
            gGroupTransferAccount.length &&
            ConstantTimeEqual(gGroupTransferAccount, token));
}

bool Eligible(const std::shared_ptr<Attempt> &attempt) {
    const NativeProfile *profile = ActiveNativeProfile();
    if (!profile || !attempt || attempt->generation != gGeneration.load(std::memory_order_acquire)) {
        return false;
    }
    const Receipt &receipt = attempt->receipt;
    NSString *account = StringValue(receipt.account);
    if (gAccountBlocked || gConfiguredAccount.empty() ||
        receipt.account != gConfiguredAccount ||
        !account.length || CurrentAccount() != receipt.account) return false;
    if (receipt.kind == ReceiptKind::Transfer) {
        if (!TransferEnabled(receipt) ||
            !TransferBindingMatches(account, receipt.group)) return false;
        const int64_t now = static_cast<int64_t>(std::time(nullptr));
        if (now - static_cast<int64_t>(attempt->created) > kFreshSeconds ||
            (receipt.expiresAt && now >= receipt.expiresAt)) return false;
    } else {
        const bool enabled = receipt.group ? gGroupChats.load(std::memory_order_acquire)
                                           : gPrivateChats.load(std::memory_order_acquire);
        const int64_t now = static_cast<int64_t>(std::time(nullptr));
        if (!enabled || now - static_cast<int64_t>(attempt->created) > kFreshSeconds) {
            return false;
        }
    }
    return !Blocked(receipt);
}

void CancelCurrentPacket(const char *status);
void WCRAutoReceivePump(void);

void FinishPacket(const std::shared_ptr<Attempt> &attempt, const char *status) {
    if (!attempt || attempt->stage == PacketStage::Done) return;
    attempt->stage = PacketStage::Done;
    attempt->subscription = {};
    RetireAttempt(attempt);
    SetPacketStatus(status);
    if (gCurrent == attempt) {
        gCurrent.reset();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            WCRAutoReceivePump();
        });
    }
}

void SchedulePacketTimeout(const std::shared_ptr<Attempt> &attempt,
                           PacketStage expectedStage) {
    std::shared_ptr<Attempt> held = attempt;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kRequestTimeoutSeconds * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        if (gCurrent == held && held->stage == expectedStage) {
            FinishPacket(held, "请求超时，已跳过且不会重试");
        }
    });
}

void HandlePacketReply(const std::shared_ptr<Attempt> &attempt,
                       const std::shared_ptr<void> &response, bool opening);

void RequestPacket(const std::shared_ptr<Attempt> &attempt, bool opening,
                   const std::string &timing) {
    const NativeProfile *profile = ActiveNativeProfile();
    const uintptr_t slide = ActiveSlide();
    if (!profile || !attempt || !attempt->display || !attempt->service) {
        FinishPacket(attempt, "红包服务不可用，已跳过");
        return;
    }
    try {
        NativeTask task{};
        if (opening) {
            auto open = reinterpret_cast<OpenFn>(slide + profile->openService);
            task = open(attempt->service.get(), attempt->display->bytes, &timing);
        } else {
            auto receive = reinterpret_cast<ReceiveFn>(slide + profile->receiveService);
            task = receive(attempt->service.get(), attempt->display->bytes);
        }
        SuccessCallback success =
            [attempt, opening](const std::shared_ptr<void> &response) {
                std::shared_ptr<void> held = response;
                std::shared_ptr<Attempt> heldAttempt = attempt;
                dispatch_async(dispatch_get_main_queue(), ^{
                    HandlePacketReply(heldAttempt, held, opening);
                });
            };
        ErrorCallback failure = [attempt, opening] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                const PacketStage expected =
                    opening ? PacketStage::Opening : PacketStage::Receiving;
                if (gCurrent == heldAttempt && heldAttempt->stage == expected) {
                    FinishPacket(heldAttempt, "微信返回错误，已跳过且不会重试");
                }
            });
        };
        CompleteCallback complete = [] {};
        static const char functionName[] = "WCRefineAutoReceive";
        static const char fileName[] = "WCRAutoReceive.mm";
        SourceLocation location{functionName, fileName, 1, 0, 0};
        auto subscribe = reinterpret_cast<SubscribeFn>(slide + profile->subscribe);
        attempt->subscription = subscribe(&task, &success, &failure, &complete, &location);
        SchedulePacketTimeout(attempt, opening ? PacketStage::Opening : PacketStage::Receiving);
    } catch (...) {
        FinishPacket(attempt, "原生红包调用失败，已跳过");
    }
}

void AcquirePacketService(const std::shared_ptr<Attempt> &attempt) {
    if (gCurrent != attempt || !Eligible(attempt)) {
        FinishPacket(attempt, "红包状态已变化，已跳过");
        return;
    }
    std::shared_ptr<void> service;
    try {
        service = CurrentService();
    } catch (...) {
        FinishPacket(attempt, "无法连接红包服务，已跳过");
        return;
    }
    if (service) {
        attempt->service = std::move(service);
        attempt->stage = PacketStage::Receiving;
        RequestPacket(attempt, false, "");
        return;
    }
    if (attempt->serviceRetries >= kMaxServiceRetries) {
        FinishPacket(attempt, "红包服务尚未就绪，已跳过");
        return;
    }
    ++attempt->serviceRetries;
    SetPacketStatus("等待红包服务就绪");
    if (gPending.size() >= kMaxPendingPackets) {
        FinishPacket(attempt, "待处理红包过多，已跳过");
        return;
    }
    gCurrent.reset();
    gPending.push_back(attempt);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kServiceRetryDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        WCRAutoReceivePump();
    });
}

void WCRAutoReceivePump(void) {
    if (gCurrent || gPending.empty() ||
        (!gPrivateChats.load(std::memory_order_acquire) &&
         !gGroupChats.load(std::memory_order_acquire))) {
        return;
    }
    gCurrent = gPending.front();
    gPending.pop_front();
    std::shared_ptr<Attempt> attempt = gCurrent;
    if (attempt->serviceRetries > 0) {
        AcquirePacketService(attempt);
        return;
    }
    SetPacketStatus("正在后台请求新红包");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kFirstRequestDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (gCurrent != attempt || !Eligible(attempt)) {
            FinishPacket(attempt, "红包状态已变化，已跳过");
            return;
        }
        AcquirePacketService(attempt);
    });
}

bool ReadResponseString(const void *result, size_t offset, size_t limit,
                        std::string &out) {
    return ReadLibcppString(static_cast<const uint8_t *>(result) + offset, limit, out);
}

void HandlePacketReply(const std::shared_ptr<Attempt> &attempt,
                       const std::shared_ptr<void> &response, bool opening) {
    @autoreleasepool {
        if (!attempt || attempt->stage == PacketStage::Done) return;
        const PacketStage expected =
            opening ? PacketStage::Opening : PacketStage::Receiving;
        if (attempt->stage != expected || gCurrent != attempt) return;
        if (!response || !Eligible(attempt)) {
            FinishPacket(attempt, "红包状态已变化，已跳过");
            return;
        }
        const NativeProfile *profile = ActiveNativeProfile();
        if (!profile) {
            FinishPacket(attempt, "红包接口不可用，已跳过");
            return;
        }
        static DynamicCastFn dynamicCast =
            reinterpret_cast<DynamicCastFn>(dlsym(RTLD_DEFAULT, "__dynamic_cast"));
        if (!dynamicCast) {
            FinishPacket(attempt, "微信运行时缺少类型校验，已跳过");
            return;
        }
        void *result = dynamicCast(response.get(),
            reinterpret_cast<void *>(ActiveSlide() + profile->rttiBase),
            reinterpret_cast<void *>(ActiveSlide() +
                (opening ? profile->rttiOpen : profile->rttiReceive)), 0);
        const size_t required = opening ? 0xB8 : 0x148;
        uint8_t first = 0;
        uint8_t last = 0;
        if (!result ||
            !ReadBytes(result, &first, sizeof(first)) ||
            !ReadBytes(static_cast<const uint8_t *>(result) + required - 1,
                       &last, sizeof(last))) {
            FinishPacket(attempt, "红包回包不可读，已跳过");
            return;
        }
        int32_t retcode = 0;
        uint8_t isSender = 0;
        int32_t receiveStatus = 0;
        int32_t hbStatus = 0;
        int32_t hbType = 0;
        std::string sendID;
        if (!ReadValue(static_cast<const uint8_t *>(result) + 0x08, retcode) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x58, isSender) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x78, receiveStatus) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x7C, hbStatus) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x98, hbType) ||
            !ReadResponseString(result, 0x28, 256, sendID) ||
            sendID != attempt->receipt.sendID) {
            FinishPacket(attempt, "红包回包与当前消息不匹配，已跳过");
            return;
        }
        if (opening) {
            const bool received = retcode == 0 && receiveStatus == 2;
            FinishPacket(attempt, received ? "已领取红包" : "微信未确认领取，已跳过");
            return;
        }
        std::string timing;
        const bool valid = retcode == 0 && !isSender && receiveStatus == 0 &&
            (hbStatus == 2 || hbStatus == 3) && (hbType == 0 || hbType == 1 || hbType == 3) &&
            ReadResponseString(result, 0x130, 4096, timing) && !timing.empty();
        if (!valid || !Eligible(attempt)) {
            FinishPacket(attempt, "红包当前不可领取，已跳过");
            return;
        }
        attempt->stage = PacketStage::Opening;
        attempt->subscription = {};
        SetPacketStatus("正在后台拆开红包");
        RequestPacket(attempt, true, timing);
    }
}

void CancelCurrentPacket(const char *status) {
    if (gCurrent) {
        auto current = gCurrent;
        gCurrent.reset();
        if (current->stage != PacketStage::Done) {
            current->stage = PacketStage::Done;
            current->subscription = {};
            RetireAttempt(current);
            if (status) SetPacketStatus(status);
        }
    }
    gPending.clear();
}

void PumpTransfer(void);

void FinishTransfer(const std::shared_ptr<Attempt> &attempt, const char *status) {
    if (!attempt || attempt->transferStage == TransferStage::Done) return;
    const bool currentGeneration =
        attempt->generation == gGeneration.load(std::memory_order_acquire) &&
        TransferEnabled(attempt->receipt);
    attempt->transferStage = TransferStage::Done;
    attempt->subscription = {};
    RetireAttempt(attempt);
    if (currentGeneration && status) SetTransferStatus(status);
    if (gTransferCurrent == attempt) {
        gTransferCurrent.reset();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            PumpTransfer();
        });
    }
}

void ScheduleTransferTimeout(const std::shared_ptr<Attempt> &attempt) {
    std::shared_ptr<Attempt> held = attempt;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 250 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        if (gTransferCurrent == held &&
            held->transferStage == TransferStage::Running) {
            FinishTransfer(held, "转账确认超时，请手动查看且不会重试");
        }
    });
}

bool TransferResponseConfirmed(const NativeProfile &profile,
                               const std::shared_ptr<void> &response) {
    if (!profile.transferResultCgiCodeOffset || !profile.transferResultRetcodeOffset ||
        !response || !response.get()) {
        return false;
    }
    const auto *payload = static_cast<const uint8_t *>(response.get());
    int32_t cgiCode = -1;
    std::string retcode;
    return ReadValue(payload + profile.transferResultCgiCodeOffset, cgiCode) &&
        ReadLibcppString(payload + profile.transferResultRetcodeOffset, 16, retcode) &&
        cgiCode == 0 && retcode == "0";
}

void SubmitTransfer(const std::shared_ptr<Attempt> &attempt) {
    const NativeProfile *profile = ActiveNativeProfile();
    const uintptr_t slide = ActiveSlide();
    if (!profile || !profile->transferTask || !profile->transferSubscribe || !attempt) {
        FinishTransfer(attempt, "当前构建不支持后台转账");
        return;
    }
    if (!Eligible(attempt)) {
        FinishTransfer(attempt, "转账状态已变化，已跳过");
        return;
    }
    try {
        attempt->service = CurrentService();
        if (!attempt->service) {
            if (attempt->serviceRetries < kMaxServiceRetries) {
                ++attempt->serviceRetries;
                SetTransferStatus("等待转账服务就绪");
                if (gTransferPending.size() >= kMaxPendingTransfers) {
                    FinishTransfer(attempt, "待处理转账过多，已跳过");
                    return;
                }
                gTransferCurrent.reset();
                gTransferPending.push_back(attempt);
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             kServiceRetryDelayMilliseconds * NSEC_PER_MSEC),
                               dispatch_get_main_queue(), ^{
                    PumpTransfer();
                });
                return;
            }
            FinishTransfer(attempt, "转账服务尚未就绪，已跳过");
            return;
        }
        auto info = std::make_shared<TransferInfoObject>(*profile, attempt->receipt);
        attempt->transferInfo = info;
        const auto *input = reinterpret_cast<const std::shared_ptr<void> *>(&info);
        auto makeTask = reinterpret_cast<TransferTaskFn>(slide + profile->transferTask);
        NativeTask task = makeTask(attempt->service.get(), input,
                                   &attempt->receipt.session);
        if (!task.callable) {
            FinishTransfer(attempt, "无法创建转账任务，已跳过");
            return;
        }
        SuccessCallback success = [attempt, profile](const std::shared_ptr<void> &response) {
            const bool confirmed = TransferResponseConfirmed(*profile, response);
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (gTransferCurrent == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    FinishTransfer(heldAttempt, confirmed
                        ? "已确认收款转账，请以微信结果为准"
                        : "微信未确认收款，请手动查看且不会重试");
                }
            });
        };
        ErrorCallback failure = [attempt] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (gTransferCurrent == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    FinishTransfer(heldAttempt, "转账确认失败，请手动查看且不会重试");
                }
            });
        };
        CompleteCallback complete = [attempt] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                if (gTransferCurrent == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    FinishTransfer(heldAttempt, "转账任务已结束，请手动查看");
                }
            });
        };
        static const char functionName[] = "WCRefineAutoTransfer";
        static const char fileName[] = "WCRAutoReceive.mm";
        SourceLocation location{functionName, fileName, 1, 0, 0};
        auto subscribe =
            reinterpret_cast<SubscribeFn>(slide + profile->transferSubscribe);
        attempt->transferStage = TransferStage::Running;
        attempt->subscription =
            subscribe(&task, &success, &failure, &complete, &location);
        ScheduleTransferTimeout(attempt);
    } catch (...) {
        FinishTransfer(attempt, "原生转账任务失败，请手动查看");
    }
}

void PumpTransfer(void) {
    if (gTransferCurrent || gTransferPending.empty() ||
        !AnyTransfersEnabled()) {
        return;
    }
    gTransferCurrent = gTransferPending.front();
    gTransferPending.pop_front();
    std::shared_ptr<Attempt> attempt = gTransferCurrent;
    if (attempt->serviceRetries > 0) {
        SubmitTransfer(attempt);
        return;
    }
    SetTransferStatus("正在后台提交转账确认");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kFirstRequestDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        if (gTransferCurrent != attempt) return;
        SubmitTransfer(attempt);
    });
}

void ScheduleTransfer(const std::shared_ptr<Attempt> &attempt) {
    const NativeProfile *profile = ActiveNativeProfile();
    if (!profile || !profile->transferTask || !profile->transferSubscribe ||
        gTransferPending.size() >= kMaxPendingTransfers) {
        SetTransferStatus("待处理转账过多，已跳过");
        return;
    }
    gTransferPending.push_back(attempt);
    if (!gTransferCurrent) PumpTransfer();
}

void CancelPendingTransfers(void) {
    gTransferPending.clear();
}

void ClearAutoReceivePreferences(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:kWCRRedPacketPrivateKey];
    [defaults removeObjectForKey:kWCRRedPacketGroupKey];
    [defaults removeObjectForKey:kWCRTransferAccountKey];
    [defaults removeObjectForKey:kWCRTransferPrivateAccountKey];
    [defaults removeObjectForKey:kWCRTransferGroupAccountKey];
}

void EnforceConfiguredAccount(const std::string &account) {
    if (account.empty() || gAccountBlocked) return;
    if (gConfiguredAccount.empty()) {
        gConfiguredAccount = account;
        const bool bindingMismatch =
            (gPrivateTransfers.load(std::memory_order_acquire) &&
             !TransferBindingMatches(StringValue(account), false)) ||
            (gGroupTransfers.load(std::memory_order_acquire) &&
             !TransferBindingMatches(StringValue(account), true));
        if (bindingMismatch) {
            ClearAutoReceivePreferences();
            WCRAutoReceiveConfigure(nullptr, NO, NO, nil, nil, nil);
        }
        return;
    }
    if (account == gConfiguredAccount) return;
    ClearAutoReceivePreferences();
    WCRAutoReceiveConfigure(nullptr, NO, NO, nil, nil, nil);
}

void CheckAccountBinding(void) {
    if (gAccountBlocked ||
        (!gPrivateChats.load(std::memory_order_acquire) &&
         !gGroupChats.load(std::memory_order_acquire) &&
         !AnyTransfersEnabled())) {
        return;
    }
    std::string account = CurrentAccount();
    if (!account.empty()) EnforceConfiguredAccount(account);
}

void StartAccountMonitor(void) {
    if (gAccountTimer) return;
    dispatch_source_t timer =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                              NSEC_PER_SEC, NSEC_PER_SEC / 5);
    dispatch_source_set_event_handler(timer, ^{
        CheckAccountBinding();
    });
    gAccountTimer = timer;
    dispatch_resume(timer);
}

void StopAccountMonitor(void) {
    if (!gAccountTimer) return;
    dispatch_source_cancel(gAccountTimer);
    gAccountTimer = nil;
}

void HandleSnapshot(const std::shared_ptr<MessageSnapshot> &snapshot,
                    const std::shared_ptr<DisplayStorage> &display) {
    @autoreleasepool {
        if (!snapshot || snapshot->generation != gGeneration.load(std::memory_order_acquire) ||
            !ActiveNativeProfile() || !Fresh(*snapshot)) {
            return;
        }
        const bool anyPacket = gPrivateChats.load(std::memory_order_acquire) ||
                               gGroupChats.load(std::memory_order_acquire);
        const bool anyTransfer = AnyTransfersEnabled();
        if (!anyPacket && !anyTransfer) return;
        std::string account = CurrentAccount();
        if (gAccountBlocked || account.empty() ||
            account == snapshot->from || account == snapshot->sender ||
            account != snapshot->to) {
            return;
        }
        if (gConfiguredAccount.empty()) {
            gConfiguredAccount = account;
        } else if (account != gConfiguredAccount) {
            EnforceConfiguredAccount(account);
            return;
        }
        Receipt receipt;
        BOOL parsed = NO;
        @try {
            parsed = ParseReceipt(*snapshot, StringValue(account), receipt);
        } @catch (NSException *exception) {
            (void)exception;
            return;
        }
        if (!parsed) return;
        const bool transfer = receipt.kind == ReceiptKind::Transfer;
        const bool group = receipt.group;
        const uint64_t capturedEpoch = transfer
            ? (group ? snapshot->groupTransferEpoch : snapshot->privateTransferEpoch)
            : (group ? snapshot->groupPacketEpoch : snapshot->privatePacketEpoch);
        const uint64_t currentEpoch = transfer
            ? (group ? gGroupTransfersEpoch.load(std::memory_order_acquire)
                     : gPrivateTransfersEpoch.load(std::memory_order_acquire))
            : (group ? gGroupPacketsEpoch.load(std::memory_order_acquire)
                     : gPrivatePacketsEpoch.load(std::memory_order_acquire));
        if (capturedEpoch != currentEpoch) return;
        if (receipt.kind == ReceiptKind::Transfer) {
            if (!anyTransfer || !TransferEnabled(receipt) ||
                !TransferBindingMatches(StringValue(account), receipt.group)) return;
        } else if (receipt.kind == ReceiptKind::RedPacket) {
            if (!display ||
                (!receipt.group && !gPrivateChats.load(std::memory_order_acquire)) ||
                (receipt.group && !gGroupChats.load(std::memory_order_acquire))) {
                return;
            }
        } else {
            return;
        }
        if (Blocked(receipt)) return;
        NSString *key = SeenKey(receipt);
        if (gSeen && [gSeen containsObject:key]) return;
        if (!Remember(key)) {
            if (receipt.kind == ReceiptKind::Transfer) {
                SetTransferStatus("去重记录已满，请重新开启自动接收");
            } else {
                SetPacketStatus("去重记录已满，请重新开启自动领取");
            }
            return;
        }
        auto attempt = std::make_shared<Attempt>();
        attempt->receipt = std::move(receipt);
        attempt->generation = gGeneration.load(std::memory_order_acquire);
        attempt->created = snapshot->created;
        attempt->display = display;
        if (attempt->receipt.kind == ReceiptKind::Transfer) {
            ScheduleTransfer(attempt);
            return;
        }
        if (gPending.size() >= kMaxPendingPackets) {
            SetPacketStatus("待处理红包过多，已跳过");
            return;
        }
        gPending.push_back(attempt);
        if (!gCurrent) WCRAutoReceivePump();
    }
}

}

BOOL WCRAutoReceiveSupportsProfile(const WCRPatchProfile *profile) {
    if (!profile || !profile->buildVersion ||
        !WCRMessageCaptureSupportsProfile(profile) ||
        !profile->messageCreateTimeSecOffset || !profile->messageServerIDOffset ||
        !profile->messageTypeOffset || !profile->messageContentOffset) return NO;
    const NativeProfile *native = ProfileForBuild(profile->buildVersion);
    return native && native->receiveService && native->openService &&
        native->messageToDisplay && native->displayDestroy;
}

BOOL WCRTransferReceiveSupportsProfile(const WCRPatchProfile *profile) {
    if (!WCRAutoReceiveSupportsProfile(profile)) return NO;
    const NativeProfile *native = ProfileForBuild(profile->buildVersion);
    return native && native->transferTask != 0 && native->transferSubscribe != 0;
}

NSData *WCRTransferAccountToken(void) {
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(nil);
    if (!profile || !PrepareRuntime(profile->buildVersion, profile, nil)) return nil;
    return AccountToken(StringValue(CurrentAccount()));
}

BOOL WCRAutoReceiveConfigure(const WCRPatchProfile *profile, BOOL privatePackets,
                             BOOL groupPackets, NSData *privateTransferAccount,
                             NSData *groupTransferAccount,
                             NSError **error) {
    if (!NSThread.isMainThread) {
        if (error) *error = ReceiveError(@"自动收款配置必须在主线程更新");
        return NO;
    }
    if (!privatePackets && !groupPackets &&
        !privateTransferAccount.length && !groupTransferAccount.length) {
        bool alreadyDisabled = false;
        {
            std::lock_guard<std::mutex> lock(gTransferAccountMutex);
            alreadyDisabled = !gPrivateChats.load(std::memory_order_acquire) &&
                !gGroupChats.load(std::memory_order_acquire) &&
                !gPrivateTransfers.load(std::memory_order_acquire) &&
                !gGroupTransfers.load(std::memory_order_acquire) &&
                gPrivateTransferAccount == nil && gGroupTransferAccount == nil &&
                gAccountTimer == nil &&
                !gAccountBlocked && gConfiguredAccount.empty();
        }
        if (alreadyDisabled) return YES;
        StopAccountMonitor();
        gGeneration.fetch_add(1, std::memory_order_acq_rel);
        CancelCurrentPacket("自动收款已关闭");
        CancelPendingTransfers();
        if (gTransferCurrent) FinishTransfer(gTransferCurrent, nullptr);
        gPrivateChats.store(false, std::memory_order_release);
        gGroupChats.store(false, std::memory_order_release);
        {
            std::lock_guard<std::mutex> lock(gTransferAccountMutex);
            gPrivateTransferAccount = nil;
            gGroupTransferAccount = nil;
        }
        gPrivateTransfers.store(false, std::memory_order_release);
        gGroupTransfers.store(false, std::memory_order_release);
        gPrivatePacketsEpoch.fetch_add(1, std::memory_order_acq_rel);
        gGroupPacketsEpoch.fetch_add(1, std::memory_order_acq_rel);
        gPrivateTransfersEpoch.fetch_add(1, std::memory_order_acq_rel);
        gGroupTransfersEpoch.fetch_add(1, std::memory_order_acq_rel);
        gPacketStatus = nil;
        gTransferStatus = nil;
        ResetSeen();
        gAccountBlocked = false;
        gConfiguredAccount.clear();
        return YES;
    }
    if (!profile || !WCRAutoReceiveSupportsProfile(profile)) {
        if (error) *error = ReceiveError(@"当前微信构建不支持原生后台收款");
        return NO;
    }
    const BOOL transferSupported = WCRTransferReceiveSupportsProfile(profile);
    if (!transferSupported) {
        privateTransferAccount = nil;
        groupTransferAccount = nil;
    }
    const NativeProfile *native = ProfileForBuild(profile->buildVersion);
    bool sameConfiguration = false;
    if (gRuntimePrepared.load(std::memory_order_acquire) &&
        gNativeProfile.load(std::memory_order_acquire) == native &&
        gPrivateChats.load(std::memory_order_acquire) == privatePackets &&
        gGroupChats.load(std::memory_order_acquire) == groupPackets) {
        std::lock_guard<std::mutex> lock(gTransferAccountMutex);
        const bool privateMatches = privateTransferAccount.length
            ? (gPrivateTransfers.load(std::memory_order_acquire) &&
               [gPrivateTransferAccount isEqualToData:privateTransferAccount])
            : !gPrivateTransfers.load(std::memory_order_acquire);
        const bool groupMatches = groupTransferAccount.length
            ? (gGroupTransfers.load(std::memory_order_acquire) &&
               [gGroupTransferAccount isEqualToData:groupTransferAccount])
            : !gGroupTransfers.load(std::memory_order_acquire);
        sameConfiguration = privateMatches && groupMatches;
    }
    if (sameConfiguration) {
        StartAccountMonitor();
        return YES;
    }
    if (!PrepareRuntime(profile->buildVersion, profile, error)) {
        gInitFailure = error && *error ? [*error localizedDescription] : nil;
        return NO;
    }
    NSString *currentAccount = StringValue(CurrentAccount());
    NSData *currentToken = currentAccount.length ? AccountToken(currentAccount) : nil;
    if (currentToken.length) {
        const bool bindingMismatch =
            (privateTransferAccount.length &&
             ![privateTransferAccount isEqualToData:currentToken]) ||
            (groupTransferAccount.length &&
             ![groupTransferAccount isEqualToData:currentToken]);
        if (bindingMismatch) {
            ClearAutoReceivePreferences();
            privatePackets = NO;
            groupPackets = NO;
            privateTransferAccount = nil;
            groupTransferAccount = nil;
            return WCRAutoReceiveConfigure(nullptr, NO, NO, nil, nil, nil);
        }
    }
    const bool canUpdateInPlace =
        gRuntimePrepared.load(std::memory_order_acquire) &&
        gNativeProfile.load(std::memory_order_acquire) == native &&
        !gAccountBlocked && gAccountTimer != nil;
    if (canUpdateInPlace) {
        const bool oldPrivatePackets =
            gPrivateChats.load(std::memory_order_acquire);
        const bool oldGroupPackets =
            gGroupChats.load(std::memory_order_acquire);
        const bool oldPrivateTransfers =
            gPrivateTransfers.load(std::memory_order_acquire);
        const bool oldGroupTransfers =
            gGroupTransfers.load(std::memory_order_acquire);
        const bool privateTransferEnabled =
            transferSupported && privateTransferAccount.length != 0;
        const bool groupTransferEnabled =
            transferSupported && groupTransferAccount.length != 0;
        bool privateTokenChanged = false;
        bool groupTokenChanged = false;
        {
            std::lock_guard<std::mutex> lock(gTransferAccountMutex);
            privateTokenChanged = privateTransferEnabled
                ? (!gPrivateTransferAccount ||
                   ![gPrivateTransferAccount isEqualToData:privateTransferAccount])
                : (gPrivateTransferAccount != nil);
            groupTokenChanged = groupTransferEnabled
                ? (!gGroupTransferAccount ||
                   ![gGroupTransferAccount isEqualToData:groupTransferAccount])
                : (gGroupTransferAccount != nil);
            gPrivateTransferAccount = [privateTransferAccount copy];
            gGroupTransferAccount = [groupTransferAccount copy];
        }
        const bool invalidatePrivate = oldPrivateTransfers && privateTokenChanged;
        const bool invalidateGroup = oldGroupTransfers && groupTokenChanged;
        gPrivateChats.store(privatePackets, std::memory_order_release);
        gGroupChats.store(groupPackets, std::memory_order_release);
        gPrivateTransfers.store(privateTransferEnabled, std::memory_order_release);
        gGroupTransfers.store(groupTransferEnabled, std::memory_order_release);
        if (oldPrivatePackets != privatePackets) {
            gPrivatePacketsEpoch.fetch_add(1, std::memory_order_acq_rel);
        }
        if (oldGroupPackets != groupPackets) {
            gGroupPacketsEpoch.fetch_add(1, std::memory_order_acq_rel);
        }
        if (oldPrivateTransfers != privateTransferEnabled || privateTokenChanged) {
            gPrivateTransfersEpoch.fetch_add(1, std::memory_order_acq_rel);
        }
        if (oldGroupTransfers != groupTransferEnabled || groupTokenChanged) {
            gGroupTransfersEpoch.fetch_add(1, std::memory_order_acq_rel);
        }

        if (gCurrent &&
            !(gCurrent->receipt.group ? groupPackets : privatePackets)) {
            FinishPacket(gCurrent, nullptr);
        }
        std::deque<std::shared_ptr<Attempt>> keptPackets;
        for (const auto &pending : gPending) {
            if (pending->receipt.group ? groupPackets : privatePackets) {
                keptPackets.push_back(pending);
            }
        }
        gPending.swap(keptPackets);

        const auto invalidTransfer = [&](const std::shared_ptr<Attempt> &attempt) {
            return attempt->receipt.group ? invalidateGroup : invalidatePrivate;
        };
        if (gTransferCurrent && invalidTransfer(gTransferCurrent)) {
            FinishTransfer(gTransferCurrent, nullptr);
        }
        std::deque<std::shared_ptr<Attempt>> keptTransfers;
        for (const auto &pending : gTransferPending) {
            if (!invalidTransfer(pending)) keptTransfers.push_back(pending);
        }
        gTransferPending.swap(keptTransfers);

        if (!gCurrent && !gPending.empty() &&
            (gPrivateChats.load(std::memory_order_acquire) ||
             gGroupChats.load(std::memory_order_acquire))) {
            WCRAutoReceivePump();
        }
        if (!gTransferCurrent && !gTransferPending.empty() && AnyTransfersEnabled()) {
            PumpTransfer();
        }
        StartAccountMonitor();
        return YES;
    }
    gInitFailure = nil;
    gGeneration.fetch_add(1, std::memory_order_acq_rel);
    CancelCurrentPacket("自动处理配置已更新");
    CancelPendingTransfers();
    if (gTransferCurrent) FinishTransfer(gTransferCurrent, nullptr);
    gAccountBlocked = false;
    gConfiguredAccount = CurrentAccount();
    gEnabledAt.store(static_cast<int64_t>(std::time(nullptr)), std::memory_order_release);
    gPrivateChats.store(privatePackets, std::memory_order_release);
    gGroupChats.store(groupPackets, std::memory_order_release);
    {
        std::lock_guard<std::mutex> lock(gTransferAccountMutex);
        gPrivateTransferAccount = [privateTransferAccount copy];
        gGroupTransferAccount = [groupTransferAccount copy];
    }
    const bool nativeTransfers =
        native && native->transferTask && native->transferSubscribe;
    gPrivateTransfers.store(nativeTransfers && privateTransferAccount.length != 0,
                            std::memory_order_release);
    gGroupTransfers.store(nativeTransfers && groupTransferAccount.length != 0,
                          std::memory_order_release);
    gPrivatePacketsEpoch.fetch_add(1, std::memory_order_acq_rel);
    gGroupPacketsEpoch.fetch_add(1, std::memory_order_acq_rel);
    gPrivateTransfersEpoch.fetch_add(1, std::memory_order_acq_rel);
    gGroupTransfersEpoch.fetch_add(1, std::memory_order_acq_rel);
    gPacketStatus = nil;
    gTransferStatus = nil;
    ResetSeen();
    StartAccountMonitor();
    return YES;
}

NSString *WCRAutoReceiveStatus(BOOL transfer) {
    const NativeProfile *profile = ActiveNativeProfile();
    if (!profile) return gInitFailure ?: @"正在等待原生收款接口就绪";
    if (!transfer) {
        if (!gPrivateChats.load() && !gGroupChats.load()) return @"自动领取已关闭";
        return gPacketStatus ?: @"等待后台新红包";
    }
    if (!AnyTransfersEnabled()) return @"自动接收已关闭";
    NSString *account = StringValue(CurrentAccount());
    if (!account.length) return @"等待微信登录状态";
    if (!AnyTransferBindingMatches(account)) {
        return @"已绑定其他微信账号，已跳过转账";
    }
    return gTransferStatus ?: @"等待后台新转账";
}

void WCRAutoReceiveObserveFinalizedObject(const void *object, uint32_t mode) {
    if (!object || mode != 1 || !ActiveNativeProfile()) return;
    const bool packets = gPrivateChats.load(std::memory_order_acquire) ||
                         gGroupChats.load(std::memory_order_acquire);
    const bool transfers = AnyTransfersEnabled();
    if (!packets && !transfers) return;
    @autoreleasepool {
        try {
            auto snapshot = std::make_shared<MessageSnapshot>();
            if (!CopySnapshot(object, *snapshot)) return;
            const bool packetWire = snapshot->wireType == 49 ||
                snapshot->wireType == 2001 ||
                snapshot->wireType == 436207665 ||
                snapshot->wireType == 469762097;
            const bool packetCandidate = packets && packetWire &&
                snapshot->content.find("<wcpayinfo") != std::string::npos &&
                snapshot->content.find("receivehongbao") != std::string::npos;
            const bool transferCandidate = transfers &&
                snapshot->content.find("<wcpayinfo") != std::string::npos &&
                snapshot->content.find("<transferid") != std::string::npos;
            if (!packetCandidate && !transferCandidate) return;
            std::shared_ptr<DisplayStorage> display;
            if (packetCandidate) {
                if (!ConvertMessage(object, display)) return;
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                HandleSnapshot(snapshot, display);
            });
        } catch (...) {
        }
    }
}

