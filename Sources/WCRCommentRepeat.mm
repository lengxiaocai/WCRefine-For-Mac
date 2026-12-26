#import "WCRCommentRepeat.h"

#import "WCRCodePatch.h"
#import "WCRLibcppString.h"
#import "WCRX86Hook.h"

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <libkern/OSCacheControl.h>

#import <atomic>
#import <cstdint>
#import <cstring>
#import <sys/mman.h>

#include <cstdio>
#include <ctime>

// 270351 / 270390 朋友圈评论长按菜单。菜单对象是构建函数的返回值，所以先跑原函数，
// 再把「复读」插到动作列表最前面。点击时用评论行上的正文，再加上这条评论
// 自带的表情图片，走微信自己的评论发送入口。回复目标留空。不走聊天转发，
// 也不打开回复框。

extern "C" {

void *gWCRCommentRepeatTrampoline = nullptr;
void *gWCRCommentRepeatStringFromQ = nullptr;
void *gWCRCommentRepeatTextQ = nullptr;
void *gWCRCommentRepeatShareCopy = nullptr;
void *gWCRCommentRepeatConnectFn = nullptr;

void WCRCommentRepeatBuilderHook(void *collect, void *menu);
void WCRCommentRepeatSlot(int op, void *slot);
void WCRCommentRepeatStringFromQ(void *dest, void *qstring);
void WCRCommentRepeatTextQ(void *dest, void *textObject);
void WCRCommentRepeatWidgetText(void *dest, void *widget);
void WCRCommentRepeatShareCopy(void *dest, void *controller);
void WCRCommentRepeatConnect(void *action, void *methodPair, void *menu,
                             void *slot, void *qmeta, void *connection);

}  // extern "C"

namespace {

constexpr uint64_t kBuilderOffset = 0x1bfd67c;
constexpr uint64_t kAddItemOffset = 0x1f99618;
constexpr uint64_t kInsertActionOffset = 0x6b67ee4;
constexpr uint64_t kConnectOffset = 0x71489b0;
constexpr uint64_t kConnectCleanupOffset = 0x7144ac4;
constexpr uint64_t kMakeTitleOffset = 0x7065338;
constexpr uint64_t kMallocOffset = 0x72acd48;
constexpr uint64_t kFreeOffset = 0x72acd24;
constexpr uint64_t kQStringFreeOffset = 0x700e7dc;
constexpr uint64_t kStringFromQOffset = 0x20d820;
constexpr uint64_t kStringCopyOffset = 0x16d20;
constexpr uint64_t kStringCopyCtorOffset = 0x29318;
constexpr uint64_t kStringDestroyOffset = 0x2948c;
constexpr uint64_t kRecordAssignOffset = 0x1a1ebd4;
constexpr uint64_t kEmojiTypeGetterOffset = 0x47956f8;
constexpr uint64_t kTextQStringOffset = 0x1bfbc58;
constexpr uint64_t kTextGetterOffset = 0x20ac498;
constexpr uint64_t kInfoDestroyOffset = 0x1ed978;
constexpr uint64_t kShareCopyOffset = 0xf0f1f4;
constexpr uint64_t kShareReleaseOffset = 0x12968c;
constexpr uint64_t kDynCastOffset = 0x72ace44;
constexpr uint64_t kSubmitOffset = 0x1b5b250;
constexpr uint64_t kDescriptorSlotOffset = 0x9ea4670;
constexpr uint64_t kActionQMetaOffset = 0xa1012c8;
constexpr uint64_t kTriggeredOffset = 0x6b38030;
constexpr uint64_t kTypeInfoAOffset = 0x9e822f8;
constexpr uint64_t kTypeInfoBOffset = 0x9e82378;
constexpr uint64_t kViewVptrOffset = 0x9d24bf8;
#if defined(__arm64__)
constexpr uint32_t kBuilderPrologue[4] = {0x6db923e9, 0xa9016ffc, 0xa90267fa, 0xa9035ff8};
constexpr uint32_t kAddItemPrologue[4] = {0xd10183ff, 0xa90167fa, 0xa9025ff8, 0xa90357f6};
constexpr uint32_t kInsertActionPrologue[4] = {0xd10203ff, 0xa90367fa, 0xa9045ff8, 0xa90557f6};
constexpr uint32_t kConnectPrologue[4] = {0xd10283ff, 0xa90567fa, 0xa9065ff8, 0xa90757f6};
constexpr uint32_t kConnectCleanupPrologue[4] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f3};
constexpr uint32_t kMakeTitlePrologue[4] = {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
constexpr uint32_t kMallocPrologue[4] = {0xd0014e70, 0xf945a210, 0xd61f0200, 0xd0014e70};
constexpr uint32_t kFreePrologue[4] = {0xd0014e70, 0xf9459610, 0xd61f0200, 0xd0014e70};
constexpr uint32_t kQStringFreePrologue[4] = {0xb0019b88, 0x9124e108, 0xeb08001f, 0x54000040};
constexpr uint32_t kStringFromQPrologue[4] = {0xd10143ff, 0xa9015ff8, 0xa90257f6, 0xa9034ff4};
constexpr uint32_t kStringCopyPrologue[4] = {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
constexpr uint32_t kStringCopyCtorPrologue[4] = {0x39c05c28, 0x37f800c8, 0x3dc00020, 0xf9400828};
constexpr uint32_t kStringDestroyPrologue[4] = {0x39c05c08, 0x37f80048, 0xd65f03c0, 0xa9be4ff4};
constexpr uint32_t kRecordAssignPrologue[4] = {0xa9bb67fa, 0xa9015ff8, 0xa90257f6, 0xa9034ff4};
constexpr uint32_t kEmojiTypeGetterPrologue[4] = {0x9002f108, 0xf944b500, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kTextQStringPrologue[4] = {0xd10103ff, 0xa9024ff4, 0xa9037bfd, 0x9100c3fd};
constexpr uint32_t kTextGetterPrologue[4] = {0xf941cc09, 0xf9400120, 0xf9400009, 0xf940d921};
constexpr uint32_t kInfoDestroyPrologue[4] = {0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd};
constexpr uint32_t kShareCopyPrologue[4] = {0xa941240a, 0xa900250a, 0xb4000089, 0x91002128};
constexpr uint32_t kShareReleasePrologue[4] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xf9400413};
constexpr uint32_t kDynCastPrologue[4] = {0xd0014e70, 0xf9460210, 0xd61f0200, 0xd0014e70};
constexpr uint32_t kSubmitPrologue[4] = {0xd10583ff, 0xa9125ff8, 0xa91357f6, 0xa9144ff4};
// 270390 的 operator new / delete、dynamic_cast、QString 释放和表情单例
// 仍是 ADRP 跳板，页地址变了。第 4 条是紧挨着的下一条，安装时整段核对。
constexpr uint32_t kMallocPrologue270390[4] = {0xb0017110, 0xf941a610, 0xd61f0200, 0xb0017110};
constexpr uint32_t kFreePrologue270390[4] = {0xb0017110, 0xf9419a10, 0xd61f0200, 0xb0017110};
constexpr uint32_t kQStringFreePrologue270390[4] = {0xf0019868, 0x9121e108, 0xeb08001f, 0x54000040};
constexpr uint32_t kDynCastPrologue270390[4] = {0x90017110, 0xf940de10, 0xd61f0200, 0x90017110};
constexpr uint32_t kEmojiTypeGetterPrologue270390[4] = {0xf002e928, 0xf9437500, 0xd65f03c0, 0xd100c3ff};
// 270604 序言和 270351 不同的那些。没列出的仍用上面的基准。
constexpr uint32_t kBuilderPrologue270604[4] = {0xa9ba6ffc, 0xa90167fa, 0xa9025ff8, 0xa90357f6};
constexpr uint32_t kAddItemPrologue270604[4] = {0xa9bb67fa, 0xa9015ff8, 0xa90257f6, 0xa9034ff4};
constexpr uint32_t kInsertActionPrologue270604[4] = {0xd10183ff, 0xa90357f6, 0xa9044ff4, 0xa9057bfd};
constexpr uint32_t kConnectCleanupPrologue270604[4] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xf9400013};
constexpr uint32_t kMallocPrologue270604[4] = {0xd00111f0, 0xf9401a10, 0xd61f0200, 0xd00111f0};
constexpr uint32_t kFreePrologue270604[4] = {0xd00111f0, 0xf9400610, 0xd61f0200, 0xd00111f0};
constexpr uint32_t kQStringFreePrologue270604[4] = {0xb00137c8, 0x913f0108, 0xeb08001f, 0x54000040};
constexpr uint32_t kRecordAssignPrologue270604[4] = {0xa9ba6ffc, 0xa90167fa, 0xa9025ff8, 0xa90357f6};
constexpr uint32_t kEmojiTypeGetterPrologue270604[4] = {0xb0026f68, 0xf9419900, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kTextGetterPrologue270604[4] = {0xf941d409, 0xf9400120, 0xf9400009, 0xf940d921};
constexpr uint32_t kShareCopyPrologue270604[4] = {0xf9400c09, 0x3dc00400, 0x3d800100, 0xb4000089};
constexpr uint32_t kDynCastPrologue270604[4] = {0xb00111f0, 0xf9440210, 0xd61f0200, 0xb00111f0};
constexpr uint32_t kMallocPrologue270627[4] = {0xd00111d0, 0xf9401a10, 0xd61f0200, 0xd00111d0};
constexpr uint32_t kFreePrologue270627[4] = {0xd00111d0, 0xf9400610, 0xd61f0200, 0xd00111d0};
constexpr uint32_t kQStringFreePrologue270627[4] = {0xb00137a8, 0x913e0108, 0xeb08001f, 0x54000040};
constexpr uint32_t kEmojiTypeGetterPrologue270627[4] = {0xf0026f48, 0xf9414100, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kDynCastPrologue270627[4] = {0xb00111d0, 0xf9440210, 0xd61f0200, 0xb00111d0};
// 270690（4.2.1.98）中仅 ADRP 页地址变化的 5 个跳板序言，其余与 270604 一致。
constexpr uint32_t kMallocPrologue270690[4] = {0x900116d0, 0xf9401a10, 0xd61f0200, 0x900116d0};
constexpr uint32_t kFreePrologue270690[4] = {0x900116d0, 0xf9400610, 0xd61f0200, 0x900116d0};
constexpr uint32_t kQStringFreePrologue270690[4] = {0xb0013ca8, 0x91060108, 0xeb08001f, 0x54000040};
constexpr uint32_t kEmojiTypeGetterPrologue270690[4] = {0x900282a8, 0xf9443100, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kDynCastPrologue270690[4] = {0xf00116b0, 0xf9440610, 0xd61f0200, 0xf00116b0};
// 270691（4.2.1.99）的 ADRP 页和 270690 不同，不能沿用上面 5 组。
constexpr uint32_t kMallocPrologue270691[4] = {0xd00116f0, 0xf9401a10, 0xd61f0200, 0xd00116f0};
constexpr uint32_t kFreePrologue270691[4] = {0xd00116f0, 0xf9400610, 0xd61f0200, 0xd00116f0};
constexpr uint32_t kQStringFreePrologue270691[4] = {0xf0013cc8, 0x91070108, 0xeb08001f, 0x54000040};
constexpr uint32_t kEmojiTypeGetterPrologue270691[4] = {0xf00282c8, 0xf9446100, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kDynCastPrologue270691[4] = {0xb00116f0, 0xf9440610, 0xd61f0200, 0xb00116f0};
// 270692（4.2.1.100）的 ADRP 页和 270691 不同，不能沿用上面 5 组。
constexpr uint32_t kMallocPrologue270692[4] = {0xd00116d0, 0xf9401a10, 0xd61f0200, 0xd00116d0};
constexpr uint32_t kFreePrologue270692[4] = {0xd00116d0, 0xf9400610, 0xd61f0200, 0xd00116d0};
constexpr uint32_t kQStringFreePrologue270692[4] = {0xf0013ca8, 0x91070108, 0xeb08001f, 0x54000040};
constexpr uint32_t kEmojiTypeGetterPrologue270692[4] = {0xf00282a8, 0xf9446100, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kDynCastPrologue270692[4] = {0xd00116d0, 0xf9440610, 0xd61f0200, 0xd00116d0};
// 270860（4.2.2.12）：QObject::connectImpl 栈帧由 0xa0 扩为 0xb0（多保存 x28/x27），
// 其余 5 个 ADRP 跳板页地址随布局变更；其它序言与 270604/基准一致。
constexpr uint32_t kConnectPrologue270860[4] = {0xd102c3ff, 0xa9056ffc, 0xa90667fa, 0xa9075ff8};
constexpr uint32_t kMallocPrologue270860[4] = {0xd00128d0, 0xf9401a10, 0xd61f0200, 0xd00128d0};
constexpr uint32_t kFreePrologue270860[4] = {0xd00128d0, 0xf9400610, 0xd61f0200, 0xd00128d0};
constexpr uint32_t kQStringFreePrologue270860[4] = {0xb0014ea8, 0x91150108, 0xeb08001f, 0x54000040};
constexpr uint32_t kEmojiTypeGetterPrologue270860[4] = {0xb0029928, 0xf9444100, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kDynCastPrologue270860[4] = {0xd00128d0, 0xf9440610, 0xd61f0200, 0xd00128d0};
// 270861（4.2.2.13）：connectImpl 序言同 270860，其余 5 个 ADRP 页地址随段移位变更。
constexpr uint32_t kMallocPrologue270861[4] = {0xd0012890, 0xf9401a10, 0xd61f0200, 0xd0012890};
constexpr uint32_t kFreePrologue270861[4] = {0xd0012890, 0xf9400610, 0xd61f0200, 0xd0012890};
constexpr uint32_t kQStringFreePrologue270861[4] = {0xb0014e68, 0x910f0108, 0xeb08001f, 0x54000040};
constexpr uint32_t kEmojiTypeGetterPrologue270861[4] = {0xb0029848, 0xf9439100, 0xd65f03c0, 0xd100c3ff};
constexpr uint32_t kDynCastPrologue270861[4] = {0xd0012890, 0xf9440610, 0xd61f0200, 0xd0012890};
#endif

// 评论列表虚表有 kViewVptrOffset 和 kViewVptrAltOffset 两个兄弟类型。行和列表
// 之间还有内容容器，要沿父链向上找。评论行有 A/B 两套布局，字段偏移见下方
// kLayoutA/kLayoutB。B 型的 +0x220 是辅助对象，它的取字结果在点击时是空的，
// 只在布局识别失败时再试。QWidget 动作数组在 d_ptr+0x190。
constexpr size_t kObjectDPtrOffset = 8;
constexpr size_t kParentOffset = 0x10;
constexpr size_t kActionsOffset = 0x190;
constexpr size_t kControllerOffset = 0x240;
constexpr size_t kVisibleTextOffset = 0x1e8;
constexpr size_t kTextObjectOffset = 0x220;
constexpr uint64_t kTextVptrOffset = 0x9d1f940;
constexpr size_t kTextVectorOffset = 0x398;
constexpr size_t kTextVectorEndOffset = 0x3a0;
constexpr size_t kTextGetterSlot = 0x1f8;
constexpr size_t kTextRunMethod = 0x1b0;
constexpr uint64_t kEmojiVptrOffset = 0x9e8a360;
#if defined(__arm64__)
constexpr size_t kCommentModelOffset = 0x9f8;
constexpr size_t kEmojiPointerOffset = 0xd8;
constexpr size_t kEmojiStringOffset = 0x10;
constexpr size_t kEmojiString2Offset = 0x28;
constexpr size_t kInfoTextBytes = 0x18;
constexpr size_t kInfoRecordOffset = 0x18;
constexpr size_t kRecordBytes = 0x38;
constexpr size_t kRecordTypeOffset = 0x30;
constexpr size_t kEmojiTypeSlot = 0x50;
#endif
constexpr size_t kModelTextOffset = 0x40;
constexpr uint64_t kWeChatImageSize = 0xa672010;
constexpr size_t kInfoBytes = 0x48;
constexpr size_t kSlotBytes = 0x18;
#if defined(__arm64__)
constexpr size_t kTrampolineBytes = 32;
#endif
constexpr int kMaxParentWalk = 16;
constexpr int kMaxMenuActions = 64;
constexpr uint64_t kViewVptrAltOffset = 0x9d205f0;
constexpr uint64_t kEmojiVptrAltOffset = 0x9ff8428;

#if defined(__x86_64__)
// WeChat 4.2.0.80 (270416) x86_64 朋友圈评论长按菜单与发送链。
constexpr uint64_t kX86BuilderOffset = 0x1cccf60;
constexpr uint64_t kX86AddItemOffset = 0x2065980;
constexpr uint64_t kX86InsertActionOffset = 0x6d2f950;
constexpr uint64_t kX86ConnectOffset = 0x73798a0;
constexpr uint64_t kX86ConnectCleanupOffset = 0x7375870;
constexpr uint64_t kX86MakeTitleOffset = 0x729b340;
constexpr uint64_t kX86MallocOffset = 0x757d41c;
constexpr uint64_t kX86FreeOffset = 0x757d40a;
constexpr uint64_t kX86QStringFreeOffset = 0x7237750;
constexpr uint64_t kX86StringCopyOffset = 0x17350;
constexpr uint64_t kX86TextGetterOffset = 0x2176330;
constexpr uint64_t kX86InfoDestroyOffset = 0x2255b0;
constexpr uint64_t kX86ShareCopyOffset = 0xfe9540;
constexpr uint64_t kX86ShareReleaseOffset = 0x13e050;
constexpr uint64_t kX86DynCastOffset = 0x757d4a6;
constexpr uint64_t kX86SubmitOffset = 0x1c2a450;
constexpr uint64_t kX86DescriptorSlotOffset = 0xa101ee0;
constexpr uint64_t kX86ActionQMetaOffset = 0xa33f1d8;
constexpr uint64_t kX86TriggeredOffset = 0x6cfda60;
constexpr uint64_t kX86TypeInfoAOffset = 0xa0dff48;
constexpr uint64_t kX86TypeInfoBOffset = 0xa0dffc8;
constexpr uint64_t kX86ViewVptrOffset = 0x9f7a5e8;
constexpr uint64_t kX86TextVptrOffset = 0x9f75330;
constexpr uint64_t kX86ViewVptrAltOffset = 0x9f75fe0;
constexpr uint64_t kX86ImageLimit = 0x9ec8000;

constexpr uint8_t kX86BuilderPrologue[16] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56,
    0x41, 0x55, 0x41, 0x54, 0x53, 0x48, 0x81, 0xec,
};
constexpr uint8_t kX86AddItemPrologue[17] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41,
    0x55, 0x41, 0x54, 0x53, 0x48, 0x83, 0xec, 0x18,
};
constexpr uint8_t kX86InsertActionPrologue[17] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41,
    0x55, 0x41, 0x54, 0x53, 0x48, 0x83, 0xec, 0x38,
};
constexpr uint8_t kX86ConnectPrologue[17] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41,
    0x55, 0x41, 0x54, 0x53, 0x48, 0x83, 0xec, 0x68,
};
constexpr uint8_t kX86ConnectCleanupPrologue[18] = {
    0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x8b, 0x1f,
    0x48, 0x85, 0xdb, 0x74, 0x54, 0xf0, 0xff, 0x4b, 0x48,
};
constexpr uint8_t kX86MakeTitlePrologue[16] = {
    0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x89, 0xf2,
    0x48, 0x89, 0xfb, 0x48, 0x85, 0xff, 0x74, 0x12,
};
constexpr uint8_t kX86MallocPrologue[6] = {0xff, 0x25, 0x1e, 0xe3, 0x94, 0x02};
constexpr uint8_t kX86FreePrologue[6] = {0xff, 0x25, 0x18, 0xe3, 0x94, 0x02};
constexpr uint8_t kX86QStringFreePrologue[16] = {
    0x55, 0x48, 0x89, 0xe5, 0x48, 0x8d, 0x05, 0x9d,
    0x78, 0x38, 0x03, 0x48, 0x39, 0xc7, 0x74, 0x06,
};
constexpr uint8_t kX86StringCopyPrologue[17] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41,
    0x54, 0x53, 0x48, 0x83, 0xfa, 0x16, 0x77, 0x0a,
};
constexpr uint8_t kX86TextGetterPrologue[16] = {
    0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x89,
    0xfb, 0x48, 0x8b, 0x86, 0x98, 0x03, 0x00, 0x00,
};
constexpr uint8_t kX86TextGetter421[16] = {
    0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x86, 0xa8,
    0x03, 0x00, 0x00, 0x48, 0x8b, 0x30, 0x48, 0x8b,
};
constexpr uint8_t kX86InfoDestroyPrologue[18] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41,
    0x54, 0x53, 0x48, 0x89, 0xfb, 0x4c, 0x8b, 0x7f, 0x30,
};
constexpr uint8_t kX86ShareCopyPrologue[14] = {
    0x48, 0x89, 0xf8, 0x48, 0x8b, 0x4e, 0x18,
    0x0f, 0x10, 0x46, 0x10, 0x0f, 0x11, 0x07,
};
constexpr uint8_t kX86ShareReleasePrologue[15] = {
    0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x8b,
    0x5f, 0x08, 0x48, 0x85, 0xdb, 0x74, 0x12,
};
constexpr uint8_t kX86DynCastPrologue[6] = {0xff, 0x25, 0x5c, 0xe3, 0x94, 0x02};
constexpr uint8_t kX86SubmitPrologue[20] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55,
    0x41, 0x54, 0x53, 0x48, 0x81, 0xec, 0x78, 0x01, 0x00, 0x00,
};
#endif

