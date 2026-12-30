#import "WCRAutoReceive.h"
#import "WCRConsole.h"
#include <vector>
#import "WCRLibcppString.h"
#import "WCRMessageBlock.h"
#import "WCRMessageCapture.h"
#import "WCRRecallNotify.h"
#import "WCRRedPacketGroupFilter.h"
#import "WCRTransferGroupFilter.h"

#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <objc/message.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdarg>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <string_view>
#include <sys/time.h>
#include <type_traits>

NSString *const kWCRRedPacketPrivateKey = @"WCRefineMacAutoRedPacketPrivateAccount";
NSString *const kWCRRedPacketGroupKey = @"WCRefineMacAutoRedPacketGroupAccount";
NSString *const kWCRTransferAccountKey = @"WCRefineMacAutoTransferAccount";
NSString *const kWCRTransferPrivateAccountKey = @"WCRefineMacAutoTransferPrivateAccount";
NSString *const kWCRTransferGroupAccountKey = @"WCRefineMacAutoTransferGroupAccount";
NSString *const kWCRAutoReceiveDelayKey = @"WCRefineMacAutoReceiveDelayMs";
NSString *const kWCRAutoReceivePacketReplyKey = @"WCRefineMacAutoReceiveRedPacketReplyText";
NSString *const kWCRAutoReceiveTransferReplyKey = @"WCRefineMacAutoReceiveTransferReplyText";
/// 旧版共用的自动回复键，仅用于一次性迁移。
static NSString *const kWCRAutoReceiveLegacyReplyKey = @"WCRefineMacAutoReceiveReplyText";
/// 旧版手动绑定账号键，已废弃，启动时清掉。
static NSString *const kWCRAutoReceiveLegacyManualAccountKey = @"WCRefineMacAutoReceiveManualAccount";

namespace {

constexpr int64_t kDefaultDelayMilliseconds = 300;
constexpr int64_t kMaximumDelayMilliseconds = 10000;
constexpr size_t kMaxReplyBytes = 200;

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
    NativeCheck checks[15];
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
        "270627",
        0x3c26774, 0x3b71948, 0x8365680, 0x47507c,
        0x3a1bba0, 0x3a1bba8, 0x592248,
        0x40e2e5c, 0x4147ff4,
        0x8377220, 0x85dd018, 0x85dd098,
        0x86177c0, 0x861e120, 0x3a1bb04, 0x58f240,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x40e2e5c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x4147ff4, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3c26774, {0xf0026f48, 0xf9414100, 0xd65f03c0}},
            {0x3b71948, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3a1bba0, {0xf9401c00, 0x17ffaae0, 0xf9401c00}},
            {0x3a1bba8, {0xf9401c00, 0x17ffaba4, 0xf9401c00}},
            {0x592248, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3a017a8, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3a0128c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3a1bb04, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x58f240, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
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
    {
        "270692",
        0x3d34e64, 0x3c71f50, 0x86c98c0, 0x48c8bc,
        0x3b190fc, 0x3b19104, 0x5a7e08,
        0x420471c, 0x4269f08,
        0x86db460, 0x8946bb0, 0x8946c30,
        0x8981aa8, 0x8988408, 0x3b19060, 0x5a4e00,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x420471c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x4269f08, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3d34e64, {0xf00282a8, 0xf9446100, 0xd65f03c0}},
            {0x3c71f50, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3b190fc, {0xf9401c00, 0x17ffaaa9, 0xf9401c00}},
            {0x3b19104, {0xf9401c00, 0x17ffab6d, 0xf9401c00}},
            {0x5a7e08, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3afec28, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3afe70c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3b19060, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x5a4e00, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        "270860",
        0x437bda4, 0x42b69dc, 0x8f9aaf8, 0x4c3efc,
        0x415f9fc, 0x415fa04, 0x6274c8,
        0x486e07c, 0x48d414c,
        0x8fc0c70, 0x9249038, 0x92490b8,
        0x92842d0, 0x928ac30, 0x415f960, 0x624480,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x486e07c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x48d414c, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x437bda4, {0xb0029928, 0xf9444100, 0xd65f03c0}},
            {0x42b69dc, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x415f9fc, {0xf9401c00, 0x17ffaad9, 0xf9401c00}},
            {0x415fa04, {0xf9401c00, 0x17ffab9d, 0xf9401c00}},
            {0x6274c8, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x41455e8, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x41450cc, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x415f960, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x624480, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        "270861",
        0x437f8a4, 0x42ba4dc, 0x8f82af8, 0x4c3f7c,
        0x41634fc, 0x4163504, 0x627548,
        0x48717fc, 0x48d78cc,
        0x8fa8c70, 0x9230da0, 0x9230e20,
        0x926c038, 0x9272998, 0x4163460, 0x624500,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x48717fc, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x48d78cc, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x437f8a4, {0xb0029848, 0xf9439100, 0xd65f03c0}},
            {0x42ba4dc, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x41634fc, {0xf9401c00, 0x17ffaad9, 0xf9401c00}},
            {0x4163504, {0xf9401c00, 0x17ffab9d, 0xf9401c00}},
            {0x627548, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x41490e8, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x4148bcc, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x4163460, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x624500, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
};
#else
constexpr NativeCheck IntelEntry(uintptr_t address) {
    return {address, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54}};
}

constexpr NativeCheck IntelTransferField(uintptr_t address, uint16_t offset) {
    return {address, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8d, 0x87,
                      static_cast<uint8_t>(offset), static_cast<uint8_t>(offset >> 8), 0, 0, 0x5d}};
}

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
    {
        "270627",
        0x42b9610, 0x41ef1b0, 0x7e606d0, 0x4d5dc0,
        0x4074040, 0x4074050, 0x60d730,
        0x482e0a0, 0x48a5390,
        0x7e72270, 0x80d76a8, 0x80d7728,
        0x8111de8, 0x8118730, 0x4073fa0, 0x60a510,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            IntelEntry(0x482e0a0),
            {0x48a5390, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x89, 0xfb, 0x4c, 0x8b}},
            {0x42b9610, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x05, 0xc5, 0x37, 0x25, 0x04, 0x5d}},
            IntelEntry(0x41ef1b0),
            {0x4074040, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0xf2, 0x7e}},
            {0x4074050, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0x22, 0x82}},
            IntelEntry(0x60d730),
            {0x405bf40, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x48, 0x81, 0xec}},
            IntelEntry(0x405c280),
            {0x4073fa0, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x10, 0x48}},
            IntelEntry(0x60a510),
            IntelTransferField(0x49496c0, 0xd8),
            {0x4949710, {0x55, 0x48, 0x89, 0xe5, 0x8b, 0x87, 8, 1, 0, 0, 0x5d, 0xc3}},
            IntelTransferField(0x4949750, 0x180), IntelTransferField(0x4949760, 0x198),
        },
    },
    {
        "270692",
        0x43e54d0, 0x430a880, 0x81cede0, 0x4f0470,
        0x418cfa0, 0x418cfb0, 0x624d60,
        0x4970330, 0x49e7e70,
        0x81e0980, 0x844b700, 0x844b780,
        0x8486588, 0x848ced0, 0x418cf00, 0x621b40,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            IntelEntry(0x4970330),
            {0x49e7e70, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x89, 0xfb, 0x4c, 0x8b}},
            {0x43e54d0, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x05, 0xb5, 0xd2, 0x4a, 0x04, 0x5d}},
            IntelEntry(0x430a880),
            {0x418cfa0, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0xd2, 0x7d}},
            {0x418cfb0, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0x02, 0x81}},
            IntelEntry(0x624d60),
            {0x4174d80, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x48, 0x81, 0xec}},
            IntelEntry(0x41750c0),
            {0x418cf00, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x10, 0x48}},
            IntelEntry(0x621b40),
            IntelTransferField(0x4a8c270, 0xd8),
            {0x4a8c2c0, {0x55, 0x48, 0x89, 0xe5, 0x8b, 0x87, 8, 1, 0, 0, 0x5d, 0xc3}},
            IntelTransferField(0x4a8c300, 0x180), IntelTransferField(0x4a8c310, 0x198),
        },
    },
    {
        "270860",
        0x4af8230, 0x4a1a830, 0x8a3c060, 0x534c70,
        0x489f090, 0x489f0a0, 0x6bafa0,
        0x50abe50, 0x5124520,
        0x8a621d8, 0x8ce9a80, 0x8ce9b00,
        0x8d24ca8, 0x8d2b5f0, 0x489eff0, 0x6b7d70,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            IntelEntry(0x50abe50),
            {0x5124520, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x89, 0xfb, 0x4c, 0x8b}},
            {0x4af8230, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x05, 0xf5, 0xcb, 0x64, 0x04, 0x5d}},
            IntelEntry(0x4a1a830),
            {0x489f090, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0xd2, 0x7d}},
            {0x489f0a0, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0x02, 0x81}},
            IntelEntry(0x6bafa0),
            {0x4886e70, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x48, 0x81, 0xec}},
            IntelEntry(0x48871b0),
            {0x489eff0, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x10, 0x48}},
            IntelEntry(0x6b7d70),
            IntelTransferField(0x51c8e80, 0xd8),
            {0x51c8ed0, {0x55, 0x48, 0x89, 0xe5, 0x8b, 0x87, 8, 1, 0, 0, 0x5d, 0xc3}},
            IntelTransferField(0x51c8f10, 0x180), IntelTransferField(0x51c8f20, 0x198),
        },
    },
    {
        "270861",
        0x4afd550, 0x4a1fb50, 0x8a2a060, 0x534c70,
        0x48a43b0, 0x48a43c0, 0x6bafc0,
        0x50b0c00, 0x51292d0,
        0x8a501d8, 0x8cd77e8, 0x8cd7868,
        0x8d12a08, 0x8d19350, 0x48a4310, 0x6b7d90,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            IntelEntry(0x50b0c00),
            {0x51292d0, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x89, 0xfb, 0x4c, 0x8b}},
            {0x4afd550, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x05, 0x75, 0x47, 0x63, 0x04, 0x5d}},
            IntelEntry(0x4a1fb50),
            {0x48a43b0, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0xd2, 0x7d}},
            {0x48a43c0, {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x76, 0x38, 0x5d, 0xe9, 0x02, 0x81}},
            IntelEntry(0x6bafc0),
            {0x488c190, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x48, 0x81, 0xec}},
            IntelEntry(0x488c4d0),
            {0x48a4310, {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x10, 0x48}},
            IntelEntry(0x6b7d90),
            IntelTransferField(0x51cdc30, 0xd8),
            {0x51cdc80, {0x55, 0x48, 0x89, 0xe5, 0x8b, 0x87, 8, 1, 0, 0, 0x5d, 0xc3}},
            IntelTransferField(0x51cdcc0, 0x180), IntelTransferField(0x51cdcd0, 0x198),
        },
    },
};
#endif

