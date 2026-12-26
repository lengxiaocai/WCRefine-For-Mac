#import "WCRPrivateFriendHooks.h"

#import "WCRCodePatch.h"
#import "WCRContactName.h"
#import "WCRGroupName.h"
#import "WCRIDSearch.h"
#import "WCRLibcppString.h"
#import "WCROriginalID.h"
#import "WCRPrivateFriendStore.h"
#import "WCRX86Hook.h"

#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <libkern/OSCacheControl.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <mach/mach_vm.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <sys/mman.h>

#include <atomic>
#include <cmath>
#include <cstddef>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <mutex>
#include <string>
#include <type_traits>
#include <unordered_map>
#include <unordered_set>
#include <vector>

// Trivial 24-byte vector triplet -> indirect x8 (arm64) / hidden rdi (x86_64) when returned by value.
struct WCRVec3 {
    void *begin;
    void *end;
    void *cap;
};
static_assert(sizeof(WCRVec3) == 24, "WCRVec3 must be 24 bytes");

// MessageResource search return value (0x40 bytes).
// CRITICAL: mapBytes holds a libc++ std::unordered_map with an interior pointer; never copy across
// stack slots and never mutate/clear mapBytes (caller executes map.at(1)).
struct WCRMsgResourceResultRaw {
    uint8_t mapBytes[0x28]; // std::unordered_map<uint32_t, std::unordered_set<std::string>>
    WCRVec3 items;          // +0x28: std::vector<std::shared_ptr<MessageResourceResultItem>>
};
static_assert(sizeof(WCRMsgResourceResultRaw) == 0x40, "WCRMsgResourceResultRaw must be 0x40 bytes");
static_assert(offsetof(WCRMsgResourceResultRaw, items) == 0x28, "items must be at +0x28");

namespace {

constexpr uintptr_t kMinValidAddress = 0x1000;
constexpr uintptr_t kMaxUserAddress = 0x00007fffffffffffULL;
constexpr size_t kPrologueLen = 16;
constexpr size_t kResolvePrologueLen = 8;

#if defined(__arm64__)
constexpr size_t kArm64TrampolineBytes = 32;
#endif

constexpr size_t kMaxSessionCount = 50000;
constexpr size_t kMaxFtsListCount = 20000;
constexpr size_t kMaxHashMapCount = 50000;
constexpr size_t kMaxHashBucketCount = 2000000;
constexpr size_t kMaxInnerMsgListCount = 100000;
constexpr size_t kMaxSingleWindowCount = 1000;
constexpr size_t kMaxContactSectionCount = 50000;
constexpr uint64_t kDockBounceSuppressWindowNs = 1500000000ULL;

// Verified WeChat C++ object layouts (270692, 270860 & 270861 arm64 & x86_64).
constexpr size_t kMasterVMReloadFieldAOffset = 0x98;
constexpr size_t kMasterVMUpdateUnreadFieldOffset = 0xa8;
constexpr size_t kMasterVMReloadFieldBOffset = 0xb8;
constexpr size_t kMasterVMStoreOffset = 0x108;
constexpr size_t kMasterStoreCurrentCellOffset = 0x40;
constexpr size_t kSessionCellUnreadPropOffset = 0x50;
constexpr size_t kSessionCellMutePropOffset = 0x80;
constexpr size_t kSessionCellPropValueOffset = 0x78;
constexpr size_t kSessionCellUsernameOffset = 0x158;
constexpr size_t kSessionCellMinReadSize = 0x170;

constexpr size_t kContactSearchFieldOffset = 0x1d0;
constexpr size_t kContactSearchPopoverWeakDataOffset = 0x1e8;
constexpr size_t kContactSearchPopoverOffset = 0x1f0;
constexpr size_t kMainWindowGetChatMasterViewVtableOffset = 0x478;
constexpr size_t kChatMasterViewModelOffset = 0x178;

std::atomic<size_t> gContactSearchFieldOffset{kContactSearchFieldOffset};
std::atomic<size_t> gContactSearchPopoverWeakDataOffset{kContactSearchPopoverWeakDataOffset};
std::atomic<size_t> gContactSearchPopoverOffset{kContactSearchPopoverOffset};
std::atomic<size_t> gMainWindowGetChatMasterViewVtableOffset{kMainWindowGetChatMasterViewVtableOffset};
std::atomic<size_t> gChatMasterViewModelOffset{kChatMasterViewModelOffset};

constexpr size_t kVoipInviteMinReadSize = 0x58;
constexpr size_t kVoipInviteCallerOffset = 0x08;
constexpr size_t kVoipInviteMembersVecOffset = 0x40;
constexpr size_t kVoipServiceMinReadSize = 0x290;
constexpr size_t kVoipServiceGroupChatroomOffset = 0x270;
constexpr size_t kMaxVoipMemberCount = 512;

constexpr size_t kSnsItemMinReadSize = 0x188;
constexpr size_t kSnsItemUsernameOffset = 0x168;

constexpr size_t kSearchRecentEntrySize = 0x38;
constexpr size_t kMaxRecentSearchCount = 512;

constexpr size_t kPickerDmMinReadSize = 0x140;
constexpr size_t kPickerDmVectorOffsets[3] = {0xf8, 0x110, 0x128};
constexpr size_t kPickerItemSize = 0x90;
constexpr size_t kPickerItemStringOffsets[5] = {0x08, 0x20, 0x38, 0x50, 0x68};
constexpr size_t kMaxPickerItemCount = 32768;
#if defined(__arm64__)
constexpr size_t kPickerDmOffset = 0x248;
constexpr size_t kPickerDm2Offset = 0x2f8;
#else
constexpr size_t kPickerDmOffset = 0x268;
constexpr size_t kPickerDm2Offset = 0x318;
#endif

constexpr size_t kFwdRecentRecordSize = 0x28;
constexpr size_t kMaxFwdRecentRecordCount = 8192;

constexpr size_t kChatSendItemMinReadSize = 0x5c0;
constexpr size_t kChatSendItemMsgTypeOffset = 0xe4;
constexpr size_t kChatSendItemTextOffset = 0x5a8;
constexpr int32_t kChatSendMsgTypeText = 1;
constexpr size_t kChatSenderInputViewOffset = 0x10;
constexpr size_t kChatInputViewGuardOffset = 0x2a0;
constexpr size_t kChatInputViewEditOffset = 0x210;
constexpr size_t kChatInputEditClearVtableOffset = 0x210;

std::atomic<size_t> gChatInputViewGuardOffset{kChatInputViewGuardOffset};
std::atomic<size_t> gChatInputViewEditOffset{kChatInputViewEditOffset};
std::atomic<size_t> gChatInputEditClearVtableOffset{kChatInputEditClearVtableOffset};

constexpr size_t kSessionCellOwnerOffset = 0x278;

constexpr size_t kListSizeOffset = 0x10;
constexpr size_t kListItemOffset = 0x10;
constexpr size_t kContactFtsNodeSize = 0xB8;
constexpr size_t kContactFtsNodeUsernameOffset = 0x40; // node+0x10 item + 0x30 username

constexpr size_t kChatroomFtsNodeSize = 0xA0;
constexpr size_t kChatroomFtsMemberUsernameOffset = 0x30;
constexpr size_t kChatroomFtsRoomUsernameOffset = 0x48;

constexpr size_t kHashBucketsOffset = 0x00;
constexpr size_t kHashBucketCountOffset = 0x08;
constexpr size_t kHashFirstNodeOffset = 0x10;
constexpr size_t kHashSizeOffset = 0x18;
constexpr size_t kHashNodeNextOffset = 0x00;
constexpr size_t kHashNodeHashOffset = 0x08;
constexpr size_t kHashNodeIdOffset = 0x10;
constexpr size_t kName2IdNodeStringOffset = 0x18;
constexpr size_t kName2IdNodeMinReadSize = 0x30;
constexpr size_t kMsgFtsOuterNodeSize = 0x30;
constexpr size_t kMsgFtsOuterListOffset = 0x18;
constexpr size_t kMsgFtsOuterListSizeOffset = 0x28;
constexpr size_t kMsgFtsInnerNodeSize = 0x30;

constexpr size_t kContactSectionIdOffset = 0x4c;
constexpr uint8_t kContactSectionIdSkip = 2;
constexpr size_t kContactSectionBeginOffset = 0x78;
constexpr size_t kContactSectionEndOffset = 0x80;
constexpr size_t kContactSectionItemStride = 0x1B8;
constexpr size_t kContactsUIMgrDataModelOffset = 0x20;

constexpr size_t kSingleWindowMapOffset = 0x30;
constexpr size_t kSingleWindowFirstNodeOffset = 0x40;
constexpr size_t kSingleWindowMapCountOffset = 0x48;
constexpr size_t kSingleWindowNodeUsernameOffset = 0x10;
constexpr size_t kSingleWindowNodePtrOffset = 0x28;
constexpr size_t kSingleWindowNodeReadSize = 0x30;

// Phase-3 verified WeChat C++ object layouts (270692 arm64 & x86_64).
constexpr size_t kMsgResourceItemMinReadSize = 0x38;
constexpr size_t kMsgResourceItemChatNameOffset = 0x08;
constexpr size_t kMsgResourceItemSenderOffset = 0x20;
constexpr size_t kMaxMsgResourceItemCount = 65536;

constexpr size_t kFavXmlMaxTotalBytes = 16u * 1024u * 1024u; // 16 MB
constexpr size_t kFavXmlFullScanThreshold = 256u * 1024u;    // 256 KB
constexpr size_t kFavXmlHalfScanBytes = 128u * 1024u;        // 128 KB head + 128 KB tail
constexpr size_t kFavItemStride = 0x7d0;
constexpr size_t kFavItemXmlOffset = 0x38;
constexpr size_t kFavItemLocalIdOffset = 0x780;
constexpr size_t kFavDetailItemMinReadSize = 0x810;
constexpr size_t kFavDetailItemXmlOffset = 0xc0;
constexpr size_t kFavDetailItemLocalIdOffset = 0x808;
constexpr size_t kMaxFavItemCount = 32768;
constexpr size_t kMaxConcealedFavLocalIds = 16384;

constexpr size_t kSnsDataItemSize = 0x328;
constexpr size_t kSnsDataItemLikeCountOffset = 0x38;
constexpr size_t kSnsDataItemLikeVecOffset = 0x40;
constexpr size_t kSnsDataItemCommentCountOffset = 0x58;
constexpr size_t kSnsDataItemCommentVecOffset = 0x60;
constexpr size_t kSnsCommentMinReadSize = 0x90;
constexpr size_t kSnsCommentUsernameOffset = 0x10;
constexpr size_t kSnsCommentRefUsernameOffset = 0x78;
constexpr size_t kMaxSnsLikeCommentCount = 8192;

constexpr size_t kSnsMessageMinReadSize = 0xd0;
constexpr size_t kSnsMessageCreateTimeOffset = 0x54;
constexpr size_t kSnsMessageFeedIdOffset = 0x60;
constexpr size_t kSnsMessageFromUsernameOffset = 0x88;
constexpr size_t kSnsMessageToUsernameOffset = 0xb8;
constexpr size_t kMaxSnsMessageCount = 16384;
constexpr size_t kSnsUnreadTaskSummaryPtrOffset = 0x10;
constexpr size_t kSnsUnreadSummaryMinReadSize = 0x20;
constexpr size_t kSnsUnreadSummaryTotalOffset = 0x00;
constexpr size_t kSnsUnreadSummaryNewestTimeOffset = 0x0c;
constexpr size_t kSnsUnreadSummaryNewestFeedIdOffset = 0x18;

// ProfileViewModelBase::NotifyDataUpdated & ProfileData layout (270692 arm64 & x86_64).
constexpr size_t kProfileVMDataPtrOffset = 0x188;
std::atomic<size_t> gProfileVMDataPtrOffset{kProfileVMDataPtrOffset};
constexpr size_t kProfileDataMinReadSize = 0x4c0;
constexpr size_t kProfileDataContactUsernameOffset = 0x38;
constexpr size_t kProfileDataContactTypeOffset = 0x80;
constexpr size_t kProfileDataDisplayNameOffset = 0x98;
constexpr size_t kProfileDataNickNameOffset = 0xb0;
constexpr size_t kProfileDataRemarkOffset = 0xe0;
constexpr size_t kProfileDataTargetUsernameOffset = 0x4a0;
constexpr uint32_t kContactTypeFriendMask = 0x01u;
constexpr uint32_t kContactTypeBlacklistMask = 0x08u;
constexpr uint32_t kContactTypeStarMask = 0x40u;
constexpr uint32_t kProfileNonFriendClearMask =
    kContactTypeFriendMask | kContactTypeBlacklistMask | kContactTypeStarMask;

struct SharedPtrPair {
    void *ptr;
    void *ctrl;
};
static_assert(sizeof(SharedPtrPair) == 16, "SharedPtrPair must be 16 bytes");

struct WCRQPointerRaw {
    void *d;
    void *value;
};
static_assert(sizeof(WCRQPointerRaw) == 16, "WCRQPointerRaw");

struct ListNodeHeader {
    ListNodeHeader *prev;
    ListNodeHeader *next;
};
static_assert(sizeof(ListNodeHeader) == 16, "ListNodeHeader must be 16 bytes");

// Trivial 24-byte struct -> returned indirectly via x8 (arm64) / hidden rdi (x86_64).
struct ChatroomFtsRet {
    void *listPtr;
    void *ctrl;
    uint64_t engaged;
};
static_assert(sizeof(ChatroomFtsRet) == 24, "ChatroomFtsRet must be 24 bytes");

// Trivial 40-byte struct -> returned indirectly via x8 (arm64) / hidden rdi (x86_64).
struct MsgFtsRet {
    void *sessionMap;
    void *sessionCtrl;
    void *name2idMap;
    void *name2idCtrl;
    uint32_t flag;
    uint32_t pad;
};
static_assert(sizeof(MsgFtsRet) == 0x28, "MsgFtsRet must be 0x28 bytes");

// Trivial 24-byte std::string raw storage -> indirect x8 (arm64) / hidden rdi (x86_64) when returned by value.
struct WCRLibcppStringRaw {
    uint8_t bytes[24];
};
static_assert(sizeof(WCRLibcppStringRaw) == 24, "WCRLibcppStringRaw must be 24 bytes");

// Itanium ABI pointer-to-member-function representation (64-bit).
struct WCRMemberFnPtr {
    uintptr_t fn;
    uintptr_t adj;
};
static_assert(sizeof(WCRMemberFnPtr) == 16, "WCRMemberFnPtr must be 16 bytes");

// Non-trivially destructible QMetaObject::Connection wrapper -> guaranteed indirect sret (x8 / rdi).
struct WCRQtConnection {
    void *d_ptr = nullptr;
    WCRQtConnection() = default;
    ~WCRQtConnection() {}
    WCRQtConnection(const WCRQtConnection &) = delete;
    WCRQtConnection &operator=(const WCRQtConnection &) = delete;
};
static_assert(sizeof(WCRQtConnection) == sizeof(void *), "WCRQtConnection must be pointer-sized");
static_assert(!std::is_trivially_destructible_v<WCRQtConnection>,
              "WCRQtConnection must be non-trivially destructible for sret ABI");

// Sanity checks for matching Apple libc++ container layout.
static_assert(sizeof(std::shared_ptr<void>) == 16, "std::shared_ptr<void> layout mismatch");
static_assert(sizeof(std::unordered_map<uint32_t, std::string>) == 0x28,
              "std::unordered_map layout mismatch");
static_assert(sizeof(std::unordered_set<uint32_t>) == 0x28,
              "std::unordered_set layout mismatch");

struct WCRSnsDataItemShim {
    std::shared_ptr<void> origOwner;
    std::vector<std::shared_ptr<void>> filteredLikes;
    std::vector<std::shared_ptr<void>> filteredComments;
    alignas(16) uint8_t data[kSnsDataItemSize];
};

using SessionInitFn = void (*)(void *vm);
using SessionDtorFn = void (*)(void *vm);
using SessionRebuildFn = void (*)(void *vm, uint8_t keepSelection);
using SessionReloadFn = void (*)(void *vm);
using SessionUpdateUnreadFn = void (*)(void *vm);

using ChatSearchInputFn = void (*)(void *self, const void *qstr, uint32_t fromInput);
using ChatSearchFinishFn = void (*)(void *self);
using ContactSearchInputFn = void (*)(void *self, const void *qstr, uint32_t flag);
using XSearchFieldClearFn = void (*)(void *searchField);
using PopoverSearchChangedFn = void (*)(void *self, const void *qstr);
using PopoverDismissFn = void (*)(void *self);
using PopoverFinishSignalFn = void (*)(void *self);

using ContactFtsItemDtorFn = void (*)(void *item);
using ChatroomMemberFtsFn = ChatroomFtsRet (*)(void *engine,
                                               const void *query,
                                               uint32_t isPinyin,
                                               void *cancelFlag);
using ChatroomMemberFtsItemDtorFn = void (*)(void *item);
using MsgFtsShardSearchFn = MsgFtsRet (*)(void *engine, const void *queryParams, void *arg2);
using MsgFtsName2IdResolveFn = std::unordered_map<uint32_t, std::string> (*)(
    void *engine,
    const std::unordered_set<uint32_t> *missing);

using ContactSectionReplaceFn = void (*)(void *sec, const void *items);
using ContactSectionRemoveFn = void (*)(void *sec, const std::string *username);
using ContactUIMgrUpsertFn = void (*)(void *mgr, const void *usernameStr);
using ContactUIMgrInsertSecFn = void (*)(void *mgr, const void *contactItem, void *secArg);
using ContactUIMgrGetDataModelFn = std::shared_ptr<void> (*)(void *mgr);
using ContactDataModelGetSectionsFn = std::vector<std::shared_ptr<void>> (*)(void *dataModel);
using ContactsUIMgrDtorFn = void (*)(void *mgr);

using SessionSelectByIndexFn = void (*)(void *vm, int32_t index, const void *cellSp, int32_t scene);
using SessionSetSelectedFn = void (*)(void *vm, const void *cellSp, const void *arg2, int32_t scene);
using SessionSelectByUsernameFn = void (*)(void *vm, const void *usernameStr, int32_t scene);
using OpenSingleWindowFn = void (*)(const void *sessionData,
                                    void *parent,
                                    uint8_t flag,
                                    int32_t scene,
                                    int32_t origin);
using AppContextGetFn = void *(*)(void *gApp);
using SingleWindowSvcGetFn = void *(*)(void *appCtx);
using WidgetCloseHelperFn = void (*)(void *dPtr, int32_t flag);

using QMetaObjectCastFn = void *(*)(const void *metaObj, void *obj);
using ServiceLocatorInstanceFn = void *(*)(void);
using ServiceContextGetServiceFn = std::shared_ptr<void> (*)(void *ctx, const void *keyObj);

using FwdRecentIsExcludedFn = uint8_t (*)(void *self, const void *sessionData);

using VoipOnRecvInviteFn = void (*)(void *self,
                                    const void *inviteInfo,
                                    uint32_t flag,
                                    uint32_t scene,
                                    bool isSub);

using SnsBuildFeedVMsFn = WCRVec3 (*)(void *self, const void *itemSharedPtr, int scene);
using SnsAddSingleItemFn = void (*)(void *self, const void *itemSharedPtr);

using RecentSearchLoadedFn = void (*)(void *vm, const WCRVec3 *items);

using PickerThunkFn = void (*)(void *closure);
using PickerDualDmChangedFn = void (*)(void *view);
using FwdRecentGetFn = void (*)(void *mgr, int32_t maxCount, WCRVec3 *outVec);

using ChatSendHandlerFn = void (*)(void *sender, int32_t sendSource, void *msgListPtr);

using SessionContextMenuFn = void (*)(void *cell, const void *pos);
using XMenuPopupFn = void (*)(void *menu, const void *pos, int32_t flags);
using XMenuAddItemFn = void *(*)(void *menu, const void *qstrPtr, void *style);
using SessionCellGetUsernameFn = WCRLibcppStringRaw (*)(void *owner);
using QStringFromUtf8Fn = void *(*)(const char *str, int32_t size);
using QArrayDataDeallocateFn = void (*)(void *data, size_t objectSize, size_t alignment);
using QObjectConnectImplFn = WCRQtConnection (*)(const void *sender,
                                                 void **signal,
                                                 const void *receiver,
                                                 void **slotPtr,
                                                 void *slotObj,
                                                 int32_t type,
                                                 const int32_t *types,
                                                 const void *senderMetaObject);
using QConnectionDtorFn = void (*)(WCRQtConnection *conn);

// Phase-3 hook & helper function types.
#if defined(__x86_64__)
using MsgResourceSearchGlobalFn = WCRMsgResourceResultRaw *(*)(WCRMsgResourceResultRaw *sret,
                                                               void *self,
                                                               uint32_t mode,
                                                               const void *kw,
                                                               const void *sp1,
                                                               const void *sp2);
using MsgResourceSearchPerChatFn = WCRMsgResourceResultRaw *(*)(WCRMsgResourceResultRaw *sret,
                                                                void *self,
                                                                uint32_t mode,
                                                                const void *kw,
                                                                const void *sp1);
#endif

using FavItemMoveAssignFn = void *(*)(void *dst, void *src);
using FavItemDtorFn = void (*)(void *item);
using FavFtsSearchByKeywordFn = WCRVec3 (*)(void *self, const void *keyword);
using FavFtsSearchFilteredFn = void (*)(void *self,
                                        const void *keyword,
                                        const void *filter,
                                        WCRVec3 *outVec);
using FavListShouldIncludeFn = bool (*)(void *self, const void *tag, const void *favItemIndex);
using FavListOnBatchGetFn = void (*)(void *ctx, const WCRVec3 *items);
using FavDetailListSetItemsFn = void (*)(void *model, const WCRVec3 *items);

// Return void* to preserve Darwin ARM64 C1/C2 constructor return value (this in x0);
// harmless on x86_64 where rax is caller-saved.
using SnsLikeCommentVMCtorFn = void *(*)(void *self,
                                         const std::shared_ptr<void> *itemSp,
                                         int32_t scene);
using SnsFeedBaseSetDataItemFn = void (*)(void *self, const std::shared_ptr<void> *itemSp);

using SnsLoadMessagesFromDBFn = WCRVec3 (*)(void *db,
                                            uint32_t cursorTime,
                                            uint32_t cursorLocalId,
                                            uint32_t flag,
                                            uint32_t limit,
                                            uint8_t isUnreadOnly);
using SnsBuildUnreadMsgSummaryFn = bool (*)(void *task);
using ProfileNotifyDataUpdatedFn = void (*)(void *vm);

using PostNotifImp = void (*)(id, SEL, NSString *, NSString *, NSString *, id, BOOL);
using WillPresentNotifImp = void (*)(id, SEL, id, id, void (^)(NSUInteger));
using DidReceiveNotifRespImp = void (*)(id, SEL, id, id, void (^)(void));
using RequestUserAttentionImp = NSInteger (*)(id, SEL, NSRequestUserAttentionType);

os_log_t PFLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.wcrefine.mac", "private-friends");
    });
    return log;
}

NSError *PFError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.PrivateFriends"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"私密好友保护初始化失败"}];
}

struct ScopedBoolGuard {
    bool &flag;
    bool active = false;

    explicit ScopedBoolGuard(bool &f) : flag(f) {
        if (!flag) {
            flag = true;
            active = true;
        }
    }
    ~ScopedBoolGuard() {
        if (active) flag = false;
    }
    ScopedBoolGuard(const ScopedBoolGuard &) = delete;
    ScopedBoolGuard &operator=(const ScopedBoolGuard &) = delete;
};

struct ScopedVectorOverride {
    uint8_t *slot = nullptr;
    void *saved[3] = {nullptr, nullptr, nullptr};
    void *replacement[3] = {nullptr, nullptr, nullptr};

    ScopedVectorOverride(uint8_t *vectorBase, void *beginPtr, void *endPtr, void *capPtr)
        : slot(vectorBase) {
        memcpy(saved, slot, sizeof(saved));
        replacement[0] = beginPtr;
        replacement[1] = endPtr;
        replacement[2] = capPtr;
        memcpy(slot, replacement, sizeof(replacement));
    }
    ~ScopedVectorOverride() {
        if (slot && memcmp(slot, replacement, sizeof(replacement)) == 0) {
            memcpy(slot, saved, sizeof(saved));
        }
    }
    ScopedVectorOverride(const ScopedVectorOverride &) = delete;
    ScopedVectorOverride &operator=(const ScopedVectorOverride &) = delete;
};

bool FindWeChatSlide(uintptr_t *outSlide) {
    if (!outSlide) return false;
    const uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; ++i) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "/Contents/Resources/wechat.dylib")) {
            *outSlide = static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(i));
            return true;
        }
    }
    return false;
}

bool RangeHasProtection(const void *address, size_t length, vm_prot_t required) {
    if (!address || length == 0) return false;
    uintptr_t current = reinterpret_cast<uintptr_t>(address);
    if (current < kMinValidAddress) return false;
    if (current > kMaxUserAddress || length > kMaxUserAddress - current) return false;
    const uintptr_t end = current + length;

    while (current < end) {
        mach_vm_address_t region = static_cast<mach_vm_address_t>(current);
        mach_vm_size_t regionSize = 0;
        vm_region_basic_info_data_64_t info = {};
        mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t objectName = MACH_PORT_NULL;
        kern_return_t kr = mach_vm_region(mach_task_self(),
                                          &region,
                                          &regionSize,
                                          VM_REGION_BASIC_INFO_COUNT_64,
                                          reinterpret_cast<vm_region_info_t>(&info),
                                          &infoCount,
                                          &objectName);
        if (objectName != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), objectName);
        if (kr != KERN_SUCCESS || regionSize == 0 ||
            region > current || (info.protection & required) != required) {
            return false;
        }
        const uintptr_t next = static_cast<uintptr_t>(region + regionSize);
        if (next <= current) return false;
        current = next;
    }
    return true;
}

bool IsReadable(const void *address, size_t length) {
    return RangeHasProtection(address, length, VM_PROT_READ);
}

bool IsExecutable(const void *address, size_t length) {
    return RangeHasProtection(address, length, VM_PROT_READ | VM_PROT_EXECUTE);
}

template <typename T>
bool SafeRead(const void *address, T *out) {
    if (!out || !IsReadable(address, sizeof(T))) return false;
    memcpy(out, address, sizeof(T));
    return true;
}

bool SafeReadReadablePtr(const void *base, size_t offset) {
    if (!base) return false;
    void *ptr = nullptr;
    if (!SafeRead(static_cast<const uint8_t *>(base) + offset, &ptr) || !ptr) {
        return false;
    }
    return IsReadable(ptr, sizeof(void *));
}

bool HasAnyNonZeroByte(const uint8_t *bytes, size_t len) {
    if (!bytes) return false;
    for (size_t i = 0; i < len; ++i) {
        if (bytes[i] != 0) return true;
    }
    return false;
}

bool ResolveRVA(uintptr_t slide, uint64_t rva, uintptr_t *outAddr) {
    if (rva == 0 || !outAddr) return false;
    const uintptr_t addr = slide + static_cast<uintptr_t>(rva);
    if (addr < slide || addr < kMinValidAddress) return false;
    *outAddr = addr;
    return true;
}

bool CheckPrologue(uintptr_t slide,
                   uint64_t rva,
                   const uint8_t *expected,
                   size_t len,
                   uintptr_t *outAddr = nullptr) {
    if (!HasAnyNonZeroByte(expected, len)) return false;
    uintptr_t addr = 0;
    if (!ResolveRVA(slide, rva, &addr)) return false;
    const void *ptr = reinterpret_cast<const void *>(addr);
    if (!IsReadable(ptr, len)) return false;
    if (memcmp(ptr, expected, len) != 0) return false;
    if (outAddr) *outAddr = addr;
    return true;
}