// 评论右键入口有两个行类型。A 型行较小，文字控件在 +0x1f0、评论模型在
// +0x230；B 型行是当前主列表常见布局，文字控件在 +0x1e8、评论模型在
// +0x1f0。两个原生菜单动作就是这么取正文的，不能只看其中一套。
constexpr size_t kLayoutAWidgetOffset = 0x1f0;
constexpr size_t kLayoutAModelOffset = 0x230;
constexpr size_t kLayoutBWidgetOffset = 0x1e8;
constexpr size_t kLayoutBModelOffset = 0x1f0;

struct CommentSites {
    const char *build;
    uint64_t builder;
    uint64_t addItem;
    uint64_t insertAction;
    uint64_t connect;
    uint64_t connectCleanup;
    uint64_t makeTitle;
    uint64_t malloc;
    uint64_t free;
    uint64_t qstringFree;
    uint64_t stringFromQ;
    uint64_t stringCopy;
    uint64_t stringCopyCtor;
    uint64_t stringDestroy;
    uint64_t recordAssign;
    uint64_t emojiTypeGetter;
    uint64_t textQString;
    uint64_t textGetter;
    uint64_t infoDestroy;
    uint64_t shareCopy;
    uint64_t shareRelease;
    uint64_t dynCast;
    uint64_t submit;
    uint64_t descriptorSlot;
    uint64_t actionQMeta;
    uint64_t triggered;
    uint64_t typeInfoA;
    uint64_t typeInfoB;
    uint64_t viewVptr;
    uint64_t textVptr;
    uint64_t emojiVptr;
    uint64_t viewVptrAlt;
    uint64_t emojiVptrAlt;
    uint64_t imageLimit;
};

struct CommentRowLayout {
    size_t widgetOffset;
    size_t modelOffset;
};