struct ReceiptGate {
    std::atomic_bool enabled{false};
    std::atomic<uint64_t> epoch{0};
    int64_t enabledAtMs = 0;

    void set(bool active, int64_t nowMs) {
        if (active == enabled.load(std::memory_order_acquire)) return;
        enabledAtMs = active ? nowMs : 0;
        epoch.fetch_add(1, std::memory_order_acq_rel);
        enabled.store(active, std::memory_order_release);
    }

    bool accepts(uint64_t capturedEpoch, int64_t createdMs) const {
        return enabled.load(std::memory_order_acquire) &&
               epoch.load(std::memory_order_acquire) == capturedEpoch &&
               createdMs > enabledAtMs;
    }
};

struct Attempt;
struct ReceiptQueue {
    size_t capacity;
    std::deque<std::shared_ptr<Attempt>> pending;
    std::deque<std::shared_ptr<Attempt>> waiting;
    std::shared_ptr<Attempt> current;

    explicit ReceiptQueue(size_t limit) : capacity(limit) {}

    bool contains(NSString *key) const;
    void promote();
    void enqueue(const std::shared_ptr<Attempt> &attempt);
};

std::atomic<const WCRPatchProfile *> gPatchProfile{nullptr};
std::atomic<const NativeProfile *> gNativeProfile{nullptr};
std::atomic<uintptr_t> gSlide{0};
std::atomic<uint64_t> gGeneration{0};
ReceiptGate gPrivatePackets, gGroupPackets, gPrivateTransfers, gGroupTransfers;
NSData *gBoundAccountToken;
NSString *gPacketStatus;
NSString *gTransferStatus;
std::string gPacketStatusSession;
std::string gPacketStatusSender;
std::string gTransferStatusSession;
std::string gTransferStatusSender;
id gPrivateFriendStateObserver = nil;
id gRedPacketGroupFilterObserver = nil;
id gTransferGroupFilterObserver = nil;
NSMutableOrderedSet<NSString *> *gSeen;
NSMutableDictionary<NSString *, NSNumber *> *gSeenTimes;
ReceiptQueue gPackets(kMaxPendingPackets);
ReceiptQueue gPrivateQueue(kMaxPendingTransfers);
ReceiptQueue gGroupQueue(kMaxPendingTransfers);
std::deque<std::shared_ptr<Attempt>> gRetiredAttempts;
std::atomic_bool gRuntimePrepared{false};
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
    int64_t createdMs = 0;
    std::string from;
    std::string to;
    std::string sender;
    std::string session;
    std::string content;
    uint64_t privatePacketEpoch = 0;
    uint64_t groupPacketEpoch = 0;
    uint64_t privateTransferEpoch = 0;
    uint64_t groupTransferEpoch = 0;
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
    NSString *key = nil;
    uint64_t generation = 0;
    uint64_t epoch = 0;
    int64_t createdMs = 0;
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

static BOOL WCRAutoReceiveShouldConcealUsername(NSString * _Nullable username) {
    if (username.length == 0) return NO;
    Class cls = NSClassFromString(@"WCRPrivateFriendBridge");
    SEL sel = @selector(shouldConcealUsername:);
    if (!cls || ![cls respondsToSelector:sel]) return NO;
    return ((BOOL (*)(id, SEL, NSString *))objc_msgSend)(cls, sel, username);
}

static BOOL WCRAutoReceiveShouldConcealUTF8(const char * _Nullable bytes, size_t len) {
    if (!bytes || len == 0 || len > 256) return NO;
    NSString *s = [[NSString alloc] initWithBytes:bytes length:len encoding:NSUTF8StringEncoding];
    return WCRAutoReceiveShouldConcealUsername(s);
}

static BOOL WCRAutoReceiveShouldConcealStdString(const std::string &value) {
    return WCRAutoReceiveShouldConcealUTF8(value.data(), value.size());
}

static std::string TrimASCIIWhitespace(std::string_view value) {
    size_t start = 0;
    while (start < value.size()) {
        const unsigned char ch = static_cast<unsigned char>(value[start]);
        if (ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n') break;
        ++start;
    }
    size_t end = value.size();
    while (end > start) {
        const unsigned char ch = static_cast<unsigned char>(value[end - 1]);
        if (ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n') break;
        --end;
    }
    return std::string(value.substr(start, end - start));
}

static BOOL WCRAutoReceiveConcealsSnapshot(const MessageSnapshot &snapshot) {
    if (WCRAutoReceiveShouldConcealStdString(snapshot.from) ||
        WCRAutoReceiveShouldConcealStdString(snapshot.to) ||
        WCRAutoReceiveShouldConcealStdString(snapshot.session) ||
        WCRAutoReceiveShouldConcealStdString(snapshot.sender)) {
        return YES;
    }
    if (!snapshot.content.empty()) {
        const std::string &content = snapshot.content;
        const size_t colonPos = content.find(":\n");
        if (colonPos != std::string::npos && colonPos > 0 && colonPos < 128) {
            const size_t anglePos = content.find('<');
            if (anglePos == std::string::npos || colonPos < anglePos) {
                std::string prefix = TrimASCIIWhitespace(
                    std::string_view(content).substr(0, colonPos));
                if (!prefix.empty() && WCRAutoReceiveShouldConcealStdString(prefix)) {
                    return YES;
                }
            }
        }
        static constexpr std::string_view kFromOpen = "<fromusername>";
        static constexpr std::string_view kFromClose = "</fromusername>";
        const size_t openPos = content.find(kFromOpen);
        if (openPos != std::string::npos) {
            const size_t valueStart = openPos + kFromOpen.size();
            const size_t closePos = content.find(kFromClose, valueStart);
            if (closePos != std::string::npos && closePos > valueStart &&
                closePos - valueStart <= 256) {
                std::string fromUser = TrimASCIIWhitespace(
                    std::string_view(content).substr(valueStart, closePos - valueStart));
                static constexpr std::string_view kCdataOpen = "<![CDATA[";
                static constexpr std::string_view kCdataClose = "]]>";
                if (fromUser.size() >= kCdataOpen.size() + kCdataClose.size() &&
                    fromUser.compare(0, kCdataOpen.size(), kCdataOpen) == 0 &&
                    fromUser.compare(fromUser.size() - kCdataClose.size(),
                                     kCdataClose.size(), kCdataClose) == 0) {
                    fromUser = TrimASCIIWhitespace(std::string_view(fromUser).substr(
                        kCdataOpen.size(),
                        fromUser.size() - kCdataOpen.size() - kCdataClose.size()));
                }
                if (!fromUser.empty() && fromUser.size() <= 128 &&
                    WCRAutoReceiveShouldConcealStdString(fromUser)) {
                    return YES;
                }
            }
        }
    }
    return NO;
}

static BOOL WCRAutoReceiveConcealsReceipt(const Receipt &receipt) {
    return WCRAutoReceiveShouldConcealStdString(receipt.session) ||
           WCRAutoReceiveShouldConcealStdString(receipt.sender);
}

NSError *ReceiveError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.AutoReceive"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"自动收款错误"}];
}

/// 诊断日志：写入应用临时目录（沙箱内）的 wcrefine-autoreceive.log，方便排查自动收款链路。
void AutoLog(const char *format, ...) {
    static std::mutex mutex;
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"wcrefine-autoreceive.log"];
    });
    std::lock_guard<std::mutex> lock(mutex);
    FILE *file = fopen(path.UTF8String, "a");
    if (!file) return;
    struct timeval now = {};
    gettimeofday(&now, nullptr);
    fprintf(file, "[%lld.%03d] ", static_cast<long long>(now.tv_sec),
            static_cast<int>(now.tv_usec / 1000));
    va_list args;
    va_start(args, format);
    vfprintf(file, format, args);
    va_end(args);
    fputc('\n', file);
    fclose(file);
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

bool LooksLikeAccountID(const std::string &value) {
    if (value.size() < 5 || value.size() > 64) return false;
    for (unsigned char character : value) {
        if (!std::isalnum(character) && character != '_' && character != '-') return false;
    }
    return true;
}

/// 扫描上下文内存时用更严格的规则，避免把 "zh_CN"、"x86_64" 之类的
/// 普通字段误当成账号：只认 wxid_ 前缀，或同时含字母和数字的较长串。
bool LooksLikeScannedAccount(const std::string &value) {
    if (!LooksLikeAccountID(value)) return false;
    if (value.rfind("wxid_", 0) == 0) return true;
    if (value.size() < 8) return false;
    bool hasLetter = false;
    bool hasDigit = false;
    for (unsigned char character : value) {
        if (std::isalpha(character)) hasLetter = true;
        if (std::isdigit(character)) hasDigit = true;
    }
    return hasLetter && hasDigit;
}

/// 270692 上 appContext 虚表 +0x28 的实现发生过变化：它不再稳定返回账号
/// 字符串。除了虚表 getter，再只读扫描一次上下文对象里的 std::string 槽位，
/// 找出 wxid/微信号形态的字段。扫描全程只做 vm_read，不调用未知方法。
std::string AccountFromContextFields() {
    void *context = AppContext();
    if (!context) return {};
    uint8_t bytes[0x400] = {};
    if (!ReadBytes(context, bytes, sizeof(bytes))) return {};
    for (size_t offset = 0; offset + sizeof(std::string) <= sizeof(bytes); offset += 8) {
        std::string candidate;
        if (!ReadLibcppString(bytes + offset, 64, candidate)) continue;
        if (LooksLikeScannedAccount(candidate)) return candidate;
    }
    return {};
}