template <typename Fn>
Fn VerifyHelper(uintptr_t slide, uint64_t rva, const uint8_t *expected, size_t len) {
    uintptr_t addr = 0;
    if (!CheckPrologue(slide, rva, expected, len, &addr)) return nullptr;
    return reinterpret_cast<Fn>(addr);
}

struct InlineHookSlot {
    uint8_t *entry = nullptr;
    std::atomic_bool installed{false};
#if defined(__arm64__)
    uint8_t saved[16] = {};
    void *hookFn = nullptr;
    std::atomic<void *> trampoline{nullptr};
#elif defined(__x86_64__)
    WCRX86Hook x86 = {};
#endif

    template <typename Fn>
    Fn original() const {
#if defined(__arm64__)
        return reinterpret_cast<Fn>(trampoline.load(std::memory_order_acquire));
#elif defined(__x86_64__)
        return x86.original<Fn>();
#endif
    }
};

BOOL InstallInlineHook(InlineHookSlot *slot,
                       uintptr_t slide,
                       uint64_t rva,
                       const uint8_t *expectedPrologue,
                       uint8_t hookLen,
                       void *hookFn,
                       NSError **error) {
    if (!slot || !expectedPrologue || !hookFn) {
        if (error) *error = PFError(@"Hook 参数不完整");
        return NO;
    }
    if (slot->installed.load(std::memory_order_acquire)) return YES;

    uintptr_t addr = 0;
    if (!CheckPrologue(slide, rva, expectedPrologue, kPrologueLen, &addr)) {
        if (error) *error = PFError(@"函数序言字节不匹配");
        return NO;
    }
    uint8_t *entry = reinterpret_cast<uint8_t *>(addr);

#if defined(__arm64__)
    (void)hookLen;
    void *tramp = slot->trampoline.load(std::memory_order_acquire);
    if (tramp) {
        if (slot->entry != entry || slot->hookFn != hookFn ||
            memcmp(slot->saved, expectedPrologue, kPrologueLen) != 0) {
            if (error) *error = PFError(@"已保存的 arm64 Hook 信息不匹配");
            return NO;
        }
    } else {
        tramp = mmap(nullptr, kArm64TrampolineBytes, PROT_READ | PROT_WRITE,
                     MAP_PRIVATE | MAP_ANON, -1, 0);
        if (tramp == MAP_FAILED) {
            if (error) *error = PFError(@"无法分配 arm64 跳板内存");
            return NO;
        }
        uint8_t *t = static_cast<uint8_t *>(tramp);
        memcpy(t, expectedPrologue, kPrologueLen);
        const uint32_t ldrX16 = 0x58000050u; // ldr x16, #8
        const uint32_t brX16 = 0xD61F0200u;  // br x16
        const uint64_t resume = reinterpret_cast<uint64_t>(entry + kPrologueLen);
        memcpy(t + 16, &ldrX16, sizeof(ldrX16));
        memcpy(t + 20, &brX16, sizeof(brX16));
        memcpy(t + 24, &resume, sizeof(resume));
        sys_icache_invalidate(t, kArm64TrampolineBytes);
        if (mprotect(t, kArm64TrampolineBytes, PROT_READ | PROT_EXEC) != 0) {
            munmap(t, kArm64TrampolineBytes);
            if (error) *error = PFError(@"无法设置 arm64 跳板为可执行");
            return NO;
        }
        slot->entry = entry;
        slot->hookFn = hookFn;
        memcpy(slot->saved, expectedPrologue, kPrologueLen);
        slot->trampoline.store(tramp, std::memory_order_release);
    }

    uint8_t patch[16] = {};
    const uint32_t ldrX16 = 0x58000050u;
    const uint32_t brX16 = 0xD61F0200u;
    const uint64_t target = reinterpret_cast<uint64_t>(hookFn);
    memcpy(patch + 0, &ldrX16, sizeof(ldrX16));
    memcpy(patch + 4, &brX16, sizeof(brX16));
    memcpy(patch + 8, &target, sizeof(target));
    if (!WCRPatchCodeBytes(entry, patch, sizeof(patch), error)) {
        return NO;
    }
    slot->installed.store(true, std::memory_order_release);
    return YES;
#elif defined(__x86_64__)
    if (hookLen < 5 || hookLen > 16) {
        if (error) *error = PFError(@"x86_64 Hook 覆盖长度无效");
        return NO;
    }
    if (!WCRX86HookInstall(&slot->x86, entry, expectedPrologue, kPrologueLen,
                           hookLen, hookFn, error)) {
        return NO;
    }
    slot->entry = entry;
    slot->installed.store(true, std::memory_order_release);
    return YES;
#endif
}

BOOL UninstallInlineHook(InlineHookSlot *slot, NSError **error) {
    if (!slot || !slot->installed.load(std::memory_order_acquire)) return YES;
#if defined(__arm64__)
    if (!WCRPatchCodeBytes(slot->entry, slot->saved, kPrologueLen, error)) {
        return NO;
    }
    slot->installed.store(false, std::memory_order_release);
    return YES;
#elif defined(__x86_64__)
    if (!WCRX86HookUninstall(&slot->x86, error)) {
        return NO;
    }
    slot->installed.store(false, std::memory_order_release);
    return YES;
#endif
}

struct FreeGuard {
    void *ptr = nullptr;
    explicit FreeGuard(void *p) : ptr(p) {}
    ~FreeGuard() {
        if (ptr) std::free(ptr);
    }
    FreeGuard(const FreeGuard &) = delete;
    FreeGuard &operator=(const FreeGuard &) = delete;
};

void *ResolveReadableRVA(uintptr_t slide, uint64_t rva, size_t minBytes = sizeof(void *)) {
    uintptr_t addr = 0;
    if (!ResolveRVA(slide, rva, &addr)) return nullptr;
    auto *ptr = reinterpret_cast<void *>(addr);
    return IsReadable(ptr, minBytes) ? ptr : nullptr;
}

uintptr_t ResolveExecutableRVA(uintptr_t slide, uint64_t rva, size_t minBytes = 4) {
    uintptr_t addr = 0;
    if (!ResolveRVA(slide, rva, &addr)) return 0;
    return IsExecutable(reinterpret_cast<const void *>(addr), minBytes) ? addr : 0;
}

void DestroyLibcppStringAt(uint8_t *strBytes) {
    if (!strBytes || !IsReadable(strBytes, 24)) return;
#if defined(__x86_64__)
    if ((strBytes[0] & 0x01u) != 0) {
        uint64_t capField = 0;
        void *dataPtr = nullptr;
        memcpy(&capField, strBytes + 0, sizeof(capField));
        memcpy(&dataPtr, strBytes + 16, sizeof(dataPtr));
        const uint64_t cap = capField & ~1ULL;
        if (dataPtr && cap > 0 && cap <= (1ULL << 26)) {
            ::operator delete(dataPtr, static_cast<size_t>(cap));
        }
    }
#else
    if (static_cast<int8_t>(strBytes[23]) < 0) {
        void *dataPtr = nullptr;
        uint64_t capField = 0;
        memcpy(&dataPtr, strBytes + 0, sizeof(dataPtr));
        memcpy(&capField, strBytes + 16, sizeof(capField));
        const uint64_t cap = capField & 0x7fffffffffffffffULL;
        if (dataPtr && cap > 0 && cap <= (1ULL << 26)) {
            ::operator delete(dataPtr, static_cast<size_t>(cap));
        }
    }
#endif
    memset(strBytes, 0, 24);
}

void *SafeVtableCallPtr(void *obj, size_t vtableByteOffset) {
    if (!obj) return nullptr;
    void **vtable = nullptr;
    if (!SafeRead(obj, &vtable) || !vtable) return nullptr;
    void *fnAddr = nullptr;
    if (!SafeRead(reinterpret_cast<const uint8_t *>(vtable) + vtableByteOffset, &fnAddr) ||
        !fnAddr || !IsExecutable(fnAddr, 4)) {
        return nullptr;
    }
    using VtableGetPtrFn = void *(*)(void *self);
    return reinterpret_cast<VtableGetPtrFn>(fnAddr)(obj);
}

template <size_t kVtableByteOffset>
std::shared_ptr<void> SafeVtableCallSharedPtr(void *obj) {
    if (!obj) return {};
    void **vtable = nullptr;
    if (!SafeRead(obj, &vtable) || !vtable) return {};
    void *fnAddr = nullptr;
    if (!SafeRead(reinterpret_cast<const uint8_t *>(vtable) + kVtableByteOffset, &fnAddr) ||
        !fnAddr || !IsExecutable(fnAddr, 4)) {
        return {};
    }
    using VtableGetSharedPtrFn = std::shared_ptr<void> (*)(void *self);
    return reinterpret_cast<VtableGetSharedPtrFn>(fnAddr)(obj);
}

bool IsConcealedLibcppString(const void *strObj, bool strObjAlreadyChecked = false) {
    if (!strObj) return false;
    if (!strObjAlreadyChecked && !IsReadable(strObj, 24)) return false;
    WCRLibcppStringView view = WCRInspectLibcppString(static_cast<const uint8_t *>(strObj));
    if (!view.valid || !view.data || view.length == 0 || view.length > 512) return false;
    if (view.isLong && !IsReadable(view.data, view.length)) return false;
    return WCRPrivateFriendShouldConcealUTF8(view.data, view.length);
}

bool ReadLibcppString(const void *strObj, std::string &out, bool strObjAlreadyChecked = false) {
    if (!strObj) return false;
    if (!strObjAlreadyChecked && !IsReadable(strObj, 24)) return false;
    WCRLibcppStringView view = WCRInspectLibcppString(static_cast<const uint8_t *>(strObj));
    if (!view.valid || !view.data || view.length == 0 || view.length > 512) return false;
    if (view.isLong && !IsReadable(view.data, view.length)) return false;
    out.assign(view.data, view.length);
    return true;
}

bool ReadConcealedLibcppString(const void *strObj,
                               std::string &out,
                               bool strObjAlreadyChecked = false) {
    if (!strObj) return false;
    if (!strObjAlreadyChecked && !IsReadable(strObj, 24)) return false;
    WCRLibcppStringView view = WCRInspectLibcppString(static_cast<const uint8_t *>(strObj));
    if (!view.valid || !view.data || view.length == 0 || view.length > 512) return false;
    if (view.isLong && !IsReadable(view.data, view.length)) return false;
    if (!WCRPrivateFriendShouldConcealUTF8(view.data, view.length)) return false;
    out.assign(view.data, view.length);
    return true;
}

NSString *ReadQString(const void *qstrPtr) {
    const uint8_t *d = nullptr;
    if (!SafeRead(qstrPtr, &d) || !d) return nil;
    if (!IsReadable(d, 24)) return nil;
    int32_t size = 0;
    ptrdiff_t offset = 0;
    memcpy(&size, d + 4, sizeof(size));
    memcpy(&offset, d + 16, sizeof(offset));
    if (size <= 0 || size > 128) return nil;
    if (offset < 24 || offset > 4096) return nil;
    const uintptr_t base = reinterpret_cast<uintptr_t>(d);
    const uintptr_t off = static_cast<uintptr_t>(offset);
    if (off > kMaxUserAddress - base) return nil;
    const auto *u16 = reinterpret_cast<const unichar *>(base + off);
    const size_t byteLen = static_cast<size_t>(size) * sizeof(unichar);
    if (!IsReadable(u16, byteLen)) return nil;
    return [[NSString alloc] initWithCharacters:u16 length:static_cast<NSUInteger>(size)];
}

size_t ConstrainHash(size_t hash, size_t bucketCount) {
    if ((bucketCount & (bucketCount - 1)) == 0) {
        return hash & (bucketCount - 1);
    }
    return hash % bucketCount;
}

bool UnlinkListNode(uint8_t *listPtr, ListNodeHeader *cur) {
    if (!listPtr || !cur) return false;
    ListNodeHeader *prev = cur->prev;
    ListNodeHeader *next = cur->next;
    if (!prev || !next) return false;
    if (!IsReadable(prev, sizeof(ListNodeHeader)) || !IsReadable(next, sizeof(ListNodeHeader))) {
        return false;
    }
    if (prev->next != cur || next->prev != cur) return false;
    prev->next = next;
    next->prev = prev;
    size_t count = 0;
    memcpy(&count, listPtr + kListSizeOffset, sizeof(count));
    if (count > 0) {
        --count;
        memcpy(listPtr + kListSizeOffset, &count, sizeof(count));
    }
    return true;
}

// ============================================================================
// Global State
// ============================================================================

std::mutex gLifecycleMutex;
std::atomic_bool gCppHooksInstalled{false};
std::atomic_bool gNotifServiceSwizzled{false};
std::atomic_bool gProfileSupportsCpp{false};
std::atomic<uint32_t> gActiveCapabilities{WCRPrivateFriendCapabilityNone};
std::atomic<WCRPrivateFriendHUDCallback> gHUDCallback{nullptr};
std::atomic<WCRPrivateFriendUnreadDotCallback> gUnreadDotCallback{nullptr};
std::atomic<uint32_t> gConcealedUnreadCount{0};

// Diagnostic detail flags (non-sensitive booleans only).
struct HookDetailStatus {
    bool sessionInit = false;
    bool sessionDtor = false;
    bool sessionRebuild = false;
    bool sessionRefreshHelpers = false;
    bool chatSearchInput = false;
    bool chatSearchFinish = false;
    bool contactSearchInput = false;
    bool xSearchFieldClear = false;
    bool popoverSearchChanged = false;
    bool popoverClearHelpers = false;
    bool contactFtsFilter = false;
    bool chatroomMemberFtsFilter = false;
    bool msgFtsShardFilter = false;
    bool msgFtsResolve = false;
    bool contactSectionReplace = false;
    bool contactUIMgrUpsert = false;
    bool contactUIMgrInsertSec = false;
    bool contactLiveRefreshHelpers = false;
    bool contactsUIMgrDtor = false;
    bool masterVMResolver = false;
    bool contactsUIMgrResolver = false;
    bool sessionSetSelected = false;
    bool sessionSelectByUsername = false;
    bool openSingleWindow = false;
    bool evictPaneHelper = false;
    bool singleWindowEnum = false;
    bool widgetCloseHelper = false;
    bool fwdRecentIsExcluded = false;
    bool voipOnRecvInvite = false;
    bool snsBuildFeedVMs = false;
    bool snsAddSingleItem = false;
    bool recentSearchLoaded = false;
    bool pickerDmLoadedThunk = false;
    bool pickerDmUpdatedThunk = false;
    bool pickerDualDmChanged = false;
    bool fwdRecentGetPrimary = false;
    bool fwdRecentGetSecondary = false;
    bool chatSendHandler = false;
    bool sessionContextMenu = false;
    bool xMenuPopup = false;
    bool sessionMenuHelpers = false;
    bool msgResourceSearchGlobal = false;
    bool msgResourceSearchPerChat = false;
    bool favFtsHelpers = false;
    bool favFtsSearchByKeyword = false;
    bool favFtsSearchFiltered = false;
    bool favListShouldInclude = false;
    bool favListOnBatchGet = false;
    bool favDetailListSetItems = false;
    bool snsLikeCommentVMCtor = false;
    bool snsFeedBaseSetDataItem = false;
    bool snsLoadMessagesFromDB = false;
    bool snsBuildUnreadMsgSummary = false;
    bool profileNotifyDataUpdated = false;
    bool notifService = false;
    bool appAttention = false;
};
HookDetailStatus gDetail;

// Live WeChat pointers captured safely via hooks or resolved on demand.
std::atomic<void *> gLiveMasterVM{nullptr};
std::atomic<void *> gLiveContactsUIMgr{nullptr};
std::mutex gContactsSuppressedMutex;
std::unordered_set<std::string> gContactsSuppressedUsernames;

// Inline hook slots.
InlineHookSlot gSessionInitHook;
InlineHookSlot gSessionDtorHook;
InlineHookSlot gSessionRebuildHook;

InlineHookSlot gChatSearchInputHook;
InlineHookSlot gContactSearchInputHook;
InlineHookSlot gPopoverSearchChangedHook;

InlineHookSlot gChatroomMemberFtsHook;
InlineHookSlot gMsgFtsShardSearchHook;

InlineHookSlot gContactSectionReplaceHook;
InlineHookSlot gContactUIMgrUpsertHook;
InlineHookSlot gContactUIMgrInsertSecHook;
InlineHookSlot gContactsUIMgrDtorHook;

InlineHookSlot gSessionSetSelectedHook;
InlineHookSlot gSessionSelectByUsernameHook;
InlineHookSlot gOpenSingleWindowHook;

InlineHookSlot gFwdRecentIsExcludedHook;

InlineHookSlot gVoipOnRecvInviteHook;
InlineHookSlot gSnsBuildFeedVMsHook;
InlineHookSlot gSnsAddSingleItemHook;
InlineHookSlot gRecentSearchLoadedHook;

InlineHookSlot gPickerDmLoadedThunkHook;
InlineHookSlot gPickerDmUpdatedThunkHook;
InlineHookSlot gPickerDualDmChangedHook;
InlineHookSlot gFwdRecentGetPrimaryHook;
InlineHookSlot gFwdRecentGetSecondaryHook;

InlineHookSlot gChatSendHandlerHook;
InlineHookSlot gSessionContextMenuHook;
InlineHookSlot gXMenuPopupHook;

// Phase-3 inline hook slots.
InlineHookSlot gMsgResourceSearchGlobalHook;
InlineHookSlot gMsgResourceSearchPerChatHook;

InlineHookSlot gFavFtsSearchByKeywordHook;
InlineHookSlot gFavFtsSearchFilteredHook;
InlineHookSlot gFavListShouldIncludeHook;
InlineHookSlot gFavListOnBatchGetHook;
InlineHookSlot gFavDetailListSetItemsHook;

InlineHookSlot gSnsLikeCommentVMCtorHook;
InlineHookSlot gSnsFeedBaseSetDataItemHook;

InlineHookSlot gSnsLoadMessagesFromDBHook;
InlineHookSlot gSnsBuildUnreadMsgSummaryHook;
InlineHookSlot gProfileNotifyDataUpdatedHook;

// Verified call-only WeChat C++ helpers.
std::atomic<SessionReloadFn> gSessionReload{nullptr};
std::atomic<SessionUpdateUnreadFn> gSessionUpdateUnread{nullptr};
std::atomic<ChatSearchFinishFn> gChatSearchFinish{nullptr};
std::atomic<XSearchFieldClearFn> gXSearchFieldClear{nullptr};
std::atomic<PopoverDismissFn> gPopoverDismiss{nullptr};
std::atomic<PopoverFinishSignalFn> gPopoverFinishSignal{nullptr};

std::atomic<ContactFtsItemDtorFn> gContactFtsItemDtor{nullptr};
std::atomic<ChatroomMemberFtsItemDtorFn> gChatroomMemberFtsItemDtor{nullptr};
std::atomic<MsgFtsName2IdResolveFn> gMsgFtsName2IdResolve{nullptr};

std::atomic<ContactSectionRemoveFn> gContactSectionRemove{nullptr};
std::atomic<ContactUIMgrGetDataModelFn> gContactUIMgrGetDataModel{nullptr};
std::atomic<ContactDataModelGetSectionsFn> gContactDataModelGetSections{nullptr};

std::atomic<SessionSelectByIndexFn> gSessionSelectByIndex{nullptr};
std::atomic<void *> gAppGlobalPtrSlot{nullptr};
std::atomic<AppContextGetFn> gAppContextGet{nullptr};
std::atomic<SingleWindowSvcGetFn> gSingleWindowSvcGet{nullptr};
std::atomic<WidgetCloseHelperFn> gWidgetCloseHelper{nullptr};

std::atomic<QMetaObjectCastFn> gQMetaObjectCast{nullptr};
std::atomic<const void *> gMainWindowMetaObj{nullptr};
std::atomic<const void *> gChatMasterViewMetaObj{nullptr};

std::atomic<ServiceLocatorInstanceFn> gServiceLocatorInstance{nullptr};
std::atomic<ServiceContextGetServiceFn> gServiceContextGetService{nullptr};
std::atomic<void *> gContactsUIMgrKeyVtable{nullptr};

std::atomic<XMenuAddItemFn> gXMenuAddItem{nullptr};
std::atomic<const void *> gXMenuNormalStylePtr{nullptr};
std::atomic<SessionCellGetUsernameFn> gSessionCellGetUsername{nullptr};
std::atomic<QStringFromUtf8Fn> gQStringFromUtf8{nullptr};
std::atomic<QArrayDataDeallocateFn> gQArrayDataDeallocate{nullptr};
std::atomic<QObjectConnectImplFn> gQObjectConnectImpl{nullptr};
std::atomic<QConnectionDtorFn> gQConnectionDtor{nullptr};
std::atomic<uintptr_t> gQActionTriggered{0};
std::atomic<const void *> gQActionStaticMetaObject{nullptr};

// Phase-3 verified helpers & state.
std::atomic<FavItemMoveAssignFn> gFavItemMoveAssign{nullptr};
std::atomic<FavItemDtorFn> gFavItemDtor{nullptr};
std::atomic<void *> gSnsLikeCommentVMVtable{nullptr};

std::mutex gConcealedFavIdsMutex;
std::unordered_set<uint64_t> gConcealedFavLocalIds;
uint64_t gConcealedFavIdsGeneration = 0;

// Zero-offset ObjC swizzle originals.
std::atomic<PostNotifImp> gOrigPostNotif{nullptr};
std::atomic<WillPresentNotifImp> gOrigWillPresent{nullptr};
std::atomic<DidReceiveNotifRespImp> gOrigDidReceiveResp{nullptr};
std::atomic<RequestUserAttentionImp> gOrigRequestAttention{nullptr};
std::atomic<uint64_t> gLastSuppressedNotifTicks{0};

void InvokeHUD(NSString *message, BOOL unlocked) {
    WCRPrivateFriendHUDCallback cb = gHUDCallback.load(std::memory_order_acquire);
    if (!cb || message.length == 0) return;
    if ([NSThread isMainThread]) {
        cb(message, unlocked);
    } else {
        NSString *copy = [message copy];
        dispatch_async(dispatch_get_main_queue(), ^{
            WCRPrivateFriendHUDCallback mainCb = gHUDCallback.load(std::memory_order_acquire);
            if (mainCb) mainCb(copy, unlocked);
        });
    }
}

std::atomic<bool> gUnreadNotifyPending{false};

void PublishConcealedUnreadCount(uint32_t nextCount, bool forceNotify = false) {
    const uint32_t prev = gConcealedUnreadCount.exchange(nextCount, std::memory_order_acq_rel);
    if (!forceNotify && prev == nextCount) return;
    if (!gUnreadDotCallback.load(std::memory_order_acquire)) return;
    bool expected = false;
    if (!gUnreadNotifyPending.compare_exchange_strong(expected, true, std::memory_order_acq_rel)) {
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        gUnreadNotifyPending.store(false, std::memory_order_release);
        WCRPrivateFriendUnreadDotCallback mainCb =
            gUnreadDotCallback.load(std::memory_order_acquire);
        if (mainCb) {
            mainCb(gConcealedUnreadCount.load(std::memory_order_acquire));
        }
    });
}

uint32_t ReadConcealedCellUnmutedUnread(const void *cellPtr) {
    if (!cellPtr) return 0;
    const auto *bytes = static_cast<const uint8_t *>(cellPtr);
    const uint8_t *muteProp = nullptr;
    memcpy(&muteProp, bytes + kSessionCellMutePropOffset, sizeof(muteProp));
    if (muteProp) {
        uint8_t isMuted = 0;
        if (!SafeRead(muteProp + kSessionCellPropValueOffset, &isMuted) || isMuted != 0) {
            return 0;
        }
    }
    const uint8_t *unreadProp = nullptr;
    memcpy(&unreadProp, bytes + kSessionCellUnreadPropOffset, sizeof(unreadProp));
    if (!unreadProp) return 0;
    int32_t unread = 0;
    if (!SafeRead(unreadProp + kSessionCellPropValueOffset, &unread) || unread <= 0) {
        return 0;
    }
    return static_cast<uint32_t>(unread);
}

uint32_t ScanConcealedUnreadFromMasterVM(void *vm) {
    if (!vm || !WCRPrivateFriendAreHidden()) return 0;
    uint8_t *store = nullptr;
    if (!SafeRead(static_cast<uint8_t *>(vm) + kMasterVMStoreOffset, &store) ||
        !store || !IsReadable(store, 0x20)) {
        return 0;
    }
    SharedPtrPair *triplet[3] = {nullptr, nullptr, nullptr};
    memcpy(triplet, store, sizeof(triplet));
    const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(triplet[0]);
    const uintptr_t endAddr = reinterpret_cast<uintptr_t>(triplet[1]);
    if (!triplet[0] || endAddr < beginAddr ||
        (endAddr - beginAddr) % sizeof(SharedPtrPair) != 0) {
        return 0;
    }
    const size_t count = (endAddr - beginAddr) / sizeof(SharedPtrPair);
    if (count == 0 || count > kMaxSessionCount ||
        !IsReadable(triplet[0], count * sizeof(SharedPtrPair))) {
        return 0;
    }
    uint32_t total = 0;
    for (size_t i = 0; i < count; ++i) {
        const SharedPtrPair pair = triplet[0][i];
        if (!pair.ptr || !IsReadable(pair.ptr, kSessionCellMinReadSize)) continue;
        const uint8_t *usernamePtr =
            static_cast<const uint8_t *>(pair.ptr) + kSessionCellUsernameOffset;
        if (!IsConcealedLibcppString(usernamePtr, true)) continue;
        const uint32_t cellUnread = ReadConcealedCellUnmutedUnread(pair.ptr);
        if (cellUnread > UINT32_MAX - total) {
            total = UINT32_MAX;
        } else {
            total += cellUnread;
        }
    }
    return total;
}

uint64_t ElapsedNsSince(uint64_t startTicks) {
    if (startTicks == 0) return UINT64_MAX;
    const uint64_t now = mach_continuous_time();
    if (now < startTicks) return UINT64_MAX;
    static mach_timebase_info_data_t tb = {};
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        mach_timebase_info(&tb);
    });
    if (tb.denom == 0) return UINT64_MAX;
    __uint128_t ns = static_cast<__uint128_t>(now - startTicks) * tb.numer / tb.denom;
    return ns > UINT64_MAX ? UINT64_MAX : static_cast<uint64_t>(ns);
}

// ============================================================================
// Tier 0 — Session List + Unread Badges + Concealed Unread Dot Counter
// ============================================================================

void SessionInitHook(void *vm) {
    if (vm && gSessionDtorHook.installed.load(std::memory_order_acquire)) {
        gLiveMasterVM.store(vm, std::memory_order_release);
    }
    if (auto orig = gSessionInitHook.original<SessionInitFn>()) {
        orig(vm);
    }
}

void SessionDtorHook(void *vm) {
    void *expected = vm;
    if (vm &&
        gLiveMasterVM.compare_exchange_strong(expected, nullptr, std::memory_order_acq_rel)) {
        gLiveContactsUIMgr.store(nullptr, std::memory_order_release);
        PublishConcealedUnreadCount(0);
    }
    if (auto orig = gSessionDtorHook.original<SessionDtorFn>()) {
        orig(vm);
    }
}