static const CommentSites kCommentSites[] = {
    {
        "270351",
        kBuilderOffset, kAddItemOffset, kInsertActionOffset, kConnectOffset, kConnectCleanupOffset,
        kMakeTitleOffset, kMallocOffset, kFreeOffset, kQStringFreeOffset, kStringFromQOffset,
        kStringCopyOffset, kStringCopyCtorOffset, kStringDestroyOffset, kRecordAssignOffset,
        kEmojiTypeGetterOffset, kTextQStringOffset, kTextGetterOffset, kInfoDestroyOffset,
        kShareCopyOffset, kShareReleaseOffset, kDynCastOffset, kSubmitOffset, kDescriptorSlotOffset,
        kActionQMetaOffset, kTriggeredOffset, kTypeInfoAOffset, kTypeInfoBOffset, kViewVptrOffset,
        kTextVptrOffset, kEmojiVptrOffset, kViewVptrAltOffset, kEmojiVptrAltOffset, kWeChatImageSize,
    },
    {
        // 两个长按入口都只调用 0x1a66640。添加、插入、连接、标题、发送的序言没变。
        // 分配 0x6abd6d4 与释放 0x6abd6b0 仍相距 0x24。dynamic_cast 是旁边另一条跳板。
        // 发送函数自己调用表情单例 0x4032264，接着仍读虚表 +0x68。
        // 描述符槽 0x96666d0 的值是菜单样式 0x9c310c0。
        // 文字虚表 0x94d8628 的 +0x1f8 仍是 0x1eaba6c。
        // A 型动作仍读 +0x230 和 +0x240，B 型动作仍读 +0x1f0。
        "270390",
        0x1a66640, 0x1dbaee8, 0x63710c4, 0x6951c80, 0x694dd94,
        0x686e608, 0x6abd6d4, 0x6abd6b0, 0x6817aac, 0x20ae34,
        0x16d4c, 0x29dfc, 0x29f64, 0x18aa828,
        0x4032264, 0x1a64d64, 0x1eaba6c, 0x1edfd8,
        0xe8f974, 0x12499c, 0x6abd7d0, 0x19d0d94, 0x96666d0,
        0x98a3568, 0x6341210, 0x96443e8, 0x9644468, 0x94dd8e0,
        0x94d8628, 0x964c450, 0x94d92d8, 0x9795118, 0x9c7a130,
    },
    {
        // 菜单构建 0x19affc0。两个长按入口 0x17f9180 / 0x1800440 都调用它。
        // 主列表虚表 0x833cd80 的 +0x258 是 0x18c2bd4，备用列表 0x83383b8 的
        // +0x258 是 0x1807170。两者都用同一对 typeinfo，控制器都在 +0x268。
        // 文字虚表 0x8337708 的 +0x1f8 是 0x1dc09d0，片段从 +0x3a8 读到 +0x3b0。
        // 发送函数 0x17f0690 从参数 +0x1e8 取表情对象，字符串在 +0x200、+0x218，
        // 类型在 +0x230。右键行的文字控件对不上这个对象，表情虚表保持 0。
        "270604",
        0x19affc0, 0x1cdc830, 0x5e0cb4c, 0x6401dbc, 0x63fde78,
        0x631a598, 0x653a650, 0x653a614, 0x62c3698, 0x20cbb0,
        0x1604c, 0x18004, 0x18170, 0x17f0a98,
        0x3c30574, 0x19ae600, 0x1dc09d0, 0x1dc430,
        0xdb106c, 0x97ce0, 0x653b208, 0x19221b0, 0x84cb3a8,
        0x873a3a0, 0x5ddc3b4, 0x84a7bf8, 0x84a7c78, 0x833cd80,
        0x8337708, 0, 0x83383b8, 0, 0x8288000,
    },
    {
        // 270690（4.2.1.98）：菜单构建 0x19cf880（由 0x185c884 / 0x1864184 调用）。
        // 主列表虚表 0x868b8d8、备用列表虚表 0x8686ec8，控制器仍在 +0x268。
        // 文字虚表 0x8686218 的 +0x1f8 是 0x1e35520，片段仍在 +0x3a8/+0x3b0。
        // A 型行模型挪到 +0x230（270604 为 +0x240），B 型行模型仍在 +0x200。
        // textQString 仅用于旧版 legacyTextFallback，270690 已内联且不走回退，填 0。
        "270690",
        0x19cf880, 0x1d4f030, 0x60d6e48, 0x66cc050, 0x66c810c,
        0x65e482c, 0x6804b90, 0x6804b54, 0x658d92c, 0x2145b4,
        0x1604c, 0x18004, 0x18170, 0x1850cd8,
        0x3d2f464, 0, 0x1e35520, 0x1e3df0,
        0xe067ac, 0x9b420, 0x6805754, 0x1978c78, 0x881df10,
        0x8a9cdb0, 0x60a6518, 0x87f85d0, 0x87f8640, 0x868b8d8,
        0x8686218, 0, 0x8686ec8, 0, 0x85d4000,
    },
#if defined(__x86_64__)
    {
        // 270416（4.2.0.80，Intel/x86_64）：评论菜单与发送链。
        // 只启用纯文字复读（textGetter），表情附件暂不启用。
        "270416",
        kX86BuilderOffset, kX86AddItemOffset, kX86InsertActionOffset,
        kX86ConnectOffset, kX86ConnectCleanupOffset, kX86MakeTitleOffset,
        kX86MallocOffset, kX86FreeOffset, kX86QStringFreeOffset, 0,
        kX86StringCopyOffset, 0, 0, 0,
        0, 0, kX86TextGetterOffset, kX86InfoDestroyOffset,
        kX86ShareCopyOffset, kX86ShareReleaseOffset, kX86DynCastOffset,
        kX86SubmitOffset, kX86DescriptorSlotOffset, kX86ActionQMetaOffset,
        kX86TriggeredOffset, kX86TypeInfoAOffset, kX86TypeInfoBOffset,
        kX86ViewVptrOffset, kX86TextVptrOffset, 0, kX86ViewVptrAltOffset, 0,
        kX86ImageLimit,
    },
    {
        "270627",
        0x1be0560, 0x1f48590, 0x668e210, 0x6cdf8c0, 0x6cdb8f0,
        0x6bfe640, 0x6e6ed94, 0x6e6ed76, 0x6b9b590, 0,
        0x16530, 0, 0, 0, 0, 0, 0x2042d80, 0x200c30,
        0xee1ca0, 0x9fb90, 0x6e6f36a, 0x1b45ee0, 0x7fb9438,
        0x8226fa8, 0x665c6b0, 0x7f96128, 0x7f961a8, 0x7e2b218,
        0x7e25ba0, 0, 0x7e26850, 0, 0x7d76000,
    },
    {
        "270692",
        0x1c06500, 0x1fcd100, 0x69a25a0, 0x6ff3040, 0x6fef070,
        0x6f11dc0, 0x7182764, 0x7182746, 0x6eaed10, 0,
        0x16530, 0, 0, 0, 0, 0, 0x20ca430, 0x219ef0,
        0xf43cd0, 0x9f3a0, 0x7182d40, 0x1baabf0, 0x832b3a0,
        0x85a8b58, 0x6970870, 0x8305bb8, 0x8305c28, 0x8198a90,
        0x81933d0, 0, 0x8194080, 0, 0x7d76000,
    },
    {
        // 270860（4.2.2.12，Intel/x86_64）：菜单构建 0x20a3630（由 0x1f10aa0 / 0x1f18f50 调用）。
        // 主列表虚表 0x8a04580、备用列表虚表 0x89ff9f0，+0x258 均对 +0x268 做 typeInfoA/B dynamic_cast。
        // 文字虚表 0x89fec90 的 +0x1f8 为 0x25af4b0（+0x3a8/+0x3b0）。描述符槽 0x8bbb410 值 0x913e230。
        // A/B 评论行字段均较 270692 后移 +0x30（A: 0x230/0x260；B: 0x228/0x230），模型正文仍在 +0x40。
        "270860",
        0x20a3630, 0x24ac0d0, 0x7128660, 0x7787080, 0x7783130,
        0x76a5290, 0x78f7e14, 0x78f7df6, 0x7641960, 0,
        0x16530, 0, 0, 0, 0, 0, 0x25af4b0, 0x23fff0,
        0x1128e80, 0x9f560, 0x78f83f0, 0x2047f60, 0x8bbb410,
        0x8e49e38, 0x70f5220, 0x8b94f88, 0x8b94ff8, 0x8a04580,
        0x89fec90, 0, 0x89ff9f0, 0, 0x892c000,
    },
    {
        // 270861（4.2.2.13，Intel/x86_64）：菜单构建 0x20a70d0（由 0x1f14540 / 0x1f1c9f0 调用）。
        // 主列表虚表 0x89f2580、备用列表虚表 0x89ed9f0，文字虚表 0x89ecc90（+0x1f8 为 0x25b2fc0）。
        // 描述符槽 0x8ba9360 值 0x912b0d0；字段偏移与 270860 一致。
        "270861",
        0x20a70d0, 0x24afbe0, 0x7117660, 0x7775f20, 0x7771fd0,
        0x7694290, 0x78e6cb4, 0x78e6c96, 0x7630960, 0,
        0x16530, 0, 0, 0, 0, 0, 0x25b2fc0, 0x23fff0,
        0x11288d0, 0x9f560, 0x78e7290, 0x204ba00, 0x8ba9360,
        0x8e37038, 0x70e4220, 0x8b82ed8, 0x8b82f48, 0x89f2580,
        0x89ecc90, 0, 0x89ed9f0, 0, 0x891a000,
    },
#else
    {
        "270627",
        0x19acc00, 0x1cd3970, 0x5e04b4c, 0x63f9dbc, 0x63f5e78,
        0x6312598, 0x6532650, 0x6532614, 0x62bb698, 0x20b330,
        0x1604c, 0x18004, 0x18170, 0x17ed6d8,
        0x3c26774, 0x19ab240, 0x1db7b10, 0x1ce6b0,
        0xdafcec, 0x97ce0, 0x6533208, 0x191edf0, 0x84be808,
        0x872da00, 0x5dd43b4, 0x849b398, 0x849b418, 0x8330540,
        0x832aec8, 0, 0x832bb78, 0, 0x827c000,
    },
    {
        // 270691（4.2.1.99）：菜单构建 0x19d3a40（由 0x1860a44 / 0x1868344 调用）。
        // 主列表虚表 0x86978e8、备用列表 0x8692ed8，+0x258 都对 +0x268 做同一对 dynamic_cast。
        // 文字虚表 0x8692228 的 +0x1f8 是 0x1e396e0。描述符槽 0x882a2a0 的值是 0x8d89240。
        // 字段偏移沿用 270690，没有逐项重走。表情虚表仍是 0。
        // infoDestroy 0x1e3f30：先释放 +0x30 的 shared_ptr 向量，再按 0x38
        // 步长销毁 +0x18 的评论记录向量（每条释放 +0x18 与 +0 两个字符串），
        // 最后释放 +0 的正文长字符串。序言与 270690 一致。
        "270691",
        0x19d3a40, 0x1d531f0, 0x60dce48, 0x66d2050, 0x66ce10c,
        0x65ea82c, 0x680ab90, 0x680ab54, 0x659392c, 0x2146f4,
        0x1604c, 0x18004, 0x18170, 0x1854e98,
        0x3d34ae4, 0, 0x1e396e0, 0x1e3f30,
        0xe0aaac, 0x9b420, 0x680b754, 0x197ce38, 0x882a2a0,
        0x8aa9280, 0x60ac518, 0x8804960, 0x88049d0, 0x86978e8,
        0x8692228, 0, 0x8692ed8, 0, 0x85e0000,
    },
    {
        // 270692（4.2.1.100）：菜单构建 0x19d3dc0。数据区整体比 270691 低 0x4000，
        // 代码区按段位移。描述符槽 0x88262a0 的值仍是菜单样式 0x8d85240。
        // 分配 0x680a288、带尺寸释放 0x680a24c、dynamic_cast 0x680ae4c。
        // 序言、字段偏移与 270691 一致，地址逐项按 270692 切片核对。
        "270692",
        0x19d3dc0, 0x1d53570, 0x60dce48, 0x66d17a0, 0x66cd85c,
        0x65e9f7c, 0x680a288, 0x680a24c, 0x659307c, 0x2146f4,
        0x1604c, 0x18004, 0x18170, 0x1855218,
        0x3d34e64, 0, 0x1e39a60, 0x1e3f30,
        0xe0aaac, 0x9b420, 0x680ae4c, 0x197d1b8, 0x88262a0,
        0x8aa5280, 0x60ac518, 0x8800960, 0x88009d0, 0x86938e8,
        0x868e228, 0, 0x868eed8, 0, 0x85dc000,
    },
    {
        // 270860（4.2.2.12，arm64）：菜单构建 0x1df0440（由 0x1c7e240 / 0x1c85e40 调用）。
        // 主列表虚表 0x8f633f8（+0x258=0x1d42064）、备用列表虚表 0x8f5e868（+0x258=0x1c8a944），
        // 控制器仍在 +0x268，同一对 typeinfo 0x90f3d30 / 0x90f3da0。
        // 文字虚表 0x8f5db08 的 +0x1f8 为 0x22941b0，片段仍在 +0x3a8/+0x3b0。
        // 描述符槽 0x911a320 的值为 0x9699d80；QAction::staticMetaObject 为 0x93aa670。
        // 分配 0x6ece3cc、带尺寸释放 0x6ece390、dynamic_cast 0x6ecef90。
        // A/B 评论行字段均较 270692 后移 +0x30（A: 0x230/0x260；B: 0x228/0x230），模型正文仍在 +0x40。
        "270860",
        0x1df0440, 0x21a7c10, 0x678da28, 0x6dac2d4, 0x6da84c8,
        0x6cbfe18, 0x6ece3cc, 0x6ece390, 0x6c6727c, 0x6d99c0,
        0x1604c, 0x18004, 0x18170, 0x1c72b40,
        0x437bda4, 0, 0x22941b0, 0x200528,
        0xfbfe2c, 0x9b5e0, 0x6ecef90, 0x1d99bdc, 0x911a320,
        0x93aa670, 0x675afa4, 0x90f3d30, 0x90f3da0, 0x8f633f8,
        0x8f5db08, 0, 0x8f5e868, 0, 0x8e8c000,
    },
    {
        // 270861（4.2.2.13，arm64）：菜单构建 0x1df3380（由 0x1c81180 / 0x1c88d80 调用）。
        // 主列表虚表 0x8f4b3f8（+0x258=0x1d44fa4）、备用列表虚表 0x8f46868（+0x258=0x1c8d884），
        // 控制器仍在 +0x268，同一对 typeinfo 0x90dbc80 / 0x90dbcf0。
        // 文字虚表 0x8f45b08 的 +0x1f8 为 0x22971b0，片段仍在 +0x3a8/+0x3b0。
        // 描述符槽 0x9102270 的值为 0x9681c20；QAction::staticMetaObject 为 0x9391880。
        "270861",
        0x1df3380, 0x21aac10, 0x677da28, 0x6d9c154, 0x6d98348,
        0x6cafe18, 0x6ebe24c, 0x6ebe210, 0x6c5727c, 0x6d9a40,
        0x1604c, 0x18004, 0x18170, 0x1c75a80,
        0x437f8a4, 0, 0x22971b0, 0x2005a8,
        0xfbf46c, 0x9b5e0, 0x6ebee10, 0x1d9cb1c, 0x9102270,
        0x9391880, 0x674afa4, 0x90dbc80, 0x90dbcf0, 0x8f4b3f8,
        0x8f45b08, 0, 0x8f46868, 0, 0x8e74000,
    },
#endif
};

// 270604 的表情对象不在文字控件上，点击时只复读可见文字和模型正文。
struct CommentFields {
    const char *build;
    size_t controller;
    size_t textVector;
    size_t textVectorEnd;
    size_t layoutAWidget;
    size_t layoutAModel;
    size_t layoutBWidget;
    size_t layoutBModel;
    bool readModelText;
    bool attachEmoji;
    bool legacyTextFallback;
    size_t emojiTextOffset;
    size_t emojiText2Offset;
    size_t emojiTypeOffset;
    bool emojiOnTextWidget;
};

static const CommentFields kCommentFields[] = {
    {"270351", kControllerOffset, kTextVectorOffset, kTextVectorEndOffset,
     kLayoutAWidgetOffset, kLayoutAModelOffset, kLayoutBWidgetOffset, kLayoutBModelOffset,
     true, true, true, 0, 0, 0, false},
    {"270390", kControllerOffset, kTextVectorOffset, kTextVectorEndOffset,
     kLayoutAWidgetOffset, kLayoutAModelOffset, kLayoutBWidgetOffset, kLayoutBModelOffset,
     true, true, true, 0, 0, 0, false},
    {"270604", 0x268, 0x3a8, 0x3b0, 0x200, 0x240, 0x1f8, 0x200,
     true, false, false, 0, 0, 0, false},
    {"270690", 0x268, 0x3a8, 0x3b0, 0x200, 0x230, 0x1f8, 0x200,
     true, false, false, 0, 0, 0, false},
#if defined(__x86_64__)
    // 270416 只走可见文字控件取正文；表情附件字段尚未启用。
    {"270416", 0x240, 0x398, 0x3a0, 0x1f0, 0x230, 0x1e8, 0x1f0,
     false, false, true, 0, 0, 0, false},
    {"270627", 0x268, 0x3a8, 0x3b0, 0x200, 0x240, 0x1f8, 0x200,
     false, false, false, 0, 0, 0, false},
    {"270692", 0x268, 0x3a8, 0x3b0, 0x200, 0x230, 0x1f8, 0x200,
     false, false, false, 0, 0, 0, false},
    // 270860：A/B 评论行字段均后移 +0x30；模型正文（+0x40）已于 x86_64 反汇编核对，启用 readModelText 并在失败时回退可见文字。
    {"270860", 0x268, 0x3a8, 0x3b0, 0x230, 0x260, 0x228, 0x230,
     true, false, false, 0, 0, 0, false},
    {"270861", 0x268, 0x3a8, 0x3b0, 0x230, 0x260, 0x228, 0x230,
     true, false, false, 0, 0, 0, false},
#else
    {"270627", 0x268, 0x3a8, 0x3b0, 0x200, 0x240, 0x1f8, 0x200,
     true, false, false, 0, 0, 0, false},
    // 与 270690 同一 ABI 小版本。控制器、文本向量和 A/B 行偏移没有在 270691 上重走。
    {"270691", 0x268, 0x3a8, 0x3b0, 0x200, 0x230, 0x1f8, 0x200,
     true, false, false, 0, 0, 0, false},
    // 270692 与 270691 同一 ABI，字段偏移沿用。
    {"270692", 0x268, 0x3a8, 0x3b0, 0x200, 0x230, 0x1f8, 0x200,
     true, false, false, 0, 0, 0, false},
    // 270860（4.2.2.12）：控制器 +0x268、文本向量 +0x3a8/+0x3b0 不变；
    // A/B 评论行控件与模型字段均后移 +0x30（A: 0x230/0x260；B: 0x228/0x230）。
    {"270860", 0x268, 0x3a8, 0x3b0, 0x230, 0x260, 0x228, 0x230,
     true, false, false, 0, 0, 0, false},
    {"270861", 0x268, 0x3a8, 0x3b0, 0x230, 0x260, 0x228, 0x230,
     true, false, false, 0, 0, 0, false},
#endif
};