/// 270692 起 appContext 不再直接暴露当前账号（ctx+0x68 为空）。退回到微信
/// 数据目录：xwechat_files 下当前登录账号的目录刚被写入，取最近修改的那个
/// `<wxid>_<4位后缀>` 目录，去掉后缀就是账号。
std::string AccountFromDisk() {
    static std::mutex cacheMutex;
    static time_t cachedAt = 0;
    static std::string cachedValue;
    {
        std::lock_guard<std::mutex> lock(cacheMutex);
        if (cachedAt && std::time(nullptr) - cachedAt <= 2) return cachedValue;
    }
    std::string result;
    @autoreleasepool {
        NSString *home = NSHomeDirectory();
        if (home.length) {
            NSString *root = [[home stringByAppendingPathComponent:@"Documents"]
                stringByAppendingPathComponent:@"xwechat_files"];
            NSFileManager *manager = [NSFileManager defaultManager];
            NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:root error:nil];
            NSDate *bestDate = nil;
            for (NSString *name in entries) {
                if (![name isKindOfClass:NSString.class] || !name.length) continue;
                NSRange underscore = [name rangeOfString:@"_" options:NSBackwardsSearch];
                if (underscore.location == NSNotFound || underscore.location < 5) continue;
                NSString *candidate = [name substringToIndex:underscore.location];
                const std::string value = candidate.UTF8String ?: "";
                if (!LooksLikeScannedAccount(value)) continue;
                NSDictionary *attributes = [manager attributesOfItemAtPath:
                    [root stringByAppendingPathComponent:name] error:nil];
                NSDate *modified = attributes[NSFileModificationDate];
                if (!modified) continue;
                if (!bestDate || [modified compare:bestDate] == NSOrderedDescending) {
                    bestDate = modified;
                    result = value;
                }
            }
        }
    }
    {
        std::lock_guard<std::mutex> lock(cacheMutex);
        cachedAt = std::time(nullptr);
        cachedValue = result;
    }
    return result;
}

std::string CurrentAccount() {
    void *context = AppContext();
    if (context) {
        uintptr_t function = MethodAt(context, 0x28);
        if (function) {
            @try {
                const std::string *account =
                    reinterpret_cast<const std::string *(*)(void *)>(function)(context);
                std::string result;
                if (account && ReadLibcppString(reinterpret_cast<const uint8_t *>(account),
                                                256, result) &&
                    LooksLikeScannedAccount(result)) {
                    return result;
                }
            } @catch (id) {
            }
        }
    }
    // 270692 起 appContext 不再暴露当前账号，回退到微信数据目录里最近活跃的账号目录。
    std::string fromDisk = AccountFromDisk();
    if (!fromDisk.empty()) return fromDisk;
    return AccountFromContextFields();
}

std::shared_ptr<void> CurrentService(uintptr_t descriptorOffset = 0) {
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
    uintptr_t descriptor = slide + (descriptorOffset ?: profile->serviceDescriptor);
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

bool Fresh(uint32_t created) {
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    return created > 0 && created <= now + 2 && now - created <= kFreshSeconds;
}

bool CopySnapshot(const void *object, MessageSnapshot &out,
                  const char **failure = nullptr) {
    const auto fail = [&](const char *reason) {
        if (failure) *failure = reason;
        return false;
    };
    const NativeProfile *profile = ActiveNativeProfile();
    const WCRPatchProfile *patch = gPatchProfile.load(std::memory_order_acquire);
    uintptr_t slide = ActiveSlide();
    if (!profile || !patch || !object) return fail("context");
    uintptr_t vtable = 0;
    if (!ReadValue(object, vtable) || vtable != slide + profile->messageVtable) {
        return fail("vtable");
    }
    const auto *base = reinterpret_cast<const uint8_t *>(object);
    out.generation = gGeneration.load(std::memory_order_acquire);
    out.privatePacketEpoch = gPrivatePackets.epoch.load(std::memory_order_acquire);
    out.groupPacketEpoch = gGroupPackets.epoch.load(std::memory_order_acquire);
    out.privateTransferEpoch = gPrivateTransfers.epoch.load(std::memory_order_acquire);
    out.groupTransferEpoch = gGroupTransfers.epoch.load(std::memory_order_acquire);
    if (!ReadValue(base + patch->messageTypeOffset, out.wireType)) return fail("type");
    if (!ReadValue(base + patch->messageServerIDOffset, out.serverID) ||
        !ReadValue(base + patch->messageCreateTimeSecOffset, out.created) ||
        !out.serverID || !out.created) {
        return fail("ids/time");
    }
    if (out.wireType != 49 && out.wireType != 2000 && out.wireType != 2001 &&
        out.wireType != 419430449 && out.wireType != 436207665 &&
        out.wireType != 469762097) {
        return fail("wire");
    }
    if (!Fresh(out.created)) return fail("stale");
    if (!patch->messageCreateTimeMsOffset ||
        !ReadValue(base + patch->messageCreateTimeMsOffset, out.createdMs) ||
        out.createdMs / 1000 != out.created) {
        out.createdMs = static_cast<int64_t>(out.created) * 1000;
    }
    if (!ReadLibcppString(base + 0x18, 256, out.from) ||
        !ReadLibcppString(base + 0x30, 256, out.to) ||
        !ReadLibcppString(base + 0x48, 256, out.sender) ||
        !ReadLibcppString(base + patch->messageContentOffset, kMaxXMLBytes, out.content)) {
        return fail("strings");
    }
    out.session = out.from;
    if (out.session.empty()) return fail("empty-from");
    if (out.to.empty()) return fail("empty-to");
    if (out.content.empty()) return fail("empty-content");
    if (out.content.find('\0') != std::string::npos) return fail("nul-content");
    return true;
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
    if (!receiver || !payer || !payerField ||
        ![receiverName isEqualToString:account] ||
        !payerName.length || (receipt.group && !payerField.length) ||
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

bool GroupFilterAllows(const Receipt &receipt) {
    if (!receipt.group) return true;
    NSString *session = StringValue(receipt.session);
    if (receipt.kind == ReceiptKind::Transfer) {
        return WCRTransferGroupFilterAllowsSession(session);
    }
    return WCRRedPacketGroupFilterAllowsSession(session);
}

int64_t MonotonicSeconds() {
    return std::chrono::duration_cast<std::chrono::seconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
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
    if (receipt.kind == ReceiptKind::Transfer) {
        return [NSString stringWithFormat:@"t:%@:%@", account, StringValue(receipt.transferID)];
    }
    return [NSString stringWithFormat:@"r:%@:%@", account, StringValue(receipt.sendID)];
}

void SetPacketStatus(const char *status, const Receipt *receipt = nullptr) {
    gPacketStatus = status ? StringValue(status) : nil;
    if (status && receipt) {
        gPacketStatusSession = receipt->session;
        gPacketStatusSender = receipt->sender;
    } else {
        gPacketStatusSession.clear();
        gPacketStatusSender.clear();
    }
}

void SetTransferStatus(const char *status, const Receipt *receipt = nullptr) {
    gTransferStatus = status ? StringValue(status) : nil;
    if (status && receipt) {
        gTransferStatusSession = receipt->session;
        gTransferStatusSender = receipt->sender;
    } else {
        gTransferStatusSession.clear();
        gTransferStatusSender.clear();
    }
}

int64_t ConfiguredDelayMilliseconds(void) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults]
        objectForKey:kWCRAutoReceiveDelayKey];
    int64_t milliseconds = value ? value.longLongValue : kDefaultDelayMilliseconds;
    if (milliseconds < 0) milliseconds = 0;
    if (milliseconds > kMaximumDelayMilliseconds) milliseconds = kMaximumDelayMilliseconds;
    return milliseconds;
}

/// 把旧版共用的回复文本迁移到红包/转账两个独立键，然后删除旧键。
void MigrateReplyPreferences(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *legacy = [defaults stringForKey:kWCRAutoReceiveLegacyReplyKey];
    if (legacy.length) {
        if ([defaults objectForKey:kWCRAutoReceivePacketReplyKey] == nil) {
            [defaults setObject:legacy forKey:kWCRAutoReceivePacketReplyKey];
        }
        if ([defaults objectForKey:kWCRAutoReceiveTransferReplyKey] == nil) {
            [defaults setObject:legacy forKey:kWCRAutoReceiveTransferReplyKey];
        }
        [defaults removeObjectForKey:kWCRAutoReceiveLegacyReplyKey];
    }
    if ([defaults objectForKey:kWCRAutoReceiveLegacyManualAccountKey]) {
        [defaults removeObjectForKey:kWCRAutoReceiveLegacyManualAccountKey];
    }
}

NSString *ReplyDefaultsKey(BOOL transfer) {
    return transfer ? kWCRAutoReceiveTransferReplyKey : kWCRAutoReceivePacketReplyKey;
}

NSString *ConfiguredReplyText(BOOL transfer) {
    NSString *value = [[NSUserDefaults standardUserDefaults] stringForKey:ReplyDefaultsKey(transfer)];
    if (value == nil) {
        // 未显式设置时兼容旧键（迁移前或刚升级）。
        value = [[NSUserDefaults standardUserDefaults] stringForKey:kWCRAutoReceiveLegacyReplyKey];
    }
    return value.length > kMaxReplyBytes ? [value substringToIndex:kMaxReplyBytes] : value;
}

/// 领取成功后在来源会话里发一条文字。自动回复文本为空时不做任何事。
void SendAutoReply(const Receipt &receipt) {
    if (WCRAutoReceiveConcealsReceipt(receipt)) return;
    const bool transfer = receipt.kind == ReceiptKind::Transfer;
    NSString *body = ConfiguredReplyText(transfer);
    if (!body.length) {
        AutoLog("reply skipped kind=%s reason=empty", transfer ? "transfer" : "packet");
        return;
    }
    NSString *session = StringValue(receipt.session);
    NSString *sender = StringValue(receipt.sender);
    if (!session.length) {
        AutoLog("reply skipped kind=%s reason=no-session", transfer ? "transfer" : "packet");
        return;
    }
    if (WCRAutoReceiveShouldConcealUsername(session) ||
        WCRAutoReceiveShouldConcealUsername(sender)) {
        return;
    }
    AutoLog("reply queued kind=%s session=%s len=%lu", transfer ? "transfer" : "packet",
            session.UTF8String, static_cast<unsigned long>(body.length));
    // 微信发送函数必须在主线程，且只发到来源会话，不群发。
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            if (WCRAutoReceiveShouldConcealUsername(session) ||
                WCRAutoReceiveShouldConcealUsername(sender)) {
                return;
            }
            BOOL sent = WCRRecallNotifySendTextToSession(session, body);
            AutoLog("reply result kind=%s sent=%d", transfer ? "transfer" : "packet", sent ? 1 : 0);
        }
    });
}