void SessionRebuildHook(void *vm, uint8_t keepSelection) {
    auto orig = gSessionRebuildHook.original<SessionRebuildFn>();
    if (!orig) return;
    if (vm && gSessionDtorHook.installed.load(std::memory_order_acquire)) {
        gLiveMasterVM.store(vm, std::memory_order_release);
    }

    static thread_local bool inRebuild = false;
    if (inRebuild || !vm) {
        orig(vm, keepSelection);
        return;
    }
    if (!WCRPrivateFriendAreHidden()) {
        PublishConcealedUnreadCount(0);
        orig(vm, keepSelection);
        return;
    }

    ScopedBoolGuard guard(inRebuild);
    if (!IsReadable(static_cast<uint8_t *>(vm) + kMasterVMStoreOffset, sizeof(void *))) {
        orig(vm, keepSelection);
        return;
    }
    uint8_t *store = nullptr;
    if (!SafeRead(static_cast<uint8_t *>(vm) + kMasterVMStoreOffset, &store) ||
        !store || !IsReadable(store, 0x20)) {
        orig(vm, keepSelection);
        return;
    }

    SharedPtrPair *triplet[3] = {nullptr, nullptr, nullptr};
    memcpy(triplet, store, sizeof(triplet));
    const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(triplet[0]);
    const uintptr_t endAddr = reinterpret_cast<uintptr_t>(triplet[1]);
    if (!triplet[0] || endAddr < beginAddr ||
        (endAddr - beginAddr) % sizeof(SharedPtrPair) != 0) {
        orig(vm, keepSelection);
        return;
    }
    const size_t count = (endAddr - beginAddr) / sizeof(SharedPtrPair);
    if (count == 0) {
        PublishConcealedUnreadCount(0);
        orig(vm, keepSelection);
        return;
    }
    if (count > kMaxSessionCount ||
        !IsReadable(triplet[0], count * sizeof(SharedPtrPair))) {
        orig(vm, keepSelection);
        return;
    }

    std::vector<SharedPtrPair> filtered;
    bool omittedAny = false;
    uint32_t concealedUnread = 0;
    for (size_t i = 0; i < count; ++i) {
        const SharedPtrPair pair = triplet[0][i];
        bool hide = false;
        if (pair.ptr && IsReadable(pair.ptr, kSessionCellMinReadSize)) {
            const uint8_t *usernamePtr =
                static_cast<const uint8_t *>(pair.ptr) + kSessionCellUsernameOffset;
            hide = IsConcealedLibcppString(usernamePtr, true);
        }
        if (hide) {
            const uint32_t cellUnread = ReadConcealedCellUnmutedUnread(pair.ptr);
            if (cellUnread > UINT32_MAX - concealedUnread) {
                concealedUnread = UINT32_MAX;
            } else {
                concealedUnread += cellUnread;
            }
            if (!omittedAny) {
                omittedAny = true;
                filtered.reserve(count - 1);
                filtered.insert(filtered.end(), triplet[0], triplet[0] + i);
            }
        } else if (omittedAny) {
            filtered.push_back(pair);
        }
    }

    if (!omittedAny) {
        PublishConcealedUnreadCount(0);
        orig(vm, keepSelection);
        return;
    }

    {
        SharedPtrPair *newBegin = filtered.empty() ? nullptr : filtered.data();
        SharedPtrPair *newEnd = filtered.empty() ? nullptr : filtered.data() + filtered.size();
        ScopedVectorOverride overrideScope(store, newBegin, newEnd, newEnd);
        orig(vm, keepSelection);
    }
    PublishConcealedUnreadCount(concealedUnread);
}

// ============================================================================
// Tier 0 — Search Box Password Unlock & Clear/Dismiss
// ============================================================================

thread_local bool gInSearchAction = false;
thread_local bool gHandledSearchInputInOuterCall = false;

void ClearSearchUI(void *chatMasterView,
                   void *popover,
                   void *contactSearchField,
                   bool returnHome) {
    if (chatMasterView) {
        if (auto finish = gChatSearchFinish.load(std::memory_order_acquire)) {
            finish(chatMasterView);
        }
    }
    bool shouldClearContactField = (contactSearchField != nullptr);
    if (popover) {
        auto finishSig = gPopoverFinishSignal.load(std::memory_order_acquire);
        auto dismiss = gPopoverDismiss.load(std::memory_order_acquire);
        if (returnHome) {
            if (finishSig) {
                finishSig(popover);
                shouldClearContactField = false;
            } else if (dismiss) {
                dismiss(popover);
            }
        } else {
            if (dismiss) {
                dismiss(popover);
            } else if (finishSig) {
                finishSig(popover);
            }
        }
    }
    if (shouldClearContactField) {
        if (auto clearFn = gXSearchFieldClear.load(std::memory_order_acquire)) {
            if (IsReadable(contactSearchField, sizeof(void *))) {
                clearFn(contactSearchField);
            }
        }
    }
}

bool HandleSearchInputText(NSString *text,
                           void *chatMasterView,
                           void *popover,
                           void *contactSearchField = nullptr) {
    if (text.length == 0 || gInSearchAction) return false;
    ScopedBoolGuard guard(gInSearchAction);

    NSString *removedName = nil;
    if (WCRPrivateFriendTryQuickRemoveFromSearchText(text, &removedName)) {
        ClearSearchUI(chatMasterView, popover, contactSearchField, true);
        WCRPrivateFriendRefreshAllUI(NO);
        NSString *display = removedName.length > 0 ? removedName : @"该联系人";
        InvokeHUD([NSString stringWithFormat:@"已取消「%@」的密友身份", display], YES);
        return true;
    }

    if (WCRPrivateFriendSearchUnlockEnabled() && WCRPrivateFriendAreHidden()) {
        NSString *candidate = WCRPrivateFriendExtractUnlockCandidateFromSearchText(text);
        if (candidate.length >= 4 && candidate.length <= 32) {
            const WCRPrivateFriendUnlockResult result =
                WCRPrivateFriendTryUnlockWithPassword(candidate, nullptr);
            if (result == WCRPrivateFriendUnlockResultUnlocked) {
                ClearSearchUI(chatMasterView, popover, contactSearchField,
                              WCRPrivateFriendReturnHomeAfterSearchUnlock() != NO);
                WCRPrivateFriendRefreshAllUI(NO);
                InvokeHUD(@"私密好友已解锁", YES);
                return true;
            }
            if (result == WCRPrivateFriendUnlockResultDisabled) {
                ClearSearchUI(chatMasterView, popover, contactSearchField,
                              WCRPrivateFriendReturnHomeAfterSearchUnlock() != NO);
                WCRPrivateFriendRefreshAllUI(NO);
                InvokeHUD(@"私密好友已关闭", YES);
                return true;
            }
        }
    }
    return false;
}

void ChatSearchInputHook(void *self, const void *qstr, uint32_t fromInput) {
    auto orig = gChatSearchInputHook.original<ChatSearchInputFn>();
    if (!gInSearchAction && self && qstr) {
        @autoreleasepool {
            NSString *text = ReadQString(qstr);
            if (HandleSearchInputText(text, self, nullptr)) return;
        }
    }
    if (orig) {
        ScopedBoolGuard outerGuard(gHandledSearchInputInOuterCall);
        orig(self, qstr, fromInput);
    }
}

void ContactSearchInputHook(void *self, const void *qstr, uint32_t flag) {
    auto orig = gContactSearchInputHook.original<ContactSearchInputFn>();
    if (!gInSearchAction && self && qstr) {
        void *popover = nullptr;
        void *weakData = nullptr;
        const size_t weakDataOff = gContactSearchPopoverWeakDataOffset.load(std::memory_order_acquire);
        const size_t popoverOff = gContactSearchPopoverOffset.load(std::memory_order_acquire);
        const size_t fieldOff = gContactSearchFieldOffset.load(std::memory_order_acquire);
        if (SafeRead(static_cast<uint8_t *>(self) + weakDataOff, &weakData) &&
            weakData != nullptr) {
            int32_t strongRef = 0;
            if (SafeRead(static_cast<uint8_t *>(weakData) + 4, &strongRef) && strongRef > 0) {
                SafeRead(static_cast<uint8_t *>(self) + popoverOff, &popover);
                if (popover && !IsReadable(popover, sizeof(void *))) popover = nullptr;
            }
        }
        void *searchField = nullptr;
        if (SafeRead(static_cast<uint8_t *>(self) + fieldOff, &searchField) &&
            searchField && !IsReadable(searchField, sizeof(void *))) {
            searchField = nullptr;
        }
        @autoreleasepool {
            NSString *text = ReadQString(qstr);
            if (HandleSearchInputText(text, nullptr, popover, searchField)) return;
        }
    }
    if (orig) {
        ScopedBoolGuard outerGuard(gHandledSearchInputInOuterCall);
        orig(self, qstr, flag);
    }
}

void PopoverSearchChangedHook(void *self, const void *qstr) {
    auto orig = gPopoverSearchChangedHook.original<PopoverSearchChangedFn>();
    if (!gInSearchAction && !gHandledSearchInputInOuterCall && self && qstr) {
        @autoreleasepool {
            NSString *text = ReadQString(qstr);
            if (HandleSearchInputText(text, nullptr, self)) return;
        }
    }
    if (orig) orig(self, qstr);
}

// ============================================================================
// Tier 0 — Search FTS Result Filtering (Worker-Thread Safe)
// ============================================================================

BOOL ConcealPredicateAdapter(const char *data, size_t length) {
    return WCRPrivateFriendShouldConcealUTF8(data, length) ? YES : NO;
}

void FilterContactFtsList(void *rawListPtr) {
    if (!rawListPtr || !WCRPrivateFriendAreHidden()) return;
    ContactFtsItemDtorFn dtor = gContactFtsItemDtor.load(std::memory_order_acquire);
    if (!dtor) return;

    auto *listPtr = static_cast<uint8_t *>(rawListPtr);
    if (!IsReadable(listPtr, 0x18)) return;

    size_t count = 0;
    memcpy(&count, listPtr + kListSizeOffset, sizeof(count));
    if (count == 0 || count > kMaxFtsListCount) return;

    auto *head = reinterpret_cast<ListNodeHeader *>(listPtr);
    ListNodeHeader *cur = head->next;
    const size_t maxSteps = count + 1;
    for (size_t step = 0; cur && cur != head && step < maxSteps && step < kMaxFtsListCount; ++step) {
        auto *nodeBytes = reinterpret_cast<uint8_t *>(cur);
        if (!IsReadable(nodeBytes, kContactFtsNodeSize)) break;
        ListNodeHeader *next = cur->next;
        if (IsConcealedLibcppString(nodeBytes + kContactFtsNodeUsernameOffset, true)) {
            if (!UnlinkListNode(listPtr, cur)) break;
            dtor(nodeBytes + kListItemOffset);
            ::operator delete(cur, kContactFtsNodeSize);
        }
        cur = next;
    }
}

ChatroomFtsRet ChatroomMemberFtsHook(void *engine,
                                     const void *query,
                                     uint32_t isPinyin,
                                     void *cancelFlag) {
    auto orig = gChatroomMemberFtsHook.original<ChatroomMemberFtsFn>();
    if (!orig) return {};

    ChatroomFtsRet ret = orig(engine, query, isPinyin, cancelFlag);
    if (!WCRPrivateFriendAreHidden() || (ret.engaged & 1u) == 0 || !ret.listPtr) {
        return ret;
    }
    ChatroomMemberFtsItemDtorFn dtor = gChatroomMemberFtsItemDtor.load(std::memory_order_acquire);
    if (!dtor) return ret;

    auto *listPtr = static_cast<uint8_t *>(ret.listPtr);
    if (!IsReadable(listPtr, 0x18)) return ret;

    size_t count = 0;
    memcpy(&count, listPtr + kListSizeOffset, sizeof(count));
    if (count == 0 || count > kMaxFtsListCount) return ret;

    auto *head = reinterpret_cast<ListNodeHeader *>(listPtr);
    ListNodeHeader *cur = head->next;
    const size_t maxSteps = count + 1;
    for (size_t step = 0; cur && cur != head && step < maxSteps && step < kMaxFtsListCount; ++step) {
        auto *nodeBytes = reinterpret_cast<uint8_t *>(cur);
        if (!IsReadable(nodeBytes, kChatroomFtsNodeSize)) break;
        ListNodeHeader *next = cur->next;
        const bool hideMember =
            IsConcealedLibcppString(nodeBytes + kChatroomFtsMemberUsernameOffset, true);
        const bool hideRoom =
            !hideMember && IsConcealedLibcppString(nodeBytes + kChatroomFtsRoomUsernameOffset, true);
        if (hideMember || hideRoom) {
            if (!UnlinkListNode(listPtr, cur)) break;
            dtor(nodeBytes + kListItemOffset);
            ::operator delete(cur, kChatroomFtsNodeSize);
        }
        cur = next;
    }
    return ret;
}

void DrainMsgFtsInnerList(uint8_t *outerNode) {
    auto *innerHead = reinterpret_cast<ListNodeHeader *>(outerNode + kMsgFtsOuterListOffset);
    size_t innerSize = 0;
    memcpy(&innerSize, outerNode + kMsgFtsOuterListSizeOffset, sizeof(innerSize));
    const size_t maxSteps = innerSize < kMaxInnerMsgListCount ? innerSize + 1 : kMaxInnerMsgListCount;

    ListNodeHeader *cur = innerHead->next;
    for (size_t step = 0; cur && cur != innerHead && step < maxSteps; ++step) {
        if (!IsReadable(cur, kMsgFtsInnerNodeSize)) break;
        ListNodeHeader *next = cur->next;
        ::operator delete(cur, kMsgFtsInnerNodeSize);
        cur = next;
    }
    innerHead->prev = innerHead;
    innerHead->next = innerHead;
    size_t zero = 0;
    memcpy(outerNode + kMsgFtsOuterListSizeOffset, &zero, sizeof(zero));
}

MsgFtsRet MsgFtsShardSearchHook(void *engine, const void *queryParams, void *arg2) {
    auto orig = gMsgFtsShardSearchHook.original<MsgFtsShardSearchFn>();
    if (!orig) return {};

    MsgFtsRet ret = orig(engine, queryParams, arg2);
    if (!WCRPrivateFriendAreHidden() || !ret.sessionMap) {
        return ret;
    }
    auto *sessionMap = static_cast<uint8_t *>(ret.sessionMap);
    if (!IsReadable(sessionMap, 0x28)) return ret;

    size_t sessionCount = 0;
    memcpy(&sessionCount, sessionMap + kHashSizeOffset, sizeof(sessionCount));
    if (sessionCount == 0 || sessionCount > kMaxHashMapCount) return ret;

    // 1. Seed idToName from ret.name2idMap.
    std::unordered_map<uint32_t, std::string> idToName;
    if (ret.name2idMap && IsReadable(ret.name2idMap, 0x28)) {
        auto *n2i = static_cast<const uint8_t *>(ret.name2idMap);
        size_t n2iCount = 0;
        uint8_t *cur = nullptr;
        memcpy(&n2iCount, n2i + kHashSizeOffset, sizeof(n2iCount));
        memcpy(&cur, n2i + kHashFirstNodeOffset, sizeof(cur));
        if (n2iCount > kMaxHashMapCount) n2iCount = kMaxHashMapCount;
        for (size_t step = 0; cur && step < n2iCount + 1 && step < kMaxHashMapCount; ++step) {
            if (!IsReadable(cur, kName2IdNodeMinReadSize)) break;
            uint8_t *next = nullptr;
            uint32_t sessionId = 0;
            memcpy(&next, cur + kHashNodeNextOffset, sizeof(next));
            memcpy(&sessionId, cur + kHashNodeIdOffset, sizeof(sessionId));
            std::string name;
            if (ReadLibcppString(cur + kName2IdNodeStringOffset, name, true)) {
                idToName.emplace(sessionId, std::move(name));
            }
            cur = next;
        }
    }

    // 2. Collect missing sessionIds and resolve via WeChat helper when verified.
    std::unordered_set<uint32_t> missing;
    {
        uint8_t *cur = nullptr;
        memcpy(&cur, sessionMap + kHashFirstNodeOffset, sizeof(cur));
        for (size_t step = 0; cur && step < sessionCount + 1 && step < kMaxHashMapCount; ++step) {
            if (!IsReadable(cur, kMsgFtsOuterNodeSize)) break;
            uint8_t *next = nullptr;
            uint32_t sessionId = 0;
            memcpy(&next, cur + kHashNodeNextOffset, sizeof(next));
            memcpy(&sessionId, cur + kHashNodeIdOffset, sizeof(sessionId));
            if (idToName.find(sessionId) == idToName.end()) {
                missing.insert(sessionId);
            }
            cur = next;
        }
    }
    if (!missing.empty() && engine) {
        if (auto resolve = gMsgFtsName2IdResolve.load(std::memory_order_acquire)) {
            std::unordered_map<uint32_t, std::string> resolved = resolve(engine, &missing);
            for (auto &kv : resolved) {
                idToName.emplace(kv.first, std::move(kv.second));
            }
        }
    }

    // 3. Drain inner doc lists and cleanly unlink outer libc++ __hash_table nodes.
    uint8_t **buckets = nullptr;
    size_t bucketCount = 0;
    memcpy(&buckets, sessionMap + kHashBucketsOffset, sizeof(buckets));
    memcpy(&bucketCount, sessionMap + kHashBucketCountOffset, sizeof(bucketCount));
    const bool canUnlinkOuter =
        (buckets != nullptr && bucketCount > 0 && bucketCount <= kMaxHashBucketCount &&
         IsReadable(buckets, bucketCount * sizeof(uint8_t *)));

    uint8_t *prev = sessionMap + kHashFirstNodeOffset;
    uint8_t *cur = nullptr;
    memcpy(&cur, prev, sizeof(cur));
    const size_t maxSteps = sessionCount + 1;
    for (size_t step = 0; cur && step < maxSteps && step < kMaxHashMapCount; ++step) {
        if (!IsReadable(cur, kMsgFtsOuterNodeSize)) break;
        uint8_t *next = nullptr;
        size_t nodeHash = 0;
        uint32_t sessionId = 0;
        memcpy(&next, cur + kHashNodeNextOffset, sizeof(next));
        memcpy(&nodeHash, cur + kHashNodeHashOffset, sizeof(nodeHash));
        memcpy(&sessionId, cur + kHashNodeIdOffset, sizeof(sessionId));

        auto it = idToName.find(sessionId);
        const bool conceal = (it != idToName.end()) &&
                             WCRPrivateFriendShouldConcealUTF8(it->second.data(), it->second.size());
        if (!conceal) {
            prev = cur;
            cur = next;
            continue;
        }

        DrainMsgFtsInnerList(cur);
        if (canUnlinkOuter) {
            // Repair libc++ __hash_table singly-linked chain and bucket predecessor pointers.
            memcpy(prev + kHashNodeNextOffset, &next, sizeof(next));
            const size_t bucket = ConstrainHash(nodeHash, bucketCount);
            if (next != nullptr && IsReadable(next, kHashNodeHashOffset + sizeof(size_t))) {
                size_t nextHash = 0;
                memcpy(&nextHash, next + kHashNodeHashOffset, sizeof(nextHash));
                const size_t nextBucket = ConstrainHash(nextHash, bucketCount);
                if (nextBucket != bucket) {
                    if (buckets[bucket] == prev) buckets[bucket] = nullptr;
                    if (buckets[nextBucket] == cur) buckets[nextBucket] = prev;
                }
            } else {
                if (buckets[bucket] == prev) buckets[bucket] = nullptr;
            }
            size_t curSize = 0;
            memcpy(&curSize, sessionMap + kHashSizeOffset, sizeof(curSize));
            if (curSize > 0) {
                --curSize;
                memcpy(sessionMap + kHashSizeOffset, &curSize, sizeof(curSize));
            }
            ::operator delete(cur, kMsgFtsOuterNodeSize);
        } else {
            prev = cur;
        }
        cur = next;
    }
    return ret;
}

// ============================================================================
// Tier 1 — Contact List Hiding & Live Refresh
// ============================================================================

void RecordSuppressedContactUsername(const std::string &u) {
    if (u.empty()) return;
    std::lock_guard<std::mutex> lock(gContactsSuppressedMutex);
    gContactsSuppressedUsernames.insert(u);
}

std::vector<std::string> TakeSuppressedContactUsernames(void) {
    std::unordered_set<std::string> taken;
    {
        std::lock_guard<std::mutex> lock(gContactsSuppressedMutex);
        taken.swap(gContactsSuppressedUsernames);
    }
    std::vector<std::string> result;
    result.reserve(taken.size());
    while (!taken.empty()) {
        auto node = taken.extract(taken.begin());
        result.push_back(std::move(node.value()));
    }
    return result;
}

std::vector<std::string> TakeRestorableSuppressedContactUsernames(void) {
    std::vector<std::string> result;
    std::lock_guard<std::mutex> lock(gContactsSuppressedMutex);
    for (auto it = gContactsSuppressedUsernames.begin();
         it != gContactsSuppressedUsernames.end(); ) {
        auto cur = it++;
        if (!cur->empty() && !WCRPrivateFriendShouldConcealUTF8(cur->data(), cur->size())) {
            auto node = gContactsSuppressedUsernames.extract(cur);
            result.push_back(std::move(node.value()));
        }
    }
    return result;
}

void ClearSuppressedContactUsernames(void) {
    std::lock_guard<std::mutex> lock(gContactsSuppressedMutex);
    gContactsSuppressedUsernames.clear();
}

void RemoveConcealedContactsFromSection(void *sec, ContactSectionRemoveFn removeFn) {
    if (!sec || !removeFn) return;
    auto *secBytes = static_cast<uint8_t *>(sec);
    if (!IsReadable(secBytes, 0x90)) return;
    uint8_t sectionId = 0;
    memcpy(&sectionId, secBytes + kContactSectionIdOffset, sizeof(sectionId));
    if (sectionId == kContactSectionIdSkip) return;

    uint8_t *begin = nullptr;
    uint8_t *end = nullptr;
    memcpy(&begin, secBytes + kContactSectionBeginOffset, sizeof(begin));
    memcpy(&end, secBytes + kContactSectionEndOffset, sizeof(end));
    const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(begin);
    const uintptr_t endAddr = reinterpret_cast<uintptr_t>(end);
    if (!begin || endAddr < beginAddr ||
        (endAddr - beginAddr) % kContactSectionItemStride != 0) {
        return;
    }
    const size_t count = (endAddr - beginAddr) / kContactSectionItemStride;
    if (count == 0 || count > kMaxContactSectionCount ||
        !IsReadable(begin, count * kContactSectionItemStride)) {
        return;
    }

    std::vector<std::string> toRemove;
    for (size_t i = 0; i < count; ++i) {
        const uint8_t *item = begin + i * kContactSectionItemStride;
        std::string username;
        if (ReadConcealedLibcppString(item, username, true)) {
            toRemove.push_back(std::move(username));
        }
    }
    for (const std::string &u : toRemove) {
        removeFn(sec, &u);
        RecordSuppressedContactUsername(u);
    }
}

void ContactSectionReplaceHook(void *sec, const void *items) {
    auto orig = gContactSectionReplaceHook.original<ContactSectionReplaceFn>();
    if (orig) orig(sec, items);

    if (!sec || !WCRPrivateFriendAreHidden()) return;
    ContactSectionRemoveFn removeFn = gContactSectionRemove.load(std::memory_order_acquire);
    if (!removeFn) return;

    static thread_local bool inSectionFilter = false;
    if (inSectionFilter) return;
    ScopedBoolGuard guard(inSectionFilter);

    RemoveConcealedContactsFromSection(sec, removeFn);
}

void ContactUIMgrUpsertHook(void *mgr, const void *usernameStr) {
    if (mgr && gContactsUIMgrDtorHook.installed.load(std::memory_order_acquire)) {
        gLiveContactsUIMgr.store(mgr, std::memory_order_release);
    }
    if (WCRPrivateFriendAreHidden() && usernameStr) {
        std::string u;
        if (ReadConcealedLibcppString(usernameStr, u)) {
            RecordSuppressedContactUsername(u);
            return;
        }
    }
    if (auto orig = gContactUIMgrUpsertHook.original<ContactUIMgrUpsertFn>()) {
        orig(mgr, usernameStr);
    }
}

void ContactUIMgrInsertSecHook(void *mgr, const void *contactItem, void *secArg) {
    if (mgr && gContactsUIMgrDtorHook.installed.load(std::memory_order_acquire)) {
        gLiveContactsUIMgr.store(mgr, std::memory_order_release);
    }
    if (WCRPrivateFriendAreHidden() && contactItem) {
        std::string u;
        if (ReadConcealedLibcppString(contactItem, u)) {
            RecordSuppressedContactUsername(u);
            return;
        }
    }
    if (auto orig = gContactUIMgrInsertSecHook.original<ContactUIMgrInsertSecFn>()) {
        orig(mgr, contactItem, secArg);
    }
}

void ContactsUIMgrDtorHook(void *mgr) {
    void *expected = mgr;
    if (mgr) {
        gLiveContactsUIMgr.compare_exchange_strong(expected, nullptr, std::memory_order_acq_rel);
        ClearSuppressedContactUsernames();
    }
    if (auto orig = gContactsUIMgrDtorHook.original<ContactsUIMgrDtorFn>()) {
        orig(mgr);
    }
}

void *ResolveLiveMasterVMOnMainThread(void) {
    if (![NSThread isMainThread]) return nullptr;
    const bool canCache = gSessionDtorHook.installed.load(std::memory_order_acquire);
    if (canCache) {
        if (void *cached = gLiveMasterVM.load(std::memory_order_acquire)) {
            return cached;
        }
    }
    void *appPtrSlot = gAppGlobalPtrSlot.load(std::memory_order_acquire);
    AppContextGetFn appCtxGet = gAppContextGet.load(std::memory_order_acquire);
    QMetaObjectCastFn metaCast = gQMetaObjectCast.load(std::memory_order_acquire);
    const void *mainWinMeta = gMainWindowMetaObj.load(std::memory_order_acquire);
    const void *chatMasterMeta = gChatMasterViewMetaObj.load(std::memory_order_acquire);
    if (!appPtrSlot || !appCtxGet || !metaCast || !mainWinMeta || !chatMasterMeta) {
        return nullptr;
    }

    void *app = nullptr;
    if (!SafeRead(appPtrSlot, &app) || !app) return nullptr;
    void *appInner = nullptr;
    if (!SafeRead(static_cast<const uint8_t *>(app) + 0x10, &appInner) ||
        !appInner || !IsReadable(appInner, sizeof(void *))) {
        return nullptr;
    }
    void *appCtx = appCtxGet(app);
    if (!appCtx) return nullptr;
    void *win = SafeVtableCallPtr(appCtx, 0x78);
    if (!win) return nullptr;
    void *mainWin = metaCast(mainWinMeta, win);
    if (!mainWin) return nullptr;
    void *child = SafeVtableCallPtr(
        mainWin, gMainWindowGetChatMasterViewVtableOffset.load(std::memory_order_acquire));
    if (!child) return nullptr;
    void *chatMasterView = metaCast(chatMasterMeta, child);
    if (!chatMasterView) return nullptr;

    uint8_t *raw = nullptr;
    const size_t vmOff = gChatMasterViewModelOffset.load(std::memory_order_acquire);
    if (!SafeRead(static_cast<const uint8_t *>(chatMasterView) + vmOff, &raw) ||
        !raw || reinterpret_cast<uintptr_t>(raw) < kMinValidAddress + 0x10) {
        return nullptr;
    }
    void *vm = raw - 0x10;
    if (!IsReadable(vm, 0x120)) return nullptr;

    if (canCache) {
        void *expected = nullptr;
        if (gLiveMasterVM.compare_exchange_strong(expected, vm, std::memory_order_acq_rel)) {
            return vm;
        }
        return expected;
    }
    return vm;
}