#if defined(__arm64__)
static const uint32_t *PrologueFor(const char *build, const uint32_t *baseline,
                                   const uint32_t *override270390,
                                   const uint32_t *override270604 = nullptr,
                                   const uint32_t *override270690 = nullptr,
                                   const uint32_t *override270691 = nullptr,
                                   const uint32_t *override270692 = nullptr,
                                   const uint32_t *override270627 = nullptr,
                                   const uint32_t *override270860 = nullptr,
                                   const uint32_t *override270861 = nullptr) {
    if (build && strcmp(build, "270861") == 0) {
        if (override270861) return override270861;
        if (override270860) return override270860;
        return override270604 ? override270604 : baseline;
    }
    if (build && strcmp(build, "270860") == 0) {
        if (override270860) return override270860;
        return override270604 ? override270604 : baseline;
    }
    if (build && strcmp(build, "270627") == 0) {
        if (override270627) return override270627;
        return override270604 ? override270604 : baseline;
    }
    if (build && strcmp(build, "270692") == 0) {
        if (override270692) return override270692;
        if (override270691) return override270691;
        if (override270604) return override270604;
        return baseline;
    }
    if (build && strcmp(build, "270691") == 0) {
        if (override270691) return override270691;
        if (override270604) return override270604;
        return baseline;
    }
    if (build && strcmp(build, "270690") == 0) {
        if (override270690) return override270690;
        if (override270604) return override270604;
        return baseline;
    }
    if (build && override270604 && strcmp(build, "270604") == 0) return override270604;
    if (build && override270390 && strcmp(build, "270390") == 0) return override270390;
    return baseline;
}
#endif

static const CommentSites *gSites = nullptr;
static const CommentFields *gFields = nullptr;
static std::atomic_bool gInstalled(false);
static std::atomic_bool gEnabled(false);
static std::atomic_bool gInFlight(false);
static std::atomic<uintptr_t> gSlide(0);
static thread_local bool gInBuilderHook = false;

#if defined(__x86_64__)
using X86BuilderFn = void *(*)(void *collect, void *arg1, void *arg2, void *arg3);
static WCRX86Hook gBuilderHook = {};
#endif

static uint8_t *gBuilderEntry = nullptr;
#if defined(__arm64__)
static uint8_t gSavedPrologue[16];
#endif
static void *gMalloc = nullptr;
static void *gFree = nullptr;
static void *gQStringFree = nullptr;
static void *gAddItem = nullptr;
static void *gInsertAction = nullptr;
static void *gMakeTitle = nullptr;
static void *gConnectCleanup = nullptr;
static void *gInfoDestroy = nullptr;
static void *gStringCopy = nullptr;
static void *gStringCopyCtor = nullptr;
static void *gStringDestroy = nullptr;
static void *gRecordAssign = nullptr;
static void *gShareRelease = nullptr;
static void *gDynCast = nullptr;
static void *gSubmit = nullptr;
static FILE *gLog = nullptr;

using MallocFn = void *(*)(size_t size);
using FreeFn = void (*)(void *pointer, size_t size);
using QStringFreeFn = void (*)(void *data, int type, int align);
using MakeTitleFn = void *(*)(const char *text, int length);
using AddItemFn = void *(*)(void *menu, void *title, void *descriptor);
using InsertActionFn = void (*)(void *menu, void *before, void *action);
using CleanupFn = void (*)(void *connection);
using InfoDestroyFn = void (*)(void *info);
using StringCopyFn = void (*)(void *dest, const void *bytes, size_t size);
using StringCopyCtorFn = void (*)(void *dest, const void *source);
using StringDestroyFn = void (*)(void *text);
using RecordAssignFn = void (*)(void *vector, void *begin, void *end, uint64_t count);
using EmojiTypeSingletonFn = void *(*)();
using EmojiTypeFn = uint32_t (*)(void *service);
using ShareReleaseFn = void (*)(void *shared);
using DynCastFn = void *(*)(void *object, void *from, void *to, int zero);
using SubmitFn = void (*)(void *service, void *moment, void *reply, void *info);

static const CommentSites *CommentSitesFor(const char *build) {
    if (!build) return nullptr;
    for (const CommentSites &sites : kCommentSites) {
        if (strcmp(sites.build, build) == 0) return &sites;
    }
    return nullptr;
}

static const CommentFields *CommentFieldsFor(const char *build) {
    if (!build) return nullptr;
    for (const CommentFields &fields : kCommentFields) {
        if (strcmp(fields.build, build) == 0) return &fields;
    }
    return nullptr;
}

static NSError *CommentError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.CommentRepeat"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"朋友圈评论复读错误"}];
}

static FILE *CommentLog(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = [@"~/Library/Logs/WCRefine" stringByExpandingTildeInPath];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"comment-repeat.log"];
        gLog = fopen(path.fileSystemRepresentation, "a");
        if (gLog) {
            const char *build = [[[NSBundle mainBundle]
                objectForInfoDictionaryKey:@"CFBundleVersion"] UTF8String];
            fprintf(gLog, "=== comment repeat session %ld build=%s ===\n",
                    (long)time(nullptr), build ? build : "?");
            fflush(gLog);
        }
    });
    return gLog;
}

static void LogLine(NSString *line) {
    if (FILE *log = CommentLog()) {
        flockfile(log);
        fprintf(log, "%s\n", line.UTF8String ?: "?");
        fflush(log);
        funlockfile(log);
    }
}

static bool SafeRead(const void *address, void *out, size_t length) {
    if (!address || !out || length == 0) return false;
    vm_size_t read = 0;
    kern_return_t result = vm_read_overwrite(mach_task_self(),
                                             reinterpret_cast<vm_address_t>(address),
                                             static_cast<vm_size_t>(length),
                                             reinterpret_cast<vm_address_t>(out),
                                             &read);
    return result == KERN_SUCCESS && read == length;
}

static bool PlausiblePointer(uintptr_t value) {
    if (value < 0x100000000ULL) return false;
    if (value > 0x00007FFFFFFFFFFFULL) return false;
    return true;
}

static uintptr_t CurrentWeChatSlide(void) {
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        const char *name = _dyld_get_image_name(index);
        if (name && strstr(name, "/Contents/Resources/wechat.dylib")) {
            return static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(index));
        }
    }
    return 0;
}

#if defined(__arm64__)
static bool VerifyEntry(uintptr_t slide, uint64_t offset, const uint32_t expected[4],
                        NSString *name, NSError **error) {
    uint8_t actual[16] = {};
    if (!SafeRead(reinterpret_cast<const void *>(slide + offset), actual, sizeof(actual))) {
        if (error) *error = CommentError([NSString stringWithFormat:@"无法读取%@", name]);
        return false;
    }
    uint8_t wanted[16] = {};
    for (int index = 0; index < 4; ++index) {
        memcpy(wanted + index * 4, &expected[index], 4);
    }
    if (memcmp(actual, wanted, sizeof(actual)) != 0) {
        NSMutableString *hex = [NSMutableString string];
        for (uint8_t byte : actual) [hex appendFormat:@"%02x", byte];
        LogLine([NSString stringWithFormat:@"install: %@ prologue %@", name, hex]);
        if (error) {
            *error = CommentError([NSString stringWithFormat:@"%@字节不匹配（当前 %@）", name, hex]);
        }
        return false;
    }
    return true;
}

#else
static bool VerifyBytes(uintptr_t slide, uint64_t offset, const uint8_t *expected, size_t length,
                        NSString *name, NSError **error) {
    uint8_t actual[32] = {};
    if (!expected || length == 0 || length > sizeof(actual) ||
        !SafeRead(reinterpret_cast<const void *>(slide + offset), actual, length)) {
        if (error) *error = CommentError([NSString stringWithFormat:@"无法读取%@", name]);
        return false;
    }
    if (memcmp(actual, expected, length) != 0) {
        NSMutableString *hex = [NSMutableString string];
        for (size_t index = 0; index < length; ++index) {
            [hex appendFormat:@"%02x", actual[index]];
        }
        LogLine([NSString stringWithFormat:@"install: %@ prologue %@", name, hex]);
        if (error) {
            *error = CommentError([NSString stringWithFormat:@"%@字节不匹配（当前 %@）", name, hex]);
        }
        return false;
    }
    return true;
}

static bool VerifyPointerSlot(uintptr_t slide, uint64_t offset, NSString *name, NSError **error) {
    uint64_t value = 0;
    if (!SafeRead(reinterpret_cast<const void *>(slide + offset), &value, sizeof(value)) ||
        !PlausiblePointer(value)) {
        if (error) *error = CommentError([NSString stringWithFormat:@"无法读取%@", name]);
        return false;
    }
    return true;
}
#endif

static bool ReadU64(const void *address, uint64_t *out) {
    return SafeRead(address, out, sizeof(*out));
}

static void ReleaseTitle(void *data) {
    if (!data || !gQStringFree) return;
    auto *ref = reinterpret_cast<std::atomic<int32_t> *>(data);
    int32_t current = ref->load(std::memory_order_acquire);
    if (current == -1) return;
    if (current != 0) {
        int32_t previous = ref->fetch_add(-1, std::memory_order_acq_rel);
        if (previous != 1) return;
    }
    reinterpret_cast<QStringFreeFn>(gQStringFree)(data, 2, 8);
}

static bool ReadI32(const void *address, int32_t *out) {
    return SafeRead(address, out, sizeof(*out));
}

static bool ObjectParent(uintptr_t object, uintptr_t *parent) {
    uint64_t dptr = 0;
    uint64_t value = 0;
    if (!ReadU64(reinterpret_cast<void *>(object + kObjectDPtrOffset), &dptr) ||
        !PlausiblePointer(dptr) ||
        !ReadU64(reinterpret_cast<void *>(dptr + kParentOffset), &value) ||
        !PlausiblePointer(value) || (value & 7) != 0) {
        return false;
    }
    *parent = static_cast<uintptr_t>(value);
    return true;
}

// 评论行的直接父级是内容容器，不是 0x2c8 的评论列表。沿父链找到列表虚表。
static bool FindCommentList(void *collect, uintptr_t slide, uintptr_t *view) {
    if (!gSites || !gFields) return false;
    uintptr_t current = reinterpret_cast<uintptr_t>(collect);
    uint64_t seen[kMaxParentWalk] = {};
    int count = 0;
    for (int depth = 0; depth < kMaxParentWalk; ++depth) {
        uintptr_t parent = 0;
        if (!ObjectParent(current, &parent) || parent == current) break;
        uint64_t vptr = 0;
        if (!ReadU64(reinterpret_cast<void *>(parent), &vptr)) break;
        if (count < kMaxParentWalk) seen[count++] = vptr;
        const bool primary = gSites->viewVptr != 0 && vptr == slide + gSites->viewVptr;
        const bool alternate = gSites->viewVptrAlt != 0 && vptr == slide + gSites->viewVptrAlt;
        if (primary || alternate) {
            uint64_t raw = 0;
            if (ReadU64(reinterpret_cast<void *>(parent + gFields->controller), &raw) &&
                PlausiblePointer(raw)) {
                *view = parent;
                return true;
            }
        }
        current = parent;
    }
    NSMutableString *line = [NSMutableString stringWithString:@"submit: comment list not found"];
    for (int index = 0; index < count; ++index) {
        const uint64_t relative = seen[index] > slide ? seen[index] - slide : seen[index];
        [line appendFormat:@" 0x%llx", (unsigned long long)relative];
    }
    LogLine(line);
    return false;
}

static bool StringEmpty(const uint8_t *text) {
    const WCRLibcppStringView view = WCRInspectLibcppString(text);
    return view.valid && view.length == 0;
}

static bool StringBytes(const uint8_t *text, const uint8_t **bytes, size_t *size) {
    if (!text || !bytes || !size) return false;
    const WCRLibcppStringView view = WCRInspectLibcppString(text);
    if (!view.valid || !view.data || view.length == 0 || view.length > (1u << 20)) return false;
    if (view.isLong && !PlausiblePointer(reinterpret_cast<uintptr_t>(view.data))) return false;
    *bytes = reinterpret_cast<const uint8_t *>(view.data);
    *size = view.length;
    return true;
}

#if defined(__arm64__)
static bool StringLayoutLooksValid(const uint8_t *text) {
    if (!text) return false;
    alignas(16) uint8_t copy[24] = {};
    if (!SafeRead(text, copy, sizeof(copy))) return false;
    const WCRLibcppStringView view = WCRInspectLibcppString(copy);
    if (!view.valid || view.length > (1u << 20)) return false;
    return !view.isLong || PlausiblePointer(reinterpret_cast<uintptr_t>(view.data));
}