void RetireAttempt(const std::shared_ptr<Attempt> &attempt) {
    if (!attempt) return;
    attempt->receipt.amountCents = 0;
    std::shared_ptr<Attempt> held = attempt;
    gRetiredAttempts.push_back(held);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        auto found = std::find(gRetiredAttempts.begin(), gRetiredAttempts.end(), held);
        if (found != gRetiredAttempts.end()) gRetiredAttempts.erase(found);
    });
}

bool AnyTransfersEnabled() {
    return gPrivateTransfers.enabled.load(std::memory_order_acquire) ||
           gGroupTransfers.enabled.load(std::memory_order_acquire);
}

bool AnyPacketsEnabled() {
    return gPrivatePackets.enabled.load(std::memory_order_acquire) ||
           gGroupPackets.enabled.load(std::memory_order_acquire);
}

const ReceiptGate &GateFor(const Receipt &receipt) {
    if (receipt.kind == ReceiptKind::Transfer) {
        return receipt.group ? gGroupTransfers : gPrivateTransfers;
    }
    return receipt.group ? gGroupPackets : gPrivatePackets;
}

ReceiptQueue &Transfers(bool group) {
    return group ? gGroupQueue : gPrivateQueue;
}

bool ReceiptQueue::contains(NSString *key) const {
    auto matches = [key](const auto &item) {
        return item && [item->key isEqualToString:key];
    };
    return matches(current) || std::any_of(pending.begin(), pending.end(), matches) ||
           std::any_of(waiting.begin(), waiting.end(), matches);
}

void ReceiptQueue::promote() {
    const auto discard = [](const auto &attempt) {
        return !attempt ||
               WCRAutoReceiveConcealsReceipt(attempt->receipt) ||
               !GroupFilterAllows(attempt->receipt) ||
               !Fresh(attempt->created) ||
               !GateFor(attempt->receipt).accepts(attempt->epoch, attempt->createdMs);
    };
    std::erase_if(pending, discard);
    std::erase_if(waiting, discard);
    while (pending.size() < capacity && !waiting.empty()) {
        pending.push_back(std::move(waiting.front()));
        waiting.pop_front();
    }
}

void ReceiptQueue::enqueue(const std::shared_ptr<Attempt> &attempt) {
    if (!attempt || WCRAutoReceiveConcealsReceipt(attempt->receipt)) return;
    promote();
    PruneSeen();
    NSString *key = attempt->key;
    if (!key || [gSeen containsObject:key] || gSeen.count >= kMaxSeen ||
        gPackets.contains(key) || gPrivateQueue.contains(key) || gGroupQueue.contains(key)) return;
    if (pending.size() < capacity) {
        pending.push_back(attempt);
    } else if (waiting.size() < capacity) {
        waiting.push_back(attempt);
    }
}

bool EnforceConfiguredAccount(const std::string &account);

bool Eligible(const std::shared_ptr<Attempt> &attempt) {
    const NativeProfile *profile = ActiveNativeProfile();
    if (!profile || !attempt || attempt->generation != gGeneration.load(std::memory_order_acquire)) {
        return false;
    }
    const Receipt &receipt = attempt->receipt;
    if (WCRAutoReceiveConcealsReceipt(receipt)) return false;
    // 以消息里的接收方与绑定账号哈希为准，不依赖 CurrentAccount 的瞬时结果。
    const bool bound = gBoundAccountToken &&
        ConstantTimeEqual(gBoundAccountToken, AccountToken(StringValue(receipt.account)));
    const bool gate = GateFor(receipt).accepts(attempt->epoch, attempt->createdMs);
    const bool fresh = Fresh(attempt->created);
    const bool notExpired = !receipt.expiresAt || std::time(nullptr) < receipt.expiresAt;
    const bool blocked = Blocked(receipt);
    const bool groupAllowed = GroupFilterAllows(receipt);
    if (!bound || !gate || !fresh || !notExpired || blocked || !groupAllowed) {
        AutoLog("eligible reject kind=%s bound=%d gate=%d fresh=%d notExpired=%d blocked=%d groupAllowed=%d",
                receipt.kind == ReceiptKind::Transfer ? "transfer" : "packet",
                bound ? 1 : 0, gate ? 1 : 0, fresh ? 1 : 0, notExpired ? 1 : 0,
                blocked ? 1 : 0, groupAllowed ? 1 : 0);
        return false;
    }
    return true;
}

void CancelCurrentPacket(const char *status);
void WCRAutoReceivePump(void);

void FinishPacket(std::shared_ptr<Attempt> attempt, const char *status) {
    if (!attempt || attempt->stage == PacketStage::Done) return;
    const bool concealed = WCRAutoReceiveConcealsReceipt(attempt->receipt);
    if (!concealed) {
        AutoLog("packet finish status=%s", status ? status : "(null)");
    }
    attempt->stage = PacketStage::Done;
    attempt->subscription = {};
    RetireAttempt(attempt);
    if (!concealed) {
        SetPacketStatus(status, &attempt->receipt);
    }
    if (gPackets.current == attempt) {
        gPackets.current.reset();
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
        if (gPackets.current == held && held->stage == expectedStage) {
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
        if (!task.callable) {
            FinishPacket(attempt, "无法创建红包任务，已跳过");
            return;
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
                if (gPackets.current == heldAttempt && heldAttempt->stage == expected) {
                    FinishPacket(heldAttempt, "微信返回错误，已跳过且不会重试");
                }
            });
        };
        CompleteCallback complete = [] {};
        static const char functionName[] = "WCRefineAutoReceive";
        static const char fileName[] = "WCRAutoReceive.mm";
        SourceLocation location{functionName, fileName, 1, 0, 0};
        auto subscribe = reinterpret_cast<SubscribeFn>(slide + profile->subscribe);
        if (gPackets.current != attempt || !Eligible(attempt) ||
            (!opening && !Remember(attempt->key))) {
            FinishPacket(attempt, "红包状态已变化，已跳过");
            return;
        }
        attempt->subscription = subscribe(&task, &success, &failure, &complete, &location);
        AutoLog("packet request subscribed opening=%d", opening ? 1 : 0);
        SchedulePacketTimeout(attempt, opening ? PacketStage::Opening : PacketStage::Receiving);
    } catch (...) {
        FinishPacket(attempt, "原生红包调用失败，已跳过");
    }
}

void AcquirePacketService(std::shared_ptr<Attempt> attempt) {
    if (!attempt || gPackets.current != attempt || attempt->stage != PacketStage::Idle) return;
    if (!Eligible(attempt)) {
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
    if (!WCRAutoReceiveConcealsReceipt(attempt->receipt)) {
        SetPacketStatus("等待红包服务就绪", &attempt->receipt);
    }
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kServiceRetryDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        AcquirePacketService(attempt);
    });
}

void WCRAutoReceivePump(void) {
    if (gPackets.current || !AnyPacketsEnabled()) return;
    gPackets.promote();
    if (gPackets.pending.empty()) return;
    auto attempt = gPackets.pending.front();
    gPackets.pending.pop_front();
    if (!attempt || WCRAutoReceiveConcealsReceipt(attempt->receipt)) return;
    gPackets.current = attempt;
    AutoLog("packet pump start session=%s sendID=%s", attempt->receipt.session.c_str(),
            attempt->receipt.sendID.c_str());
    SetPacketStatus("正在后台请求新红包", &attempt->receipt);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kFirstRequestDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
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
        if (attempt->stage != expected || gPackets.current != attempt) return;
        if (WCRAutoReceiveConcealsReceipt(attempt->receipt)) {
            FinishPacket(attempt, nullptr);
            return;
        }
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
            AutoLog("packet open reply retcode=%d receiveStatus=%d received=%d",
                    retcode, receiveStatus, received ? 1 : 0);
            FinishPacket(attempt, received ? "已领取红包" : "微信未确认领取，已跳过");
            if (received) SendAutoReply(attempt->receipt);
            return;
        }
        std::string timing;
        const bool valid = retcode == 0 && !isSender && receiveStatus == 0 &&
            (hbStatus == 2 || hbStatus == 3) && (hbType == 0 || hbType == 1 || hbType == 3) &&
            ReadResponseString(result, 0x130, 4096, timing) && !timing.empty();
        if (!valid || !Eligible(attempt)) {
            AutoLog("packet receive reply invalid retcode=%d isSender=%u receiveStatus=%d hbStatus=%d hbType=%d timingLen=%zu",
                    retcode, isSender, receiveStatus, hbStatus, hbType, timing.size());
            FinishPacket(attempt, "红包当前不可领取，已跳过");
            return;
        }
        attempt->stage = PacketStage::Opening;
        attempt->subscription = {};
        SetPacketStatus("正在后台拆开红包", &attempt->receipt);
        RequestPacket(attempt, true, timing);
    }
}

void CancelCurrentPacket(const char *status) {
    if (gPackets.current) {
        auto current = gPackets.current;
        gPackets.current.reset();
        if (current->stage != PacketStage::Done) {
            current->stage = PacketStage::Done;
            current->subscription = {};
            RetireAttempt(current);
            if (status && !WCRAutoReceiveConcealsReceipt(current->receipt)) {
                SetPacketStatus(status, &current->receipt);
            }
        }
    }
    gPackets.pending.clear();
    gPackets.waiting.clear();
}

void PumpTransfer(bool group);