std::shared_ptr<void> AcquireLiveContactsUIMgrOnMainThread(bool *outResolverAvailable = nullptr) {
    if (outResolverAvailable) *outResolverAvailable = false;
    if (![NSThread isMainThread]) return {};

    ServiceLocatorInstanceFn locInstance =
        gServiceLocatorInstance.load(std::memory_order_acquire);
    ServiceContextGetServiceFn getService =
        gServiceContextGetService.load(std::memory_order_acquire);
    void *keyVtable = gContactsUIMgrKeyVtable.load(std::memory_order_acquire);
    if (!locInstance || !getService || !keyVtable) return {};
    if (outResolverAvailable) *outResolverAvailable = true;

    // Only resolve when logged in (never pre-login or during logout/teardown):
    // ChatMasterViewModel only exists while MainWindow is live for an active session.
    if (!ResolveLiveMasterVMOnMainThread()) return {};

    void *loc = locInstance();
    if (!loc) return {};
    std::shared_ptr<void> holder = SafeVtableCallSharedPtr<0x68>(loc);
    if (!holder) return {};
    std::shared_ptr<void> ctx = SafeVtableCallSharedPtr<0x30>(holder.get());
    if (!ctx) return {};

    void *keyVptr = keyVtable;
    std::shared_ptr<void> mgr = getService(ctx.get(), &keyVptr);
    if (!mgr) return {};

    void *rawMgr = mgr.get();
    if (!IsReadable(rawMgr, sizeof(void *))) return {};
    if (gContactsUIMgrDtorHook.installed.load(std::memory_order_acquire)) {
        void *expected = nullptr;
        gLiveContactsUIMgr.compare_exchange_strong(expected, rawMgr, std::memory_order_acq_rel);
    }
    return mgr;
}

// ============================================================================
// Tier 1 — Active Chat Guard & Pop-out Window Close
// ============================================================================

void SessionSetSelectedHook(void *vm, const void *cellSp, const void *arg2, int32_t scene) {
    if (WCRPrivateFriendAreHidden() && cellSp) {
        void *cell = nullptr;
        if (SafeRead(cellSp, &cell) && cell && IsReadable(cell, kSessionCellMinReadSize)) {
            if (IsConcealedLibcppString(
                    static_cast<const uint8_t *>(cell) + kSessionCellUsernameOffset, true)) {
                return;
            }
        }
    }
    if (auto orig = gSessionSetSelectedHook.original<SessionSetSelectedFn>()) {
        orig(vm, cellSp, arg2, scene);
    }
}

void SessionSelectByUsernameHook(void *vm, const void *usernameStr, int32_t scene) {
    if (WCRPrivateFriendAreHidden() && usernameStr && IsConcealedLibcppString(usernameStr)) {
        return;
    }
    if (auto orig = gSessionSelectByUsernameHook.original<SessionSelectByUsernameFn>()) {
        orig(vm, usernameStr, scene);
    }
}

void OpenSingleWindowHook(const void *sessionData,
                          void *parent,
                          uint8_t flag,
                          int32_t scene,
                          int32_t origin) {
    if (WCRPrivateFriendAreHidden() && sessionData && IsConcealedLibcppString(sessionData)) {
        return;
    }
    if (auto orig = gOpenSingleWindowHook.original<OpenSingleWindowFn>()) {
        orig(sessionData, parent, flag, scene, origin);
    }
}

void CloseSecondaryQNSWindowsFallback(void) {
    Class qnsWindowCls = NSClassFromString(@"QNSWindow");
    if (!qnsWindowCls) return;
    Class winObserverCls = NSClassFromString(@"WindowObserver");

    NSMutableArray<NSWindow *> *candidates = [NSMutableArray array];
    for (NSWindow *win in [NSApp.windows copy]) {
        if (![win isKindOfClass:qnsWindowCls]) continue;
        if (winObserverCls && win.delegate && ![win.delegate isKindOfClass:winObserverCls]) {
            continue;
        }
        [candidates addObject:win];
    }
    if (candidates.count <= 1) return;

    NSWindow *primary = nil;
    for (NSWindow *win in candidates) {
        if ([win.title isEqualToString:@"微信"] || [win.title isEqualToString:@"WeChat"]) {
            primary = win;
            break;
        }
    }
    if (!primary) {
        CGFloat bestArea = -1.0;
        for (NSWindow *win in candidates) {
            const CGFloat area = win.frame.size.width * win.frame.size.height;
            if (area > bestArea) {
                bestArea = area;
                primary = win;
            }
        }
    }
    for (NSWindow *win in candidates) {
        if (win == primary) continue;
        NSButton *closeBtn = [win standardWindowButton:NSWindowCloseButton];
        if (closeBtn && closeBtn.enabled) {
            [closeBtn performClick:nil];
        }
    }
}

void CloseConcealedSingleWindows(void) {
    void *appPtrSlot = gAppGlobalPtrSlot.load(std::memory_order_acquire);
    AppContextGetFn appCtxGet = gAppContextGet.load(std::memory_order_acquire);
    SingleWindowSvcGetFn svcGet = gSingleWindowSvcGet.load(std::memory_order_acquire);
    if (!appPtrSlot || !appCtxGet || !svcGet) return;

    void *gApp = nullptr;
    if (!SafeRead(appPtrSlot, &gApp) || !gApp) return;
    void *appInner = nullptr;
    if (!SafeRead(static_cast<const uint8_t *>(gApp) + 0x10, &appInner) ||
        !appInner || !IsReadable(appInner, sizeof(void *))) {
        return;
    }
    void *appCtx = appCtxGet(gApp);
    void *svc = appCtx ? svcGet(appCtx) : nullptr;
    if (!svc || !IsReadable(static_cast<uint8_t *>(svc) + kSingleWindowMapOffset, 0x20)) return;

    const auto *svcBytes = static_cast<const uint8_t *>(svc);
    uint8_t *cur = nullptr;
    size_t count = 0;
    memcpy(&cur, svcBytes + kSingleWindowFirstNodeOffset, sizeof(cur));
    memcpy(&count, svcBytes + kSingleWindowMapCountOffset, sizeof(count));
    if (count == 0) return;
    if (count > kMaxSingleWindowCount) count = kMaxSingleWindowCount;

    std::vector<void *> matchingWindows;
    for (size_t step = 0; cur && step < count + 1 && step < kMaxSingleWindowCount; ++step) {
        if (!IsReadable(cur, kSingleWindowNodeReadSize)) break;
        uint8_t *next = nullptr;
        void *win = nullptr;
        memcpy(&next, cur + kHashNodeNextOffset, sizeof(next));
        memcpy(&win, cur + kSingleWindowNodePtrOffset, sizeof(win));
        if (win && IsConcealedLibcppString(cur + kSingleWindowNodeUsernameOffset, true)) {
            matchingWindows.push_back(win);
        }
        cur = next;
    }

    if (matchingWindows.empty()) return;

    if (auto closeHelper = gWidgetCloseHelper.load(std::memory_order_acquire)) {
        for (void *win : matchingWindows) {
            void *d = nullptr;
            if (SafeRead(static_cast<uint8_t *>(win) + sizeof(void *), &d) && d) {
                closeHelper(d, 1);
            }
        }
    } else {
        CloseSecondaryQNSWindowsFallback();
    }
}

void DismissSearchPopups(void) {
    Class qnsPanelCls = NSClassFromString(@"QNSPanel");
    if (!qnsPanelCls) return;
    for (NSWindow *win in [NSApp.windows copy]) {
        if ([win isKindOfClass:qnsPanelCls] && win.isVisible) {
            [win orderOut:nil];
        }
    }
}

void PurgeDeliveredNotifications(void) {
    Class cls = NSClassFromString(@"MMNotificationService");
    if (!cls) return;
    SEL sharedSel = NSSelectorFromString(@"sharedInstance");
    SEL removeSel = NSSelectorFromString(@"removeNotificationByChatName:");
    if (![cls respondsToSelector:sharedSel]) return;
    id svc = ((id (*)(id, SEL))objc_msgSend)(cls, sharedSel);
    if (!svc || ![svc respondsToSelector:removeSel]) return;
    NSArray<NSString *> *selected = WCRPrivateFriendSelectedUsernames();
    for (NSString *wxid in selected) {
        if (wxid.length == 0) continue;
        ((void (*)(id, SEL, NSString *))objc_msgSend)(svc, removeSel, wxid);
    }
}

// ============================================================================
// Tier 1 — Forward Picker & Complete Picker Filtering (P9)
// ============================================================================

uint8_t FwdRecentIsExcludedHook(void *self, const void *sessionData) {
    if (WCRPrivateFriendAreHidden() && sessionData && IsConcealedLibcppString(sessionData)) {
        return 1;
    }
    if (auto orig = gFwdRecentIsExcludedHook.original<FwdRecentIsExcludedFn>()) {
        return orig(self, sessionData);
    }
    return 0;
}

void FilterDataManager(void *dm) {
    if (!WCRPrivateFriendAreHidden() || !dm || !IsReadable(dm, kPickerDmMinReadSize)) return;
    auto *dmBytes = static_cast<uint8_t *>(dm);

    for (size_t vecOffset : kPickerDmVectorOffsets) {
        auto *vec = reinterpret_cast<WCRVec3 *>(dmBytes + vecOffset);
        const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(vec->begin);
        const uintptr_t endAddr = reinterpret_cast<uintptr_t>(vec->end);
        const uintptr_t capAddr = reinterpret_cast<uintptr_t>(vec->cap);
        if (!vec->begin || endAddr < beginAddr || capAddr < endAddr) continue;
        const size_t bytes = endAddr - beginAddr;
        if (bytes == 0 || (bytes % kPickerItemSize) != 0) continue;
        const size_t count = bytes / kPickerItemSize;
        if (count > kMaxPickerItemCount || !IsReadable(vec->begin, bytes)) continue;

        auto *base = static_cast<uint8_t *>(vec->begin);
        size_t writeIdx = 0;
        for (size_t i = 0; i < count; ++i) {
            uint8_t *item = base + i * kPickerItemSize;
            if (IsConcealedLibcppString(item + kPickerItemStringOffsets[0], true)) {
                for (size_t strOffset : kPickerItemStringOffsets) {
                    DestroyLibcppStringAt(item + strOffset);
                }
            } else {
                if (writeIdx != i) {
                    memmove(base + writeIdx * kPickerItemSize, item, kPickerItemSize);
                }
                ++writeIdx;
            }
        }
        if (writeIdx != count) {
            vec->end = base + writeIdx * kPickerItemSize;
        }
    }
}

void PickerDmLoadedThunkHook(void *closure) {
    if (WCRPrivateFriendAreHidden() && closure) {
        void *view = nullptr;
        void *dm = nullptr;
        if (SafeRead(static_cast<const uint8_t *>(closure) + 0x08, &view) &&
            view &&
            SafeRead(static_cast<const uint8_t *>(view) + kPickerDmOffset, &dm)) {
            FilterDataManager(dm);
        }
    }
    if (auto orig = gPickerDmLoadedThunkHook.original<PickerThunkFn>()) {
        orig(closure);
    }
}

void PickerDmUpdatedThunkHook(void *closure) {
    if (WCRPrivateFriendAreHidden() && closure) {
        void *view = nullptr;
        void *dm = nullptr;
        if (SafeRead(static_cast<const uint8_t *>(closure) + 0x08, &view) &&
            view &&
            SafeRead(static_cast<const uint8_t *>(view) + kPickerDmOffset, &dm)) {
            FilterDataManager(dm);
        }
    }
    if (auto orig = gPickerDmUpdatedThunkHook.original<PickerThunkFn>()) {
        orig(closure);
    }
}

void PickerDualDmChangedHook(void *view) {
    if (WCRPrivateFriendAreHidden() && view) {
        void *dm2 = nullptr;
        if (SafeRead(static_cast<const uint8_t *>(view) + kPickerDm2Offset, &dm2)) {
            FilterDataManager(dm2);
        }
    }
    if (auto orig = gPickerDualDmChangedHook.original<PickerDualDmChangedFn>()) {
        orig(view);
    }
}

void RunFwdRecentGetHook(FwdRecentGetFn orig,
                         void *mgr,
                         int32_t maxCount,
                         WCRVec3 *outVec,
                         bool allowOverfetch) {
    if (!orig) return;
    if (!WCRPrivateFriendAreHidden() || !outVec || !IsReadable(outVec, sizeof(WCRVec3))) {
        orig(mgr, maxCount, outVec);
        return;
    }

    // Compute oldCount before orig so vector reallocation cannot invalidate our start offset.
    size_t oldCount = 0;
    {
        const uintptr_t oldBeginAddr = reinterpret_cast<uintptr_t>(outVec->begin);
        const uintptr_t oldEndAddr = reinterpret_cast<uintptr_t>(outVec->end);
        if (outVec->begin && oldEndAddr >= oldBeginAddr &&
            (oldEndAddr - oldBeginAddr) % kFwdRecentRecordSize == 0) {
            oldCount = (oldEndAddr - oldBeginAddr) / kFwdRecentRecordSize;
        }
    }

    const int32_t clampedOrig = maxCount < 1 ? 1 : maxCount;
    const int32_t requestCount =
        allowOverfetch
            ? ((clampedOrig <= 1000) ? (clampedOrig + 64) : clampedOrig)
            : maxCount;
    orig(mgr, requestCount, outVec);

    if (!IsReadable(outVec, sizeof(WCRVec3))) return;
    const uintptr_t newBeginAddr = reinterpret_cast<uintptr_t>(outVec->begin);
    const uintptr_t newEndAddr = reinterpret_cast<uintptr_t>(outVec->end);
    const uintptr_t newCapAddr = reinterpret_cast<uintptr_t>(outVec->cap);
    if (!outVec->begin || newEndAddr < newBeginAddr || newCapAddr < newEndAddr) return;
    const size_t totalBytes = newEndAddr - newBeginAddr;
    if (totalBytes == 0 || (totalBytes % kFwdRecentRecordSize) != 0) return;
    const size_t newCount = totalBytes / kFwdRecentRecordSize;
    if (newCount <= oldCount || newCount > kMaxFwdRecentRecordCount) return;
    if (!IsReadable(outVec->begin, totalBytes)) return;

    auto *base = static_cast<uint8_t *>(outVec->begin);
    const size_t maxAllowedTotal =
        allowOverfetch ? (oldCount + static_cast<size_t>(clampedOrig)) : SIZE_MAX;
    size_t writeIdx = oldCount;
    for (size_t i = oldCount; i < newCount; ++i) {
        uint8_t *rec = base + i * kFwdRecentRecordSize;
        const bool conceal = IsConcealedLibcppString(rec, true);
        if (conceal || writeIdx >= maxAllowedTotal) {
            DestroyLibcppStringAt(rec);
        } else {
            if (writeIdx != i) {
                memmove(base + writeIdx * kFwdRecentRecordSize, rec, kFwdRecentRecordSize);
            }
            ++writeIdx;
        }
    }
    if (writeIdx != newCount) {
        outVec->end = base + writeIdx * kFwdRecentRecordSize;
    }
}

void FwdRecentGetPrimaryHook(void *mgr, int32_t maxCount, WCRVec3 *outVec) {
    RunFwdRecentGetHook(gFwdRecentGetPrimaryHook.original<FwdRecentGetFn>(),
                        mgr, maxCount, outVec, true);
}

void FwdRecentGetSecondaryHook(void *mgr, int32_t maxCount, WCRVec3 *outVec) {
    RunFwdRecentGetHook(gFwdRecentGetSecondaryHook.original<FwdRecentGetFn>(),
                        mgr, maxCount, outVec, false);
}

// ============================================================================
// Tier 1 — VoIP OnRecvInvite Suppression (P5)
// ============================================================================

void VoipOnRecvInviteHook(void *self,
                          const void *inviteInfo,
                          uint32_t flag,
                          uint32_t scene,
                          bool isSub) {
    if (WCRPrivateFriendAreHidden() && WCRPrivateFriendBlockVoipEnabled() &&
        inviteInfo != nullptr && IsReadable(inviteInfo, kVoipInviteMinReadSize)) {
        const auto *infoBytes = static_cast<const uint8_t *>(inviteInfo);
        WCRLibcppStringView callerView =
            WCRInspectLibcppString(infoBytes + kVoipInviteCallerOffset);
        const bool callerEmpty = (!callerView.valid || callerView.length == 0);
        if (callerView.valid && callerView.data && callerView.length > 0 &&
            callerView.length <= 512 &&
            (!callerView.isLong || IsReadable(callerView.data, callerView.length)) &&
            WCRPrivateFriendShouldConcealUTF8(callerView.data, callerView.length)) {
            return;
        }

        const uint8_t *vecBegin = nullptr;
        const uint8_t *vecEnd = nullptr;
        memcpy(&vecBegin, infoBytes + kVoipInviteMembersVecOffset, sizeof(vecBegin));
        memcpy(&vecEnd, infoBytes + kVoipInviteMembersVecOffset + sizeof(void *), sizeof(vecEnd));
        const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(vecBegin);
        const uintptr_t endAddr = reinterpret_cast<uintptr_t>(vecEnd);
        if (vecBegin && endAddr >= beginAddr && (endAddr - beginAddr) % 24 == 0) {
            const size_t memberCount = (endAddr - beginAddr) / 24;
            if (memberCount > 1 && self != nullptr &&
                IsReadable(self, kVoipServiceMinReadSize) &&
                IsConcealedLibcppString(
                    static_cast<const uint8_t *>(self) + kVoipServiceGroupChatroomOffset, true)) {
                return;
            }
            if (callerEmpty && memberCount > 0 && memberCount <= kMaxVoipMemberCount &&
                IsReadable(vecBegin, memberCount * 24)) {
                for (size_t i = 0; i < memberCount; ++i) {
                    if (IsConcealedLibcppString(vecBegin + i * 24, true)) {
                        return;
                    }
                }
            }
        }
    }
    if (auto orig = gVoipOnRecvInviteHook.original<VoipOnRecvInviteFn>()) {
        orig(self, inviteInfo, flag, scene, isSub);
    }
}

// ============================================================================
// Tier 1 — Moments / SNS Timeline Filtering (P6 + P7)
// ============================================================================

bool IsConcealedSnsItemSharedPtr(const void *itemSharedPtr) {
    if (!itemSharedPtr) return false;
    const uint8_t *item = nullptr;
    if (!SafeRead(itemSharedPtr, &item) || !item || !IsReadable(item, kSnsItemMinReadSize)) {
        return false;
    }
    return IsConcealedLibcppString(item + kSnsItemUsernameOffset, true);
}

WCRVec3 SnsBuildFeedVMsHook(void *self, const void *itemSharedPtr, int scene) {
    if (WCRPrivateFriendAreHidden() && WCRPrivateFriendHideMomentsEnabled() &&
        IsConcealedSnsItemSharedPtr(itemSharedPtr)) {
        return {nullptr, nullptr, nullptr};
    }
    if (auto orig = gSnsBuildFeedVMsHook.original<SnsBuildFeedVMsFn>()) {
        return orig(self, itemSharedPtr, scene);
    }
    return {nullptr, nullptr, nullptr};
}

void SnsAddSingleItemHook(void *self, const void *itemSharedPtr) {
    if (WCRPrivateFriendAreHidden() && WCRPrivateFriendHideMomentsEnabled() &&
        IsConcealedSnsItemSharedPtr(itemSharedPtr)) {
        return;
    }
    if (auto orig = gSnsAddSingleItemHook.original<SnsAddSingleItemFn>()) {
        orig(self, itemSharedPtr);
    }
}

// ============================================================================
// Tier 1 — Empty-Query Recent Search Dropdown Filtering (P8)
// ============================================================================

void RecentSearchLoadedHook(void *vm, const WCRVec3 *items) {
    auto orig = gRecentSearchLoadedHook.original<RecentSearchLoadedFn>();
    if (!orig) return;

    if (WCRPrivateFriendAreHidden() && items != nullptr && IsReadable(items, sizeof(WCRVec3))) {
        WCRVec3 vec = {};
        memcpy(&vec, items, sizeof(vec));
        const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(vec.begin);
        const uintptr_t endAddr = reinterpret_cast<uintptr_t>(vec.end);
        if (vec.begin && endAddr > beginAddr) {
            const size_t bytes = endAddr - beginAddr;
            if ((bytes % kSearchRecentEntrySize) == 0) {
                const size_t count = bytes / kSearchRecentEntrySize;
                if (count > 0 && count <= kMaxRecentSearchCount && IsReadable(vec.begin, bytes)) {
                    uint8_t keep[kMaxRecentSearchCount];
                    size_t kept = 0;
                    const auto *src = static_cast<const uint8_t *>(vec.begin);
                    for (size_t i = 0; i < count; ++i) {
                        const uint8_t *entry = src + i * kSearchRecentEntrySize;
                        if (IsConcealedLibcppString(entry, true)) {
                            keep[i] = 0;
                        } else {
                            keep[i] = 1;
                            ++kept;
                        }
                    }
                    if (kept < count) {
                        uint8_t *buf = kept > 0
                                           ? static_cast<uint8_t *>(
                                                 std::malloc(kept * kSearchRecentEntrySize))
                                           : nullptr;
                        FreeGuard bufGuard(buf);
                        if (kept > 0 && !buf) {
                            WCRVec3 empty = {nullptr, nullptr, nullptr};
                            orig(vm, &empty);
                            return;
                        }
                        size_t outIdx = 0;
                        for (size_t i = 0; i < count; ++i) {
                            if (!keep[i]) continue;
                            memcpy(buf + outIdx * kSearchRecentEntrySize,
                                   src + i * kSearchRecentEntrySize,
                                   kSearchRecentEntrySize);
                            ++outIdx;
                        }
                        WCRVec3 filtered = {
                            buf,
                            buf ? buf + kept * kSearchRecentEntrySize : nullptr,
                            buf ? buf + kept * kSearchRecentEntrySize : nullptr,
                        };
                        orig(vm, &filtered);
                        return;
                    }
                }
            }
        }
    }
    orig(vm, items);
}

// ============================================================================
// Tier 1 — Chat #wcrmy <password> Outgoing Send Interception (P10)
// ============================================================================

void ClearChatInputBox(void *sender) {
    if (!sender) return;
    uint8_t *chatInputView = nullptr;
    if (!SafeRead(static_cast<const uint8_t *>(sender) + kChatSenderInputViewOffset,
                  &chatInputView) ||
        !chatInputView) {
        return;
    }
    const size_t guardOff = gChatInputViewGuardOffset.load(std::memory_order_acquire);
    const size_t editOff = gChatInputViewEditOffset.load(std::memory_order_acquire);
    const size_t clearVtOff = gChatInputEditClearVtableOffset.load(std::memory_order_acquire);
    void *guardPtr = nullptr;
    if (!SafeRead(chatInputView + guardOff, &guardPtr) || !guardPtr) {
        return;
    }
    void *chatInputEdit = nullptr;
    if (!SafeRead(chatInputView + editOff, &chatInputEdit) || !chatInputEdit) {
        return;
    }
    void **vtable = nullptr;
    if (!SafeRead(chatInputEdit, &vtable) || !vtable) return;
    void *clearFnAddr = nullptr;
    if (!SafeRead(reinterpret_cast<const uint8_t *>(vtable) + clearVtOff,
                  &clearFnAddr) ||
        !clearFnAddr || !IsExecutable(clearFnAddr, 4)) {
        return;
    }
    using ClearEditFn = void (*)(void *edit);
    reinterpret_cast<ClearEditFn>(clearFnAddr)(chatInputEdit);
}

bool DecodeUTF8Codepoint(const uint8_t *bytes,
                         size_t len,
                         size_t offset,
                         uint32_t *outCp,
                         size_t *outStep) {
    if (offset >= len) return false;
    const uint8_t b0 = bytes[offset];
    if (b0 < 0x80u) {
        *outCp = b0;
        *outStep = 1;
        return true;
    }
    if ((b0 & 0xE0u) == 0xC0u && offset + 1 < len) {
        const uint8_t b1 = bytes[offset + 1];
        if ((b1 & 0xC0u) != 0x80u) return false;
        const uint32_t cp = (static_cast<uint32_t>(b0 & 0x1Fu) << 6) | (b1 & 0x3Fu);
        if (cp < 0x80u) return false;
        *outCp = cp;
        *outStep = 2;
        return true;
    }
    if ((b0 & 0xF0u) == 0xE0u && offset + 2 < len) {
        const uint8_t b1 = bytes[offset + 1];
        const uint8_t b2 = bytes[offset + 2];
        if ((b1 & 0xC0u) != 0x80u || (b2 & 0xC0u) != 0x80u) return false;
        const uint32_t cp = (static_cast<uint32_t>(b0 & 0x0Fu) << 12) |
                            (static_cast<uint32_t>(b1 & 0x3Fu) << 6) |
                            (b2 & 0x3Fu);
        if (cp < 0x800u || (cp >= 0xD800u && cp <= 0xDFFFu)) return false;
        *outCp = cp;
        *outStep = 3;
        return true;
    }
    if ((b0 & 0xF8u) == 0xF0u && offset + 3 < len) {
        const uint8_t b1 = bytes[offset + 1];
        const uint8_t b2 = bytes[offset + 2];
        const uint8_t b3 = bytes[offset + 3];
        if ((b1 & 0xC0u) != 0x80u || (b2 & 0xC0u) != 0x80u || (b3 & 0xC0u) != 0x80u) return false;
        const uint32_t cp = (static_cast<uint32_t>(b0 & 0x07u) << 18) |
                            (static_cast<uint32_t>(b1 & 0x3Fu) << 12) |
                            (static_cast<uint32_t>(b2 & 0x3Fu) << 6) |
                            (b3 & 0x3Fu);
        if (cp < 0x10000u || cp > 0x10FFFFu) return false;
        *outCp = cp;
        *outStep = 4;
        return true;
    }
    return false;
}

bool IsUnicodeWhitespaceOrNewline(uint32_t cp) {
    if (cp <= 0x20u) {
        return cp == ' ' || cp == '\t' || cp == '\n' || cp == '\r' || cp == '\v' || cp == '\f';
    }
    return cp == 0x0085u || cp == 0x00A0u || cp == 0x1680u ||
           (cp >= 0x2000u && cp <= 0x200Au) ||
           cp == 0x2028u || cp == 0x2029u || cp == 0x202Fu || cp == 0x205Fu || cp == 0x3000u;
}

bool HasChatCommandPrefixUTF8(const char *data, size_t probeLen) {
    if (!data || probeLen < 7) return false;
    const auto *bytes = reinterpret_cast<const uint8_t *>(data);
    size_t pos = 0;
    while (pos < probeLen) {
        uint32_t cp = 0;
        size_t step = 0;
        if (!DecodeUTF8Codepoint(bytes, probeLen, pos, &cp, &step) ||
            !IsUnicodeWhitespaceOrNewline(cp)) {
            break;
        }
        pos += step;
    }
    static constexpr char kPrefix[] = "#wcrmy";
    constexpr size_t kPrefixLen = 6;
    if (probeLen - pos <= kPrefixLen) return false;
    for (size_t i = 0; i < kPrefixLen; ++i) {
        uint8_t c = bytes[pos + i];
        if (c >= 'A' && c <= 'Z') c = static_cast<uint8_t>(c + ('a' - 'A'));
        if (c != static_cast<uint8_t>(kPrefix[i])) return false;
    }
    uint32_t sepCp = 0;
    size_t sepStep = 0;
    return DecodeUTF8Codepoint(bytes, probeLen, pos + kPrefixLen, &sepCp, &sepStep) &&
           IsUnicodeWhitespaceOrNewline(sepCp);
}