#endif

static void ReleaseLongString(uint8_t *text) {
    if (!text) return;
#if defined(__x86_64__)
    if ((text[0] & 0x01u) && gFree) {
        uint64_t pointer = 0;
        uint64_t capacity = 0;
        memcpy(&pointer, text + 16, sizeof(pointer));
        memcpy(&capacity, text, sizeof(capacity));
        capacity &= ~0x1ULL;
        if (pointer != 0) {
            reinterpret_cast<FreeFn>(gFree)(reinterpret_cast<void *>(pointer), capacity);
        }
    }
#else
    if ((text[0x17] & 0x80) && gFree) {
        uint64_t pointer = 0;
        uint64_t capacity = 0;
        memcpy(&pointer, text, sizeof(pointer));
        memcpy(&capacity, text + 16, sizeof(capacity));
        capacity &= 0x7fffffffffffffffULL;
        if (pointer != 0) {
            reinterpret_cast<FreeFn>(gFree)(reinterpret_cast<void *>(pointer), capacity);
        }
    }
#endif
    memset(text, 0, 24);
}

static bool TextWidgetAt(void *collect, uintptr_t slide, size_t offset, uint64_t *widget) {
    if (!gSites) return false;
    uint64_t candidate = 0;
    uint64_t vptr = 0;
    if (!ReadU64(static_cast<uint8_t *>(collect) + offset, &candidate) ||
        !PlausiblePointer(candidate) || !ReadU64(reinterpret_cast<void *>(candidate), &vptr) ||
        vptr != slide + gSites->textVptr) {
        return false;
    }
    *widget = candidate;
    return true;
}

static bool CommentRowLayoutFor(void *collect, uintptr_t slide, CommentRowLayout *layout) {
    if (!collect || !slide || !layout || !gFields) return false;
    uint64_t widget = 0;
    if (TextWidgetAt(collect, slide, gFields->layoutAWidget, &widget)) {
        layout->widgetOffset = gFields->layoutAWidget;
        layout->modelOffset = gFields->layoutAModel;
        return true;
    }
    if (TextWidgetAt(collect, slide, gFields->layoutBWidget, &widget)) {
        layout->widgetOffset = gFields->layoutBWidget;
        layout->modelOffset = gFields->layoutBModel;
        return true;
    }
    return false;
}

// 原生右键动作直接从评论模型的 +0x40 取正文；这比从可见文字里剥昵称更稳，
// 也不会因为两套行布局的文字控件偏移不同而取空。
static bool CopyModelComment(void *collect, const CommentRowLayout &layout, uint8_t *info) {
    if (!gFields || !gFields->readModelText || !gStringCopy) return false;
    uint64_t model = 0;
    if (!ReadU64(static_cast<uint8_t *>(collect) + layout.modelOffset, &model) ||
        !PlausiblePointer(model)) {
        LogLine(@"submit: comment model missing");
        return false;
    }
    const uint8_t *modelText = reinterpret_cast<const uint8_t *>(model) + kModelTextOffset;
    alignas(16) uint8_t probe[24] = {};
    if (!SafeRead(modelText, probe, sizeof(probe))) {
        LogLine(@"submit: comment model unreadable");
        return false;
    }
    const uint8_t *bytes = nullptr;
    size_t size = 0;
    if (!StringBytes(modelText, &bytes, &size)) {
        LogLine(@"submit: comment model text empty");
        return false;
    }
    reinterpret_cast<StringCopyFn>(gStringCopy)(info, bytes, size);
    return true;
}

// 可见文字控件的虚表 +0x1f8 会把整行写成 std::string，里面含昵称。
// 调用前核对虚表、取字函数和文字片段，对不上就放弃。
static bool CopyVisibleComment(void *collect, uintptr_t slide, size_t widgetOffset, uint8_t *info) {
    uint64_t widget = 0;
    if (!ReadU64(static_cast<uint8_t *>(collect) + widgetOffset, &widget) ||
        !PlausiblePointer(widget)) {
        LogLine(@"submit: visible text missing");
        return false;
    }
    uint64_t vptr = 0;
    if (!gSites || !ReadU64(reinterpret_cast<void *>(widget), &vptr) || vptr != slide + gSites->textVptr) {
        LogLine(@"submit: visible text type mismatch");
        return false;
    }
    if (!gFields
#if defined(__x86_64__)
        || !VerifyBytes(slide, gSites->textGetter,
                        strcmp(gSites->build, "270416") == 0 ? kX86TextGetterPrologue : kX86TextGetter421,
                        sizeof(kX86TextGetterPrologue), @"可见评论文字", nullptr)
#else
        || !VerifyEntry(slide, gSites->textGetter,
                        PrologueFor(gSites->build, kTextGetterPrologue, nullptr, kTextGetterPrologue270604),
                        @"可见评论文字", nullptr)
#endif
    ) {
        LogLine(@"submit: visible text getter changed");
        return false;
    }
    uint64_t method = 0;
    if (!ReadU64(reinterpret_cast<void *>(vptr + kTextGetterSlot), &method) ||
        method != slide + gSites->textGetter) {
        LogLine(@"submit: visible text getter mismatch");
        return false;
    }
    uint64_t begin = 0;
    uint64_t end = 0;
    if (!ReadU64(reinterpret_cast<void *>(widget + gFields->textVector), &begin) ||
        !ReadU64(reinterpret_cast<void *>(widget + gFields->textVectorEnd), &end) ||
        !PlausiblePointer(begin) || end <= begin) {
        LogLine(@"submit: visible text runs empty");
        return false;
    }
    uint64_t run = 0;
    if (!ReadU64(reinterpret_cast<void *>(begin), &run) || !PlausiblePointer(run)) {
        LogLine(@"submit: visible text run missing");
        return false;
    }
    uint64_t runVptr = 0;
    if (!ReadU64(reinterpret_cast<void *>(run), &runVptr) || !PlausiblePointer(runVptr)) {
        LogLine(@"submit: visible text run type missing");
        return false;
    }
    uint64_t inner = 0;
    if (!ReadU64(reinterpret_cast<void *>(runVptr + kTextRunMethod), &inner) ||
        !PlausiblePointer(inner)) {
        LogLine(@"submit: visible text run method missing");
        return false;
    }
    WCRCommentRepeatWidgetText(info, reinterpret_cast<void *>(widget));
    return true;
}

// 评论行显示成「昵称：正文」。全角冒号前面是名字，复读只发送后面的正文。
// 冒号后多出来的一个空格是展示分隔，不属于评论。
static void StripDisplayedName(uint8_t *text) {
    if (!text || !gStringCopy) return;
    const WCRLibcppStringView view = WCRInspectLibcppString(text);
    if (!view.valid || !view.data || view.length < 3 || view.length > (1u << 20)) return;
    const uint8_t *bytes = reinterpret_cast<const uint8_t *>(view.data);
    const size_t size = view.length;
    static const uint8_t kNameSeparator[] = {0xef, 0xbc, 0x9a};
    size_t skip = 0;
    bool found = false;
    for (size_t index = 0; index + 3 <= size; ++index) {
        if (memcmp(bytes + index, kNameSeparator, 3) != 0) continue;
        skip = index + 3;
        found = true;
        break;
    }
    if (!found || skip > size) return;
    if (skip < size && bytes[skip] == ' ') skip += 1;
    alignas(16) uint8_t trimmed[24] = {};
    reinterpret_cast<StringCopyFn>(gStringCopy)(trimmed, bytes + skip, size - skip);
    ReleaseLongString(text);
    memcpy(text, trimmed, sizeof(trimmed));
}

#if defined(__arm64__)
static void DestroyRecord(uint8_t *record) {
    ReleaseLongString(record + kInfoTextBytes);
    if (gStringDestroy) {
        reinterpret_cast<StringDestroyFn>(gStringDestroy)(record);
    } else {
        ReleaseLongString(record);
    }
}

// 270351 / 270390：评论模型在文字控件 +0x9f8，表情在 +0xd8。
// 270604 不走这里。0x17e9abc 的两段字符串在另一个对象的 +0x200 / +0x218。
static bool AttachEmojiFromTextWidget(void *collect, uintptr_t slide, size_t widgetOffset,
                                       uint8_t *info) {
    if (!gFields || !gFields->emojiOnTextWidget || !gStringCopyCtor || !gStringDestroy ||
        !gRecordAssign || !gSites) {
        return false;
    }
    uint64_t widget = 0;
    if (!ReadU64(static_cast<uint8_t *>(collect) + widgetOffset, &widget) ||
        !PlausiblePointer(widget)) {
        return false;
    }
    uint64_t widgetVptr = 0;
    if (!ReadU64(reinterpret_cast<void *>(widget), &widgetVptr) ||
        widgetVptr != slide + gSites->textVptr) {
        return false;
    }
    const uint8_t *base = reinterpret_cast<const uint8_t *>(widget);
    if (!StringLayoutLooksValid(base + gFields->emojiTextOffset) ||
        !StringLayoutLooksValid(base + gFields->emojiText2Offset)) {
        LogLine(@"submit: widget emoji string layout mismatch");
        return false;
    }
    if (!VerifyEntry(slide, gSites->stringCopyCtor, kStringCopyCtorPrologue, @"表情字符串复制", nullptr) ||
        !VerifyEntry(slide, gSites->stringDestroy, kStringDestroyPrologue, @"表情字符串释放", nullptr) ||
        !VerifyEntry(slide, gSites->recordAssign,
                     PrologueFor(gSites->build, kRecordAssignPrologue, nullptr, kRecordAssignPrologue270604),
                     @"表情记录写入", nullptr)) {
        LogLine(@"submit: widget emoji entry changed");
        return false;
    }

    alignas(16) uint8_t record[kRecordBytes] = {};
    bool copied = false;
    try {
        reinterpret_cast<StringCopyCtorFn>(gStringCopyCtor)(
            record, const_cast<uint8_t *>(base + gFields->emojiTextOffset));
        copied = true;
        reinterpret_cast<StringCopyCtorFn>(gStringCopyCtor)(
            record + kInfoTextBytes, const_cast<uint8_t *>(base + gFields->emojiText2Offset));
        uint32_t type = 0;
        if (!SafeRead(base + gFields->emojiTypeOffset, &type, sizeof(type))) {
            DestroyRecord(record);
            return false;
        }
        memcpy(record + kRecordTypeOffset, &type, sizeof(type));
        if (StringEmpty(record + kInfoTextBytes)) {
            DestroyRecord(record);
            LogLine(@"submit: widget emoji record incomplete");
            return false;
        }
        reinterpret_cast<RecordAssignFn>(gRecordAssign)(
            info + kInfoRecordOffset, record, record + kRecordBytes, 1);
        DestroyRecord(record);
        copied = false;
    } catch (...) {
        if (copied) DestroyRecord(record);
        LogLine(@"submit: widget emoji copy threw");
        return false;
    }
    LogLine(@"submit: widget emoji attached");
    return true;
}

static bool AttachEmoji(void *collect, uintptr_t slide, size_t widgetOffset, uint8_t *info) {
    if (!gFields || !gFields->attachEmoji) return false;
    if (gFields->emojiOnTextWidget) {
        return AttachEmojiFromTextWidget(collect, slide, widgetOffset, info);
    }
    if (!gSites || (gSites->emojiVptr == 0 && gSites->emojiVptrAlt == 0)) return false;
    if (!gStringCopyCtor || !gStringDestroy || !gRecordAssign) return false;
    uint64_t widget = 0;
    if (!ReadU64(static_cast<uint8_t *>(collect) + widgetOffset, &widget) ||
        !PlausiblePointer(widget)) {
        return false;
    }
    uint64_t widgetVptr = 0;
    if (!gSites || !ReadU64(reinterpret_cast<void *>(widget), &widgetVptr) ||
        widgetVptr != slide + gSites->textVptr) {
        return false;
    }
    uint8_t *comment = reinterpret_cast<uint8_t *>(widget) + kCommentModelOffset;
    uint64_t emoji = 0;
    uint64_t control = 0;
    if (!ReadU64(comment + kEmojiPointerOffset, &emoji) ||
        !ReadU64(comment + kEmojiPointerOffset + 8, &control) ||
        emoji == 0 || control == 0 || !PlausiblePointer(emoji)) {
        return false;
    }
    uint64_t emojiVptr = 0;
    if (!ReadU64(reinterpret_cast<void *>(emoji), &emojiVptr) ||
        (emojiVptr != slide + gSites->emojiVptr && emojiVptr != slide + gSites->emojiVptrAlt)) {
        unsigned long long seen = 0;
        if (emojiVptr >= slide) seen = emojiVptr - slide;
        LogLine([NSString stringWithFormat:@"submit: emoji type mismatch %llx", seen]);
        return false;
    }
    if (emojiVptr == slide + gSites->emojiVptrAlt) LogLine(@"submit: emoji alternate type");
    if (!StringLayoutLooksValid(reinterpret_cast<const uint8_t *>(emoji) + kEmojiStringOffset) ||
        !StringLayoutLooksValid(reinterpret_cast<const uint8_t *>(emoji) + kEmojiString2Offset)) {
        LogLine(@"submit: emoji string layout mismatch");
        return false;
    }
    if (!VerifyEntry(slide, gSites->stringCopyCtor, kStringCopyCtorPrologue, @"表情字符串复制", nullptr) ||
        !VerifyEntry(slide, gSites->stringDestroy, kStringDestroyPrologue, @"表情字符串释放", nullptr) ||
        !VerifyEntry(slide, gSites->recordAssign,
                     PrologueFor(gSites->build, kRecordAssignPrologue, nullptr, kRecordAssignPrologue270604),
                     @"表情记录写入", nullptr) ||
        !VerifyEntry(slide, gSites->emojiTypeGetter,
                     PrologueFor(gSites->build, kEmojiTypeGetterPrologue, kEmojiTypeGetterPrologue270390,
                                 kEmojiTypeGetterPrologue270604, kEmojiTypeGetterPrologue270690,
                                 kEmojiTypeGetterPrologue270691, kEmojiTypeGetterPrologue270692,
                                 kEmojiTypeGetterPrologue270627, kEmojiTypeGetterPrologue270860,
                                 kEmojiTypeGetterPrologue270861),
                     @"表情类型", nullptr)) {
        LogLine(@"submit: emoji entry changed");
        return false;
    }

    void *service = reinterpret_cast<EmojiTypeSingletonFn>(slide + gSites->emojiTypeGetter)();
    if (!PlausiblePointer(reinterpret_cast<uintptr_t>(service))) {
        LogLine(@"submit: emoji type missing");
        return false;
    }
    uint64_t serviceVptr = 0;
    uint64_t typeMethod = 0;
    if (!ReadU64(service, &serviceVptr) || !PlausiblePointer(serviceVptr) ||
        !ReadU64(reinterpret_cast<void *>(serviceVptr + kEmojiTypeSlot), &typeMethod) ||
        typeMethod < slide || typeMethod >= slide + gSites->imageLimit) {
        LogLine(@"submit: emoji type missing");
        return false;
    }
    uint32_t type = reinterpret_cast<EmojiTypeFn>(typeMethod)(service);

    alignas(16) uint8_t record[kRecordBytes] = {};
    bool copied = false;
    try {
        reinterpret_cast<StringCopyCtorFn>(gStringCopyCtor)(
            record, reinterpret_cast<void *>(emoji + kEmojiStringOffset));
        copied = true;
        reinterpret_cast<StringCopyCtorFn>(gStringCopyCtor)(
            record + kInfoTextBytes, reinterpret_cast<void *>(emoji + kEmojiString2Offset));
        memcpy(record + kRecordTypeOffset, &type, sizeof(type));
        if (StringEmpty(record + kInfoTextBytes)) {
            DestroyRecord(record);
            LogLine(@"submit: emoji record incomplete");
            return false;
        }
        reinterpret_cast<RecordAssignFn>(gRecordAssign)(
            info + kInfoRecordOffset, record, record + kRecordBytes, 1);
        DestroyRecord(record);
        copied = false;
    } catch (...) {
        if (copied) DestroyRecord(record);
        LogLine(@"submit: emoji copy threw");
        return false;
    }
    LogLine(@"submit: emoji attached");
    return true;
}
#endif