void FinishTransfer(std::shared_ptr<Attempt> attempt, const char *status) {
    if (!attempt || attempt->transferStage == TransferStage::Done) return;
    const bool concealed = WCRAutoReceiveConcealsReceipt(attempt->receipt);
    if (!concealed) {
        AutoLog("transfer finish status=%s", status ? status : "(null)");
    }
    const bool group = attempt->receipt.group;
    auto &queue = Transfers(group);
    const bool currentGeneration =
        attempt->generation == gGeneration.load(std::memory_order_acquire) &&
        GateFor(attempt->receipt).accepts(attempt->epoch, attempt->createdMs);
    attempt->transferStage = TransferStage::Done;
    attempt->subscription = {};
    RetireAttempt(attempt);
    if (!concealed && currentGeneration && status) {
        SetTransferStatus(status, &attempt->receipt);
    }
    if (queue.current == attempt) {
        queue.current.reset();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            PumpTransfer(group);
        });
    }
}

void ScheduleTransferTimeout(const std::shared_ptr<Attempt> &attempt) {
    std::weak_ptr<Attempt> pending = attempt;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kRequestTimeoutSeconds * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        auto held = pending.lock();
        if (held && Transfers(held->receipt.group).current == held &&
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

void SubmitTransfer(std::shared_ptr<Attempt> attempt) {
    if (!attempt || Transfers(attempt->receipt.group).current != attempt ||
        attempt->transferStage != TransferStage::Idle) return;
    const NativeProfile *profile = ActiveNativeProfile();
    const uintptr_t slide = ActiveSlide();
    if (!profile || !profile->transferTask || !profile->transferSubscribe) {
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
                if (!WCRAutoReceiveConcealsReceipt(attempt->receipt)) {
                    SetTransferStatus("等待转账服务就绪", &attempt->receipt);
                }
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             kServiceRetryDelayMilliseconds * NSEC_PER_MSEC),
                               dispatch_get_main_queue(), ^{
                    SubmitTransfer(attempt);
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
            const bool concealed = WCRAutoReceiveConcealsReceipt(attempt->receipt);
            const bool confirmed = !concealed && TransferResponseConfirmed(*profile, response);
            if (!concealed) {
                AutoLog("transfer reply confirmed=%d", confirmed ? 1 : 0);
            }
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (Transfers(heldAttempt->receipt.group).current == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    if (concealed || WCRAutoReceiveConcealsReceipt(heldAttempt->receipt)) {
                        FinishTransfer(heldAttempt, nullptr);
                        return;
                    }
                    FinishTransfer(heldAttempt, confirmed
                        ? "已确认收款转账，请以微信结果为准"
                        : "微信未确认收款，请手动查看且不会重试");
                    if (confirmed) SendAutoReply(heldAttempt->receipt);
                }
            });
        };
        ErrorCallback failure = [attempt] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (Transfers(heldAttempt->receipt.group).current == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    FinishTransfer(heldAttempt, "转账确认失败，请手动查看且不会重试");
                }
            });
        };
        CompleteCallback complete = [attempt] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                if (Transfers(heldAttempt->receipt.group).current == heldAttempt &&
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
        if (Transfers(attempt->receipt.group).current != attempt ||
            !Eligible(attempt) || !Remember(attempt->key)) {
            FinishTransfer(attempt, "转账状态已变化，已跳过");
            return;
        }
        attempt->transferStage = TransferStage::Running;
        attempt->subscription =
            subscribe(&task, &success, &failure, &complete, &location);
        ScheduleTransferTimeout(attempt);
    } catch (...) {
        FinishTransfer(attempt, "原生转账任务失败，请手动查看");
    }
}

void PumpTransfer(bool group) {
    auto &queue = Transfers(group);
    if (queue.current || !(group ? gGroupTransfers : gPrivateTransfers).enabled.load()) return;
    queue.promote();
    if (queue.pending.empty()) return;
    auto attempt = queue.pending.front();
    queue.pending.pop_front();
    if (!attempt || WCRAutoReceiveConcealsReceipt(attempt->receipt)) return;
    queue.current = attempt;
    AutoLog("transfer pump start group=%d session=%s transferID=%s", group ? 1 : 0,
            attempt->receipt.session.c_str(), attempt->receipt.transferID.c_str());
    SetTransferStatus("正在后台提交转账确认", &attempt->receipt);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kFirstRequestDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        SubmitTransfer(attempt);
    });
}

void CancelTransfers(bool group) {
    auto &queue = Transfers(group);
    queue.pending.clear();
    queue.waiting.clear();
    if (queue.current) FinishTransfer(queue.current, nullptr);
}

void ClearAutoReceivePreferences(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:kWCRRedPacketPrivateKey];
    [defaults removeObjectForKey:kWCRRedPacketGroupKey];
    [defaults removeObjectForKey:kWCRTransferAccountKey];
    [defaults removeObjectForKey:kWCRTransferPrivateAccountKey];
    [defaults removeObjectForKey:kWCRTransferGroupAccountKey];
}

bool EnforceConfiguredAccount(const std::string &account) {
    if (!gBoundAccountToken) return false;
    // 识别不到账号时不能据此清空用户已保存的配置：保留绑定并继续运行，
    // 由消息里的接收方与绑定值做校验。这修复了「无法识别登录账号」后
    // 开关被强制清空、红包和转账永远不生效的问题。
    if (account.empty()) return true;
    if (ConstantTimeEqual(gBoundAccountToken, AccountToken(StringValue(account)))) return true;
    ClearAutoReceivePreferences();
    WCRAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
    return false;
}

void CheckAccountBinding(void) {
    if (gBoundAccountToken) {
        const std::string account = CurrentAccount();
        if (!account.empty() &&
            !ConstantTimeEqual(gBoundAccountToken, AccountToken(StringValue(account)))) {
            // 只记录，不清空偏好：账号识别偶发读不到或读到别的字段时，
            // 不能把用户已经打开的开关抹掉。真正处理消息时按消息接收方
            // 与绑定哈希校验，换号后旧绑定自然匹配不上。
            AutoLog("monitor account mismatch detected=%s (kept prefs)", account.c_str());
        }
    }
    PruneSeen();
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

void HandlePrivateFriendStateDidChange(void) {
    gPackets.promote();
    gPrivateQueue.promote();
    gGroupQueue.promote();
    if (gPackets.current && WCRAutoReceiveConcealsReceipt(gPackets.current->receipt)) {
        FinishPacket(gPackets.current, nullptr);
    }
    if (gPrivateQueue.current && WCRAutoReceiveConcealsReceipt(gPrivateQueue.current->receipt)) {
        FinishTransfer(gPrivateQueue.current, nullptr);
    }
    if (gGroupQueue.current && WCRAutoReceiveConcealsReceipt(gGroupQueue.current->receipt)) {
        FinishTransfer(gGroupQueue.current, nullptr);
    }
    if (WCRAutoReceiveShouldConcealStdString(gPacketStatusSession) ||
        WCRAutoReceiveShouldConcealStdString(gPacketStatusSender)) {
        SetPacketStatus(nullptr, nullptr);
    }
    if (WCRAutoReceiveShouldConcealStdString(gTransferStatusSession) ||
        WCRAutoReceiveShouldConcealStdString(gTransferStatusSender)) {
        SetTransferStatus(nullptr, nullptr);
    }
}

void HandleGroupFilterDidChange(BOOL transfer) {
    if (transfer) {
        gGroupQueue.promote();
        if (gGroupQueue.current &&
            gGroupQueue.current->transferStage == TransferStage::Idle &&
            !GroupFilterAllows(gGroupQueue.current->receipt)) {
            FinishTransfer(gGroupQueue.current, "群聊范围已变化，已跳过");
        }
        return;
    }
    gPackets.promote();
    if (gPackets.current &&
        gPackets.current->stage == PacketStage::Idle &&
        !GroupFilterAllows(gPackets.current->receipt)) {
        FinishPacket(gPackets.current, "群聊范围已变化，已跳过");
    }
}

void StartGroupFilterObservers(void) {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (!gRedPacketGroupFilterObserver) {
        gRedPacketGroupFilterObserver =
            [center addObserverForName:WCRRedPacketGroupFilterDidChangeNotification
                                object:nil
                                 queue:nil
                            usingBlock:^(NSNotification * _Nonnull note) {
                                (void)note;
                                if (NSThread.isMainThread) {
                                    HandleGroupFilterDidChange(NO);
                                } else {
                                    dispatch_async(dispatch_get_main_queue(), ^{
                                        HandleGroupFilterDidChange(NO);
                                    });
                                }
                            }];
    }
    if (!gTransferGroupFilterObserver) {
        gTransferGroupFilterObserver =
            [center addObserverForName:WCRTransferGroupFilterDidChangeNotification
                                object:nil
                                 queue:nil
                            usingBlock:^(NSNotification * _Nonnull note) {
                                (void)note;
                                if (NSThread.isMainThread) {
                                    HandleGroupFilterDidChange(YES);
                                } else {
                                    dispatch_async(dispatch_get_main_queue(), ^{
                                        HandleGroupFilterDidChange(YES);
                                    });
                                }
                            }];
    }
}

void StopGroupFilterObservers(void) {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    if (gRedPacketGroupFilterObserver) {
        [center removeObserver:gRedPacketGroupFilterObserver];
        gRedPacketGroupFilterObserver = nil;
    }
    if (gTransferGroupFilterObserver) {
        [center removeObserver:gTransferGroupFilterObserver];
        gTransferGroupFilterObserver = nil;
    }
}

void StartPrivateFriendObserver(void) {
    if (gPrivateFriendStateObserver) return;
    gPrivateFriendStateObserver = [[NSNotificationCenter defaultCenter]
        addObserverForName:@"com.wcrefine.mac.private-friend.state-did-change"
                    object:nil
                     queue:nil
                usingBlock:^(NSNotification * _Nonnull note) {
                    (void)note;
                    if (NSThread.isMainThread) {
                        HandlePrivateFriendStateDidChange();
                    } else {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            HandlePrivateFriendStateDidChange();
                        });
                    }
                }];
}

void StopPrivateFriendObserver(void) {
    if (!gPrivateFriendStateObserver) return;
    [[NSNotificationCenter defaultCenter] removeObserver:gPrivateFriendStateObserver];
    gPrivateFriendStateObserver = nil;
}