void ChatSendHandlerHook(void *sender, int32_t sendSource, void *msgListPtr) {
    auto orig = gChatSendHandlerHook.original<ChatSendHandlerFn>();
    if (WCRPrivateFriendIsEnabled() && WCRPrivateFriendChatCommandUnlockEnabled() &&
        msgListPtr != nullptr) {
        const uint8_t *d = nullptr;
        if (SafeRead(msgListPtr, &d) && d != nullptr && IsReadable(d, 24)) {
            int32_t begin = 0;
            int32_t end = 0;
            memcpy(&begin, d + 8, sizeof(begin));
            memcpy(&end, d + 12, sizeof(end));
            if (begin >= 0 && begin < 4096 && end == begin + 1) {
                void *node = nullptr;
                if (SafeRead(d + 16 + static_cast<size_t>(begin) * sizeof(void *), &node) &&
                    node != nullptr) {
                    const uint8_t *item = nullptr;
                    if (SafeRead(node, &item) && item != nullptr &&
                        IsReadable(item, kChatSendItemMinReadSize)) {
                        int32_t msgType = 0;
                        memcpy(&msgType, item + kChatSendItemMsgTypeOffset, sizeof(msgType));
                        if (msgType == kChatSendMsgTypeText) {
                            WCRLibcppStringView view =
                                WCRInspectLibcppString(item + kChatSendItemTextOffset);
                            if (view.valid && view.data && view.length > 0) {
                                if (view.length <= 256 &&
                                    (!view.isLong || IsReadable(view.data, view.length))) {
                                    @autoreleasepool {
                                        NSString *text = [[NSString alloc]
                                            initWithBytes:view.data
                                                   length:view.length
                                                 encoding:NSUTF8StringEncoding];
                                        NSString *candidate = nil;
                                        if (text.length > 0 &&
                                            WCRPrivateFriendParseChatCommand(text, &candidate)) {
                                            // Always swallow & clear so #wcrmy never leaks over network.
                                            ClearChatInputBox(sender);
                                            if (!WCRPrivateFriendIsLocked()) {
                                                InvokeHUD(@"私密好友当前已解锁", YES);
                                            } else if (candidate.length == 0) {
                                                InvokeHUD(@"请输入密码，格式：#wcrmy 密码", NO);
                                            } else {
                                                NSTimeInterval retryAfter = 0;
                                                const WCRPrivateFriendUnlockResult res =
                                                    WCRPrivateFriendTryUnlockWithPassword(candidate,
                                                                                          &retryAfter);
                                                switch (res) {
                                                    case WCRPrivateFriendUnlockResultUnlocked:
                                                        WCRPrivateFriendRefreshAllUI(NO);
                                                        InvokeHUD(@"私密好友已解锁", YES);
                                                        break;
                                                    case WCRPrivateFriendUnlockResultDisabled:
                                                        WCRPrivateFriendRefreshAllUI(NO);
                                                        InvokeHUD(@"已关闭私密好友保护", YES);
                                                        break;
                                                    case WCRPrivateFriendUnlockResultRateLimited: {
                                                        const long secs =
                                                            static_cast<long>(std::ceil(retryAfter));
                                                        InvokeHUD(
                                                            [NSString stringWithFormat:
                                                                @"密码尝试过多，请 %ld 秒后重试",
                                                                secs > 0 ? secs : 1L],
                                                            NO);
                                                        break;
                                                    }
                                                    case WCRPrivateFriendUnlockResultNoMatch:
                                                    default:
                                                        InvokeHUD(@"私密好友密码错误", NO);
                                                        break;
                                                }
                                            }
                                            return;
                                        }
                                    }
                                } else if (view.length > 256) {
                                    constexpr size_t kMaxCommandPrefixProbe = 64;
                                    if ((!view.isLong ||
                                         IsReadable(view.data, kMaxCommandPrefixProbe)) &&
                                        HasChatCommandPrefixUTF8(view.data,
                                                                 kMaxCommandPrefixProbe)) {
                                        // Overlong pasted #wcrmy command: swallow & clear so it never leaks.
                                        ClearChatInputBox(sender);
                                        if (!WCRPrivateFriendIsLocked()) {
                                            InvokeHUD(@"私密好友当前已解锁", YES);
                                        } else {
                                            InvokeHUD(@"私密好友密码错误", NO);
                                        }
                                        return;
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
    if (orig) orig(sender, sendSource, msgListPtr);
}

// ============================================================================
// Tier 1 — Session Right-Click Context Menu Quick-Add / Remove (P12)
// ============================================================================

struct WCRQtSlotBase {
    using ImplFn = void (*)(int which, WCRQtSlotBase *selfObj, void *receiver, void **args, bool *ret);
    std::atomic<int32_t> ref{1};
    int32_t pad{0};
    ImplFn impl{nullptr};
};
static_assert(sizeof(WCRQtSlotBase) == 16, "WCRQtSlotBase must be 16 bytes");
static_assert(offsetof(WCRQtSlotBase, ref) == 0, "WCRQtSlotBase::ref must be at offset 0");
static_assert(offsetof(WCRQtSlotBase, impl) == 8, "WCRQtSlotBase::impl must be at offset 8");

struct WCRSessionMenuSlotObj : WCRQtSlotBase {
    std::string username;

    explicit WCRSessionMenuSlotObj(std::string user) : username(std::move(user)) {
        impl = &WCRSessionMenuSlotObj::SlotImpl;
    }

    static void SlotImpl(int which,
                         WCRQtSlotBase *baseObj,
                         void * /*receiver*/,
                         void ** /*args*/,
                         bool *ret) {
        auto *selfObj = static_cast<WCRSessionMenuSlotObj *>(baseObj);
        if (!selfObj) return;
        if (which == 0) {
            delete selfObj;
            return;
        }
        if (which == 2) {
            if (ret) *ret = false;
            return;
        }
        if (which != 1) return;
        if (!gCppHooksInstalled.load(std::memory_order_acquire) || WCRPrivateFriendIsLocked()) {
            return;
        }

        @autoreleasepool {
            NSString *user = [[NSString alloc] initWithBytes:selfObj->username.data()
                                                      length:selfObj->username.size()
                                                    encoding:NSUTF8StringEncoding];
            if (user.length == 0) return;
            if (WCRPrivateFriendIsSelectedUsername(user)) {
                if (WCRPrivateFriendRemoveUsername(user)) {
                    WCRPrivateFriendRefreshAllUI(WCRPrivateFriendAreHidden());
                    InvokeHUD(@"已移出私密好友", YES);
                }
            } else {
                NSString *resolvedName = WCRContactShowNameLive(user);
                if (resolvedName.length == 0 || [resolvedName isEqualToString:user]) {
                    NSString *fallback = WCRContactNameDisplay(user);
                    if (fallback.length > 0 && ![fallback isEqualToString:user]) {
                        resolvedName = fallback;
                    } else {
                        resolvedName = nil;
                    }
                }
                if (WCRPrivateFriendAddUsername(user, resolvedName)) {
                    WCRPrivateFriendRefreshAllUI(WCRPrivateFriendAreHidden());
                    InvokeHUD(WCRPrivateFriendIsEnabled() ? @"已设为私密好友" : @"已加入私密好友名单",
                              YES);
                }
            }
        }
    }
};

void ReleaseQStringData(void *qstrData) {
    if (!qstrData) return;
    auto *ref = reinterpret_cast<std::atomic<int32_t> *>(qstrData);
    const int32_t cur = ref->load(std::memory_order_relaxed);
    if (cur == -1) return;
    if (cur == 0 || ref->fetch_sub(1, std::memory_order_acq_rel) == 1) {
        if (auto dealloc = gQArrayDataDeallocate.load(std::memory_order_acquire)) {
            dealloc(qstrData, 2, 8);
        }
    }
}

thread_local void *tCurrentSessionCell = nullptr;
thread_local bool tSessionMenuInjected = false;

struct ScopedSessionCellContext {
    void *prevCell = nullptr;
    bool prevInjected = false;

    explicit ScopedSessionCellContext(void *cell)
        : prevCell(tCurrentSessionCell), prevInjected(tSessionMenuInjected) {
        tCurrentSessionCell = cell;
        tSessionMenuInjected = false;
    }
    ~ScopedSessionCellContext() {
        tCurrentSessionCell = prevCell;
        tSessionMenuInjected = prevInjected;
    }
    ScopedSessionCellContext(const ScopedSessionCellContext &) = delete;
    ScopedSessionCellContext &operator=(const ScopedSessionCellContext &) = delete;
};

void SessionContextMenuHook(void *cell, const void *pos) {
    ScopedSessionCellContext scope(cell);
    if (auto orig = gSessionContextMenuHook.original<SessionContextMenuFn>()) {
        orig(cell, pos);
    }
}

void XMenuPopupHook(void *menu, const void *pos, int32_t flags) {
    if (menu && tCurrentSessionCell && !tSessionMenuInjected && !WCRPrivateFriendIsLocked()) {
        XMenuAddItemFn addItem = gXMenuAddItem.load(std::memory_order_acquire);
        const void *stylePtrSlot = gXMenuNormalStylePtr.load(std::memory_order_acquire);
        SessionCellGetUsernameFn getUsername =
            gSessionCellGetUsername.load(std::memory_order_acquire);
        QStringFromUtf8Fn qstrFromUtf8 = gQStringFromUtf8.load(std::memory_order_acquire);
        QArrayDataDeallocateFn qarrayDealloc =
            gQArrayDataDeallocate.load(std::memory_order_acquire);
        QObjectConnectImplFn connectImpl = gQObjectConnectImpl.load(std::memory_order_acquire);
        QConnectionDtorFn connDtor = gQConnectionDtor.load(std::memory_order_acquire);
        const uintptr_t qActionTriggered = gQActionTriggered.load(std::memory_order_acquire);
        const void *qActionMetaObj = gQActionStaticMetaObject.load(std::memory_order_acquire);

        if (addItem && stylePtrSlot && getUsername && qstrFromUtf8 && qarrayDealloc &&
            connectImpl && connDtor && qActionTriggered != 0 && qActionMetaObj) {
            tSessionMenuInjected = true;
            void *owner = nullptr;
            void *slotPtr = nullptr;
            void *innerObj = nullptr;
            void *vt = nullptr;
            void *fnPtr = nullptr;
            if (SafeRead(static_cast<const uint8_t *>(tCurrentSessionCell) + kSessionCellOwnerOffset,
                         &owner) &&
                owner &&
                SafeRead(static_cast<const uint8_t *>(owner) + 0x3a8, &slotPtr) && slotPtr &&
                SafeRead(slotPtr, &innerObj) && innerObj &&
                SafeRead(innerObj, &vt) && vt &&
                SafeRead(static_cast<const uint8_t *>(vt) + 0x158, &fnPtr) && fnPtr &&
                IsExecutable(fnPtr, 4)) {
                WCRLibcppStringRaw raw = getUsername(owner);
                std::string userUtf8;
                {
                    WCRLibcppStringView view = WCRInspectLibcppString(raw.bytes);
                    if (view.valid && view.data && view.length > 0 && view.length <= 128 &&
                        (!view.isLong || IsReadable(view.data, view.length))) {
                        userUtf8.assign(view.data, view.length);
                    }
                }
                DestroyLibcppStringAt(raw.bytes);

                if (!userUtf8.empty()) {
                    @autoreleasepool {
                        NSString *username = [[NSString alloc] initWithBytes:userUtf8.data()
                                                                      length:userUtf8.size()
                                                                    encoding:NSUTF8StringEncoding];
                        NSString *selfWxid = WCROriginalIDSelfWXID();
                        const BOOL isSelf =
                            (selfWxid.length > 0 && [username isEqualToString:selfWxid]);
                        if (username.length > 0 && username.length <= 128 && !isSelf &&
                            WCRPrivateFriendValidUsername(username)) {
                            const BOOL selected = WCRPrivateFriendIsSelectedUsername(username);
                            const char *titleUtf8 =
                                selected ? "移出私密好友" : "设为私密好友";
                            void *qstrData = qstrFromUtf8(titleUtf8, -1);
                            void *style = nullptr;
                            if (qstrData && SafeRead(stylePtrSlot, &style) &&
                                style != nullptr && IsReadable(style, 0x100)) {
                                void *action = addItem(menu, &qstrData, style);
                                ReleaseQStringData(qstrData);
                                if (action) {
                                    auto *slot = new WCRSessionMenuSlotObj(std::move(userUtf8));
                                    WCRMemberFnPtr sig = {qActionTriggered, 0};
                                    WCRQtConnection conn = connectImpl(
                                        action,
                                        reinterpret_cast<void **>(&sig),
                                        action,
                                        nullptr,
                                        slot,
                                        0,
                                        nullptr,
                                        qActionMetaObj);
                                    connDtor(&conn);
                                }
                            } else if (qstrData) {
                                ReleaseQStringData(qstrData);
                            }
                        }
                    }
                }
            }
        }
    }
    if (auto orig = gXMenuPopupHook.original<XMenuPopupFn>()) {
        orig(menu, pos, flags);
    }
}

// ============================================================================
// Tier 1 (Phase-3) — Feature 1: Global & Per-Chat Files/Links/Media Search
// ============================================================================

}  // namespace

extern "C" __attribute__((used, visibility("hidden"))) void
WCRFilterMsgResourceResult(WCRMsgResourceResultRaw *sret) noexcept {
    if (!WCRPrivateFriendAreHidden() || !sret ||
        !IsReadable(sret, sizeof(WCRMsgResourceResultRaw))) {
        return;
    }

    const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(sret->items.begin);
    const uintptr_t endAddr = reinterpret_cast<uintptr_t>(sret->items.end);
    const uintptr_t capAddr = reinterpret_cast<uintptr_t>(sret->items.cap);
    if (!sret->items.begin || endAddr < beginAddr || capAddr < endAddr) return;
    const size_t bytes = endAddr - beginAddr;
    if (bytes == 0 || (bytes % sizeof(std::shared_ptr<void>)) != 0) return;
    const size_t count = bytes / sizeof(std::shared_ptr<void>);
    if (count > kMaxMsgResourceItemCount || !IsReadable(sret->items.begin, bytes)) return;

    auto *arr = static_cast<std::shared_ptr<void> *>(sret->items.begin);
    auto *arrEnd = arr + count;
    auto *out = arr;
    for (auto *it = arr; it != arrEnd; ++it) {
        const auto *item = static_cast<const uint8_t *>(it->get());
        const bool conceal =
            item != nullptr && IsReadable(item, kMsgResourceItemMinReadSize) &&
            (IsConcealedLibcppString(item + kMsgResourceItemChatNameOffset, true) ||
             IsConcealedLibcppString(item + kMsgResourceItemSenderOffset, true));
        if (conceal) continue;
        if (out != it) {
            *out = std::move(*it);
        }
        ++out;
    }
    if (out != arrEnd) {
        for (auto *p = arrEnd; p > out; ) {
            --p;
            p->reset();
        }
        sret->items.end = out;
    }
}

#if defined(__arm64__)
extern "C" __attribute__((used, visibility("hidden"))) void *
WCRLoadMsgResourceGlobalTrampoline(void) noexcept {
    return gMsgResourceSearchGlobalHook.trampoline.load(std::memory_order_acquire);
}

extern "C" __attribute__((used, visibility("hidden"))) void *
WCRLoadMsgResourcePerChatTrampoline(void) noexcept {
    return gMsgResourceSearchPerChatHook.trampoline.load(std::memory_order_acquire);
}
#endif

namespace {

#if defined(__arm64__)
__attribute__((naked)) void MsgResourceSearchGlobalHookArm64(void) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-96]!\n"
        ".cfi_def_cfa_offset 96\n"
        ".cfi_offset w30, -88\n"
        ".cfi_offset w29, -96\n"
        "mov x29, sp\n"
        ".cfi_def_cfa w29, 96\n"
        "stp x19, x20, [sp, #16]\n"
        ".cfi_offset w20, -72\n"
        ".cfi_offset w19, -80\n"
        "stp x0,  x1,  [sp, #32]\n"
        "stp x2,  x3,  [sp, #48]\n"
        "stp x4,  x5,  [sp, #64]\n"
        "stp x6,  x7,  [sp, #80]\n"
        "mov x19, x8\n"
        "bl  _WCRLoadMsgResourceGlobalTrampoline\n"
        "mov x16, x0\n"
        "ldp x6,  x7,  [sp, #80]\n"
        "ldp x4,  x5,  [sp, #64]\n"
        "ldp x2,  x3,  [sp, #48]\n"
        "ldp x0,  x1,  [sp, #32]\n"
        "mov x8,  x19\n"
        "cbz x16, 1f\n"
        "blr x16\n"
        "mov x0,  x19\n"
        "bl  _WCRFilterMsgResourceResult\n"
        "1:\n"
        "ldp x19, x20, [sp, #16]\n"
        "ldp x29, x30, [sp], #96\n"
        ".cfi_def_cfa wsp, 0\n"
        ".cfi_restore w30\n"
        ".cfi_restore w29\n"
        ".cfi_restore w20\n"
        ".cfi_restore w19\n"
        "ret\n"
    );
}

__attribute__((naked)) void MsgResourceSearchPerChatHookArm64(void) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-96]!\n"
        ".cfi_def_cfa_offset 96\n"
        ".cfi_offset w30, -88\n"
        ".cfi_offset w29, -96\n"
        "mov x29, sp\n"
        ".cfi_def_cfa w29, 96\n"
        "stp x19, x20, [sp, #16]\n"
        ".cfi_offset w20, -72\n"
        ".cfi_offset w19, -80\n"
        "stp x0,  x1,  [sp, #32]\n"
        "stp x2,  x3,  [sp, #48]\n"
        "stp x4,  x5,  [sp, #64]\n"
        "stp x6,  x7,  [sp, #80]\n"
        "mov x19, x8\n"
        "bl  _WCRLoadMsgResourcePerChatTrampoline\n"
        "mov x16, x0\n"
        "ldp x6,  x7,  [sp, #80]\n"
        "ldp x4,  x5,  [sp, #64]\n"
        "ldp x2,  x3,  [sp, #48]\n"
        "ldp x0,  x1,  [sp, #32]\n"
        "mov x8,  x19\n"
        "cbz x16, 1f\n"
        "blr x16\n"
        "mov x0,  x19\n"
        "bl  _WCRFilterMsgResourceResult\n"
        "1:\n"
        "ldp x19, x20, [sp, #16]\n"
        "ldp x29, x30, [sp], #96\n"
        ".cfi_def_cfa wsp, 0\n"
        ".cfi_restore w30\n"
        ".cfi_restore w29\n"
        ".cfi_restore w20\n"
        ".cfi_restore w19\n"
        "ret\n"
    );
}
#elif defined(__x86_64__)
void ZeroInitMsgResourceResult(WCRMsgResourceResultRaw *sret) {
    if (!sret) return;
    memset(sret, 0, sizeof(WCRMsgResourceResultRaw));
    const uint32_t maxLoadFactorOne = 0x3f800000U;
    memcpy(reinterpret_cast<uint8_t *>(sret) + 0x20, &maxLoadFactorOne, sizeof(maxLoadFactorOne));
}

WCRMsgResourceResultRaw *MsgResourceSearchGlobalHook(WCRMsgResourceResultRaw *sret,
                                                     void *self,
                                                     uint32_t mode,
                                                     const void *kw,
                                                     const void *sp1,
                                                     const void *sp2) {
    auto orig = gMsgResourceSearchGlobalHook.original<MsgResourceSearchGlobalFn>();
    if (!orig) {
        ZeroInitMsgResourceResult(sret);
        return sret;
    }
    WCRMsgResourceResultRaw *out = orig(sret, self, mode, kw, sp1, sp2);
    WCRMsgResourceResultRaw *target = out ? out : sret;
    WCRFilterMsgResourceResult(target);
    return target;
}

WCRMsgResourceResultRaw *MsgResourceSearchPerChatHook(WCRMsgResourceResultRaw *sret,
                                                      void *self,
                                                      uint32_t mode,
                                                      const void *kw,
                                                      const void *sp1) {
    auto orig = gMsgResourceSearchPerChatHook.original<MsgResourceSearchPerChatFn>();
    if (!orig) {
        ZeroInitMsgResourceResult(sret);
        return sret;
    }
    WCRMsgResourceResultRaw *out = orig(sret, self, mode, kw, sp1);
    WCRMsgResourceResultRaw *target = out ? out : sret;
    WCRFilterMsgResourceResult(target);
    return target;
}
#endif

// ============================================================================
// Tier 1 (Phase-3) — Feature 2: Favorites Search & Main List UI Filtering
// ============================================================================

bool IsConcealedFavItemXml(const void *xmlStdStringPtr) {
    if (!xmlStdStringPtr || !IsReadable(xmlStdStringPtr, 24)) return false;
    WCRLibcppStringView view = WCRInspectLibcppString(static_cast<const uint8_t *>(xmlStdStringPtr));
    if (!view.valid || !view.data || view.length == 0 || view.length > kFavXmlMaxTotalBytes) {
        return false;
    }
    if (view.isLong) {
        if (view.length <= kFavXmlFullScanThreshold) {
            if (!IsReadable(view.data, view.length)) return false;
        } else {
            if (!IsReadable(view.data, kFavXmlHalfScanBytes) ||
                !IsReadable(view.data + (view.length - kFavXmlHalfScanBytes),
                            kFavXmlHalfScanBytes)) {
                return false;
            }
        }
    }
    return WCRPrivateFriendFavXmlMatchesConcealedUTF8(view.data, view.length) != NO;
}

void RecordFavLocalIdConcealed(uint64_t localId, bool concealed) {
    if (localId == 0) return;
    std::lock_guard<std::mutex> lock(gConcealedFavIdsMutex);
    const uint64_t gen = WCRPrivateFriendStateGeneration();
    if (gConcealedFavIdsGeneration != gen) {
        gConcealedFavLocalIds.clear();
        gConcealedFavIdsGeneration = gen;
    }
    if (concealed) {
        if (gConcealedFavLocalIds.size() < kMaxConcealedFavLocalIds) {
            gConcealedFavLocalIds.insert(localId);
        }
    } else {
        gConcealedFavLocalIds.erase(localId);
    }
}

void ClearConcealedFavLocalIds(void) {
    std::lock_guard<std::mutex> lock(gConcealedFavIdsMutex);
    gConcealedFavLocalIds.clear();
    gConcealedFavIdsGeneration = 0;
}

void FilterFavItemVector(WCRVec3 *vec) {
    if (!WCRPrivateFriendAreHidden() || !vec || !IsReadable(vec, sizeof(WCRVec3))) return;
    FavItemMoveAssignFn moveAssign = gFavItemMoveAssign.load(std::memory_order_acquire);
    FavItemDtorFn dtor = gFavItemDtor.load(std::memory_order_acquire);
    if (!moveAssign || !dtor) return;

    const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(vec->begin);
    const uintptr_t endAddr = reinterpret_cast<uintptr_t>(vec->end);
    const uintptr_t capAddr = reinterpret_cast<uintptr_t>(vec->cap);
    if (!vec->begin || endAddr < beginAddr || capAddr < endAddr) return;
    const size_t bytes = endAddr - beginAddr;
    if (bytes == 0 || (bytes % kFavItemStride) != 0) return;
    const size_t count = bytes / kFavItemStride;
    if (count > kMaxFavItemCount || !IsReadable(vec->begin, bytes)) return;

    auto *begin = static_cast<uint8_t *>(vec->begin);
    auto *end = static_cast<uint8_t *>(vec->end);
    uint8_t *w = begin;
    for (uint8_t *r = begin; r < end; r += kFavItemStride) {
        if (IsConcealedFavItemXml(r + kFavItemXmlOffset)) continue;
        if (w != r) {
            moveAssign(w, r); // CRITICAL: never self-move-assign.
        }
        w += kFavItemStride;
    }
    if (w != end) {
        for (uint8_t *p = end; p > w; ) {
            p -= kFavItemStride;
            dtor(p);
        }
        vec->end = w;
    }
}

WCRVec3 FavFtsSearchByKeywordHook(void *self, const void *keyword) {
    auto orig = gFavFtsSearchByKeywordHook.original<FavFtsSearchByKeywordFn>();
    if (!orig) return {nullptr, nullptr, nullptr};
    WCRVec3 ret = orig(self, keyword);
    FilterFavItemVector(&ret);
    return ret;
}

void FavFtsSearchFilteredHook(void *self,
                              const void *keyword,
                              const void *filter,
                              WCRVec3 *outVec) {
    auto orig = gFavFtsSearchFilteredHook.original<FavFtsSearchFilteredFn>();
    if (!orig) return;
    orig(self, keyword, filter, outVec);
    FilterFavItemVector(outVec);
}

void FavListOnBatchGetHook(void *ctx, const WCRVec3 *items) {
    if (WCRPrivateFriendAreHidden() && items && IsReadable(items, sizeof(WCRVec3))) {
        WCRVec3 vec = {};
        memcpy(&vec, items, sizeof(vec));
        const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(vec.begin);
        const uintptr_t endAddr = reinterpret_cast<uintptr_t>(vec.end);
        const uintptr_t capAddr = reinterpret_cast<uintptr_t>(vec.cap);
        if (vec.begin && endAddr > beginAddr && capAddr >= endAddr) {
            const size_t bytes = endAddr - beginAddr;
            if ((bytes % kFavItemStride) == 0) {
                const size_t count = bytes / kFavItemStride;
                if (count <= kMaxFavItemCount && IsReadable(vec.begin, bytes)) {
                    const auto *base = static_cast<const uint8_t *>(vec.begin);
                    for (size_t i = 0; i < count; ++i) {
                        const uint8_t *item = base + i * kFavItemStride;
                        uint64_t localId = 0;
                        memcpy(&localId, item + kFavItemLocalIdOffset, sizeof(localId));
                        RecordFavLocalIdConcealed(
                            localId, IsConcealedFavItemXml(item + kFavItemXmlOffset));
                    }
                }
            }
        }
    }
    if (auto orig = gFavListOnBatchGetHook.original<FavListOnBatchGetFn>()) {
        orig(ctx, items);
    }
}

bool FavListShouldIncludeHook(void *self, const void *tag, const void *favItemIndex) {
    if (WCRPrivateFriendAreHidden() && favItemIndex) {
        uint64_t localId = 0;
        if (SafeRead(favItemIndex, &localId) && localId != 0) {
            std::lock_guard<std::mutex> lock(gConcealedFavIdsMutex);
            const uint64_t gen = WCRPrivateFriendStateGeneration();
            if (gConcealedFavIdsGeneration != gen) {
                gConcealedFavLocalIds.clear();
                gConcealedFavIdsGeneration = gen;
            }
            if (gConcealedFavLocalIds.count(localId) != 0) {
                return false;
            }
        }
    }
    if (auto orig = gFavListShouldIncludeHook.original<FavListShouldIncludeFn>()) {
        return orig(self, tag, favItemIndex);
    }
    return false;
}

void FavDetailListSetItemsHook(void *model, const WCRVec3 *items) {
    auto orig = gFavDetailListSetItemsHook.original<FavDetailListSetItemsFn>();
    if (!orig) return;

    if (WCRPrivateFriendAreHidden() && items && IsReadable(items, sizeof(WCRVec3))) {
        WCRVec3 vec = {};
        memcpy(&vec, items, sizeof(vec));
        const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(vec.begin);
        const uintptr_t endAddr = reinterpret_cast<uintptr_t>(vec.end);
        const uintptr_t capAddr = reinterpret_cast<uintptr_t>(vec.cap);
        if (vec.begin && endAddr > beginAddr && capAddr >= endAddr) {
            const size_t bytes = endAddr - beginAddr;
            if ((bytes % sizeof(WCRQPointerRaw)) == 0) {
                const size_t count = bytes / sizeof(WCRQPointerRaw);
                if (count <= kMaxFavItemCount && IsReadable(vec.begin, bytes)) {
                    const auto *arr = reinterpret_cast<const WCRQPointerRaw *>(vec.begin);
                    std::vector<WCRQPointerRaw> filtered;
                    bool omittedAny = false;
                    for (size_t i = 0; i < count; ++i) {
                        const WCRQPointerRaw entry = arr[i];
                        bool concealed = false;
                        if (entry.d != nullptr && entry.value != nullptr) {
                            int32_t strongRef = 0;
                            if (SafeRead(static_cast<const uint8_t *>(entry.d) + 4, &strongRef) &&
                                strongRef > 0 &&
                                IsReadable(entry.value, kFavDetailItemMinReadSize)) {
                                const auto *item = static_cast<const uint8_t *>(entry.value);
                                concealed = IsConcealedFavItemXml(item + kFavDetailItemXmlOffset);
                                uint64_t localId = 0;
                                memcpy(&localId,
                                       item + kFavDetailItemLocalIdOffset,
                                       sizeof(localId));
                                RecordFavLocalIdConcealed(localId, concealed);
                            }
                        }
                        if (concealed) {
                            if (!omittedAny) {
                                omittedAny = true;
                                filtered.reserve(count - 1);
                                filtered.insert(filtered.end(), arr, arr + i);
                            }
                        } else if (omittedAny) {
                            filtered.push_back(entry);
                        }
                    }
                    if (omittedAny) {
                        WCRQPointerRaw *fBegin = filtered.empty() ? nullptr : filtered.data();
                        WCRQPointerRaw *fEnd = fBegin ? (fBegin + filtered.size()) : nullptr;
                        WCRQPointerRaw *fCap = fBegin ? (fBegin + filtered.capacity()) : nullptr;
                        WCRVec3 filteredVec = {fBegin, fEnd, fCap};
                        orig(model, &filteredVec);
                        return;
                    }
                }
            }
        }
    }
    orig(model, items);
}

// ============================================================================
// Tier 1 (Phase-3) — Feature 3: Moments Likes & Comments on Third-Party Posts
// ============================================================================

bool IsConcealedSnsComment(const void *commentPtr, bool checkRefUsername) {
    if (!commentPtr || !IsReadable(commentPtr, kSnsCommentMinReadSize)) return false;
    const auto *bytes = static_cast<const uint8_t *>(commentPtr);
    if (IsConcealedLibcppString(bytes + kSnsCommentUsernameOffset, true)) {
        return true;
    }
    if (checkRefUsername && IsConcealedLibcppString(bytes + kSnsCommentRefUsernameOffset, true)) {
        return true;
    }
    return false;
}

bool ValidateSharedPtrVec(const WCRVec3 &vec,
                          size_t maxCount,
                          const std::shared_ptr<void> **outBegin,
                          size_t *outCount) {
    *outBegin = nullptr;
    *outCount = 0;
    if (!vec.begin && !vec.end) return true;
    const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(vec.begin);
    const uintptr_t endAddr = reinterpret_cast<uintptr_t>(vec.end);
    const uintptr_t capAddr = reinterpret_cast<uintptr_t>(vec.cap);
    if (!vec.begin || endAddr < beginAddr || capAddr < endAddr) return false;
    const size_t bytes = endAddr - beginAddr;
    if ((bytes % sizeof(std::shared_ptr<void>)) != 0) return false;
    const size_t count = bytes / sizeof(std::shared_ptr<void>);
    if (count > maxCount) return false;
    if (bytes > 0 && !IsReadable(vec.begin, bytes)) return false;
    *outBegin = static_cast<const std::shared_ptr<void> *>(vec.begin);
    *outCount = count;
    return true;
}

std::shared_ptr<void> BuildFilteredSnsDataItemShim(const std::shared_ptr<void> &origSp) {
    const auto *orig = static_cast<const uint8_t *>(origSp.get());
    if (!orig || !IsReadable(orig, kSnsDataItemSize)) return {};

    WCRVec3 likeVec = {};
    WCRVec3 commentVec = {};
    memcpy(&likeVec, orig + kSnsDataItemLikeVecOffset, sizeof(likeVec));
    memcpy(&commentVec, orig + kSnsDataItemCommentVecOffset, sizeof(commentVec));

    const std::shared_ptr<void> *likeBegin = nullptr;
    size_t likeCount = 0;
    const std::shared_ptr<void> *commentBegin = nullptr;
    size_t commentCount = 0;
    if (!ValidateSharedPtrVec(likeVec, kMaxSnsLikeCommentCount, &likeBegin, &likeCount) ||
        !ValidateSharedPtrVec(commentVec, kMaxSnsLikeCommentCount, &commentBegin, &commentCount)) {
        return {};
    }

    size_t concealedLikes = 0;
    for (size_t i = 0; i < likeCount; ++i) {
        if (IsConcealedSnsComment(likeBegin[i].get(), false)) {
            ++concealedLikes;
        }
    }
    size_t concealedComments = 0;
    for (size_t i = 0; i < commentCount; ++i) {
        if (IsConcealedSnsComment(commentBegin[i].get(), true)) {
            ++concealedComments;
        }
    }
    if (concealedLikes == 0 && concealedComments == 0) {
        return {};
    }

    auto *shim = new WCRSnsDataItemShim();
    shim->origOwner = origSp;
    memcpy(shim->data, orig, kSnsDataItemSize);

    shim->filteredLikes.reserve(likeCount - concealedLikes);
    for (size_t i = 0; i < likeCount; ++i) {
        if (!IsConcealedSnsComment(likeBegin[i].get(), false)) {
            shim->filteredLikes.push_back(likeBegin[i]);
        }
    }
    shim->filteredComments.reserve(commentCount - concealedComments);
    for (size_t i = 0; i < commentCount; ++i) {
        if (!IsConcealedSnsComment(commentBegin[i].get(), true)) {
            shim->filteredComments.push_back(commentBegin[i]);
        }
    }

    const int32_t likeCountVal = static_cast<int32_t>(shim->filteredLikes.size());
    memcpy(shim->data + kSnsDataItemLikeCountOffset, &likeCountVal, sizeof(likeCountVal));
    WCRVec3 likesRaw = {
        shim->filteredLikes.empty() ? nullptr : shim->filteredLikes.data(),
        shim->filteredLikes.empty() ? nullptr : shim->filteredLikes.data() + shim->filteredLikes.size(),
        shim->filteredLikes.empty() ? nullptr : shim->filteredLikes.data() + shim->filteredLikes.capacity(),
    };
    memcpy(shim->data + kSnsDataItemLikeVecOffset, &likesRaw, sizeof(likesRaw));

    const int32_t commentCountVal = static_cast<int32_t>(shim->filteredComments.size());
    memcpy(shim->data + kSnsDataItemCommentCountOffset, &commentCountVal, sizeof(commentCountVal));
    WCRVec3 commentsRaw = {
        shim->filteredComments.empty() ? nullptr : shim->filteredComments.data(),
        shim->filteredComments.empty() ? nullptr : shim->filteredComments.data() + shim->filteredComments.size(),
        shim->filteredComments.empty() ? nullptr : shim->filteredComments.data() + shim->filteredComments.capacity(),
    };
    memcpy(shim->data + kSnsDataItemCommentVecOffset, &commentsRaw, sizeof(commentsRaw));

    return std::shared_ptr<void>(shim->data, [shim](void *) { delete shim; });
}

void *SnsLikeCommentVMCtorHook(void *self, const std::shared_ptr<void> *itemSp, int32_t scene) {
    auto orig = gSnsLikeCommentVMCtorHook.original<SnsLikeCommentVMCtorFn>();
    if (!orig) return self;
    if (WCRPrivateFriendAreHidden() && WCRPrivateFriendHideMomentsEnabled() &&
        itemSp && IsReadable(itemSp, sizeof(std::shared_ptr<void>)) && itemSp->get()) {
        std::shared_ptr<void> shimSp = BuildFilteredSnsDataItemShim(*itemSp);
        if (shimSp) {
            return orig(self, &shimSp, scene);
        }
    }
    return orig(self, itemSp, scene);
}

void SnsFeedBaseSetDataItemHook(void *self, const std::shared_ptr<void> *itemSp) {
    auto orig = gSnsFeedBaseSetDataItemHook.original<SnsFeedBaseSetDataItemFn>();
    if (!orig) return;
    if (WCRPrivateFriendAreHidden() && WCRPrivateFriendHideMomentsEnabled() &&
        self && itemSp && IsReadable(itemSp, sizeof(std::shared_ptr<void>)) && itemSp->get()) {
        void *vt = nullptr;
        void *targetVt = gSnsLikeCommentVMVtable.load(std::memory_order_acquire);
        if (targetVt && SafeRead(self, &vt) && vt == targetVt) {
            std::shared_ptr<void> shimSp = BuildFilteredSnsDataItemShim(*itemSp);
            if (shimSp) {
                orig(self, &shimSp);
                return;
            }
        }
    }
    orig(self, itemSp);
}

// ============================================================================
// Tier 1 (Phase-3) — Feature 4: Moments Interaction Inbox & Unread Summary
// ============================================================================

thread_local bool tInSnsUnreadSummary = false;
thread_local bool tSnsUnreadOmittedAny = false;
thread_local uint32_t tSnsUnreadNewestTime = 0;
thread_local uint64_t tSnsUnreadNewestFeedId = 0;

struct ScopedSnsUnreadSummaryContext {
    bool prevIn = false;
    bool prevOmittedAny = false;
    uint32_t prevTime = 0;
    uint64_t prevFeedId = 0;

    ScopedSnsUnreadSummaryContext()
        : prevIn(tInSnsUnreadSummary),
          prevOmittedAny(tSnsUnreadOmittedAny),
          prevTime(tSnsUnreadNewestTime),
          prevFeedId(tSnsUnreadNewestFeedId) {
        tInSnsUnreadSummary = true;
        tSnsUnreadOmittedAny = false;
        tSnsUnreadNewestTime = 0;
        tSnsUnreadNewestFeedId = 0;
    }
    ~ScopedSnsUnreadSummaryContext() {
        tInSnsUnreadSummary = prevIn;
        tSnsUnreadOmittedAny = prevOmittedAny;
        tSnsUnreadNewestTime = prevTime;
        tSnsUnreadNewestFeedId = prevFeedId;
    }
    ScopedSnsUnreadSummaryContext(const ScopedSnsUnreadSummaryContext &) = delete;
    ScopedSnsUnreadSummaryContext &operator=(const ScopedSnsUnreadSummaryContext &) = delete;
};

WCRVec3 SnsLoadMessagesFromDBHook(void *db,
                                  uint32_t cursorTime,
                                  uint32_t cursorLocalId,
                                  uint32_t flag,
                                  uint32_t limit,
                                  uint8_t isUnreadOnly) {
    auto orig = gSnsLoadMessagesFromDBHook.original<SnsLoadMessagesFromDBFn>();
    if (!orig) return {nullptr, nullptr, nullptr};

    WCRVec3 ret = orig(db, cursorTime, cursorLocalId, flag, limit, isUnreadOnly);
    if (!WCRPrivateFriendAreHidden() || !WCRPrivateFriendHideMomentsEnabled()) {
        return ret;
    }

    const uintptr_t beginAddr = reinterpret_cast<uintptr_t>(ret.begin);
    const uintptr_t endAddr = reinterpret_cast<uintptr_t>(ret.end);
    const uintptr_t capAddr = reinterpret_cast<uintptr_t>(ret.cap);
    if (!ret.begin || endAddr < beginAddr || capAddr < endAddr) return ret;
    const size_t bytes = endAddr - beginAddr;
    if (bytes == 0 || (bytes % sizeof(std::shared_ptr<void>)) != 0) return ret;
    const size_t count = bytes / sizeof(std::shared_ptr<void>);
    if (count > kMaxSnsMessageCount || !IsReadable(ret.begin, bytes)) return ret;

    auto *arr = static_cast<std::shared_ptr<void> *>(ret.begin);
    auto *arrEnd = arr + count;
    auto *out = arr;
    for (auto *it = arr; it != arrEnd; ++it) {
        const auto *msg = static_cast<const uint8_t *>(it->get());
        const bool conceal =
            msg != nullptr && IsReadable(msg, kSnsMessageMinReadSize) &&
            (IsConcealedLibcppString(msg + kSnsMessageFromUsernameOffset, true) ||
             IsConcealedLibcppString(msg + kSnsMessageToUsernameOffset, true));
        if (conceal) continue;
        if (out != it) {
            *out = std::move(*it);
        }
        ++out;
    }
    const bool omittedAny = (out != arrEnd);
    if (omittedAny) {
        for (auto *p = arrEnd; p > out; ) {
            --p;
            p->reset();
        }
        ret.end = out;
    }

    if (tInSnsUnreadSummary && isUnreadOnly != 0) {
        if (omittedAny) {
            tSnsUnreadOmittedAny = true;
        }
        for (auto *it = arr; it != out; ++it) {
            const auto *msg = static_cast<const uint8_t *>(it->get());
            if (!msg || !IsReadable(msg, kSnsMessageFeedIdOffset + sizeof(uint64_t))) continue;
            uint32_t createTime = 0;
            uint64_t feedId = 0;
            memcpy(&createTime, msg + kSnsMessageCreateTimeOffset, sizeof(createTime));
            memcpy(&feedId, msg + kSnsMessageFeedIdOffset, sizeof(feedId));
            if (createTime > tSnsUnreadNewestTime ||
                (createTime == tSnsUnreadNewestTime && tSnsUnreadNewestFeedId == 0 && feedId != 0)) {
                tSnsUnreadNewestTime = createTime;
                tSnsUnreadNewestFeedId = feedId;
            }
        }
    }
    return ret;
}

bool SnsBuildUnreadMsgSummaryHook(void *task) {
    auto orig = gSnsBuildUnreadMsgSummaryHook.original<SnsBuildUnreadMsgSummaryFn>();
    if (!orig) return false;

    ScopedSnsUnreadSummaryContext scope;
    const bool ok = orig(task);
    if (tSnsUnreadOmittedAny && WCRPrivateFriendAreHidden() &&
        WCRPrivateFriendHideMomentsEnabled() && task) {
        uint8_t *summary = nullptr;
        if (SafeRead(static_cast<const uint8_t *>(task) + kSnsUnreadTaskSummaryPtrOffset,
                     &summary) &&
            summary && IsReadable(summary, kSnsUnreadSummaryMinReadSize)) {
            uint32_t total = 0;
            memcpy(&total, summary + kSnsUnreadSummaryTotalOffset, sizeof(total));
            if (total == 0) {
                const uint32_t zero32 = 0;
                const uint64_t zero64 = 0;
                memcpy(summary + kSnsUnreadSummaryNewestTimeOffset, &zero32, sizeof(zero32));
                memcpy(summary + kSnsUnreadSummaryNewestFeedIdOffset, &zero64, sizeof(zero64));
            } else if (tSnsUnreadNewestTime != 0 || tSnsUnreadNewestFeedId != 0) {
                memcpy(summary + kSnsUnreadSummaryNewestTimeOffset,
                       &tSnsUnreadNewestTime, sizeof(tSnsUnreadNewestTime));
                memcpy(summary + kSnsUnreadSummaryNewestFeedIdOffset,
                       &tSnsUnreadNewestFeedId, sizeof(tSnsUnreadNewestFeedId));
            }
        }
    }
    return ok;
}

// ============================================================================
// Tier 1 — Profile Card Non-Friend Disguise When Locked
// ============================================================================

// Temporarily masks in-memory ProfileData fields on ProfileViewModelBase::NotifyDataUpdated
// so concealed friends clicked in a group chat render as non-friends ("添加到通讯录", no remark,
// star, moments, friend details, or friend "..." menu) while locked, and restores the exact raw
// bytes on return without mutating ContactService or the persistent database.
struct ScopedProfileNonFriendDisguise {
    uint8_t *data = nullptr;
    uint32_t savedType = 0;
    uint8_t savedDisplayName[24] = {};
    uint8_t savedRemark[24] = {};
    bool swappedDisplayName = false;
    bool clearedRemark = false;
    bool active = false;

    explicit ScopedProfileNonFriendDisguise(void *vm) {
        if (!vm || !WCRPrivateFriendAreHidden()) return;
        uint8_t *profileData = nullptr;
        const size_t dataPtrOff = gProfileVMDataPtrOffset.load(std::memory_order_acquire);
        if (!SafeRead(static_cast<const uint8_t *>(vm) + dataPtrOff, &profileData) ||
            !profileData ||
            !RangeHasProtection(profileData, kProfileDataMinReadSize,
                                VM_PROT_READ | VM_PROT_WRITE)) {
            return;
        }
        const bool concealed =
            IsConcealedLibcppString(profileData + kProfileDataTargetUsernameOffset, true) ||
            IsConcealedLibcppString(profileData + kProfileDataContactUsernameOffset, true);
        if (!concealed) return;

        data = profileData;
        memcpy(&savedType, data + kProfileDataContactTypeOffset, sizeof(savedType));
        const uint32_t maskedType = savedType & ~kProfileNonFriendClearMask;
        memcpy(data + kProfileDataContactTypeOffset, &maskedType, sizeof(maskedType));

        const WCRLibcppStringView remarkView =
            WCRInspectLibcppString(data + kProfileDataRemarkOffset);
        if (remarkView.valid && remarkView.length > 0) {
            memcpy(savedRemark, data + kProfileDataRemarkOffset, sizeof(savedRemark));
            memset(data + kProfileDataRemarkOffset, 0, sizeof(savedRemark));
            clearedRemark = true;

            const WCRLibcppStringView nickView =
                WCRInspectLibcppString(data + kProfileDataNickNameOffset);
            if (nickView.valid && nickView.length > 0) {
                memcpy(savedDisplayName, data + kProfileDataDisplayNameOffset,
                       sizeof(savedDisplayName));
                memcpy(data + kProfileDataDisplayNameOffset,
                       data + kProfileDataNickNameOffset, sizeof(savedDisplayName));
                swappedDisplayName = true;
            }
        }
        active = true;
    }

    ~ScopedProfileNonFriendDisguise() {
        if (!active || !data) return;
        if (swappedDisplayName) {
            memcpy(data + kProfileDataDisplayNameOffset, savedDisplayName,
                   sizeof(savedDisplayName));
        }
        if (clearedRemark) {
            memcpy(data + kProfileDataRemarkOffset, savedRemark, sizeof(savedRemark));
        }
        memcpy(data + kProfileDataContactTypeOffset, &savedType, sizeof(savedType));
    }

    ScopedProfileNonFriendDisguise(const ScopedProfileNonFriendDisguise &) = delete;
    ScopedProfileNonFriendDisguise &operator=(const ScopedProfileNonFriendDisguise &) = delete;
};

void ProfileNotifyDataUpdatedHook(void *vm) {
    auto orig = gProfileNotifyDataUpdatedHook.original<ProfileNotifyDataUpdatedFn>();
    if (!orig) return;
    ScopedProfileNonFriendDisguise disguise(vm);
    orig(vm);
}

// ============================================================================
// Tier 1 — Zero-Offset ObjC Notification, Sound, Click & Dock Bounce Swizzles
// ============================================================================

NSString *ExtractChatNameFromNotification(id notification) {
    if (!notification) return nil;
    SEL reqSel = NSSelectorFromString(@"request");
    SEL contentSel = NSSelectorFromString(@"content");
    SEL userInfoSel = NSSelectorFromString(@"userInfo");
    if (![notification respondsToSelector:reqSel]) return nil;
    id request = ((id (*)(id, SEL))objc_msgSend)(notification, reqSel);
    if (!request || ![request respondsToSelector:contentSel]) return nil;
    id content = ((id (*)(id, SEL))objc_msgSend)(request, contentSel);
    if (!content || ![content respondsToSelector:userInfoSel]) return nil;
    id info = ((id (*)(id, SEL))objc_msgSend)(content, userInfoSel);
    if (![info isKindOfClass:[NSDictionary class]]) return nil;
    id chatName = ((NSDictionary *)info)[@"chatname"];
    return [chatName isKindOfClass:[NSString class]] ? (NSString *)chatName : nil;
}

void PFPostNotification(id self,
                        SEL _cmd,
                        NSString *title,
                        NSString *content,
                        NSString *chatName,
                        id uniqueId,
                        BOOL allowReply) {
    PostNotifImp orig = gOrigPostNotif.load(std::memory_order_acquire);
    if ([chatName isKindOfClass:[NSString class]] &&
        WCRPrivateFriendShouldConcealUsername(chatName)) {
        if (WCRPrivateFriendNotifyModeCurrent() == WCRPrivateFriendNotifyModeDisguise) {
            if (orig) {
                orig(self, _cmd,
                     WCRPrivateFriendDisguiseTitle(),
                     WCRPrivateFriendDisguiseBody(),
                     chatName,
                     uniqueId,
                     NO);
            }
        } else {
            gLastSuppressedNotifTicks.store(mach_continuous_time(), std::memory_order_relaxed);
        }
        return;
    }
    if (orig) orig(self, _cmd, title, content, chatName, uniqueId, allowReply);
}

void PFWillPresentNotification(id self,
                               SEL _cmd,
                               id center,
                               id notification,
                               void (^completionHandler)(NSUInteger options)) {
    WillPresentNotifImp orig = gOrigWillPresent.load(std::memory_order_acquire);
    NSString *chatName = ExtractChatNameFromNotification(notification);
    if (chatName && WCRPrivateFriendShouldConcealUsername(chatName) &&
        WCRPrivateFriendNotifyModeCurrent() == WCRPrivateFriendNotifyModeSuppress) {
        if (completionHandler) completionHandler(0);
        return;
    }
    if (orig) orig(self, _cmd, center, notification, completionHandler);
}

void PFDidReceiveNotificationResponse(id self,
                                      SEL _cmd,
                                      id center,
                                      id response,
                                      void (^completionHandler)(void)) {
    DidReceiveNotifRespImp orig = gOrigDidReceiveResp.load(std::memory_order_acquire);
    id notification = nil;
    SEL notifSel = NSSelectorFromString(@"notification");
    if (response && [response respondsToSelector:notifSel]) {
        notification = ((id (*)(id, SEL))objc_msgSend)(response, notifSel);
    }
    NSString *chatName = ExtractChatNameFromNotification(notification);
    if (chatName && WCRPrivateFriendShouldConcealUsername(chatName)) {
        if (completionHandler) completionHandler();
        return;
    }
    if (orig) orig(self, _cmd, center, response, completionHandler);
}

NSInteger PFRequestUserAttention(id self, SEL _cmd, NSRequestUserAttentionType requestType) {
    if (WCRPrivateFriendAreHidden()) {
        const uint64_t lastTicks = gLastSuppressedNotifTicks.load(std::memory_order_relaxed);
        if (ElapsedNsSince(lastTicks) <= kDockBounceSuppressWindowNs) {
            return 0;
        }
    }
    RequestUserAttentionImp orig = gOrigRequestAttention.load(std::memory_order_acquire);
    return orig ? orig(self, _cmd, requestType) : 0;
}

template <typename ImpFn>
bool SwizzleInstanceMethod(Class cls,
                           SEL sel,
                           IMP newImp,
                           std::atomic<ImpFn> *origOut) {
    if (!cls || !sel || !newImp || !origOut) return false;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return false;
    IMP current = method_getImplementation(m);
    if (current == newImp) return true;
    // Publish the original IMP before exposing newImp to concurrent callers.
    origOut->store(reinterpret_cast<ImpFn>(current), std::memory_order_release);
    const char *types = method_getTypeEncoding(m);
    if (class_addMethod(cls, sel, newImp, types)) {
        return true;
    }
    IMP prev = method_setImplementation(m, newImp);
    if (!prev) return false;
    if (prev != current) {
        origOut->store(reinterpret_cast<ImpFn>(prev), std::memory_order_release);
    }
    return true;
}

void InstallObjCNotificationHooksLocked(void) {
    static dispatch_once_t appOnce;
    dispatch_once(&appOnce, ^{
        Class appCls = [NSApplication class];
        const bool ok = SwizzleInstanceMethod(appCls,
                                              @selector(requestUserAttention:),
                                              reinterpret_cast<IMP>(PFRequestUserAttention),
                                              &gOrigRequestAttention);
        gDetail.appAttention = ok;
    });

    if (gNotifServiceSwizzled.load(std::memory_order_acquire)) return;
    Class notifCls = NSClassFromString(@"MMNotificationService");
    if (!notifCls) return;

    const bool postOk = SwizzleInstanceMethod(
        notifCls,
        NSSelectorFromString(@"postNotification:content:chatName:uniqueId:AllowReply:"),
        reinterpret_cast<IMP>(PFPostNotification),
        &gOrigPostNotif);
    const bool presentOk = SwizzleInstanceMethod(
        notifCls,
        NSSelectorFromString(@"userNotificationCenter:willPresentNotification:withCompletionHandler:"),
        reinterpret_cast<IMP>(PFWillPresentNotification),
        &gOrigWillPresent);
    const bool respOk = SwizzleInstanceMethod(
        notifCls,
        NSSelectorFromString(@"userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"),
        reinterpret_cast<IMP>(PFDidReceiveNotificationResponse),
        &gOrigDidReceiveResp);

    if (postOk || presentOk || respOk) {
        gDetail.notifService = true;
        gNotifServiceSwizzled.store(true, std::memory_order_release);
        uint32_t caps = gActiveCapabilities.load(std::memory_order_relaxed);
        caps |= WCRPrivateFriendCapabilityNotificationFilter;
        gActiveCapabilities.store(caps, std::memory_order_release);
    }
}

void RefreshAllUIOnMainThread(BOOL evictActiveChats) {
    ClearConcealedFavLocalIds();
    const BOOL hidden = WCRPrivateFriendAreHidden();
    void *vm = ResolveLiveMasterVMOnMainThread();

    // 1. Evict active main chat pane, close matching pop-outs, dismiss popups, purge notifications.
    if (evictActiveChats && hidden) {
        if (vm) {
            if (auto selectByIdx = gSessionSelectByIndex.load(std::memory_order_acquire)) {
                uint8_t *store = nullptr;
                void *curCell = nullptr;
                if (IsReadable(static_cast<uint8_t *>(vm) + kMasterVMStoreOffset, sizeof(void *)) &&
                    SafeRead(static_cast<uint8_t *>(vm) + kMasterVMStoreOffset, &store) &&
                    store &&
                    SafeRead(store + kMasterStoreCurrentCellOffset, &curCell) &&
                    curCell &&
                    IsReadable(curCell, kSessionCellMinReadSize) &&
                    IsConcealedLibcppString(
                        static_cast<const uint8_t *>(curCell) + kSessionCellUsernameOffset, true)) {
                    SharedPtrPair emptySp = {nullptr, nullptr};
                    selectByIdx(vm, -1, &emptySp, 0);
                }
            }
        }
        CloseConcealedSingleWindows();
        DismissSearchPopups();
        PurgeDeliveredNotifications();
    }

    // 2. Refresh session list + unread badges (Chat tab, Dock, menu bar StatusBarController)
    //    and force-notify concealed unread dot state.
    if (vm && IsReadable(vm, kMasterVMStoreOffset + sizeof(void *))) {
        auto reload = gSessionReload.load(std::memory_order_acquire);
        if (reload &&
            SafeReadReadablePtr(vm, kMasterVMReloadFieldAOffset) &&
            SafeReadReadablePtr(vm, kMasterVMReloadFieldBOffset) &&
            SafeReadReadablePtr(vm, kMasterVMStoreOffset)) {
            reload(vm);
        }
        auto updateUnread = gSessionUpdateUnread.load(std::memory_order_acquire);
        if (updateUnread &&
            SafeReadReadablePtr(vm, kMasterVMUpdateUnreadFieldOffset) &&
            SafeReadReadablePtr(vm, kMasterVMStoreOffset)) {
            updateUnread(vm);
        }
        if (!hidden) {
            PublishConcealedUnreadCount(0, true);
        } else {
            PublishConcealedUnreadCount(ScanConcealedUnreadFromMasterVM(vm), true);
        }
    } else {
        PublishConcealedUnreadCount(0, true);
    }

    // 3. Refresh Contacts tab live (acquiring an owning shared_ptr when the on-demand
    //    resolver is available so ContactsUIManager remains alive throughout refresh).
    bool contactsResolverAvailable = false;
    std::shared_ptr<void> mgrOwner =
        AcquireLiveContactsUIMgrOnMainThread(&contactsResolverAvailable);
    void *mgr = mgrOwner.get();
    if (!mgr && !contactsResolverAvailable &&
        gContactsUIMgrDtorHook.installed.load(std::memory_order_acquire)) {
        mgr = gLiveContactsUIMgr.load(std::memory_order_acquire);
    }
    if (mgr && IsReadable(mgr, kContactsUIMgrDataModelOffset + sizeof(SharedPtrPair))) {
        void *rawDM = nullptr;
        // Skip completely when dataModel_ is still null (Contacts tab never opened yet):
        // calling origUpsert crashes at +0x20 and calling getDM forces a main-thread DB load.
        if (SafeRead(static_cast<const uint8_t *>(mgr) + kContactsUIMgrDataModelOffset, &rawDM) &&
            rawDM != nullptr) {
            auto getDM = gContactUIMgrGetDataModel.load(std::memory_order_acquire);
            std::shared_ptr<void> dm = getDM ? getDM(mgr) : std::shared_ptr<void>{};
            if (hidden) {
                auto getSections = gContactDataModelGetSections.load(std::memory_order_acquire);
                auto removeFn = gContactSectionRemove.load(std::memory_order_acquire);
                if (dm && getSections && removeFn) {
                    std::vector<std::shared_ptr<void>> sections = getSections(dm.get());
                    for (const std::shared_ptr<void> &sec : sections) {
                        if (!sec) continue;
                        RemoveConcealedContactsFromSection(sec.get(), removeFn);
                    }
                }
                if (dm && gContactUIMgrUpsertHook.installed.load(std::memory_order_acquire)) {
                    std::vector<std::string> toRestore =
                        TakeRestorableSuppressedContactUsernames();
                    if (!toRestore.empty()) {
                        if (auto origUpsert =
                                gContactUIMgrUpsertHook.original<ContactUIMgrUpsertFn>()) {
                            for (const std::string &u : toRestore) {
                                if (!u.empty() &&
                                    !WCRPrivateFriendShouldConcealUTF8(u.data(), u.size())) {
                                    origUpsert(mgr, &u);
                                }
                            }
                        }
                    }
                }
            } else {
                std::vector<std::string> toRestore = TakeSuppressedContactUsernames();
                if (!toRestore.empty() && dm &&
                    gContactUIMgrUpsertHook.installed.load(std::memory_order_acquire)) {
                    if (auto origUpsert =
                            gContactUIMgrUpsertHook.original<ContactUIMgrUpsertFn>()) {
                        for (const std::string &u : toRestore) {
                            if (!u.empty() &&
                                !WCRPrivateFriendShouldConcealUTF8(u.data(), u.size())) {
                                origUpsert(mgr, &u);
                            }
                        }
                    }
                }
            }
        }
    }
}

void TryInstallOptionalHook(InlineHookSlot *slot,
                            uintptr_t slide,
                            uint64_t rva,
                            const uint8_t *prologue,
                            uint8_t hookLen,
                            void *hookFn,
                            bool *outInstalled,
                            const char *label) {
    if (rva == 0) {
        if (outInstalled) *outInstalled = false;
        return;
    }
    NSError *err = nil;
    if (InstallInlineHook(slot, slide, rva, prologue, hookLen, hookFn, &err)) {
        if (outInstalled) *outInstalled = true;
    } else {
        if (outInstalled) *outInstalled = false;
        os_log_error(PFLog(), "optional hook %{public}s skipped: %{public}@",
                     label, err.localizedDescription);
    }
}

BOOL UninstallCppHooksLocked(NSError **error) {
    WCRIDSearchSetPostFilter(nullptr);
    WCRIDSearchSetConcealPredicate(nullptr);

    BOOL allOk = YES;
    NSError *firstError = nil;
    auto uninstallOne = [&](InlineHookSlot *slot) {
        NSError *err = nil;
        if (!UninstallInlineHook(slot, &err)) {
            allOk = NO;
            if (!firstError) firstError = err;
        }
    };

    uninstallOne(&gSessionInitHook);
    uninstallOne(&gSessionDtorHook);
    uninstallOne(&gSessionRebuildHook);
    uninstallOne(&gChatSearchInputHook);
    uninstallOne(&gContactSearchInputHook);
    uninstallOne(&gPopoverSearchChangedHook);
    uninstallOne(&gChatroomMemberFtsHook);
    uninstallOne(&gMsgFtsShardSearchHook);
    uninstallOne(&gContactSectionReplaceHook);
    uninstallOne(&gContactUIMgrUpsertHook);
    uninstallOne(&gContactUIMgrInsertSecHook);
    uninstallOne(&gContactsUIMgrDtorHook);
    uninstallOne(&gSessionSetSelectedHook);
    uninstallOne(&gSessionSelectByUsernameHook);
    uninstallOne(&gOpenSingleWindowHook);
    uninstallOne(&gFwdRecentIsExcludedHook);
    uninstallOne(&gVoipOnRecvInviteHook);
    uninstallOne(&gSnsBuildFeedVMsHook);
    uninstallOne(&gSnsAddSingleItemHook);
    uninstallOne(&gRecentSearchLoadedHook);
    uninstallOne(&gPickerDmLoadedThunkHook);
    uninstallOne(&gPickerDmUpdatedThunkHook);
    uninstallOne(&gPickerDualDmChangedHook);
    uninstallOne(&gFwdRecentGetPrimaryHook);
    uninstallOne(&gFwdRecentGetSecondaryHook);
    uninstallOne(&gChatSendHandlerHook);
    uninstallOne(&gSessionContextMenuHook);
    uninstallOne(&gXMenuPopupHook);
    uninstallOne(&gMsgResourceSearchGlobalHook);
    uninstallOne(&gMsgResourceSearchPerChatHook);
    uninstallOne(&gFavFtsSearchByKeywordHook);
    uninstallOne(&gFavFtsSearchFilteredHook);
    uninstallOne(&gFavListShouldIncludeHook);
    uninstallOne(&gFavListOnBatchGetHook);
    uninstallOne(&gFavDetailListSetItemsHook);
    uninstallOne(&gSnsLikeCommentVMCtorHook);
    uninstallOne(&gSnsFeedBaseSetDataItemHook);
    uninstallOne(&gSnsLoadMessagesFromDBHook);
    uninstallOne(&gSnsBuildUnreadMsgSummaryHook);
    uninstallOne(&gProfileNotifyDataUpdatedHook);

    // Clear helper function pointers and live object pointers because hooks are removed.
    gSessionReload.store(nullptr, std::memory_order_release);
    gSessionUpdateUnread.store(nullptr, std::memory_order_release);
    gChatSearchFinish.store(nullptr, std::memory_order_release);
    gXSearchFieldClear.store(nullptr, std::memory_order_release);
    gPopoverDismiss.store(nullptr, std::memory_order_release);
    gPopoverFinishSignal.store(nullptr, std::memory_order_release);
    gContactFtsItemDtor.store(nullptr, std::memory_order_release);
    gChatroomMemberFtsItemDtor.store(nullptr, std::memory_order_release);
    gMsgFtsName2IdResolve.store(nullptr, std::memory_order_release);
    gContactSectionRemove.store(nullptr, std::memory_order_release);
    gContactUIMgrGetDataModel.store(nullptr, std::memory_order_release);
    gContactDataModelGetSections.store(nullptr, std::memory_order_release);
    gSessionSelectByIndex.store(nullptr, std::memory_order_release);
    gAppGlobalPtrSlot.store(nullptr, std::memory_order_release);
    gAppContextGet.store(nullptr, std::memory_order_release);
    gSingleWindowSvcGet.store(nullptr, std::memory_order_release);
    gWidgetCloseHelper.store(nullptr, std::memory_order_release);
    gQMetaObjectCast.store(nullptr, std::memory_order_release);
    gMainWindowMetaObj.store(nullptr, std::memory_order_release);
    gChatMasterViewMetaObj.store(nullptr, std::memory_order_release);
    gServiceLocatorInstance.store(nullptr, std::memory_order_release);
    gServiceContextGetService.store(nullptr, std::memory_order_release);
    gContactsUIMgrKeyVtable.store(nullptr, std::memory_order_release);
    gXMenuAddItem.store(nullptr, std::memory_order_release);
    gXMenuNormalStylePtr.store(nullptr, std::memory_order_release);
    gSessionCellGetUsername.store(nullptr, std::memory_order_release);
    gQStringFromUtf8.store(nullptr, std::memory_order_release);
    gQArrayDataDeallocate.store(nullptr, std::memory_order_release);
    gQObjectConnectImpl.store(nullptr, std::memory_order_release);
    gQConnectionDtor.store(nullptr, std::memory_order_release);
    gQActionTriggered.store(0, std::memory_order_release);
    gQActionStaticMetaObject.store(nullptr, std::memory_order_release);
    gFavItemMoveAssign.store(nullptr, std::memory_order_release);
    gFavItemDtor.store(nullptr, std::memory_order_release);
    gSnsLikeCommentVMVtable.store(nullptr, std::memory_order_release);
    ClearConcealedFavLocalIds();
    ClearSuppressedContactUsernames();

    gContactSearchFieldOffset.store(kContactSearchFieldOffset, std::memory_order_release);
    gContactSearchPopoverWeakDataOffset.store(kContactSearchPopoverWeakDataOffset, std::memory_order_release);
    gContactSearchPopoverOffset.store(kContactSearchPopoverOffset, std::memory_order_release);
    gMainWindowGetChatMasterViewVtableOffset.store(kMainWindowGetChatMasterViewVtableOffset, std::memory_order_release);
    gChatMasterViewModelOffset.store(kChatMasterViewModelOffset, std::memory_order_release);
    gChatInputViewGuardOffset.store(kChatInputViewGuardOffset, std::memory_order_release);
    gChatInputViewEditOffset.store(kChatInputViewEditOffset, std::memory_order_release);
    gChatInputEditClearVtableOffset.store(kChatInputEditClearVtableOffset, std::memory_order_release);
    gProfileVMDataPtrOffset.store(kProfileVMDataPtrOffset, std::memory_order_release);

    gLiveMasterVM.store(nullptr, std::memory_order_release);
    gLiveContactsUIMgr.store(nullptr, std::memory_order_release);
    gCppHooksInstalled.store(false, std::memory_order_release);
    PublishConcealedUnreadCount(0);

    const uint32_t remainingCaps = gNotifServiceSwizzled.load(std::memory_order_acquire)
                                       ? WCRPrivateFriendCapabilityNotificationFilter
                                       : WCRPrivateFriendCapabilityNone;
    gActiveCapabilities.store(remainingCaps, std::memory_order_release);

    const bool keepNotif = gDetail.notifService;
    const bool keepAttn = gDetail.appAttention;
    gDetail = {};
    gDetail.notifService = keepNotif;
    gDetail.appAttention = keepAttn;

    if (!allOk && error) *error = firstError;
    return allOk;
}

}  // namespace

BOOL WCRPrivateFriendSupportsProfile(const WCRPatchProfile *profile) {
    if (!profile || !profile->privateFriendProfile) return NO;
    const WCRPrivateFriendProfile *p = profile->privateFriendProfile;
    return p->sessionRebuildAddress != 0 &&
           p->popoverSearchChangedAddress != 0 &&
           p->chatSearchInputAddress != 0;
}

BOOL WCRPrivateFriendHooksInstall(const WCRPatchProfile *profile, NSError **error) {
    std::lock_guard<std::mutex> lock(gLifecycleMutex);

    // Always try installing zero-offset ObjC notification & attention swizzles first.
    InstallObjCNotificationHooksLocked();

    const BOOL supported = WCRPrivateFriendSupportsProfile(profile);
    gProfileSupportsCpp.store(supported, std::memory_order_release);
    if (!supported) {
        if (gNotifServiceSwizzled.load(std::memory_order_acquire)) {
            return YES;
        }
        if (error) *error = PFError(@"当前微信版本暂不支持私密好友 C++ Hook");
        return NO;
    }

    if (gCppHooksInstalled.load(std::memory_order_acquire)) {
        return YES;
    }

    uintptr_t slide = 0;
    if (!FindWeChatSlide(&slide)) {
        if (error) *error = PFError(@"wechat.dylib 尚未加载");
        return NO;
    }

    const WCRPrivateFriendProfile *p = profile->privateFriendProfile;
    gContactSearchFieldOffset.store(
        p->contactSearchFieldOffset ? p->contactSearchFieldOffset : kContactSearchFieldOffset,
        std::memory_order_release);
    gContactSearchPopoverWeakDataOffset.store(
        p->contactSearchPopoverWeakDataOffset
            ? p->contactSearchPopoverWeakDataOffset
            : kContactSearchPopoverWeakDataOffset,
        std::memory_order_release);
    gContactSearchPopoverOffset.store(
        p->contactSearchPopoverOffset ? p->contactSearchPopoverOffset : kContactSearchPopoverOffset,
        std::memory_order_release);
    gMainWindowGetChatMasterViewVtableOffset.store(
        p->mainWindowGetChatMasterViewVtableOffset
            ? p->mainWindowGetChatMasterViewVtableOffset
            : kMainWindowGetChatMasterViewVtableOffset,
        std::memory_order_release);
    gChatMasterViewModelOffset.store(
        p->chatMasterViewModelOffset ? p->chatMasterViewModelOffset : kChatMasterViewModelOffset,
        std::memory_order_release);
    gChatInputViewGuardOffset.store(
        p->chatInputViewGuardOffset ? p->chatInputViewGuardOffset : kChatInputViewGuardOffset,
        std::memory_order_release);
    gChatInputViewEditOffset.store(
        p->chatInputViewEditOffset ? p->chatInputViewEditOffset : kChatInputViewEditOffset,
        std::memory_order_release);
    gChatInputEditClearVtableOffset.store(
        p->chatInputEditClearVtableOffset
            ? p->chatInputEditClearVtableOffset
            : kChatInputEditClearVtableOffset,
        std::memory_order_release);
    gProfileVMDataPtrOffset.store(
        p->profileVMDataPtrOffset ? p->profileVMDataPtrOffset : kProfileVMDataPtrOffset,
        std::memory_order_release);
    uint32_t caps = gNotifServiceSwizzled.load(std::memory_order_acquire)
                        ? WCRPrivateFriendCapabilityNotificationFilter
                        : WCRPrivateFriendCapabilityNone;

    // Reset C++ detail flags while preserving ObjC flags.
    const bool keepNotif = gDetail.notifService;
    const bool keepAttn = gDetail.appAttention;
    gDetail = {};
    gDetail.notifService = keepNotif;
    gDetail.appAttention = keepAttn;

    // ---- Tier 0: Session list & unread badges ----
    TryInstallOptionalHook(&gSessionInitHook, slide,
                           p->sessionInitAddress, p->sessionInitPrologue, p->sessionInitHookLen,
                           reinterpret_cast<void *>(SessionInitHook),
                           &gDetail.sessionInit, "sessionInit");
    TryInstallOptionalHook(&gSessionDtorHook, slide,
                           p->sessionDtorAddress, p->sessionDtorPrologue, p->sessionDtorHookLen,
                           reinterpret_cast<void *>(SessionDtorHook),
                           &gDetail.sessionDtor, "sessionDtor");

    NSError *tier0Err = nil;
    if (InstallInlineHook(&gSessionRebuildHook, slide,
                          p->sessionRebuildAddress, p->sessionRebuildPrologue, p->sessionRebuildHookLen,
                          reinterpret_cast<void *>(SessionRebuildHook), &tier0Err)) {
        gDetail.sessionRebuild = true;
        caps |= WCRPrivateFriendCapabilitySessionList;
    } else {
        os_log_error(PFLog(), "Tier-0 sessionRebuild failed: %{public}@",
                     tier0Err.localizedDescription);
    }

    auto reloadFn = VerifyHelper<SessionReloadFn>(
        slide, p->sessionReloadAddress, p->sessionReloadPrologue, kPrologueLen);
    auto updateUnreadFn = VerifyHelper<SessionUpdateUnreadFn>(
        slide, p->sessionUpdateUnreadAddress, p->sessionUpdateUnreadPrologue, kPrologueLen);
    gSessionReload.store(reloadFn, std::memory_order_release);
    gSessionUpdateUnread.store(updateUnreadFn, std::memory_order_release);
    gDetail.sessionRefreshHelpers = (reloadFn != nullptr && updateUnreadFn != nullptr);

    // ---- Tier 0: Search box password unlock & clear ----
    NSError *chatErr = nil;
    if (InstallInlineHook(&gChatSearchInputHook, slide,
                          p->chatSearchInputAddress, p->chatSearchInputPrologue, p->chatSearchInputHookLen,
                          reinterpret_cast<void *>(ChatSearchInputHook), &chatErr)) {
        gDetail.chatSearchInput = true;
    } else {
        os_log_error(PFLog(), "Tier-0 chatSearchInput failed: %{public}@",
                     chatErr.localizedDescription);
    }
    auto chatFinishFn = VerifyHelper<ChatSearchFinishFn>(
        slide, p->chatSearchFinishAddress, p->chatSearchFinishPrologue, kPrologueLen);
    gChatSearchFinish.store(chatFinishFn, std::memory_order_release);
    gDetail.chatSearchFinish = (chatFinishFn != nullptr);

    TryInstallOptionalHook(&gContactSearchInputHook, slide,
                           p->contactSearchInputAddress, p->contactSearchInputPrologue,
                           p->contactSearchInputHookLen,
                           reinterpret_cast<void *>(ContactSearchInputHook),
                           &gDetail.contactSearchInput, "contactSearchInput");
    auto xSearchClearFn = VerifyHelper<XSearchFieldClearFn>(
        slide, p->xSearchFieldClearAddress, p->xSearchFieldClearPrologue, kPrologueLen);
    gXSearchFieldClear.store(xSearchClearFn, std::memory_order_release);
    gDetail.xSearchFieldClear = (xSearchClearFn != nullptr);

    NSError *popErr = nil;
    if (InstallInlineHook(&gPopoverSearchChangedHook, slide,
                          p->popoverSearchChangedAddress, p->popoverSearchChangedPrologue,
                          p->popoverSearchChangedHookLen,
                          reinterpret_cast<void *>(PopoverSearchChangedHook), &popErr)) {
        gDetail.popoverSearchChanged = true;
    } else {
        os_log_error(PFLog(), "Tier-0 popoverSearchChanged failed: %{public}@",
                     popErr.localizedDescription);
    }
    auto popDismissFn = VerifyHelper<PopoverDismissFn>(
        slide, p->popoverDismissAddress, p->popoverDismissPrologue, kPrologueLen);
    auto popFinishFn = VerifyHelper<PopoverFinishSignalFn>(
        slide, p->popoverFinishSignalAddress, p->popoverFinishSignalPrologue, kPrologueLen);
    gPopoverDismiss.store(popDismissFn, std::memory_order_release);
    gPopoverFinishSignal.store(popFinishFn, std::memory_order_release);
    gDetail.popoverClearHelpers = (popFinishFn != nullptr || popDismissFn != nullptr);

    if (gDetail.chatSearchInput && gDetail.popoverSearchChanged) {
        caps |= WCRPrivateFriendCapabilitySearchUnlock;
    }

    // ---- Tier 0: Search FTS result filtering ----
    WCRIDSearchSetConcealPredicate(&ConcealPredicateAdapter);
    auto contactFtsDtorFn = VerifyHelper<ContactFtsItemDtorFn>(
        slide, p->contactFtsItemDtorAddress, p->contactFtsItemDtorPrologue, kPrologueLen);
    if (contactFtsDtorFn) {
        gContactFtsItemDtor.store(contactFtsDtorFn, std::memory_order_release);
        WCRIDSearchSetPostFilter(&FilterContactFtsList);
        gDetail.contactFtsFilter = true;
    }

    auto chatroomFtsDtorFn = VerifyHelper<ChatroomMemberFtsItemDtorFn>(
        slide, p->chatroomMemberFtsItemDtorAddress, p->chatroomMemberFtsItemDtorPrologue, kPrologueLen);
    if (chatroomFtsDtorFn) {
        gChatroomMemberFtsItemDtor.store(chatroomFtsDtorFn, std::memory_order_release);
        TryInstallOptionalHook(&gChatroomMemberFtsHook, slide,
                               p->chatroomMemberFtsAddress, p->chatroomMemberFtsPrologue,
                               p->chatroomMemberFtsHookLen,
                               reinterpret_cast<void *>(ChatroomMemberFtsHook),
                               &gDetail.chatroomMemberFtsFilter, "chatroomMemberFts");
    }

    auto msgResolveFn = VerifyHelper<MsgFtsName2IdResolveFn>(
        slide, p->msgFtsName2IdResolveAddress, p->msgFtsName2IdResolvePrologue, kResolvePrologueLen);
    gMsgFtsName2IdResolve.store(msgResolveFn, std::memory_order_release);
    gDetail.msgFtsResolve = (msgResolveFn != nullptr);

    TryInstallOptionalHook(&gMsgFtsShardSearchHook, slide,
                           p->msgFtsShardSearchAddress, p->msgFtsShardSearchPrologue,
                           p->msgFtsShardSearchHookLen,
                           reinterpret_cast<void *>(MsgFtsShardSearchHook),
                           &gDetail.msgFtsShardFilter, "msgFtsShardSearch");

    if (gDetail.contactFtsFilter || gDetail.chatroomMemberFtsFilter || gDetail.msgFtsShardFilter) {
        caps |= WCRPrivateFriendCapabilitySearchFilter;
    }

    // ---- Tier 1: Contact list hiding & live refresh ----
    auto secRemoveFn = VerifyHelper<ContactSectionRemoveFn>(
        slide, p->contactSectionRemoveAddress, p->contactSectionRemovePrologue, kPrologueLen);
    auto getDMFn = VerifyHelper<ContactUIMgrGetDataModelFn>(
        slide, p->contactUIMgrGetDataModelAddress, p->contactUIMgrGetDataModelPrologue, kPrologueLen);
    auto getSecFn = VerifyHelper<ContactDataModelGetSectionsFn>(
        slide, p->contactDataModelGetSectionsAddress, p->contactDataModelGetSectionsPrologue, kPrologueLen);
    gContactSectionRemove.store(secRemoveFn, std::memory_order_release);
    gContactUIMgrGetDataModel.store(getDMFn, std::memory_order_release);
    gContactDataModelGetSections.store(getSecFn, std::memory_order_release);
    gDetail.contactLiveRefreshHelpers =
        (secRemoveFn != nullptr && getDMFn != nullptr && getSecFn != nullptr);

    TryInstallOptionalHook(&gContactSectionReplaceHook, slide,
                           p->contactSectionReplaceAddress, p->contactSectionReplacePrologue,
                           p->contactSectionReplaceHookLen,
                           reinterpret_cast<void *>(ContactSectionReplaceHook),
                           &gDetail.contactSectionReplace, "contactSectionReplace");
    TryInstallOptionalHook(&gContactUIMgrUpsertHook, slide,
                           p->contactUIMgrUpsertAddress, p->contactUIMgrUpsertPrologue,
                           p->contactUIMgrUpsertHookLen,
                           reinterpret_cast<void *>(ContactUIMgrUpsertHook),
                           &gDetail.contactUIMgrUpsert, "contactUIMgrUpsert");
    TryInstallOptionalHook(&gContactUIMgrInsertSecHook, slide,
                           p->contactUIMgrInsertSecAddress, p->contactUIMgrInsertSecPrologue,
                           p->contactUIMgrInsertSecHookLen,
                           reinterpret_cast<void *>(ContactUIMgrInsertSecHook),
                           &gDetail.contactUIMgrInsertSec, "contactUIMgrInsertSec");
    TryInstallOptionalHook(&gContactsUIMgrDtorHook, slide,
                           p->contactsUIMgrDtorAddress, p->contactsUIMgrDtorPrologue,
                           p->contactsUIMgrDtorHookLen,
                           reinterpret_cast<void *>(ContactsUIMgrDtorHook),
                           &gDetail.contactsUIMgrDtor, "contactsUIMgrDtor");
    if (gDetail.contactSectionReplace || gDetail.contactUIMgrUpsert || gDetail.contactUIMgrInsertSec) {
        caps |= WCRPrivateFriendCapabilityContactList;
    }

    // ---- Tier 1: Active chat guard, on-demand live resolvers & pop-out window close ----
    auto selectByIdxFn = VerifyHelper<SessionSelectByIndexFn>(
        slide, p->sessionSelectByIndexAddress, p->sessionSelectByIndexPrologue, kPrologueLen);
    gSessionSelectByIndex.store(selectByIdxFn, std::memory_order_release);
    gDetail.evictPaneHelper = (selectByIdxFn != nullptr);

    TryInstallOptionalHook(&gSessionSetSelectedHook, slide,
                           p->sessionSetSelectedAddress, p->sessionSetSelectedPrologue,
                           p->sessionSetSelectedHookLen,
                           reinterpret_cast<void *>(SessionSetSelectedHook),
                           &gDetail.sessionSetSelected, "sessionSetSelected");
    TryInstallOptionalHook(&gSessionSelectByUsernameHook, slide,
                           p->sessionSelectByUsernameAddress, p->sessionSelectByUsernamePrologue,
                           p->sessionSelectByUsernameHookLen,
                           reinterpret_cast<void *>(SessionSelectByUsernameHook),
                           &gDetail.sessionSelectByUsername, "sessionSelectByUsername");
    TryInstallOptionalHook(&gOpenSingleWindowHook, slide,
                           p->openSingleWindowAddress, p->openSingleWindowPrologue,
                           p->openSingleWindowHookLen,
                           reinterpret_cast<void *>(OpenSingleWindowHook),
                           &gDetail.openSingleWindow, "openSingleWindow");

    void *appGlobalPtr = ResolveReadableRVA(slide, p->appGlobalPtrAddress);
    AppContextGetFn appCtxFn = nullptr;
    if (p->appContextGetPrologueLen > 0 && p->appContextGetPrologueLen <= kPrologueLen) {
        appCtxFn = VerifyHelper<AppContextGetFn>(
            slide, p->appContextGetAddress, p->appContextGetPrologue, p->appContextGetPrologueLen);
    }
    auto svcGetFn = VerifyHelper<SingleWindowSvcGetFn>(
        slide, p->singleWindowSvcGetAddress, p->singleWindowSvcGetPrologue, kPrologueLen);
    if (appGlobalPtr && appCtxFn) {
        gAppGlobalPtrSlot.store(appGlobalPtr, std::memory_order_release);
        gAppContextGet.store(appCtxFn, std::memory_order_release);
    } else {
        gAppGlobalPtrSlot.store(nullptr, std::memory_order_release);
        gAppContextGet.store(nullptr, std::memory_order_release);
    }
    gSingleWindowSvcGet.store(svcGetFn, std::memory_order_release);
    gDetail.singleWindowEnum = (appGlobalPtr != nullptr && appCtxFn != nullptr && svcGetFn != nullptr);

    auto qMetaCastFn = VerifyHelper<QMetaObjectCastFn>(
        slide, p->qMetaObjectCastAddress, p->qMetaObjectCastPrologue, kPrologueLen);
    const void *mainWinMeta = ResolveReadableRVA(slide, p->mainWindowMetaObjectAddress);
    const void *chatMasterMeta = ResolveReadableRVA(slide, p->chatMasterViewMetaObjectAddress);
    gQMetaObjectCast.store(qMetaCastFn, std::memory_order_release);
    gMainWindowMetaObj.store(mainWinMeta, std::memory_order_release);
    gChatMasterViewMetaObj.store(chatMasterMeta, std::memory_order_release);
    gDetail.masterVMResolver = (appGlobalPtr != nullptr && appCtxFn != nullptr &&
                                qMetaCastFn != nullptr && mainWinMeta != nullptr &&
                                chatMasterMeta != nullptr);

    ServiceLocatorInstanceFn svcLocFn = nullptr;
    if (p->serviceLocatorInstancePrologueLen > 0 &&
        p->serviceLocatorInstancePrologueLen <= kPrologueLen) {
        svcLocFn = VerifyHelper<ServiceLocatorInstanceFn>(
            slide, p->serviceLocatorInstanceAddress, p->serviceLocatorInstancePrologue,
            p->serviceLocatorInstancePrologueLen);
    }
    auto svcCtxGetFn = VerifyHelper<ServiceContextGetServiceFn>(
        slide, p->serviceContextGetServiceAddress, p->serviceContextGetServicePrologue, kPrologueLen);
    void *contactsKeyVtable = ResolveReadableRVA(slide, p->contactsUIMgrKeyVtableAddress);
    gServiceLocatorInstance.store(svcLocFn, std::memory_order_release);
    gServiceContextGetService.store(svcCtxGetFn, std::memory_order_release);
    gContactsUIMgrKeyVtable.store(contactsKeyVtable, std::memory_order_release);
    gDetail.contactsUIMgrResolver =
        (svcLocFn != nullptr && svcCtxGetFn != nullptr && contactsKeyVtable != nullptr);

    auto widgetCloseFn = VerifyHelper<WidgetCloseHelperFn>(
        slide, p->widgetCloseHelperAddress, p->widgetCloseHelperPrologue, kPrologueLen);
    gWidgetCloseHelper.store(widgetCloseFn, std::memory_order_release);
    gDetail.widgetCloseHelper = (widgetCloseFn != nullptr);

    if (gDetail.sessionSetSelected || gDetail.sessionSelectByUsername || gDetail.openSingleWindow) {
        caps |= WCRPrivateFriendCapabilityActiveChatGuard;
    }

    // ---- Tier 1: Forward / Share / Create-Group Picker filtering (P9) ----
    TryInstallOptionalHook(&gFwdRecentIsExcludedHook, slide,
                           p->fwdRecentIsExcludedAddress, p->fwdRecentIsExcludedPrologue,
                           p->fwdRecentIsExcludedHookLen,
                           reinterpret_cast<void *>(FwdRecentIsExcludedHook),
                           &gDetail.fwdRecentIsExcluded, "fwdRecentIsExcluded");
    TryInstallOptionalHook(&gPickerDmLoadedThunkHook, slide,
                           p->pickerDmLoadedThunkAddress, p->pickerDmLoadedThunkPrologue,
                           p->pickerDmLoadedThunkHookLen,
                           reinterpret_cast<void *>(PickerDmLoadedThunkHook),
                           &gDetail.pickerDmLoadedThunk, "pickerDmLoadedThunk");
    TryInstallOptionalHook(&gPickerDmUpdatedThunkHook, slide,
                           p->pickerDmUpdatedThunkAddress, p->pickerDmUpdatedThunkPrologue,
                           p->pickerDmUpdatedThunkHookLen,
                           reinterpret_cast<void *>(PickerDmUpdatedThunkHook),
                           &gDetail.pickerDmUpdatedThunk, "pickerDmUpdatedThunk");
    TryInstallOptionalHook(&gPickerDualDmChangedHook, slide,
                           p->pickerDualDmChangedAddress, p->pickerDualDmChangedPrologue,
                           p->pickerDualDmChangedHookLen,
                           reinterpret_cast<void *>(PickerDualDmChangedHook),
                           &gDetail.pickerDualDmChanged, "pickerDualDmChanged");
    TryInstallOptionalHook(&gFwdRecentGetPrimaryHook, slide,
                           p->fwdRecentGetPrimaryAddress, p->fwdRecentGetPrimaryPrologue,
                           p->fwdRecentGetPrimaryHookLen,
                           reinterpret_cast<void *>(FwdRecentGetPrimaryHook),
                           &gDetail.fwdRecentGetPrimary, "fwdRecentGetPrimary");
    TryInstallOptionalHook(&gFwdRecentGetSecondaryHook, slide,
                           p->fwdRecentGetSecondaryAddress, p->fwdRecentGetSecondaryPrologue,
                           p->fwdRecentGetSecondaryHookLen,
                           reinterpret_cast<void *>(FwdRecentGetSecondaryHook),
                           &gDetail.fwdRecentGetSecondary, "fwdRecentGetSecondary");
    if (gDetail.fwdRecentIsExcluded || gDetail.pickerDmLoadedThunk ||
        gDetail.pickerDmUpdatedThunk || gDetail.pickerDualDmChanged ||
        gDetail.fwdRecentGetPrimary || gDetail.fwdRecentGetSecondary) {
        caps |= WCRPrivateFriendCapabilityForwardPicker;
    }

    // ---- Tier 1: VoIP OnRecvInvite suppression (P5) ----
    TryInstallOptionalHook(&gVoipOnRecvInviteHook, slide,
                           p->voipOnRecvInviteAddress, p->voipOnRecvInvitePrologue,
                           p->voipOnRecvInviteHookLen,
                           reinterpret_cast<void *>(VoipOnRecvInviteHook),
                           &gDetail.voipOnRecvInvite, "voipOnRecvInvite");

    // ---- Tier 1: Moments / SNS timeline filtering (P6 + P7) ----
    TryInstallOptionalHook(&gSnsBuildFeedVMsHook, slide,
                           p->snsBuildFeedVMsAddress, p->snsBuildFeedVMsPrologue,
                           p->snsBuildFeedVMsHookLen,
                           reinterpret_cast<void *>(SnsBuildFeedVMsHook),
                           &gDetail.snsBuildFeedVMs, "snsBuildFeedVMs");
    TryInstallOptionalHook(&gSnsAddSingleItemHook, slide,
                           p->snsAddSingleItemAddress, p->snsAddSingleItemPrologue,
                           p->snsAddSingleItemHookLen,
                           reinterpret_cast<void *>(SnsAddSingleItemHook),
                           &gDetail.snsAddSingleItem, "snsAddSingleItem");

    // ---- Tier 1: Empty-query Recent Search dropdown filtering (P8) ----
    TryInstallOptionalHook(&gRecentSearchLoadedHook, slide,
                           p->recentSearchLoadedAddress, p->recentSearchLoadedPrologue,
                           p->recentSearchLoadedHookLen,
                           reinterpret_cast<void *>(RecentSearchLoadedHook),
                           &gDetail.recentSearchLoaded, "recentSearchLoaded");

    // ---- Tier 1: Chat #wcrmy <password> outgoing send interception (P10) ----
    TryInstallOptionalHook(&gChatSendHandlerHook, slide,
                           p->chatSendHandlerAddress, p->chatSendHandlerPrologue,
                           p->chatSendHandlerHookLen,
                           reinterpret_cast<void *>(ChatSendHandlerHook),
                           &gDetail.chatSendHandler, "chatSendHandler");

    // ---- Tier 1: Session right-click context menu quick-add/remove (P12) ----
    auto xMenuAddItemFn = VerifyHelper<XMenuAddItemFn>(
        slide, p->xMenuAddItemAddress, p->xMenuAddItemPrologue, kPrologueLen);
    const void *xMenuStylePtr = ResolveReadableRVA(slide, p->xMenuNormalStylePtrAddress);
    auto cellGetUsernameFn = VerifyHelper<SessionCellGetUsernameFn>(
        slide, p->sessionCellGetUsernameAddress, p->sessionCellGetUsernamePrologue, kPrologueLen);
    auto qstrFromUtf8Fn = VerifyHelper<QStringFromUtf8Fn>(
        slide, p->qStringFromUtf8Address, p->qStringFromUtf8Prologue, kPrologueLen);
    auto qarrayDeallocFn = VerifyHelper<QArrayDataDeallocateFn>(
        slide, p->qArrayDataDeallocateAddress, p->qArrayDataDeallocatePrologue, kPrologueLen);
    auto qObjConnectFn = VerifyHelper<QObjectConnectImplFn>(
        slide, p->qObjectConnectImplAddress, p->qObjectConnectImplPrologue, kPrologueLen);
    auto qConnDtorFn = VerifyHelper<QConnectionDtorFn>(
        slide, p->qConnectionDtorAddress, p->qConnectionDtorPrologue, kPrologueLen);
    const uintptr_t qActionTrig = ResolveExecutableRVA(slide, p->qActionTriggeredAddress);
    const void *qActionMeta = ResolveReadableRVA(slide, p->qActionStaticMetaObjectAddress);

    gXMenuAddItem.store(xMenuAddItemFn, std::memory_order_release);
    gXMenuNormalStylePtr.store(xMenuStylePtr, std::memory_order_release);
    gSessionCellGetUsername.store(cellGetUsernameFn, std::memory_order_release);
    gQStringFromUtf8.store(qstrFromUtf8Fn, std::memory_order_release);
    gQArrayDataDeallocate.store(qarrayDeallocFn, std::memory_order_release);
    gQObjectConnectImpl.store(qObjConnectFn, std::memory_order_release);
    gQConnectionDtor.store(qConnDtorFn, std::memory_order_release);
    gQActionTriggered.store(qActionTrig, std::memory_order_release);
    gQActionStaticMetaObject.store(qActionMeta, std::memory_order_release);

    gDetail.sessionMenuHelpers =
        (xMenuAddItemFn != nullptr && xMenuStylePtr != nullptr && cellGetUsernameFn != nullptr &&
         qstrFromUtf8Fn != nullptr && qarrayDeallocFn != nullptr && qObjConnectFn != nullptr &&
         qConnDtorFn != nullptr && qActionTrig != 0 && qActionMeta != nullptr);
    if (gDetail.sessionMenuHelpers &&
        p->sessionContextMenuAddress != 0 && p->xMenuPopupAddress != 0) {
        TryInstallOptionalHook(&gSessionContextMenuHook, slide,
                               p->sessionContextMenuAddress, p->sessionContextMenuPrologue,
                               p->sessionContextMenuHookLen,
                               reinterpret_cast<void *>(SessionContextMenuHook),
                               &gDetail.sessionContextMenu, "sessionContextMenu");
        if (gDetail.sessionContextMenu) {
            TryInstallOptionalHook(&gXMenuPopupHook, slide,
                                   p->xMenuPopupAddress, p->xMenuPopupPrologue,
                                   p->xMenuPopupHookLen,
                                   reinterpret_cast<void *>(XMenuPopupHook),
                                   &gDetail.xMenuPopup, "xMenuPopup");
            if (!gDetail.xMenuPopup) {
                UninstallInlineHook(&gSessionContextMenuHook, nullptr);
                gDetail.sessionContextMenu = false;
            }
        }
    }

    // ---- Tier 1 (Phase-3): Global & per-chat Files/Links/Media search ----
#if defined(__arm64__)
    void *msgResGlobalFn = reinterpret_cast<void *>(MsgResourceSearchGlobalHookArm64);
    void *msgResPerChatFn = reinterpret_cast<void *>(MsgResourceSearchPerChatHookArm64);
#elif defined(__x86_64__)
    void *msgResGlobalFn = reinterpret_cast<void *>(MsgResourceSearchGlobalHook);
    void *msgResPerChatFn = reinterpret_cast<void *>(MsgResourceSearchPerChatHook);
#endif
    TryInstallOptionalHook(&gMsgResourceSearchGlobalHook, slide,
                           p->msgResourceSearchGlobalAddress, p->msgResourceSearchGlobalPrologue,
                           p->msgResourceSearchGlobalHookLen,
                           msgResGlobalFn,
                           &gDetail.msgResourceSearchGlobal, "msgResourceSearchGlobal");
    TryInstallOptionalHook(&gMsgResourceSearchPerChatHook, slide,
                           p->msgResourceSearchPerChatAddress, p->msgResourceSearchPerChatPrologue,
                           p->msgResourceSearchPerChatHookLen,
                           msgResPerChatFn,
                           &gDetail.msgResourceSearchPerChat, "msgResourceSearchPerChat");

    // ---- Tier 1 (Phase-3): Favorites search & main list UI filtering ----
    auto favMoveAssignFn = VerifyHelper<FavItemMoveAssignFn>(
        slide, p->favItemMoveAssignAddress, p->favItemMoveAssignPrologue, kPrologueLen);
    auto favDtorFn = VerifyHelper<FavItemDtorFn>(
        slide, p->favItemDtorAddress, p->favItemDtorPrologue, kPrologueLen);
    gFavItemMoveAssign.store(favMoveAssignFn, std::memory_order_release);
    gFavItemDtor.store(favDtorFn, std::memory_order_release);
    gDetail.favFtsHelpers = (favMoveAssignFn != nullptr && favDtorFn != nullptr);
    if (gDetail.favFtsHelpers) {
        TryInstallOptionalHook(&gFavFtsSearchByKeywordHook, slide,
                               p->favFtsSearchByKeywordAddress, p->favFtsSearchByKeywordPrologue,
                               p->favFtsSearchByKeywordHookLen,
                               reinterpret_cast<void *>(FavFtsSearchByKeywordHook),
                               &gDetail.favFtsSearchByKeyword, "favFtsSearchByKeyword");
        TryInstallOptionalHook(&gFavFtsSearchFilteredHook, slide,
                               p->favFtsSearchFilteredAddress, p->favFtsSearchFilteredPrologue,
                               p->favFtsSearchFilteredHookLen,
                               reinterpret_cast<void *>(FavFtsSearchFilteredHook),
                               &gDetail.favFtsSearchFiltered, "favFtsSearchFiltered");
    }
    TryInstallOptionalHook(&gFavListShouldIncludeHook, slide,
                           p->favListShouldIncludeAddress, p->favListShouldIncludePrologue,
                           p->favListShouldIncludeHookLen,
                           reinterpret_cast<void *>(FavListShouldIncludeHook),
                           &gDetail.favListShouldInclude, "favListShouldInclude");
    TryInstallOptionalHook(&gFavListOnBatchGetHook, slide,
                           p->favListOnBatchGetAddress, p->favListOnBatchGetPrologue,
                           p->favListOnBatchGetHookLen,
                           reinterpret_cast<void *>(FavListOnBatchGetHook),
                           &gDetail.favListOnBatchGet, "favListOnBatchGet");
    TryInstallOptionalHook(&gFavDetailListSetItemsHook, slide,
                           p->favDetailListSetItemsAddress, p->favDetailListSetItemsPrologue,
                           p->favDetailListSetItemsHookLen,
                           reinterpret_cast<void *>(FavDetailListSetItemsHook),
                           &gDetail.favDetailListSetItems, "favDetailListSetItems");

    if (gDetail.msgResourceSearchGlobal || gDetail.msgResourceSearchPerChat ||
        gDetail.favFtsSearchByKeyword || gDetail.favFtsSearchFiltered) {
        caps |= WCRPrivateFriendCapabilitySearchFilter;
    }

    // ---- Tier 1 (Phase-3): Moments likes/comments on third-party posts ----
    void *snsLikeCommentVt = ResolveReadableRVA(slide, p->snsLikeCommentVMVtableAddress);
    gSnsLikeCommentVMVtable.store(snsLikeCommentVt, std::memory_order_release);
    TryInstallOptionalHook(&gSnsLikeCommentVMCtorHook, slide,
                           p->snsLikeCommentVMCtorAddress, p->snsLikeCommentVMCtorPrologue,
                           p->snsLikeCommentVMCtorHookLen,
                           reinterpret_cast<void *>(SnsLikeCommentVMCtorHook),
                           &gDetail.snsLikeCommentVMCtor, "snsLikeCommentVMCtor");
    if (snsLikeCommentVt) {
        TryInstallOptionalHook(&gSnsFeedBaseSetDataItemHook, slide,
                               p->snsFeedBaseSetDataItemAddress, p->snsFeedBaseSetDataItemPrologue,
                               p->snsFeedBaseSetDataItemHookLen,
                               reinterpret_cast<void *>(SnsFeedBaseSetDataItemHook),
                               &gDetail.snsFeedBaseSetDataItem, "snsFeedBaseSetDataItem");
    }

    // ---- Tier 1 (Phase-3): Moments interaction inbox & unread summary ----
    TryInstallOptionalHook(&gSnsLoadMessagesFromDBHook, slide,
                           p->snsLoadMessagesFromDBAddress, p->snsLoadMessagesFromDBPrologue,
                           p->snsLoadMessagesFromDBHookLen,
                           reinterpret_cast<void *>(SnsLoadMessagesFromDBHook),
                           &gDetail.snsLoadMessagesFromDB, "snsLoadMessagesFromDB");
    TryInstallOptionalHook(&gSnsBuildUnreadMsgSummaryHook, slide,
                           p->snsBuildUnreadMsgSummaryAddress, p->snsBuildUnreadMsgSummaryPrologue,
                           p->snsBuildUnreadMsgSummaryHookLen,
                           reinterpret_cast<void *>(SnsBuildUnreadMsgSummaryHook),
                           &gDetail.snsBuildUnreadMsgSummary, "snsBuildUnreadMsgSummary");

    // ---- Tier 1: Profile card non-friend disguise when locked ----
    TryInstallOptionalHook(&gProfileNotifyDataUpdatedHook, slide,
                           p->profileNotifyDataUpdatedAddress, p->profileNotifyDataUpdatedPrologue,
                           p->profileNotifyDataUpdatedHookLen,
                           reinterpret_cast<void *>(ProfileNotifyDataUpdatedHook),
                           &gDetail.profileNotifyDataUpdated, "profileNotifyDataUpdated");
    if (gDetail.profileNotifyDataUpdated) {
        caps |= WCRPrivateFriendCapabilityProfileDisguise;
    }

    gActiveCapabilities.store(caps, std::memory_order_release);

    const BOOL tier0Ok = gDetail.sessionRebuild && gDetail.chatSearchInput && gDetail.popoverSearchChanged;
    os_log_info(PFLog(), "private-friend hooks install: tier0=%{public}d caps=0x%x",
                tier0Ok ? 1 : 0, caps);
    if (!tier0Ok) {
        UninstallCppHooksLocked(nullptr);
        if (error) *error = PFError(@"核心保护 Hook（会话列表/搜索解锁）未全部验证通过");
        return NO;
    }
    gCppHooksInstalled.store(true, std::memory_order_release);
    return YES;
}

BOOL WCRPrivateFriendHooksUninstall(NSError **error) {
    std::lock_guard<std::mutex> lock(gLifecycleMutex);
    return UninstallCppHooksLocked(error);
}

BOOL WCRPrivateFriendHooksAreInstalled(void) {
    if (gCppHooksInstalled.load(std::memory_order_acquire)) return YES;
    if (!gProfileSupportsCpp.load(std::memory_order_acquire) &&
        gNotifServiceSwizzled.load(std::memory_order_acquire)) {
        return YES;
    }
    return NO;
}

WCRPrivateFriendCapabilities WCRPrivateFriendActiveCapabilities(void) {
    return static_cast<WCRPrivateFriendCapabilities>(
        gActiveCapabilities.load(std::memory_order_acquire));
}

NSString *WCRPrivateFriendCapabilityReport(void) {
    HookDetailStatus d = {};
    BOOL cppInstalled = NO;
    BOOL notifSwizzled = NO;
    {
        std::lock_guard<std::mutex> lock(gLifecycleMutex);
        d = gDetail;
        cppInstalled = gCppHooksInstalled.load(std::memory_order_acquire);
        notifSwizzled = gNotifServiceSwizzled.load(std::memory_order_acquire);
    }

    auto mark = [](bool ok) -> NSString * { return ok ? @"✅" : @"⚪"; };
    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    [lines addObject:[NSString stringWithFormat:@"保护状态：%@",
                      cppInstalled ? @"完整保护已就绪"
                                   : (notifSwizzled ? @"仅通知保护（当前构建无已验证 C++ 偏移）"
                                                    : @"未安装")]];
    [lines addObject:[NSString stringWithFormat:@"%@ 会话列表与未读角标（重建：%@，实时刷新：%@，按需解析：%@）",
                      mark(d.sessionRebuild),
                      mark(d.sessionRebuild),
                      mark(d.sessionRefreshHelpers),
                      mark(d.masterVMResolver)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 搜索框密码解锁与清除（主搜索：%@，联系人搜索：%@/%@，弹层：%@，清除：%@）",
                      mark(d.chatSearchInput && d.popoverSearchChanged),
                      mark(d.chatSearchInput),
                      mark(d.contactSearchInput),
                      mark(d.xSearchFieldClear),
                      mark(d.popoverSearchChanged),
                      mark(d.chatSearchFinish && d.popoverClearHelpers)]];
    const bool idSearchOn = WCRIDSearchIsInstalled() ? true : false;
    [lines addObject:[NSString stringWithFormat:@"%@ 搜索结果过滤（联系人 FTS：%@/%@，群成员：%@，消息分片：%@，ID 解析：%@，最近搜索：%@）",
                      mark(d.contactFtsFilter || d.chatroomMemberFtsFilter || d.msgFtsShardFilter ||
                           d.recentSearchLoaded),
                      mark(d.contactFtsFilter),
                      idSearchOn ? @"已挂载" : @"待 ID 搜索 Hook",
                      mark(d.chatroomMemberFtsFilter),
                      mark(d.msgFtsShardFilter),
                      mark(d.msgFtsResolve),
                      mark(d.recentSearchLoaded)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 通讯录隐藏与实时刷新（替换：%@，插入：%@/%@，实时刷新：%@，按需解析：%@/%@）",
                      mark(d.contactSectionReplace || d.contactUIMgrUpsert || d.contactUIMgrInsertSec),
                      mark(d.contactSectionReplace),
                      mark(d.contactUIMgrUpsert),
                      mark(d.contactUIMgrInsertSec),
                      mark(d.contactLiveRefreshHelpers),
                      mark(d.contactsUIMgrResolver),
                      mark(d.contactsUIMgrDtor)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 会话防误开与独立窗口关闭（选中：%@/%@，弹窗：%@，清空面板：%@，关窗：%@）",
                      mark(d.sessionSetSelected || d.sessionSelectByUsername || d.openSingleWindow),
                      mark(d.sessionSetSelected),
                      mark(d.sessionSelectByUsername),
                      mark(d.openSingleWindow),
                      mark(d.evictPaneHelper),
                      mark(d.singleWindowEnum && d.widgetCloseHelper)]];
    const bool pickerComplete = d.pickerDmLoadedThunk || d.pickerDmUpdatedThunk ||
                                d.pickerDualDmChanged || d.fwdRecentGetPrimary ||
                                d.fwdRecentGetSecondary;
    [lines addObject:[NSString stringWithFormat:@"%@ 转发/分享/建群选择器过滤（最近排除：%@，选择器列表：%@/%@/%@，最近源：%@/%@）",
                      mark(d.fwdRecentIsExcluded || pickerComplete),
                      mark(d.fwdRecentIsExcluded),
                      mark(d.pickerDmLoadedThunk),
                      mark(d.pickerDmUpdatedThunk),
                      mark(d.pickerDualDmChanged),
                      mark(d.fwdRecentGetPrimary),
                      mark(d.fwdRecentGetSecondary)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 音视频来电静默拦截：%@　%@ 朋友圈动态过滤（列表：%@，单条：%@）",
                      mark(d.voipOnRecvInvite),
                      mark(d.voipOnRecvInvite),
                      mark(d.snsBuildFeedVMs || d.snsAddSingleItem),
                      mark(d.snsBuildFeedVMs),
                      mark(d.snsAddSingleItem)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 文件/链接/媒体搜索过滤（全局：%@，会话内：%@）",
                      mark(d.msgResourceSearchGlobal || d.msgResourceSearchPerChat),
                      mark(d.msgResourceSearchGlobal),
                      mark(d.msgResourceSearchPerChat)]];
    const bool favSearchOk = d.favFtsSearchByKeyword || d.favFtsSearchFiltered;
    const bool favListOk = d.favListShouldInclude || d.favListOnBatchGet || d.favDetailListSetItems;
    [lines addObject:[NSString stringWithFormat:@"%@ 收藏搜索与主列表过滤（搜索：%@/%@，列表：%@/%@/%@）",
                      mark(favSearchOk || favListOk),
                      mark(d.favFtsSearchByKeyword),
                      mark(d.favFtsSearchFiltered),
                      mark(d.favListShouldInclude),
                      mark(d.favListOnBatchGet),
                      mark(d.favDetailListSetItems)]];
    const bool snsInteractOk = d.snsLikeCommentVMCtor || d.snsFeedBaseSetDataItem ||
                               d.snsLoadMessagesFromDB || d.snsBuildUnreadMsgSummary;
    [lines addObject:[NSString stringWithFormat:@"%@ 朋友圈互动与消息箱过滤（赞评：%@/%@，消息列表：%@，未读摘要：%@）",
                      mark(snsInteractOk),
                      mark(d.snsLikeCommentVMCtor),
                      mark(d.snsFeedBaseSetDataItem),
                      mark(d.snsLoadMessagesFromDB),
                      mark(d.snsBuildUnreadMsgSummary)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 聊天框 #wcrmy 口令解锁：%@　%@ 会话右键快捷密友菜单：%@",
                      mark(d.chatSendHandler),
                      mark(d.chatSendHandler),
                      mark(d.sessionContextMenu && d.xMenuPopup),
                      mark(d.sessionContextMenu && d.xMenuPopup)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 群聊/资料卡非好友伪装：%@",
                      mark(d.profileNotifyDataUpdated),
                      mark(d.profileNotifyDataUpdated)]];
    [lines addObject:[NSString stringWithFormat:@"%@ 通知横幅/提示音/点击拦截与 Dock 弹跳抑制（通知：%@，Dock：%@）",
                      mark(d.notifService),
                      mark(d.notifService),
                      mark(d.appAttention)]];
    return [lines componentsJoinedByString:@"\n"];
}

void WCRPrivateFriendRefreshAllUI(BOOL evictActiveChats) {
    if ([NSThread isMainThread]) {
        @autoreleasepool {
            RefreshAllUIOnMainThread(evictActiveChats);
        }
        return;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            RefreshAllUIOnMainThread(evictActiveChats);
        }
    });
}

void WCRPrivateFriendSetHUDCallback(WCRPrivateFriendHUDCallback callback) {
    gHUDCallback.store(callback, std::memory_order_release);
}

uint32_t WCRPrivateFriendConcealedUnreadCount(void) {
    if (!WCRPrivateFriendAreHidden()) return 0;
    return gConcealedUnreadCount.load(std::memory_order_acquire);
}

void WCRPrivateFriendSetUnreadDotCallback(WCRPrivateFriendUnreadDotCallback callback) {
    gUnreadDotCallback.store(callback, std::memory_order_release);
}