static void SubmitComment(void *collect) {
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    if (!slide || !gSubmit || !gDynCast || !gInfoDestroy || !gShareRelease) {
        LogLine(@"submit: skipped missing send entry");
        return;
    }
    if (!gSites
#if defined(__x86_64__)
        || !VerifyBytes(slide, gSites->submit, kX86SubmitPrologue, sizeof(kX86SubmitPrologue),
                        @"评论发送入口", nullptr)
#else
        || !VerifyEntry(slide, gSites->submit, kSubmitPrologue, @"评论发送入口", nullptr)
#endif
    ) {
        LogLine(@"submit: native send entry changed; skipped");
        return;
    }

    uintptr_t view = 0;
    if (!FindCommentList(collect, slide, &view)) return;

    uint64_t raw = 0;
    if (!gFields ||
        !ReadU64(reinterpret_cast<void *>(view + gFields->controller), &raw) ||
        !PlausiblePointer(raw)) {
        LogLine(@"submit: controller missing");
        return;
    }
    void *controller = reinterpret_cast<DynCastFn>(gDynCast)(
        reinterpret_cast<void *>(raw),
        reinterpret_cast<void *>(slide + gSites->typeInfoA),
        reinterpret_cast<void *>(slide + gSites->typeInfoB),
        0);
    if (!controller) {
        LogLine(@"submit: controller cast failed");
        return;
    }

    alignas(16) uint8_t moment[16] = {};
    WCRCommentRepeatShareCopy(moment, controller);
    uint64_t momentObject = 0;
    memcpy(&momentObject, moment, sizeof(momentObject));
    if (momentObject == 0) {
        reinterpret_cast<ShareReleaseFn>(gShareRelease)(moment);
        LogLine(@"submit: moment missing");
        return;
    }

    CommentRowLayout layout = {};
    const bool hasLayout = CommentRowLayoutFor(collect, slide, &layout);
    if (!hasLayout) LogLine(@"submit: comment row layout unknown");

    alignas(16) uint8_t info[kInfoBytes] = {};
    bool copiedText = false;
    if (hasLayout) {
        copiedText = CopyModelComment(collect, layout, info);
        if (!copiedText) {
            ReleaseLongString(info);
            copiedText = CopyVisibleComment(collect, slide, layout.widgetOffset, info) &&
                         !StringEmpty(info);
            if (copiedText) StripDisplayedName(info);
        }
    } else if (gFields && gFields->legacyTextFallback) {
        copiedText = CopyVisibleComment(collect, slide, kVisibleTextOffset, info) &&
                     !StringEmpty(info);
        if (copiedText) StripDisplayedName(info);
    }
    if (!copiedText && !hasLayout && gFields && gFields->legacyTextFallback) {
        ReleaseLongString(info);
        uint64_t textObject = 0;
        if (!ReadU64(static_cast<uint8_t *>(collect) + kTextObjectOffset, &textObject) ||
            !PlausiblePointer(textObject)) {
            LogLine(@"submit: comment text object missing");
        } else {
            alignas(16) uint8_t qstring[8] = {};
            WCRCommentRepeatTextQ(qstring, reinterpret_cast<void *>(textObject));
            uint64_t textData = 0;
            memcpy(&textData, qstring, sizeof(textData));
            if (!PlausiblePointer(textData)) {
                LogLine(@"submit: comment text missing");
            } else {
                WCRCommentRepeatStringFromQ(info, qstring);
                ReleaseTitle(reinterpret_cast<void *>(textData));
            }
        }
    }
    bool emoji = false;
#if defined(__arm64__)
    // 纯表情图片的可见文字只剩昵称。剥掉昵称后正文为空，表情记录还在就可以发送。
    emoji = AttachEmoji(collect, slide, hasLayout ? layout.widgetOffset : kVisibleTextOffset, info);
#endif
    if (StringEmpty(info) && !emoji) {
        reinterpret_cast<InfoDestroyFn>(gInfoDestroy)(info);
        reinterpret_cast<ShareReleaseFn>(gShareRelease)(moment);
        LogLine(@"submit: empty comment");
        return;
    }

    // 两个 0 是空 shared_ptr。发送函数会读这块内存；传空指针会崩。
    // 空回复目标把文字发成这条朋友圈下的新评论。
    alignas(16) uint8_t reply[16] = {};
    bool submitted = false;
    try {
        reinterpret_cast<SubmitFn>(gSubmit)(reinterpret_cast<void *>(view), moment, reply, info);
        submitted = true;
    } catch (...) {
        LogLine(@"submit: native call threw");
    }
    reinterpret_cast<InfoDestroyFn>(gInfoDestroy)(info);
    reinterpret_cast<ShareReleaseFn>(gShareRelease)(moment);
    if (submitted) LogLine(@"submit: ok");
}

static void HandleSlot(int op, void *slot) {
    if (op == 1) {
        if (!gEnabled.load(std::memory_order_acquire) || !gInstalled.load() || !slot) return;
        if (![NSThread isMainThread]) {
            LogLine(@"invoke: ignored off-main-thread click");
            return;
        }
        if (gInFlight.exchange(true)) return;
        void *collect = nullptr;
        memcpy(&collect, static_cast<uint8_t *>(slot) + 0x10, sizeof(collect));
        if (!collect) {
            gInFlight.store(false);
            return;
        }
        @try {
            try {
                SubmitComment(collect);
            } catch (...) {
                LogLine(@"invoke: native call threw");
            }
        } @catch (NSException *) {
            LogLine(@"invoke: exception");
        }
        gInFlight.store(false);
        return;
    }
    if (op == 0 && slot && gFree) {
        reinterpret_cast<FreeFn>(gFree)(slot, kSlotBytes);
    }
}

// 0x1f99618 只追加。AI 解读在本钩子返回后才加入，所以这里把新动作移到下标 0。
static void MoveRepeatFirst(void *menu, void *action) {
    if (!gInsertAction || !menu || !action) return;
    uint64_t dptr = 0;
    uint64_t list = 0;
    if (!ReadU64(static_cast<uint8_t *>(menu) + kObjectDPtrOffset, &dptr) ||
        !PlausiblePointer(dptr) ||
        !ReadU64(reinterpret_cast<void *>(dptr + kActionsOffset), &list) ||
        !PlausiblePointer(list)) {
        LogLine(@"append: menu actions unreadable");
        return;
    }
    int32_t begin = 0;
    int32_t end = 0;
    if (!ReadI32(reinterpret_cast<void *>(list + 8), &begin) ||
        !ReadI32(reinterpret_cast<void *>(list + 12), &end) ||
        begin < 0 || end <= begin || end - begin > kMaxMenuActions) {
        LogLine(@"append: menu action count rejected");
        return;
    }
    uint64_t first = 0;
    const uintptr_t slot = list + 0x10 + static_cast<uintptr_t>(begin) * 8;
    if (!ReadU64(reinterpret_cast<void *>(slot), &first) || !PlausiblePointer(first)) {
        LogLine(@"append: first menu action unreadable");
        return;
    }
    if (reinterpret_cast<void *>(first) == action) return;
    reinterpret_cast<InsertActionFn>(gInsertAction)(menu, reinterpret_cast<void *>(first), action);
    LogLine(@"append: repeat item moved first");
}

static void AppendRepeatItem(void *collect, void *menu) {
    if (!collect || !menu || !gAddItem || !gMakeTitle || !gMalloc || !gFree) return;
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    if (!slide) return;

    uint64_t descriptor = 0;
    if (!gSites || !ReadU64(reinterpret_cast<void *>(slide + gSites->descriptorSlot), &descriptor) ||
        !PlausiblePointer(descriptor)) {
        LogLine(@"append: menu descriptor missing");
        return;
    }

    static const char titleBytes[] = "复读";
    void *title = reinterpret_cast<MakeTitleFn>(gMakeTitle)(titleBytes, -1);
    if (!title) {
        LogLine(@"append: title factory returned null");
        return;
    }
    void *qstring = title;
    void *action = reinterpret_cast<AddItemFn>(gAddItem)(menu, &qstring, reinterpret_cast<void *>(descriptor));
    ReleaseTitle(qstring);
    if (!action) {
        LogLine(@"append: native item was rejected");
        return;
    }
    MoveRepeatFirst(menu, action);

    void *slot = reinterpret_cast<MallocFn>(gMalloc)(kSlotBytes);
    if (!slot) {
        LogLine(@"append: slot allocation failed");
        return;
    }
    memset(slot, 0, kSlotBytes);
    uint32_t flag = 1;
    void *function = reinterpret_cast<void *>(&WCRCommentRepeatSlot);
    memcpy(slot, &flag, sizeof(flag));
    memcpy(static_cast<uint8_t *>(slot) + 8, &function, sizeof(function));
    memcpy(static_cast<uint8_t *>(slot) + 0x10, &collect, sizeof(collect));

    uint64_t methodPair[2] = {slide + gSites->triggered, 0};
    alignas(16) uint8_t connection[16] = {};
    WCRCommentRepeatConnect(action, methodPair, menu, slot,
                            reinterpret_cast<void *>(slide + gSites->actionQMeta),
                            connection);
    if (gConnectCleanup) {
        reinterpret_cast<CleanupFn>(gConnectCleanup)(connection);
    }
    LogLine(@"append: repeat item added");
}

#if defined(__x86_64__)
static void *WCRCommentRepeatBuilderHookX86(void *collect, void *arg1,
                                            void *arg2, void *arg3) {
    auto original = gBuilderHook.original<X86BuilderFn>();
    if (!original) return nullptr;
    void *menu = original(collect, arg1, arg2, arg3);
    if (menu) WCRCommentRepeatBuilderHook(collect, menu);
    return menu;
}
#endif

}  // namespace

extern "C" void WCRCommentRepeatSlot(int op, void *slot) {
    HandleSlot(op, slot);
}

extern "C" void WCRCommentRepeatBuilderHook(void *collect, void *menu) {
    if (!gEnabled.load(std::memory_order_acquire) || !collect || !menu) return;
    if (gInBuilderHook) return;
    gInBuilderHook = true;
    @try {
        try {
            AppendRepeatItem(collect, menu);
        } catch (...) {
            LogLine(@"append: native allocation failed");
        }
    } @catch (NSException *) {
        LogLine(@"append: exception");
    }
    gInBuilderHook = false;
}

/// x0 = 目标 std::string，x1 = 可见文字控件。虚表 +0x1f8 从 x8 取目标地址。
#if defined(__arm64__)
__attribute__((naked)) extern "C" void WCRCommentRepeatWidgetText(void *dest, void *widget) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-16]!\n"
        "mov x8, x0\n"
        "mov x0, x1\n"
        "ldr x9, [x0]\n"
        "ldr x9, [x9, #0x1f8]\n"
        "blr x9\n"
        "ldp x29, x30, [sp], #16\n"
        "ret\n");
}
/// x0 = 目标 QString，x1 = 行上的文本对象。0x1bfbc58 从 x8 取目标地址。
__attribute__((naked)) extern "C" void WCRCommentRepeatTextQ(void *dest, void *textObject) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-16]!\n"
        "mov x8, x0\n"
        "mov x0, x1\n"
        "adrp x16, _gWCRCommentRepeatTextQ@PAGE\n"
        "ldr x16, [x16, _gWCRCommentRepeatTextQ@PAGEOFF]\n"
        "blr x16\n"
        "ldp x29, x30, [sp], #16\n"
        "ret\n");
}