void HandleSnapshot(const std::shared_ptr<MessageSnapshot> &snapshot,
                    const std::shared_ptr<DisplayStorage> &display) {
    @autoreleasepool {
        if (snapshot && WCRAutoReceiveConcealsSnapshot(*snapshot)) return;
        if (!snapshot || snapshot->generation != gGeneration.load(std::memory_order_acquire) ||
            !ActiveNativeProfile() || !Fresh(snapshot->created)) {
            AutoLog("snapshot reject: stale/gen/profile/fresh created=%u", snapshot ? snapshot->created : 0);
            return;
        }
        if (!AnyPacketsEnabled() && !AnyTransfersEnabled()) {
            AutoLog("snapshot reject: no feature enabled");
            return;
        }
        NSString *toAccount = StringValue(snapshot->to);
        const BOOL boundMatchesTo = gBoundAccountToken && toAccount.length &&
            ConstantTimeEqual(gBoundAccountToken, AccountToken(toAccount));
        if (!boundMatchesTo) {
            AutoLog("snapshot reject: to=%s does not match bound account", toAccount.UTF8String ?: "");
            return;
        }
        std::string account = snapshot->to;
        const std::string detected = CurrentAccount();
        if (!detected.empty() && detected != account) {
            AutoLog("snapshot warn: detected=%s != to=%s", detected.c_str(), account.c_str());
        }
        if (account.empty() || account == snapshot->from || account == snapshot->sender) {
            AutoLog("snapshot reject: self message from=%s sender=%s",
                    snapshot->from.c_str(), snapshot->sender.c_str());
            return;
        }
        Receipt receipt;
        BOOL parsed = NO;
        @try {
            parsed = ParseReceipt(*snapshot, StringValue(account), receipt);
        } @catch (NSException *exception) {
            AutoLog("snapshot reject: ParseReceipt exception %s",
                    exception.reason.UTF8String ?: "");
            return;
        }
        if (!parsed) {
            const BOOL isGroup = IsGroupSession(StringValue(snapshot->session));
            AutoLog("snapshot reject: ParseReceipt failed wire=%u contentLen=%zu isGroup=%d",
                    snapshot->wireType, snapshot->content.size(), isGroup ? 1 : 0);
            return;
        }
        if (WCRAutoReceiveConcealsReceipt(receipt)) return;
        const bool transfer = receipt.kind == ReceiptKind::Transfer;
        const bool group = receipt.group;
        const uint64_t capturedEpoch = transfer
            ? (group ? snapshot->groupTransferEpoch : snapshot->privateTransferEpoch)
            : (group ? snapshot->groupPacketEpoch : snapshot->privatePacketEpoch);
        const bool accepted = GateFor(receipt).accepts(capturedEpoch, snapshot->createdMs);
        const bool groupAllowed = GroupFilterAllows(receipt);
        AutoLog("snapshot parsed kind=%s group=%d gate=%d groupAllowed=%d created=%u createdMs=%lld display=%d",
                transfer ? "transfer" : "packet", group ? 1 : 0, accepted ? 1 : 0,
                groupAllowed ? 1 : 0, snapshot->created, static_cast<long long>(snapshot->createdMs),
                display ? 1 : 0);
        if (!accepted ||
            (!transfer && (receipt.kind != ReceiptKind::RedPacket || !display)) ||
            Blocked(receipt) || !groupAllowed) {
            AutoLog("snapshot reject: gate=%d display=%d blocked=%d groupAllowed=%d",
                    accepted ? 1 : 0, display ? 1 : 0, Blocked(receipt) ? 1 : 0,
                    groupAllowed ? 1 : 0);
            return;
        }
        auto attempt = std::make_shared<Attempt>();
        attempt->key = SeenKey(receipt);
        attempt->receipt = std::move(receipt);
        attempt->generation = snapshot->generation;
        attempt->epoch = capturedEpoch;
        attempt->created = snapshot->created;
        attempt->createdMs = snapshot->createdMs;
        attempt->display = display;
        // 延迟按用户设置入队。attempt 持有 receipt/display 的共享指针，
        // 跨 dispatch_after 仍然安全；入队和 Pump 都留在主线程。
        const int64_t delay = ConfiguredDelayMilliseconds();
        AutoLog("snapshot enqueue kind=%s session=%s delay=%lld",
                transfer ? "transfer" : "packet", attempt->receipt.session.c_str(),
                static_cast<long long>(delay));
        dispatch_block_t enqueue = ^{
            auto &queue = transfer ? Transfers(group) : gPackets;
            queue.enqueue(attempt);
            if (transfer) PumpTransfer(group);
            else WCRAutoReceivePump();
        };
        if (delay > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         delay * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), enqueue);
        } else {
            enqueue();
        }
    }
}

}

// arm64 270692, ChatSessionCellViewModel::MarkSessionRead (0x9b7ee4)
// and ::Delete (0x9b8ae4). Use the same account service center as CurrentService.
// Reject changed call sites as well as changed callees, including after hot updates.
#if defined(__arm64__)
namespace {
constexpr uintptr_t kSessionService = 0x86b9ea0, kHistoryService = 0x871ed88;
constexpr uintptr_t kMarkRead = 0x3a40c30, kDeleteSession = 0x3a4327c, kDeleteHistory = 0x36aab7c;
constexpr NativeCheck kSessionChecks[] = {
    {0x9b7fa4, {0x52800062, 0x52800023, 0x94c22321}},
    {0x9b8c94, {0x9100c3e2, 0xaa1403e0, 0x94c22978}},
    {0x9b8e1c, {0x9100c3e1, 0xaa1403e0, 0x94b3c756}},
    {kMarkRead, {0xd10303ff, 0xa90957f6, 0xa90a4ff4}},
    {kDeleteSession, {0xd10303ff, 0xa90957f6, 0xa90a4ff4}},
    {kDeleteHistory, {0xd10283ff, 0xa9084ff4, 0xa9097bfd}},
};
}
#endif

bool WCRConsoleSessionsReady() {
#if defined(__arm64__)
    if (!NSThread.isMainThread) return false;
    auto profile = WCRCurrentProcessProfile(nil);
    if (!profile || strcmp(profile->buildVersion, "270692") ||
        !PrepareRuntime(profile->buildVersion, profile, nil)) return false;
    ImageInfo image;
    if (!FindWeChatImage(image) || image.slide != ActiveSlide()) return false;
    for (const auto &check : kSessionChecks)
        if (!VerifyCheck(image, check)) return false;
    uintptr_t key = 0;
    return ReadValue(reinterpret_cast<void *>(image.slide + kSessionService + 16), key)
        && key == image.slide + 0x329b7c
        && ReadValue(reinterpret_cast<void *>(image.slide + kHistoryService + 16), key)
        && key == image.slide + 0x9bafa0;
#else
    return false;
#endif
}

bool WCRConsoleMarkRead(NSString *session) {
#if defined(__arm64__)
    if (!session.length || !WCRConsoleSessionsReady()) return false;
    auto service = CurrentService(kSessionService);
    if (!service) return false;
    using Mark = void (*)(void *, const std::string &, int, bool);
    reinterpret_cast<Mark>(ActiveSlide() + kMarkRead)(service.get(), session.UTF8String, 3, true);
    return true;
#else
    (void)session;
    return false;
#endif
}

bool WCRConsoleDeleteChat(NSString *session) {
#if defined(__arm64__)
    if (!session.length || !WCRConsoleSessionsReady()) return false;
    // Resolve both services before making any change. The UI passes a pointer
    // to a 32-bit option, then a one-element vector of the same raw ID.
    auto sessions = CurrentService(kSessionService);
    auto history = CurrentService(kHistoryService);
    if (!sessions || !history) return false;
    const std::vector<std::string> ids{session.UTF8String};
    const int32_t option = 1;
    using DeleteSession = void (*)(void *, const std::string &, const int32_t *);
    using DeleteHistory = void (*)(void *, const std::vector<std::string> &);
    reinterpret_cast<DeleteSession>(ActiveSlide() + kDeleteSession)(sessions.get(), ids.front(), &option);
    reinterpret_cast<DeleteHistory>(ActiveSlide() + kDeleteHistory)(history.get(), ids);
    return true;
#else
    (void)session;
    return false;
#endif
}

#if defined(__arm64__)
namespace {
// 270692 arm64. Use the quoted-message lookup by session and server ID
// (0x88b754, 0x88b7a4). The optional result owns a 0x330-byte MessageData.
constexpr uintptr_t kImageService = 0x86b5ba0, kFindImage = 0x37ecd78, kSubscribeImage = 0x4b6688;
constexpr uintptr_t kCopyImage = 0x4268ab0, kDestroyImage = 0x4269f08;
constexpr uintptr_t kImagePath = 0x426b04c, kRequestImage = 0x37ef184;
constexpr NativeCheck kImageChecks[] = {
    {0x88b79c, {0x91016281, 0xaa1503e2, 0x94bd8575}},
    {0xc23b6c, {0x910a43e8, 0x91004281, 0x94af2481}},
    {0xc23c34, {0x9106c3e3, 0xd102c3a4, 0x97e24a93}},
    {0x4b8b68, {0x394cc028, 0x340001e8, 0xf9400413}},
    {0x42048f8, {0xa94e2688, 0xf9004a68, 0xf9005269}},
    {kFindImage, {0xd10203ff, 0xa90557f6, 0xa9064ff4}},
    {kSubscribeImage, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
    {kCopyImage, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
    {kDestroyImage, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
    {kImagePath, {0xd10083ff, 0xa9017bfd, 0x910043fd}},
    {0x426b170, {0x912f4021, 0x900238c2, 0x913f0042}},
    {0x12a0c88, {0xb941f808, 0x34000248, 0xb9401e68}},
    {0x12a0c94, {0x7100091f, 0x540001e1, 0x52800075}},
    {0x12a13fc, {0x39408268, 0x52800c89, 0x5280208a}},
    {0x12a1418, {0x1a9f17e3, 0x910143e1, 0x94953759}},
    {kRequestImage, {0xd10443ff, 0xa90c6ffc, 0xa90d5ff8}},
};

struct ImageMessage {
    alignas(8) uint8_t bytes[0x330];
    explicit ImageMessage(const void *source) {
        reinterpret_cast<void (*)(void *, const void *)>(ActiveSlide() + kCopyImage)(bytes, source);
    }
    ~ImageMessage() { reinterpret_cast<void (*)(void *)>(ActiveSlide() + kDestroyImage)(bytes); }
    ImageMessage(const ImageMessage &) = delete;
};

// Same fields and defaults as the resource request constructor at 0x69c118.
struct ImageRequest {
    std::shared_ptr<ImageMessage> message;
    uint32_t resource;
    uint32_t padding = 0;
    uint32_t mode = 1;
    std::string path, extra;
};
static_assert(sizeof(ImageRequest) == 0x50 && offsetof(ImageRequest, mode) == 0x18 &&
              offsetof(ImageRequest, path) == 0x20);

uint8_t RequestImage(const std::shared_ptr<void> &service, const std::shared_ptr<ImageMessage> &message) {
    if (!message || !WCRConsoleImagesReady() || CurrentService(kImageService) != service) return 41;
    uintptr_t slide = ActiveSlide();
    static auto cast = reinterpret_cast<DynamicCastFn>(dlsym(RTLD_DEFAULT, "__dynamic_cast"));
    void *object = nullptr;
    if (!cast || !ReadValue(message->bytes + 0x218, object) || !object) return 42;
    auto image = static_cast<uint8_t *>(cast(object, reinterpret_cast<void *>(slide + 0x8982bd0),
                                           reinterpret_cast<void *>(slide + 0x8983fc0), 0));
    uint32_t hd = 0;
    if (!image || !ReadValue(image + 0x1f8, hd)) return 43;
    // WeChat only offers resource 3 when the sender included an original.
    // Otherwise request its best available image (2), never a thumbnail (1).
    uint32_t resource = hd ? 3 : 2;
    using Path = std::string (*)(const void *, uint32_t);
    auto path = reinterpret_cast<Path>(slide + kImagePath)(message.get(), resource);
    NSString *file = StringValue(path);
    if (![file hasSuffix:hd ? @"_h.dat" : @".dat"]) return 44;
    if ([NSFileManager.defaultManager fileExistsAtPath:file]) return WCRImageCached;
    auto request = std::make_shared<ImageRequest>();
    request->message = message;
    request->resource = resource;
    using Request = void (*)(void *, const std::shared_ptr<ImageRequest> &, int, bool);
    reinterpret_cast<Request>(slide + kRequestImage)(service.get(), request, 100, false);
    return hd ? WCRImageOriginal : WCRImageStandard;
}
}
#endif

bool WCRConsoleImagesReady() {
#if defined(__arm64__)
    if (!NSThread.isMainThread) return false;
    auto profile = WCRCurrentProcessProfile(nil);
    if (!profile || strcmp(profile->buildVersion, "270692") ||
        !PrepareRuntime(profile->buildVersion, profile, nil)) return false;
    ImageInfo image;
    if (!FindWeChatImage(image) || image.slide != ActiveSlide()) return false;
    for (const auto &check : kImageChecks)
        if (!VerifyCheck(image, check)) return false;
    uintptr_t key = 0;
    return ReadValue(reinterpret_cast<void *>(image.slide + kImageService + 16), key)
        && key == image.slide + 0x2e574c;
#else
    return false;
#endif
}

static bool LookupConsoleMessage(NSString *session, uint64_t serverID, uint32_t expectedType,
                                 NSString *recipient,
                         bool (^current)(void), void (^finish)(uint8_t)) {
#if defined(__arm64__)
    if (!session.length || !serverID || !WCRConsoleImagesReady()) return false;
    auto service = CurrentService(kImageService);
    if (!service) return false;
    const std::string target = session.UTF8String;
    const auto slide = ActiveSlide();
    using Find = NativeTask (*)(void *, const std::string &, uint64_t);
    auto task = reinterpret_cast<Find>(slide + kFindImage)(service.get(), target, serverID);
    if (!task.callable) return false;

    // Keep the subscription alive through the lookup, never keep the borrowed
    // result. Serialize timeout and completion on the main queue.
    auto subscription = std::make_shared<Subscription>();
    __block bool done = false;
    auto deliver = ^(std::shared_ptr<ImageMessage> message, uint8_t code) {
        if (done) return;
        done = true;
        *subscription = {};
        @try {
            try {
                if (message && current() && CurrentService(kImageService) == service) {
                    if (recipient) {
                        code = WCRTextUnconfirmed;
                        auto result = WCRConsoleSubmitMedia(session, recipient, message->bytes);
                        code = result == WCRTextSubmitted ? (uint8_t)WCRMediaSubmitted : (uint8_t)result;
                    } else {
                        code = RequestImage(service, message);
                    }
                }
            }
            catch (...) {}
        } @catch (NSException *) {}
        finish(code);
    };
    struct alignas(8) LookupResult { uint8_t bytes[0x330]; uint8_t present; };
    using Found = std::function<void(const LookupResult &)>;
    Found found = [=](const LookupResult &result) {
        std::shared_ptr<ImageMessage> message;
        uint8_t status = 45;
        try {
            auto row = result.bytes;
            uint8_t valid = 0;
            uintptr_t table = 0;
            uint32_t type = 0;
            uint64_t id = 0;
            std::string peer;
            if (!ReadValue(&result.present, valid) || valid != 1) status = 46;
            else if (!ReadValue(row, table) || table != slide + 0x8988408) status = 47;
            else if (!ReadValue(row + 8, type) || type != expectedType) status = 48;
            else if (type == 49 && (!ReadValue(row + 12, type) || type != 6)) status = 48;
            else if (!ReadValue(row + 0x90, id) || id != serverID) status = 50;
            else if (!ReadLibcppString(row + 0x58, 256, peer) || peer != target) status = 51;
            else message = std::make_shared<ImageMessage>(row);
        } catch (...) {}
        dispatch_async(dispatch_get_main_queue(), ^{ deliver(message, status); });
    };
    ErrorCallback failed = [deliver] { dispatch_async(dispatch_get_main_queue(), ^{ deliver({}, 52); }); };
    CompleteCallback complete = [] {};
    SourceLocation location{"WCRConsoleLoadImage", "WCRAutoReceive.mm", 1, 0, 0};
    using Subscribe = Subscription (*)(NativeTask *, Found *, ErrorCallback *, CompleteCallback *, SourceLocation *);
    *subscription = reinterpret_cast<Subscribe>(slide + kSubscribeImage)(&task, &found, &failed, &complete, &location);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        deliver({}, 53);
    });
    return true;
#else
    (void)expectedType; (void)recipient; (void)session; (void)serverID; (void)current; (void)finish;
    return false;
#endif
}

bool WCRConsoleLoadImage(NSString *session, uint64_t serverID,
                         bool (^current)(void), void (^finish)(uint8_t)) {
    return LookupConsoleMessage(session, serverID, 3, nil, current, finish);
}

bool WCRConsoleForwardMedia(NSString *source, uint64_t serverID, uint32_t type, NSString *recipient,
                            bool (^current)(void), void (^finish)(uint8_t)) {
    if (!recipient.length || (type != 3 && type != 43 && type != 49) || !WCRConsoleTextReady()) return false;
    return LookupConsoleMessage(source, serverID, type, recipient, current, finish);
}

void WCRAutoReceiveDebugLog(NSString *message) {
    AutoLog("%s", message.UTF8String ?: "");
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

BOOL WCRAutoReceiveEnabledForKey(NSString *key) {
    if (!WCRMessageCaptureIsInstalled() || !ActiveNativeProfile()) return NO;
    if ([key isEqualToString:kWCRRedPacketPrivateKey]) return gPrivatePackets.enabled.load();
    if ([key isEqualToString:kWCRRedPacketGroupKey]) return gGroupPackets.enabled.load();
    if ([key isEqualToString:kWCRTransferPrivateAccountKey]) return gPrivateTransfers.enabled.load();
    if ([key isEqualToString:kWCRTransferGroupAccountKey]) return gGroupTransfers.enabled.load();
    return NO;
}

NSString *WCRCurrentReplyAccount(void) {
    if (!NSThread.isMainThread) return nil;
    if (!gRuntimePrepared.load(std::memory_order_acquire)) {
        auto profile = WCRCurrentProcessProfile(nil);
        if (!profile || !PrepareRuntime(profile->buildVersion, profile, nil)) return nil;
    }
    return StringValue(CurrentAccount());
}

NSData *WCRAutoReceiveAccountTokenWithError(NSError **error) {
    if (!NSThread.isMainThread) {
        if (error) *error = ReceiveError(@"账号识别必须在主线程执行");
        return nil;
    }
    NSError *profileError = nil;
    const WCRPatchProfile *profile = WCRCurrentProcessProfile(&profileError);
    NSError *runtimeError = nil;
    if (!profile || !PrepareRuntime(profile->buildVersion, profile, &runtimeError)) {
        if (error) {
            *error = runtimeError ?: profileError ?:
                ReceiveError(@"当前微信版本不支持自动收款");
        }
        return nil;
    }
    // 领取账号始终取微信当前登录账号，不提供手动填写。
    const std::string account = CurrentAccount();
    if (account.empty()) {
        AutoLog("account detect failed");
        if (error) {
            *error = ReceiveError(@"暂时无法从微信读取登录账号，请确认微信已登录后再试。");
        }
        return nil;
    }
    AutoLog("account detected=%s", account.c_str());
    if (gBoundAccountToken) EnforceConfiguredAccount(account);
    NSData *token = AccountToken(StringValue(account));
    if (!token) {
        if (error) *error = ReceiveError(@"登录账号格式无效");
    }
    return token;
}

NSData *WCRAutoReceiveAccountToken(void) {
    return WCRAutoReceiveAccountTokenWithError(nil);
}

int64_t WCRAutoReceiveDelayMilliseconds(void) {
    return ConfiguredDelayMilliseconds();
}

void WCRAutoReceiveSetDelayMilliseconds(int64_t milliseconds) {
    if (milliseconds < 0) milliseconds = 0;
    if (milliseconds > kMaximumDelayMilliseconds) milliseconds = kMaximumDelayMilliseconds;
    [[NSUserDefaults standardUserDefaults] setObject:@(milliseconds)
                                              forKey:kWCRAutoReceiveDelayKey];
}

NSString *WCRAutoReceiveReplyText(BOOL transfer) {
    return ConfiguredReplyText(transfer);
}

void WCRAutoReceiveSetReplyText(NSString *text, BOOL transfer) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (!text.length) {
        [defaults removeObjectForKey:ReplyDefaultsKey(transfer)];
        return;
    }
    NSUInteger replyLength = text.length < kMaxReplyBytes ? text.length : kMaxReplyBytes;
    [defaults setObject:[text substringToIndex:replyLength] forKey:ReplyDefaultsKey(transfer)];
}

NSString *WCRAutoReceiveStatusText(BOOL transfer) {
    if (transfer) {
        if (WCRAutoReceiveShouldConcealStdString(gTransferStatusSession) ||
            WCRAutoReceiveShouldConcealStdString(gTransferStatusSender)) {
            return nil;
        }
        return gTransferStatus.length ? gTransferStatus : nil;
    }
    if (WCRAutoReceiveShouldConcealStdString(gPacketStatusSession) ||
        WCRAutoReceiveShouldConcealStdString(gPacketStatusSender)) {
        return nil;
    }
    return gPacketStatus.length ? gPacketStatus : nil;
}

BOOL WCRAutoReceiveConfigure(const WCRPatchProfile *profile,
                             NSData *privatePacketAccount, NSData *groupPacketAccount,
                             NSData *privateTransferAccount,
                             NSData *groupTransferAccount,
                             NSError **error) {
    if (!NSThread.isMainThread) {
        if (error) *error = ReceiveError(@"自动收款配置必须在主线程更新");
        return NO;
    }
    MigrateReplyPreferences();
    static std::string lastSignature;
    static bool offLogged = false;
    NSData *token = privatePacketAccount ?: groupPacketAccount ?: privateTransferAccount ?: groupTransferAccount;
    if (!token) {
        if (!offLogged) {
            AutoLog("configure off");
            offLogged = true;
        }
        lastSignature.clear();
        WCRMessageCaptureSetPostObjectObserver(nullptr);
        StopPrivateFriendObserver();
        StopGroupFilterObservers();
        if (!gBoundAccountToken) return YES;
        StopAccountMonitor();
        gPrivatePackets.set(false, 0);
        gGroupPackets.set(false, 0);
        gPrivateTransfers.set(false, 0);
        gGroupTransfers.set(false, 0);
        gBoundAccountToken = nil;
        gGeneration.fetch_add(1, std::memory_order_acq_rel);
        CancelCurrentPacket(nullptr);
        CancelTransfers(false);
        CancelTransfers(true);
        SetPacketStatus(nullptr, nullptr);
        SetTransferStatus(nullptr, nullptr);
        if (gSeen.count) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kSeenRetentionSeconds * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                PruneSeen();
            });
        }
        return YES;
    }
    if (!WCRAutoReceiveSupportsProfile(profile) ||
        ((privateTransferAccount || groupTransferAccount) && !WCRTransferReceiveSupportsProfile(profile))) {
        AutoLog("configure reject: profile=%p supports=%d transferSupports=%d pktPriv=%lu pktGroup=%lu trPriv=%lu trGroup=%lu",
                profile, WCRAutoReceiveSupportsProfile(profile) ? 1 : 0,
                WCRTransferReceiveSupportsProfile(profile) ? 1 : 0,
                (unsigned long)privatePacketAccount.length, (unsigned long)groupPacketAccount.length,
                (unsigned long)privateTransferAccount.length, (unsigned long)groupTransferAccount.length);
        WCRAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
        if (error) *error = ReceiveError(@"当前微信构建不支持原生后台收款");
        return NO;
    }
    if (ActiveNativeProfile() != ProfileForBuild(profile->buildVersion) &&
        !PrepareRuntime(profile->buildVersion, profile, error)) {
        AutoLog("configure reject: prepare runtime failed: %s",
                error && *error ? (*error).localizedDescription.UTF8String : "(null)");
        WCRAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
        return NO;
    }
    const std::string account = CurrentAccount();
    const std::string signature = account + "|" +
        (privatePacketAccount ? "P" : "-") + (groupPacketAccount ? "G" : "-") +
        (privateTransferAccount ? "p" : "-") + (groupTransferAccount ? "g" : "-");
    const bool changed = signature != lastSignature;
    if (changed) {
        offLogged = false;
        lastSignature = signature;
        AutoLog("configure account=%s packetPrivate=%d packetGroup=%d transferPrivate=%d transferGroup=%d tokenMatch=%d",
                account.empty() ? "(empty)" : account.c_str(),
                privatePacketAccount ? 1 : 0, groupPacketAccount ? 1 : 0,
                privateTransferAccount ? 1 : 0, groupTransferAccount ? 1 : 0,
                (!account.empty() && token.length == CC_SHA256_DIGEST_LENGTH &&
                 ConstantTimeEqual(token, AccountToken(StringValue(account)))) ? 1 : 0);
    }
    if (token.length != CC_SHA256_DIGEST_LENGTH ||
        (privatePacketAccount && !ConstantTimeEqual(token, privatePacketAccount)) ||
        (groupPacketAccount && !ConstantTimeEqual(token, groupPacketAccount)) ||
        (privateTransferAccount && !ConstantTimeEqual(token, privateTransferAccount)) ||
        (groupTransferAccount && !ConstantTimeEqual(token, groupTransferAccount)) ||
        (!account.empty() && !ConstantTimeEqual(token, AccountToken(StringValue(account))))) {
        AutoLog("configure rejected: token mismatch");
        ClearAutoReceivePreferences();
        WCRAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
        if (error) *error = ReceiveError(@"收款设置与当前账号不匹配，已关闭自动收款");
        return NO;
    }
    if (gBoundAccountToken && !ConstantTimeEqual(gBoundAccountToken, token)) {
        WCRAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
    }
    if (!gBoundAccountToken) {
        gGeneration.fetch_add(1, std::memory_order_acq_rel);
        gBoundAccountToken = [token copy];
    }
    const int64_t nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::system_clock::now().time_since_epoch()).count();
    gPrivatePackets.set(privatePacketAccount != nil, nowMs);
    gGroupPackets.set(groupPacketAccount != nil, nowMs);
    gPrivateTransfers.set(privateTransferAccount != nil, nowMs);
    gGroupTransfers.set(groupTransferAccount != nil, nowMs);
    if (gPackets.current && !GateFor(gPackets.current->receipt).enabled.load()) {
        FinishPacket(gPackets.current, nullptr);
    }
    gPackets.promote();
    if (!privateTransferAccount) CancelTransfers(false);
    if (!groupTransferAccount) CancelTransfers(true);
    WCRMessageCaptureSetPostObjectObserver(WCRAutoReceiveObserveFinalizedObject);
    StartAccountMonitor();
    StartPrivateFriendObserver();
    StartGroupFilterObservers();
    if (changed) {
        AutoLog("configure applied pktPriv=%d pktGroup=%d trPriv=%d trGroup=%d capture=%d",
                gPrivatePackets.enabled.load() ? 1 : 0, gGroupPackets.enabled.load() ? 1 : 0,
                gPrivateTransfers.enabled.load() ? 1 : 0, gGroupTransfers.enabled.load() ? 1 : 0,
                WCRMessageCaptureIsInstalled() ? 1 : 0);
    }
    WCRAutoReceivePump();
    PumpTransfer(false);
    PumpTransfer(true);
    return YES;
}