/// x0 = 目标 std::string，x1 = QString*。0x20d820 从 x8 取目标地址。
__attribute__((naked)) extern "C" void WCRCommentRepeatStringFromQ(void *dest, void *qstring) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-16]!\n"
        "mov x8, x0\n"
        "mov x0, x1\n"
        "adrp x16, _gWCRCommentRepeatStringFromQ@PAGE\n"
        "ldr x16, [x16, _gWCRCommentRepeatStringFromQ@PAGEOFF]\n"
        "blr x16\n"
        "ldp x29, x30, [sp], #16\n"
        "ret\n");
}

/// x0 = 目标 shared_ptr，x1 = controller。0xf0f1f4 从 x8 取目标，并复制 controller+0x10。
__attribute__((naked)) extern "C" void WCRCommentRepeatShareCopy(void *dest, void *controller) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-16]!\n"
        "mov x8, x0\n"
        "mov x0, x1\n"
        "adrp x16, _gWCRCommentRepeatShareCopy@PAGE\n"
        "ldr x16, [x16, _gWCRCommentRepeatShareCopy@PAGEOFF]\n"
        "blr x16\n"
        "ldp x29, x30, [sp], #16\n"
        "ret\n");
}

/// x8 是连接临时对象。调用后要用 0x7144ac4 把它释放掉，连接本身留在菜单项上。
__attribute__((naked)) extern "C" void WCRCommentRepeatConnect(
    void *action, void *methodPair, void *menu, void *slot, void *qmeta, void *connection) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-16]!\n"
        "mov x8, x5\n"
        "mov x7, x4\n"
        "mov x4, x3\n"
        "mov x3, xzr\n"
        "mov w5, wzr\n"
        "mov x6, xzr\n"
        "adrp x16, _gWCRCommentRepeatConnectFn@PAGE\n"
        "ldr x16, [x16, _gWCRCommentRepeatConnectFn@PAGEOFF]\n"
        "blr x16\n"
        "ldp x29, x30, [sp], #16\n"
        "ret\n");
}

/// 原函数把菜单放在 x0 里返回。先跑完原函数，再追加，然后把同一个菜单交回去。
__attribute__((naked)) extern "C" void WCRCommentRepeatBuilderStub(void) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-128]!\n"
        "stp x0, x1, [sp, #16]\n"
        "stp x2, x3, [sp, #32]\n"
        "stp x4, x5, [sp, #48]\n"
        "stp x6, x7, [sp, #64]\n"
        "str x8, [sp, #80]\n"
        "adrp x16, _gWCRCommentRepeatTrampoline@PAGE\n"
        "ldr x16, [x16, _gWCRCommentRepeatTrampoline@PAGEOFF]\n"
        "blr x16\n"
        "str x0, [sp, #96]\n"
        "ldr x0, [sp, #16]\n"
        "ldr x1, [sp, #96]\n"
        "bl _WCRCommentRepeatBuilderHook\n"
        "ldr x0, [sp, #96]\n"
        "ldp x29, x30, [sp], #128\n"
        "ret\n");
}
#endif

#if defined(__x86_64__)
using WidgetTextFn = void (*)(void *dest, void *widget);
using ShareCopyFn = void (*)(void *dest, void *controller);
using ConnectFn = void *(*)(void *connectionOut, void *action, void *methodPair,
                            void *menu, void *unused0, void *slot,
                            void *unused1, void *unused2, void *qmeta);

extern "C" void WCRCommentRepeatWidgetText(void *dest, void *widget) {
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    if (!gSites || !slide || !widget) return;
    reinterpret_cast<WidgetTextFn>(slide + gSites->textGetter)(dest, widget);
}

extern "C" void WCRCommentRepeatTextQ(void *, void *) {}
extern "C" void WCRCommentRepeatStringFromQ(void *, void *) {}

extern "C" void WCRCommentRepeatShareCopy(void *dest, void *controller) {
    if (!gWCRCommentRepeatShareCopy) return;
    reinterpret_cast<ShareCopyFn>(gWCRCommentRepeatShareCopy)(dest, controller);
}

extern "C" void WCRCommentRepeatConnect(void *action, void *methodPair, void *menu,
                                        void *slot, void *qmeta, void *connection) {
    if (!gWCRCommentRepeatConnectFn) return;
    reinterpret_cast<ConnectFn>(gWCRCommentRepeatConnectFn)(
        connection, action, methodPair, menu, nullptr, slot,
        nullptr, nullptr, qmeta);
}
#endif

static void LoadRuntimePointers(uintptr_t slide) {
    gSlide.store(slide);
    gMalloc = reinterpret_cast<void *>(slide + gSites->malloc);
    gFree = reinterpret_cast<void *>(slide + gSites->free);
    gQStringFree = reinterpret_cast<void *>(slide + gSites->qstringFree);
    gAddItem = reinterpret_cast<void *>(slide + gSites->addItem);
    gInsertAction = reinterpret_cast<void *>(slide + gSites->insertAction);
    gMakeTitle = reinterpret_cast<void *>(slide + gSites->makeTitle);
    gConnectCleanup = reinterpret_cast<void *>(slide + gSites->connectCleanup);
    gInfoDestroy = reinterpret_cast<void *>(slide + gSites->infoDestroy);
    gStringCopy = reinterpret_cast<void *>(slide + gSites->stringCopy);
    gStringCopyCtor =
        gSites->stringCopyCtor ? reinterpret_cast<void *>(slide + gSites->stringCopyCtor) : nullptr;
    gStringDestroy =
        gSites->stringDestroy ? reinterpret_cast<void *>(slide + gSites->stringDestroy) : nullptr;
    gRecordAssign = gSites->recordAssign ? reinterpret_cast<void *>(slide + gSites->recordAssign) : nullptr;
    gShareRelease = reinterpret_cast<void *>(slide + gSites->shareRelease);
    gDynCast = reinterpret_cast<void *>(slide + gSites->dynCast);
    gSubmit = reinterpret_cast<void *>(slide + gSites->submit);
    gWCRCommentRepeatStringFromQ =
        gSites->stringFromQ ? reinterpret_cast<void *>(slide + gSites->stringFromQ) : nullptr;
    gWCRCommentRepeatTextQ =
        gSites->textQString ? reinterpret_cast<void *>(slide + gSites->textQString) : nullptr;
    gWCRCommentRepeatShareCopy = reinterpret_cast<void *>(slide + gSites->shareCopy);
    gWCRCommentRepeatConnectFn = reinterpret_cast<void *>(slide + gSites->connect);
}

#if defined(__x86_64__)
static bool VerifyX86CommentSites(uintptr_t slide, NSError **error) {
    const bool appStore = strcmp(gSites->build, "270627") == 0;
    const bool build270692 = strcmp(gSites->build, "270692") == 0;
    const bool build270860 = strcmp(gSites->build, "270860") == 0;
    const bool build270861 = strcmp(gSites->build, "270861") == 0;
    if (appStore || build270692 || build270860 || build270861) {
        const uint8_t insert[] = {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56,
                                  0x41, 0x54, 0x53, 0x48, 0x83, 0xec, 0x30, 0x48, 0x85, 0xd2};
        const uint8_t cleanup421[] = {0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x8b, 0x1f,
                                      0x48, 0x85, 0xdb, 0x74, 0x5a, 0xf0, 0xff, 0x4b, 0x48};
        const uint8_t cleanup270860[] = {0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x8b, 0x1f,
                                         0x48, 0x85, 0xdb, 0x74, 0x59, 0xf0, 0xff, 0x4b, 0x48};
        const uint8_t title[] = {0x55, 0x48, 0x89, 0xe5, 0x53, 0x50, 0x48, 0x89,
                                 0xfb, 0x48, 0x85, 0xff, 0x0f, 0x94, 0xc0, 0x83};
        const uint8_t stringCopy[] = {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56,
                                      0x41, 0x54, 0x53, 0x48, 0x83, 0xfa, 0xf7, 0x73};
        const uint8_t freeStringStore[] = {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8d, 0x05, 0xad,
                                           0xca, 0x90, 0x01, 0x48, 0x39, 0xc7, 0x74, 0x06};
        const uint8_t freeStringWeb[] = {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8d, 0x05, 0x2d,
                                         0xd6, 0x97, 0x01, 0x48, 0x39, 0xc7, 0x74, 0x06};
        const uint8_t freeString270860[] = {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8d, 0x05, 0x1d,
                                            0x9d, 0xa9, 0x01, 0x48, 0x39, 0xc7, 0x74, 0x06};
        const uint8_t freeString270861[] = {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8d, 0x05, 0x9d,
                                            0x7b, 0xa9, 0x01, 0x48, 0x39, 0xc7, 0x74, 0x06};
        const uint8_t storeStubs[][6] = {{0xff, 0x25, 0x96, 0x42, 0x3f, 1},
                                         {0xff, 0x25, 0x8c, 0x42, 0x3f, 1},
                                         {0xff, 0x25, 0x88, 0x44, 0x3f, 1}};
        const uint8_t webStubs[][6] = {{0xff, 0x25, 0xc6, 0x38, 0x46, 1},
                                       {0xff, 0x25, 0xbc, 0x38, 0x46, 1},
                                       {0xff, 0x25, 0xba, 0x3a, 0x46, 1}};
        const uint8_t stubs270860[][6] = {{0xff, 0x25, 0x16, 0xf2, 0x58, 1},
                                          {0xff, 0x25, 0x0c, 0xf2, 0x58, 1},
                                          {0xff, 0x25, 0x0a, 0xf4, 0x58, 1}};
        const uint8_t stubs270861[][6] = {{0xff, 0x25, 0x76, 0xd3, 0x58, 1},
                                          {0xff, 0x25, 0x6c, 0xd3, 0x58, 1},
                                          {0xff, 0x25, 0x6a, 0xd5, 0x58, 1}};
        const uint8_t *cleanup = (build270860 || build270861) ? cleanup270860 : cleanup421;
        const uint8_t *freeString = appStore ? freeStringStore
            : (build270861 ? freeString270861 : (build270860 ? freeString270860 : freeStringWeb));
        const auto &stubs = appStore ? storeStubs
            : (build270861 ? stubs270861 : (build270860 ? stubs270860 : webStubs));
        return VerifyBytes(slide, gSites->builder, kX86BuilderPrologue, sizeof(kX86BuilderPrologue), @"评论菜单入口", error) &&
               VerifyBytes(slide, gSites->addItem, kX86AddItemPrologue, sizeof(kX86AddItemPrologue), @"评论添加项", error) &&
               VerifyBytes(slide, gSites->insertAction, insert, sizeof(insert), @"评论插入项", error) &&
               VerifyBytes(slide, gSites->connect, kX86ConnectPrologue, sizeof(kX86ConnectPrologue), @"评论菜单连接", error) &&
               VerifyBytes(slide, gSites->connectCleanup, cleanup, sizeof(cleanup421), @"评论连接释放", error) &&
               VerifyBytes(slide, gSites->makeTitle, title, sizeof(title), @"评论菜单标题", error) &&
               VerifyBytes(slide, gSites->malloc, stubs[0], 6, @"评论菜单分配", error) &&
               VerifyBytes(slide, gSites->free, stubs[1], 6, @"评论菜单释放", error) &&
               VerifyBytes(slide, gSites->qstringFree, freeString, sizeof(freeStringStore), @"评论标题释放", error) &&
               VerifyBytes(slide, gSites->stringCopy, stringCopy, sizeof(stringCopy), @"评论文字复制", error) &&
               VerifyBytes(slide, gSites->textGetter, kX86TextGetter421, sizeof(kX86TextGetter421), @"可见评论文字", error) &&
               VerifyBytes(slide, gSites->infoDestroy, kX86InfoDestroyPrologue, sizeof(kX86InfoDestroyPrologue), @"评论内容释放", error) &&
               VerifyBytes(slide, gSites->shareCopy, kX86ShareCopyPrologue, sizeof(kX86ShareCopyPrologue), @"评论动态复制", error) &&
               VerifyBytes(slide, gSites->shareRelease, kX86ShareReleasePrologue, sizeof(kX86ShareReleasePrologue), @"评论动态释放", error) &&
               VerifyBytes(slide, gSites->dynCast, stubs[2], 6, @"评论控制器转换", error) &&
               VerifyBytes(slide, gSites->submit, kX86SubmitPrologue, sizeof(kX86SubmitPrologue), @"评论发送入口", error) &&
               VerifyPointerSlot(slide, gSites->descriptorSlot, @"评论菜单描述符", error);
    }
    return VerifyBytes(slide, gSites->builder, kX86BuilderPrologue, sizeof(kX86BuilderPrologue),
                       @"朋友圈评论菜单入口", error) &&
           VerifyBytes(slide, gSites->addItem, kX86AddItemPrologue, sizeof(kX86AddItemPrologue),
                       @"评论菜单添加项", error) &&
           VerifyBytes(slide, gSites->insertAction, kX86InsertActionPrologue,
                       sizeof(kX86InsertActionPrologue), @"评论菜单插入项", error) &&
           VerifyBytes(slide, gSites->connect, kX86ConnectPrologue, sizeof(kX86ConnectPrologue),
                       @"评论菜单连接", error) &&
           VerifyBytes(slide, gSites->connectCleanup, kX86ConnectCleanupPrologue,
                       sizeof(kX86ConnectCleanupPrologue), @"评论菜单连接释放", error) &&
           VerifyBytes(slide, gSites->makeTitle, kX86MakeTitlePrologue, sizeof(kX86MakeTitlePrologue),
                       @"评论菜单标题", error) &&
           VerifyBytes(slide, gSites->malloc, kX86MallocPrologue, sizeof(kX86MallocPrologue),
                       @"评论菜单分配", error) &&
           VerifyBytes(slide, gSites->free, kX86FreePrologue, sizeof(kX86FreePrologue),
                       @"评论菜单释放", error) &&
           VerifyBytes(slide, gSites->qstringFree, kX86QStringFreePrologue,
                       sizeof(kX86QStringFreePrologue), @"评论菜单标题释放", error) &&
           VerifyBytes(slide, gSites->stringCopy, kX86StringCopyPrologue,
                       sizeof(kX86StringCopyPrologue), @"评论文字复制", error) &&
           VerifyBytes(slide, gSites->textGetter, kX86TextGetterPrologue,
                       sizeof(kX86TextGetterPrologue), @"可见评论文字", error) &&
           VerifyBytes(slide, gSites->infoDestroy, kX86InfoDestroyPrologue,
                       sizeof(kX86InfoDestroyPrologue), @"评论内容释放", error) &&
           VerifyBytes(slide, gSites->shareCopy, kX86ShareCopyPrologue,
                       sizeof(kX86ShareCopyPrologue), @"评论动态复制", error) &&
           VerifyBytes(slide, gSites->shareRelease, kX86ShareReleasePrologue,
                       sizeof(kX86ShareReleasePrologue), @"评论动态释放", error) &&
           VerifyBytes(slide, gSites->dynCast, kX86DynCastPrologue,
                       sizeof(kX86DynCastPrologue), @"评论控制器转换", error) &&
           VerifyBytes(slide, gSites->submit, kX86SubmitPrologue, sizeof(kX86SubmitPrologue),
                       @"评论发送入口", error) &&
           VerifyPointerSlot(slide, gSites->descriptorSlot, @"评论菜单描述符", error);
}
#endif

BOOL WCRCommentRepeatSupportsProfile(const WCRPatchProfile *profile) {
#if defined(__x86_64__)
    if (!profile || !profile->buildVersion || profile->cpuType != CPU_TYPE_X86_64) return NO;
    const CommentSites *sites = CommentSitesFor(profile->buildVersion);
    return sites && profile->commentMenuBuilderAddress != 0 &&
           profile->commentMenuBuilderAddress == sites->builder;
#else
    return profile && profile->commentMenuBuilderAddress != 0 &&
           CommentSitesFor(profile->buildVersion) != nullptr;
#endif
}

BOOL WCRCommentRepeatInstall(const WCRPatchProfile *profile, NSError **error) {
    if (gInstalled.load()) return YES;
    if (!WCRCommentRepeatSupportsProfile(profile)) {
        if (error) *error = CommentError(@"当前微信构建没有朋友圈评论复读所需的入口");
        return NO;
    }
    gSites = CommentSitesFor(profile->buildVersion);
    gFields = CommentFieldsFor(profile->buildVersion);
    if (!gFields) {
        if (error) *error = CommentError(@"当前微信构建没有朋友圈评论复读所需的字段");
        return NO;
    }
#if defined(__x86_64__)
    uintptr_t slide = CurrentWeChatSlide();
    if (!slide) {
        if (error) *error = CommentError(@"wechat.dylib 尚未加载");
        return NO;
    }
    auto *entry = reinterpret_cast<uint8_t *>(slide + gSites->builder);
    if (!VerifyX86CommentSites(slide, error)) {
        return NO;
    }
    NSError *hookError = nil;
    if (!WCRX86HookInstall(&gBuilderHook, entry,
                           kX86BuilderPrologue, sizeof(kX86BuilderPrologue), 13,
                           reinterpret_cast<void *>(&WCRCommentRepeatBuilderHookX86),
                           &hookError)) {
        if (error) {
            *error = hookError ? hookError : CommentError(@"无法安装朋友圈评论复读 Hook");
        }
        return NO;
    }
    gBuilderEntry = entry;
    LoadRuntimePointers(slide);
    gEnabled.store(true);
    gInstalled.store(true);
    LogLine([NSString stringWithFormat:@"install: ok x86 entry=%p slide=0x%llx",
             entry, (unsigned long long)slide]);
    return YES;
#else
    const uint32_t *builderPrologue = PrologueFor(profile->buildVersion, kBuilderPrologue, nullptr,
                                                   kBuilderPrologue270604);
    if (memcmp(profile->commentMenuBuilderPrologue, builderPrologue, sizeof(kBuilderPrologue)) != 0 ||
        profile->commentMenuBuilderAddress != gSites->builder) {
        if (error) *error = CommentError(@"朋友圈评论菜单入口与已核对序言不一致");
        return NO;
    }

    uintptr_t slide = CurrentWeChatSlide();
    if (!slide) {
        if (error) *error = CommentError(@"wechat.dylib 尚未加载");
        return NO;
    }

    auto *entry = reinterpret_cast<uint8_t *>(slide + profile->commentMenuBuilderAddress);
    uint8_t current[16] = {};
    if (!SafeRead(entry, current, sizeof(current))) {
        if (error) *error = CommentError(@"无法读取朋友圈评论菜单入口");
        return NO;
    }
    if (memcmp(current, profile->commentMenuBuilderPrologue, sizeof(current)) != 0) {
        NSMutableString *actual = [NSMutableString string];
        for (uint8_t byte : current) [actual appendFormat:@"%02x", byte];
        LogLine([NSString stringWithFormat:@"install: prologue mismatch %@", actual]);
        if (error) *error = CommentError([NSString stringWithFormat:
            @"朋友圈评论菜单入口字节不匹配（当前 %@）", actual]);
        return NO;
    }

    const char *build = gSites->build;
    if (!VerifyEntry(slide, gSites->addItem,
                     PrologueFor(build, kAddItemPrologue, nullptr, kAddItemPrologue270604),
                     @"评论菜单添加项", error) ||
        !VerifyEntry(slide, gSites->insertAction,
                     PrologueFor(build, kInsertActionPrologue, nullptr, kInsertActionPrologue270604),
                     @"评论菜单插入项", error) ||
        !VerifyEntry(slide, gSites->connect,
                     PrologueFor(build, kConnectPrologue, nullptr, nullptr, nullptr, nullptr,
                                 nullptr, nullptr, kConnectPrologue270860),
                     @"评论菜单连接", error) ||
        !VerifyEntry(slide, gSites->connectCleanup,
                     PrologueFor(build, kConnectCleanupPrologue, nullptr, kConnectCleanupPrologue270604),
                     @"评论菜单连接释放", error) ||
        !VerifyEntry(slide, gSites->makeTitle, kMakeTitlePrologue, @"评论菜单标题", error) ||
        !VerifyEntry(slide, gSites->malloc,
                     PrologueFor(build, kMallocPrologue, kMallocPrologue270390,
                                 kMallocPrologue270604, kMallocPrologue270690,
                                 kMallocPrologue270691, kMallocPrologue270692, kMallocPrologue270627,
                                 kMallocPrologue270860, kMallocPrologue270861),
                     @"评论菜单分配", error) ||
        !VerifyEntry(slide, gSites->free,
                     PrologueFor(build, kFreePrologue, kFreePrologue270390,
                                 kFreePrologue270604, kFreePrologue270690,
                                 kFreePrologue270691, kFreePrologue270692, kFreePrologue270627,
                                 kFreePrologue270860, kFreePrologue270861),
                     @"评论菜单释放", error) ||
        !VerifyEntry(slide, gSites->qstringFree,
                     PrologueFor(build, kQStringFreePrologue, kQStringFreePrologue270390,
                                 kQStringFreePrologue270604, kQStringFreePrologue270690,
                                 kQStringFreePrologue270691, kQStringFreePrologue270692,
                                 kQStringFreePrologue270627, kQStringFreePrologue270860,
                                 kQStringFreePrologue270861),
                     @"评论菜单标题释放", error) ||
        !VerifyEntry(slide, gSites->stringFromQ, kStringFromQPrologue, @"评论文字转换", error) ||
        !VerifyEntry(slide, gSites->stringCopy, kStringCopyPrologue, @"评论文字复制", error) ||
        !VerifyEntry(slide, gSites->stringCopyCtor, kStringCopyCtorPrologue, @"表情字符串复制", error) ||
        !VerifyEntry(slide, gSites->stringDestroy, kStringDestroyPrologue, @"表情字符串释放", error) ||
        !VerifyEntry(slide, gSites->recordAssign,
                     PrologueFor(build, kRecordAssignPrologue, nullptr, kRecordAssignPrologue270604),
                     @"表情记录写入", error) ||
        !VerifyEntry(slide, gSites->emojiTypeGetter,
                     PrologueFor(build, kEmojiTypeGetterPrologue, kEmojiTypeGetterPrologue270390,
                                 kEmojiTypeGetterPrologue270604, kEmojiTypeGetterPrologue270690,
                                 kEmojiTypeGetterPrologue270691, kEmojiTypeGetterPrologue270692,
                                 kEmojiTypeGetterPrologue270627, kEmojiTypeGetterPrologue270860,
                                 kEmojiTypeGetterPrologue270861),
                     @"表情类型", error) ||
        (gSites->textQString != 0 &&
         !VerifyEntry(slide, gSites->textQString, kTextQStringPrologue, @"评论文字读取", error)) ||
        !VerifyEntry(slide, gSites->textGetter,
                     PrologueFor(build, kTextGetterPrologue, nullptr, kTextGetterPrologue270604),
                     @"可见评论文字", error) ||
        !VerifyEntry(slide, gSites->infoDestroy, kInfoDestroyPrologue, @"评论内容释放", error) ||
        !VerifyEntry(slide, gSites->shareCopy,
                     PrologueFor(build, kShareCopyPrologue, nullptr, kShareCopyPrologue270604),
                     @"评论动态复制", error) ||
        !VerifyEntry(slide, gSites->shareRelease, kShareReleasePrologue, @"评论动态释放", error) ||
        !VerifyEntry(slide, gSites->dynCast,
                     PrologueFor(build, kDynCastPrologue, kDynCastPrologue270390,
                                 kDynCastPrologue270604, kDynCastPrologue270690,
                                 kDynCastPrologue270691, kDynCastPrologue270692,
                                 kDynCastPrologue270627, kDynCastPrologue270860,
                                 kDynCastPrologue270861),
                     @"评论控制器转换", error) ||
        !VerifyEntry(slide, gSites->submit, kSubmitPrologue, @"评论发送入口", error)) {
        return NO;
    }

    void *trampoline = mmap(nullptr, kTrampolineBytes, PROT_READ | PROT_WRITE,
                            MAP_ANON | MAP_PRIVATE, -1, 0);
    if (trampoline == MAP_FAILED) {
        if (error) *error = CommentError(@"无法分配朋友圈评论复读跳板");
        return NO;
    }
    auto *bytes = static_cast<uint8_t *>(trampoline);
    memcpy(bytes, current, 16);
    uint32_t tail[2] = {0x58000050u, 0xD61F0200u};  // ldr x16, #8; br x16
    memcpy(bytes + 16, tail, sizeof(tail));
    uint64_t continueAddress = reinterpret_cast<uint64_t>(entry) + 16;
    memcpy(bytes + 24, &continueAddress, sizeof(continueAddress));
    sys_icache_invalidate(bytes, kTrampolineBytes);
    if (mprotect(trampoline, kTrampolineBytes, PROT_READ | PROT_EXEC) != 0) {
        munmap(trampoline, kTrampolineBytes);
        if (error) *error = CommentError(@"无法将朋友圈评论复读跳板设为可执行");
        return NO;
    }

    uint8_t patch[16] = {};
    memcpy(patch, tail, sizeof(tail));
    uint64_t hookAddress = reinterpret_cast<uint64_t>(&WCRCommentRepeatBuilderStub);
    memcpy(patch + 8, &hookAddress, sizeof(hookAddress));

    LoadRuntimePointers(slide);
    gWCRCommentRepeatTrampoline = trampoline;

    NSError *patchError = nil;
    if (!WCRPatchCodeBytes(entry, patch, sizeof(patch), &patchError)) {
        gWCRCommentRepeatTrampoline = nullptr;
        gStringCopy = nullptr;
        gStringCopyCtor = nullptr;
        gStringDestroy = nullptr;
        gRecordAssign = nullptr;
        gWCRCommentRepeatStringFromQ = nullptr;
        gWCRCommentRepeatTextQ = nullptr;
        gWCRCommentRepeatShareCopy = nullptr;
        gWCRCommentRepeatConnectFn = nullptr;
        gSlide.store(0);
        munmap(trampoline, kTrampolineBytes);
        if (error) *error = patchError;
        return NO;
    }

    memcpy(gSavedPrologue, current, sizeof(current));
    gBuilderEntry = entry;
    gEnabled.store(true);
    gInstalled.store(true);
    LogLine([NSString stringWithFormat:@"install: ok entry=%p slide=0x%llx",
             entry, (unsigned long long)slide]);
    return YES;
#endif
}

BOOL WCRCommentRepeatUninstall(NSError **error) {
    gEnabled.store(false);
    if (!gInstalled.load()) return YES;

#if defined(__x86_64__)
    NSError *hookError = nil;
    if (!WCRX86HookUninstall(&gBuilderHook, &hookError)) {
        gEnabled.store(true);
        if (error) *error = hookError;
        return NO;
    }
    gBuilderEntry = nullptr;
    gSlide.store(0);
    gInstalled.store(false);
    LogLine(@"uninstall: ok");
    return YES;
#else
    NSError *patchError = nil;
    if (gBuilderEntry &&
        !WCRPatchCodeBytes(gBuilderEntry, gSavedPrologue, sizeof(gSavedPrologue), &patchError)) {
        gEnabled.store(true);
        if (error) *error = patchError;
        return NO;
    }
    if (gWCRCommentRepeatTrampoline) {
        mprotect(gWCRCommentRepeatTrampoline, kTrampolineBytes, PROT_READ | PROT_WRITE);
        munmap(gWCRCommentRepeatTrampoline, kTrampolineBytes);
        gWCRCommentRepeatTrampoline = nullptr;
    }
    gBuilderEntry = nullptr;
    gSlide.store(0);
    gInstalled.store(false);
    // gFree 留下。已经弹出的菜单销毁槽位时还要按 0x18 释放。
    LogLine(@"uninstall: ok");
    return YES;
#endif
}

BOOL WCRCommentRepeatIsInstalled(void) {
    return gInstalled.load();
}