void WCRAutoReceiveObserveFinalizedObject(const void *object, uint32_t mode) {
    if (!object || !ActiveNativeProfile()) return;
    const bool packets = AnyPacketsEnabled();
    const bool transfers = AnyTransfersEnabled();
    if (!packets && !transfers) return;
    if (mode != 1) return;
    @autoreleasepool {
        try {
            const WCRPatchProfile *patch = gPatchProfile.load(std::memory_order_acquire);
            uint32_t wire = 0;
            if (patch) {
                ReadValue(static_cast<const uint8_t *>(object) + patch->messageTypeOffset, wire);
            }
            const bool appWire = wire == 49 || wire == 2000 || wire == 2001 ||
                wire == 419430449 || wire == 436207665 || wire == 469762097;
            if (!appWire) return;
            auto snapshot = std::make_shared<MessageSnapshot>();
            const char *reason = nullptr;
            if (!CopySnapshot(object, *snapshot, &reason)) {
                // 启动时会回放大量历史消息，stale 属于正常情况，不写日志。
                if (!reason || std::strcmp(reason, "stale") != 0) {
                    AutoLog("observer reject wire=%u reason=%s", wire, reason ? reason : "?");
                }
                return;
            }
            if (WCRAutoReceiveConcealsSnapshot(*snapshot)) return;
            const bool hasPay = snapshot->content.find("<wcpayinfo") != std::string::npos;
            const bool packetWire = snapshot->wireType == 49 ||
                snapshot->wireType == 2001 ||
                snapshot->wireType == 436207665 ||
                snapshot->wireType == 469762097;
            const bool packetCandidate = packets && packetWire && hasPay &&
                snapshot->content.find("receivehongbao") != std::string::npos;
            const bool transferCandidate = transfers && hasPay &&
                snapshot->content.find("<transferid") != std::string::npos;
            if (!packetCandidate && !transferCandidate) return;
            AutoLog("observer msg wire=%u created=%u from=%s to=%s sender=%s len=%zu hasPay=%d packet=%d transfer=%d",
                    snapshot->wireType, snapshot->created, snapshot->from.c_str(),
                    snapshot->to.c_str(), snapshot->sender.c_str(), snapshot->content.size(),
                    hasPay ? 1 : 0, packetCandidate ? 1 : 0, transferCandidate ? 1 : 0);
            std::shared_ptr<DisplayStorage> display;
            if (packetCandidate) {
                if (!ConvertMessage(object, display)) {
                    AutoLog("observer reject: ConvertMessage failed");
                    return;
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                HandleSnapshot(snapshot, display);
            });
        } catch (...) {
            AutoLog("observer exception");
        }
    }
}
