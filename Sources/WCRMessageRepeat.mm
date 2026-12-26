#import "WCRMessageRepeat.h"

#import "WCRCodePatch.h"
#import "WCREmoticonSave.h"
#import "WCRImageToEmoticon.h"
#import "WCRLibcppString.h"
#import "WCRMessageDecrypt.h"
#import "WCRX86Hook.h"

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <libkern/OSCacheControl.h>

#import <atomic>
#import <cstdint>
#import <cstring>
#import <functional>
#import <map>
#import <memory>
#import <set>
#import <string>
#import <sys/mman.h>
#import <vector>

#include <cstdio>
#include <cstdlib>
#include <ctime>

// 270135（4.1.15.55）的聊天消息长按菜单。复读不伪造剪贴板动作，也不模拟
// 键盘：菜单构建前复制微信自己的 MessageData 快照，点击时交给微信原生
// 转发提交链，把原消息发回快照记录的当前会话。

extern "C" {

void *gWCRMessageRepeatTrampoline = nullptr;

void WCRMessageRepeatBuilderHook(void *menuObject, void *menu, uintptr_t fillNames);
void *WCRMessageRepeatClone(void *self);
void WCRMessageRepeatInvokeStub(void);
void WCRMessageRepeatOnInvoke(void *action);

}  // extern "C"

namespace {

constexpr uint64_t kBuildMenuOffset = 0xcf46ac;
constexpr uint64_t kAddMenuItemOffset = 0xcf4058;
constexpr uint64_t kMakeTitleOffset = 0x6ef8028;
constexpr uint64_t kActionVtableOffset = 0x9c31fa8;
constexpr uint64_t kTargetMallocOffset = 0x7140030;
constexpr uint64_t kTargetFreeOffset = 0x714000c;
constexpr uint64_t kQStringFreeOffset = 0x6ea14cc;
constexpr uint64_t kMessageCopyOffset = 0x395584;
constexpr uint64_t kMessageDestroyOffset = 0x396780;
constexpr uint64_t kAddRecipientOffset = 0x17b6c7c;
constexpr uint64_t kForwardMessageOffset = 0x187184c;
constexpr uint64_t kMenuStyleOffset = 0xa342748;
constexpr uint64_t kMenuItemCopyOffset = 0xcf5264;
constexpr uint64_t kMenuItemMoveOffset = 0xcf558c;
constexpr uint64_t kMenuItemDestroyOffset = 0x1fa03c;
constexpr uint64_t kMessageDataVtableOffset = 0x9eb6620;
#if defined(__arm64__)
constexpr uint32_t kForwardPrologue[4] = {0xd10643ff, 0xa9136ffc, 0xa91467fa, 0xa9155ff8};
// 270604 的转发栈帧是 0x1a0，保存的寄存器从 [sp,#0x140] 起。
// 入口 +0x48 是 ldrb w8, [x21,#0x47]，读的是转发目标里的企微收件人。
constexpr uint32_t kForwardPrologue270604[4] = {0xd10683ff, 0xa9146ffc, 0xa91567fa, 0xa9165ff8};
constexpr uint32_t kForwardTargetProbe270604 = 0x39411ea8;
constexpr uint64_t kForwardTargetProbeOffset270604 = 0x48;
#endif

#if defined(__x86_64__)
constexpr uint32_t kBuildMenuPrologue270416[4] = {
    0xE5894855, 0x56415741, 0x54415541, 0xEC814853};
constexpr uint32_t kAddMenuItemPrologue270416[4] = {
    0xE5894855, 0x56415741, 0x54415541, 0xEC814853};
constexpr uint32_t kMakeTitlePrologue270416[4] = {
    0xE5894855, 0xF2895053, 0x48FB8948, 0x1274FF85};
constexpr uint32_t kQStringFreePrologue270416[4] = {
    0xE5894855, 0x9D058D48, 0x48033878, 0x0674C739};
constexpr uint32_t kMessageCopyPrologue270416[4] = {
    0xE5894855, 0x56415741, 0x54415541, 0xEC814853};
constexpr uint32_t kMessageDestroyPrologue270416[4] = {
    0xE5894855, 0x48535641, 0x8B48FB89, 0x000330BF};
constexpr uint32_t kAddRecipientPrologue270416[4] = {
    0xE5894855, 0x56415741, 0x54415541, 0xEC834853};
constexpr uint32_t kForwardMessagePrologue270416[4] = {
    0xE5894855, 0x56415741, 0x54415541, 0xEC814853};
constexpr uint32_t kMenuItemCopyPrologue270416[4] = {
    0xE5894855, 0x56415741, 0x54415541, 0x068B5053};
constexpr uint32_t kMenuItemMovePrologue270416[4] = {
    0xE5894855, 0x56415741, 0x89495053, 0xFB8948F6};
constexpr uint32_t kMenuItemDestroyPrologue270416[4] = {
    0xE5894855, 0x89485053, 0xC78148FB, 0x000001A0};
constexpr uint64_t kMessageCopyProbeOffset270416 = 0x1A;
constexpr uint64_t kAddRecipientProbeOffset270416 = 0x178;
constexpr uint64_t kForwardTargetProbeOffset270416 = 0x3D;
#endif

// 运行时按构建取地址。270135 的数字就是上面的常量，测试仍核对那些字面量。
// 270351 的入口由两份 arm64 切片的唯一指令窗口对上，序言与 270135 相同。
struct RepeatSites {
    const char *build;
    uint64_t buildMenu;
    uint64_t addMenuItem;
    uint64_t makeTitle;
    uint64_t actionVtable;
    uint64_t actionClone;
    uint64_t actionInvoke;
    uint64_t targetMalloc;
    uint64_t targetFree;
    uint64_t qstringFree;
    uint64_t messageCopy;
    uint64_t messageDestroy;
    uint64_t addRecipient;
    uint64_t forwardMessage;
    uint64_t menuStyle;
    uint64_t menuItemCopy;
    uint64_t menuItemMove;
    uint64_t menuItemDestroy;
    uint64_t messageDataVtable;
};

static const RepeatSites kRepeatSites[] = {
    {
        "270135",
        kBuildMenuOffset,
        kAddMenuItemOffset,
        kMakeTitleOffset,
        kActionVtableOffset,
        0x6478dc,
        0x647a00,
        kTargetMallocOffset,
        kTargetFreeOffset,
        kQStringFreeOffset,
        kMessageCopyOffset,
        kMessageDestroyOffset,
        kAddRecipientOffset,
        kForwardMessageOffset,
        kMenuStyleOffset,
        kMenuItemCopyOffset,
        kMenuItemMoveOffset,
        kMenuItemDestroyOffset,
        kMessageDataVtableOffset,
    },
    {
        // 动作表 0x9d792f0 的 +0x10/+0x30 是 clone/invoke。
        // 分配跳板是 operator new / operator delete，间距仍是 0x24。
        // 消息虚表是复制函数里的符号地址 +0x10。
        "270351",
        0xd31de8,
        0xd3176c,
        0x7065338,
        0x9d792f0,
        0x64bdf0,
        0x64bf14,
        0x72acd48,
        0x72acd24,
        0x700e7dc,
        0x39769c,
        0x398890,
        0x180cb9c,
        0x18c8100,
        0xa493088,
        0xd329e0,
        0xd32d08,
        0x1fbae4,
        0xa002468,
    },
    {
        // 270353：代码入口按 270351 的 24 条指令窗口唯一对上。
        // 动作表 0x9d7d2f0 的 +0x10/+0x30 仍是 clone/invoke。
        // 菜单样式由 0x1f4ef4c 等 3 处引用一起搬到 0xa497138。
        "270353",
        0xd34fec,
        0xd34970,
        0x7069338,
        0x9d7d2f0,
        0x64e278,
        0x64e39c,
        0x72b0d5c,
        0x72b0d38,
        0x70127dc,
        0x399694,
        0x39a888,
        0x180ffa8,
        0x18cb50c,
        0xa497138,
        0xd35be4,
        0xd35f0c,
        0x1fdae4,
        0xa006478,
    },
    {
        // 270387：菜单和快照按 270353 的序言加内部窗口对上。
        // 动作表 0x95252e8 的 +0x10/+0x30 仍是 clone/invoke。
        // 菜单样式由两处 ADRP+ADD 对上 0x9c1ad90。
        "270387",
        0xccbe90,
        0xccb83c,
        0x68a8fb4,
        0x95252e8,
        0x65651c,
        0x656640,
        0x6af4268,
        0x6af4244,
        0x6852458,
        0x378354,
        0x379548,
        0x16cb7d8,
        0x176e424,
        0x9c1ad90,
        0xccca48,
        0xcccd70,
        0x1fde48,
        0x9789fc0,
    },
    {
        // 270390：菜单 0xccca9c 前 16 条与 270351 只差 adrp/ldr，16 条只命中这一处。
        // 动作表 0x95393f8。+0x10 的 clone 把这张表写回对象，+0x30 仍读 [x19,#0x493]。
        // operator new 0x6abd6d4 与 operator delete 0x6abd6b0 仍相距 0x24。
        // 菜单样式由两处 ADRP+ADD 对上 0x9c310c0。
        // 收件人栈帧比 270351 大 0x10，安装时单独核对这版序言。
        "270390",
        0xccca9c,
        0xccc448,
        0x686e608,
        0x95393f8,
        0x6527ec,
        0x6528d0,
        0x6abd6d4,
        0x6abd6b0,
        0x6817aac,
        0x3781ac,
        0x378e0c,
        0x16c9170,
        0x176b498,
        0x9c310c0,
        0xccd4dc,
        0xccd990,
        0x1fe4e4,
        0x979f158,
    },
    {
        // 270604：菜单 0xc1df34，添加项 0xc1d934。标题是 0x631a598，
        // 空指针后紧跟 cmn w1,#-1，32 字节只命中这一处。0x1dd89d0 前 16
        // 字节相同，但是对象方法：会把字符串读成指针。动作表从
        // 0x86ce3f8+0x10 起：+0x10 clone 0x50f814c，+0x30 是到真正
        // invoke 0x34a98b8 的调整跳转 0x50f81bc。
        // 转发是 0x165b3c8。它仍读目标结构 +0x47。0x3f29e50 只是
        // 前 16 字节相同的另一函数，会把 x0 当成 shared_ptr 去做
        // dynamic_cast，点复读就闪退。
        "270604",
        0xc1df34,
        0xc1d934,
        0x631a598,
        0x86ce408,
        0x50f814c,
        0x50f81bc,
        0x653a650,
        0x653ab3c,
        0x62c3698,
        0x414dbf4,
        0x414eff4,
        0x15e9448,
        0x165b3c8,
        0x8a16cf0,
        0xc1e714,
        0xc1ec38,
        0x1ec470,
        0x862aac0,
    },
    {
        // 270690（4.2.1.98）：菜单 0xc6aba4，添加项 0xc6a5a4，标题 0x65e482c。
        // 动作表 0x8a314a8（0x8a31498+0x10）：+0x10 clone 0x53caba4，+0x30 invoke 0x53cac14。
        // operator new 0x6804b90，1 参 operator delete 0x680507c。
        // 转发 0x16b9da8 序言及 +0x48 处的 ldrb w8,[x21,#0x47] 与 270604 一致。
        "270690",
        0xc6aba4,
        0xc6a5a4,
        0x65e482c,
        0x8a314a8,
        0x53caba4,
        0x53cac14,
        0x6804b90,
        0x680507c,
        0x658d92c,
        0x42630b0,
        0x4264508,
        0x1648008,
        0x16b9da8,
        0x8d7d1e0,
        0xc6b384,
        0xc6b8a8,
        0x1f4404,
        0x897ffc8,
    },
#if defined(__x86_64__)
    {
        // 270416 x86_64: builder 0xdf8540, addMenuItem 0xdf7da0, makeTitle 0x729b340.
        // 动作表 0x9f91158：+0x10 clone 0x28f480，+0x28 deleting dtor 0x28f530，
        // +0x30 invoke 0x28f580。菜单项 stride 为 0x1c0。
        // 转发 0x1988090 使用 SysV hidden sret（rdi）并读取目标 +0x30 的企微标记。
        "270416",
        0xdf8540,
        0xdf7da0,
        0x729b340,
        0x9f91158,
        0x28f480,
        0x28f580,
        0x757d41c,
        0x757d404,
        0x7237750,
        0x3c90a0,
        0x3ca810,
        0x18da410,
        0x1988090,
        0xa6c8a60,
        0xdf9310,
        0xdf95d0,
        0x237810,
        0xa23a4b0,
    },
    {
        "270627",
        0xd29040, 0xd28980, 0x6bfe640, 0x81bada0, 0x5908e78, 0x5908ee4,
        0x6e6ed94, 0x6e6f00a, 0x6b9b590, 0x48a3c30, 0x48a5390, 0x17c41f0,
        0x1841000, 0x8506750, 0xd299f0, 0xd29ec0, 0x212d50, 0x8118730,
    },
    {
        "270692",
        0xd7e700, 0xd7e040, 0x6f11dc0, 0x853cfd8, 0x5c24ac4, 0x5c24b30,
        0x7182764, 0x71829da, 0x6eaed10, 0x49e66b0, 0x49e7e70, 0x1832230,
        0x18aec20, 0x888c0b0, 0xd7f0b0, 0xd7f580, 0x22c6c0, 0x848ced0,
    },
    {
        // 270860（4.2.2.12）x86_64：菜单 0xf369c0，添加项 0xf36330，标题 0x76a5290。
        // operator new 0x78f7e14，1 参 operator delete 0x78f808a，标题释放 0x7641960。
        // 菜单样式 0x913e230（*0x8bbb410），动作表 0x8dde2b8（+0x10 clone 0x63a85fc，
        // +0x28 dtor 0x63a865e，+0x30 invoke 0x63a8668）。
        // 菜单项复制 0xf37370 序言改为先 mov r15,rsi，与 270692 末尾 4 字节不同。
        "270860",
        0xf369c0, 0xf36330, 0x76a5290, 0x8dde2b8, 0x63a85fc, 0x63a8668,
        0x78f7e14, 0x78f808a, 0x7641960, 0x5122d60, 0x5124520, 0x1ccb0a0,
        0x1d483d0, 0x913e230, 0xf37370, 0xf37820, 0x256ec0, 0x8d2b5f0,
    },
    {
        // 270861（4.2.2.13）x86_64：菜单 0xf36410，添加项 0xf35d80，标题 0x7694290。
        // operator new 0x78e6cb4，1 参 operator delete 0x78e6f2a，标题释放 0x7630960。
        // 菜单样式 0x912b0d0（*0x8ba9360），动作表 0x8dcb4b8（+0x10 clone 0x6397bac，
        // +0x28 dtor 0x6397c0e，+0x30 invoke 0x6397c18）。
        "270861",
        0xf36410, 0xf35d80, 0x7694290, 0x8dcb4b8, 0x6397bac, 0x6397c18,
        0x78e6cb4, 0x78e6f2a, 0x7630960, 0x5127b10, 0x51292d0, 0x1cceb40,
        0x1d4be70, 0x912b0d0, 0xf36dc0, 0xf37270, 0x256ec0, 0x8d19350,
    },
#else
    {
        "270627",
        0xc1cbb4, 0xc1c5b4, 0x6312598, 0x86c1a68, 0x50f0c8c, 0x50f0cfc,
        0x6532650, 0x6532b3c, 0x62bb698, 0x4146bf4, 0x4147ff4, 0x15e6088,
        0x1658008, 0x8a0ac40, 0xc1d394, 0xc1d8b8, 0x1de6f0, 0x861e120,
    },
    {
        // 270691（4.2.1.99）：菜单 0xc6ace4，添加项 0xc6a6e4，标题 0x65ea82c。
        // operator new 0x680ab90，1 参 operator delete 0x680b07c。
        // 菜单样式是添加项从 *0x882a2a0 拷出的 0x100 字节对象 0x8d89240（BSS）。
        // 动作表地址点 0x8a3d978（表头 0x8a3d968）：+0x10 clone 0x53d0be4
        // （分配 0x20 字节、回写动作表指针并复制负载），+0x30 invoke 0x53d0c54。
        "270691",
        0xc6ace4,
        0xc6a6e4,
        0x65ea82c,
        0x8a3d978,
        0x53d0be4,
        0x53d0c54,
        0x680ab90,
        0x680b07c,
        0x659392c,
        0x4268730,
        0x4269b88,
        0x164c2c8,
        0x16be068,
        0x8d89240,
        0xc6b4c4,
        0xc6b9e8,
        0x1f4544,
        0x898c408,
    },
    {
        // 270692（4.2.1.100）：菜单 0xc6ace4，添加项 0xc6a6e4，标题 0x65e9f7c。
        // operator new 0x680a288，1 参 operator delete 0x680a774。
        // 菜单样式与动作表随数据区整体低 0x4000：样式 0x8d85240，
        // 动作表点 0x8a39978（+0x10 clone 0x53d0f64，+0x30 invoke 0x53d0fd4）。
        // 复制/析构/收件人/转发与撤回通知同批入口，转发 +0x48 仍读目标 +0x47。
        "270692",
        0xc6ace4,
        0xc6a6e4,
        0x65e9f7c,
        0x8a39978,
        0x53d0f64,
        0x53d0fd4,
        0x680a288,
        0x680a774,
        0x659307c,
        0x4268ab0,
        0x4269f08,
        0x164c648,
        0x16be3e8,
        0x8d85240,
        0xc6b4c4,
        0xc6b9e8,
        0x1f4544,
        0x8988408,
    },
    {
        // 270860（4.2.2.12）：菜单 0xdf69b4，添加项 0xdf63c4，标题 0x6cbfe18（+0x10 改用 ccmp）。
        // operator new 0x6ece3cc，1 参 operator delete 0x6ece8b8，标题释放 0x6c6727c。
        // 菜单样式 0x9699d80（*0x911a320，BSS），动作表 0x933ed60（+0x10 clone 0x5a7f92c，
        // +0x28 dtor 0x5a7f998，+0x30 invoke 0x5a7f99c）。
        // 消息复制 0x48d2cf4 / 析构 0x48d414c 布局与 270692 一致，虚表 0x928ac30。
        // 转发 0x1ad8968 序言及 +0x48 处的 ldrb w8,[x21,#0x47] 与 270604+ 一致。
        "270860",
        0xdf69b4,
        0xdf63c4,
        0x6cbfe18,
        0x933ed60,
        0x5a7f92c,
        0x5a7f99c,
        0x6ece3cc,
        0x6ece8b8,
        0x6c6727c,
        0x48d2cf4,
        0x48d414c,
        0x1a66454,
        0x1ad8968,
        0x9699d80,
        0xdf7194,
        0xdf7698,
        0x214e90,
        0x928ac30,
    },
    {
        // 270861（4.2.2.13）：菜单 0xdf6034，添加项 0xdf5a44，标题 0x6cafe18。
        // operator new 0x6ebe24c，1 参 operator delete 0x6ebe738，标题释放 0x6c5727c。
        // 菜单样式 0x9681c20（*0x9102270，BSS），动作表 0x9325f70（+0x10 clone 0x5a6ef6c，
        // +0x28 dtor 0x5a6efd8，+0x30 invoke 0x5a6efdc）。
        // 消息复制 0x48d6474 / 析构 0x48d78cc 布局与 270860 一致，虚表 0x9272998。
        "270861",
        0xdf6034,
        0xdf5a44,
        0x6cafe18,
        0x9325f70,
        0x5a6ef6c,
        0x5a6efdc,
        0x6ebe24c,
        0x6ebe738,
        0x6c5727c,
        0x48d6474,
        0x48d78cc,
        0x1a69394,
        0x1adb8a8,
        0x9681c20,
        0xdf6814,
        0xdf6d18,
        0x214f10,
        0x9272998,
    },
#endif
};

static const RepeatSites *gSites = nullptr;

#if defined(__arm64__)
static bool Is421Build(const char *build) {
    return build && (strcmp(build, "270604") == 0 || strcmp(build, "270627") == 0 ||
                     strcmp(build, "270690") == 0 ||
                     strcmp(build, "270691") == 0 || strcmp(build, "270692") == 0 ||
                     strcmp(build, "270860") == 0 || strcmp(build, "270861") == 0);
}
#endif

static bool Uses270690MessageLayout(const char *build) {
    return build && (strcmp(build, "270690") == 0 || strcmp(build, "270691") == 0 ||
                     strcmp(build, "270692") == 0 || strcmp(build, "270860") == 0 ||
                     strcmp(build, "270861") == 0);
}

static const RepeatSites *RepeatSitesFor(const char *build) {
    if (!build) return nullptr;
    for (const RepeatSites &sites : kRepeatSites) {
        if (strcmp(sites.build, build) == 0) return &sites;
    }
    return nullptr;
}

constexpr uint32_t kRepeatKey = 1001;
// 微信 buildMenu 按 key 排序并按 key/1000 分组插分割线；1000/1001/1003/1004 都在第一组且不与内置图标冲突。
constexpr uint32_t kDecryptKey = 1000;
constexpr uint32_t kEmoticonSaveKey = 1003;
constexpr uint32_t kImageToEmoticonKey = 1004;
constexpr uint32_t kMessageTypeImage = 3;
constexpr uint32_t kMessageTypeEmoticon = 47;
constexpr uint32_t kMenuFlags = 2;
// 原生转发 action（0x647a00）从 model+0x120 读取 MessageData：
// +0x128 type、+0x12c subtype、+0x1b0 source ID。
constexpr size_t kMessageDataOffset = 0x120;
constexpr size_t kMessageDataBytes = 0x350;
constexpr size_t kMessageTypeOffset = 0x8;
constexpr size_t kMessageSubtypeOffset = 0xC;
constexpr size_t kMessageSessionOffset = 0x58;
constexpr size_t kMessageSourceIDOffset = 0x90;
constexpr size_t kMessageBodyOffset = 0xB8;
#if defined(__x86_64__)
constexpr size_t kMenuItemStride = 0x1C0;
constexpr size_t kMenuHolderBytes = 0x30;
constexpr size_t kMenuHolderActionOffset = 0x20;
#else
constexpr size_t kMenuItemStride = 0x190;
constexpr size_t kMenuHolderBytes = 0x20;
constexpr size_t kMenuHolderActionOffset = 0x18;
#endif
constexpr size_t kActionBytes = 0x20;
constexpr size_t kVtableBytes = 0x80;
#if defined(__arm64__)
constexpr size_t kTrampolineBytes = 32;
#endif
constexpr size_t kMenuStyleBytes = 0x100;
constexpr int kMaxMenuItems = 64;

static_assert(sizeof(std::function<void()>) == kMenuHolderBytes,
              "message repeat menu holder ABI mismatch");
static_assert(kMenuHolderActionOffset + sizeof(void *) <= kMenuHolderBytes,
              "message repeat menu action offset mismatch");

static std::atomic_bool gInstalled(false);
static std::atomic_bool gEnabled(false);
static std::atomic_bool gDecryptEnabled(false);
static std::atomic_bool gEmoticonSaveEnabled(false);
static std::atomic_bool gImageToEmoticonEnabled(false);
static std::atomic_bool gMenuIconFillEnabled(false);
static std::atomic_bool gInFlight(false);
static std::atomic<uintptr_t> gSlide(0);
static thread_local bool gInBuilderHook = false;

static uint8_t *gBuilderEntry = nullptr;
static uint8_t gSavedPrologue[16];
#if defined(__x86_64__)
static WCRX86Hook gX86BuilderHook = {};
using BuildMenuX86Fn = void (*)(void *menuObject, void *menu, uintptr_t fillNames);
#endif
static void *gCallableVtable = nullptr;
static void *gTargetMalloc = nullptr;
static void *gTargetFree = nullptr;
static void *gQStringFree = nullptr;
static void *gMessageCopy = nullptr;
static void *gMessageDestroy = nullptr;
static void *gAddRecipient = nullptr;
static void *gForwardMessage = nullptr;
static void *gMenuItemCopy = nullptr;
static void *gMenuItemMove = nullptr;
static void *gMenuItemDestroy = nullptr;
static FILE *gLog = nullptr;

using AddMenuItemFn = void (*)(void *menuObject, uint32_t key, void **title,
                               int *flags, void *action, const void *style);
using MakeTitleFn = void *(*)(const char *text, int length);
using MallocFn = void *(*)(size_t size);
using FreeFn = void (*)(void *pointer);
using MessageCopyFn = void (*)(void *destination, const void *source);
using MessageDestroyFn = void (*)(void *message);
using AddRecipientFn = void (*)(void *targets, int32_t key, const std::string *recipient);

struct ForwardTargets {
    std::map<int32_t, std::set<std::string>> accounts;
    std::vector<std::shared_ptr<void>> additionalItems;
    std::string wxworkRecipient;
};

struct ForwardSubscription {
    uint64_t identifier;
    std::shared_ptr<void> cancellation;
    std::shared_ptr<void> owner;
};

// 异步转发任务会保存三个回调槽。全零代表空 std::function，工作线程若直接
// 调用就会跳到 0；保持显式 no-op 回调，既满足 ABI 又不产生副作用。
struct ForwardCallbacks {
    uintptr_t reserved[2] = {};
    std::function<void()> first;
    std::function<void()> second;
    std::function<void()> third;
};

using ForwardMessageFn = ForwardSubscription (*)(ForwardTargets *, const void *,
                                                  const uintptr_t *, const uintptr_t *);

static_assert(sizeof(ForwardTargets) == 0x48, "270135 forward target ABI mismatch");
static_assert(sizeof(ForwardSubscription) == 0x28, "270135 forward subscription ABI mismatch");
#if defined(__arm64__)
static_assert(sizeof(ForwardCallbacks) == 0x70, "270135 forward callback ABI mismatch");
#elif defined(__x86_64__)
static_assert(sizeof(ForwardCallbacks) == 0xA0, "270416 forward callback ABI mismatch");
#endif

static NSError *RepeatError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.MessageRepeat"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"消息复读错误"}];
}

static FILE *RepeatLog(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = [@"~/Library/Logs/WCRefine" stringByExpandingTildeInPath];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"message-repeat.log"];
        gLog = fopen(path.fileSystemRepresentation, "a");
        if (gLog) {
            const char *build = [[[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] UTF8String];
            fprintf(gLog, "=== message repeat session %ld build=%s ===\n",
                    (long)time(nullptr), build ? build : "?");
            fflush(gLog);
        }
    });
    return gLog;
}

static void LogLine(NSString *line) {
    if (FILE *log = RepeatLog()) {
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

static void ReleaseRefcounted(void *value) {
    if (!value) return;
    auto *ref = reinterpret_cast<std::atomic<int> *>(value);
    int current = ref->load(std::memory_order_acquire);
    if (current == -1) return;
    int previous = ref->fetch_sub(1, std::memory_order_acq_rel);
    if (previous == 0 || previous == 1) {
        if (gQStringFree) {
            reinterpret_cast<void (*)(void *)>(gQStringFree)(value);
        } else {
            std::free(value);
        }
    }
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

static bool VerifyEntry(uintptr_t slide, uint64_t offset, const uint32_t expected[4],
                        const char *name, NSError **error) {
    uint8_t actual[16] = {};
    if (!SafeRead(reinterpret_cast<const void *>(slide + offset), actual, sizeof(actual))) {
        if (error) *error = RepeatError([NSString stringWithFormat:@"无法读取%s", name]);
        return false;
    }
    uint8_t wanted[16] = {};
    for (int index = 0; index < 4; ++index) {
        memcpy(wanted + index * 4, &expected[index], 4);
    }
    if (memcmp(actual, wanted, sizeof(actual)) != 0) {
        NSMutableString *hex = [NSMutableString string];
        for (uint8_t byte : actual) [hex appendFormat:@"%02x", byte];
        if (error) {
            *error = RepeatError([NSString stringWithFormat:
                @"%s字节不匹配（当前 %@）", name, hex]);
        }
        return false;
    }
    return true;
}

#if defined(__arm64__)
static const uint32_t *ForwardPrologue(void) {
    if (gSites && Is421Build(gSites->build)) return kForwardPrologue270604;
    return kForwardPrologue;
}
#endif

#if defined(__x86_64__)
static bool VerifyX86StackFrame(uintptr_t slide, uint64_t offset, uint32_t frameSize,
                                bool wide, const char *name, NSError **error) {
    uint8_t actual[7] = {};
    const size_t length = wide ? sizeof(actual) : 4;
    if (!SafeRead(reinterpret_cast<const void *>(slide + offset + 13), actual, length) ||
        actual[0] != 0x48 || actual[1] != (wide ? 0x81 : 0x83) || actual[2] != 0xEC) {
        if (error) *error = RepeatError([NSString stringWithFormat:@"%s栈帧字节不匹配", name]);
        return false;
    }
    if (wide) {
        uint32_t actualSize = 0;
        memcpy(&actualSize, actual + 3, sizeof(actualSize));
        if (actualSize != frameSize) {
            if (error) *error = RepeatError([NSString stringWithFormat:@"%s栈帧大小不匹配", name]);
            return false;
        }
    } else if (frameSize > 0x7F || actual[3] != static_cast<uint8_t>(frameSize)) {
        if (error) *error = RepeatError([NSString stringWithFormat:@"%s栈帧大小不匹配", name]);
        return false;
    }
    return true;
}

static bool VerifyX86Probe(uintptr_t slide, uint64_t offset, uint64_t probeOffset,
                           const uint8_t *expected, size_t length,
                           const char *name, NSError **error) {
    uint8_t actual[16] = {};
    if (!expected || length == 0 || length > sizeof(actual) ||
        !SafeRead(reinterpret_cast<const void *>(slide + offset + probeOffset),
                  actual, length) ||
        memcmp(actual, expected, length) != 0) {
        if (error) *error = RepeatError([NSString stringWithFormat:@"%s内部探针不匹配", name]);
        return false;
    }
    return true;
}

static bool VerifyX86ForwardProbe(uintptr_t slide, uint64_t offset, NSError **error) {
    static const uint8_t kProbe[7] = {0x41, 0x0F, 0xB6, 0x47, 0x30, 0xA8, 0x01};
    return VerifyX86Probe(slide, offset, kForwardTargetProbeOffset270416,
                          kProbe, sizeof(kProbe), "复读原生转发", error);
}
#endif

static bool VerifyForwardEntry(uintptr_t slide, NSError **error) {
#if defined(__x86_64__)
    if (gSites && strcmp(gSites->build, "270416") != 0) {
        return WCRVerifyIntel421Forward(slide, gSites->build, gSites->messageCopy,
                                       gSites->messageDestroy, gSites->addRecipient,
                                       gSites->forwardMessage, gSites->messageDataVtable, error);
    }
    if (!gSites ||
        !VerifyEntry(slide, gSites->forwardMessage, kForwardMessagePrologue270416,
                     "复读原生转发", error) ||
        !VerifyX86StackFrame(slide, gSites->forwardMessage, 0x178, true,
                             "复读原生转发", error) ||
        !VerifyX86ForwardProbe(slide, gSites->forwardMessage, error)) {
        return false;
    }
    return true;
#else
    if (!gSites || !VerifyEntry(slide, gSites->forwardMessage, ForwardPrologue(),
                                "复读原生转发", error)) {
        return false;
    }
    if (!Is421Build(gSites->build)) return true;
    uint32_t word = 0;
    if (!SafeRead(reinterpret_cast<const void *>(
                      slide + gSites->forwardMessage + kForwardTargetProbeOffset270604),
                  &word, sizeof(word)) ||
        word != kForwardTargetProbe270604) {
        if (error) *error = RepeatError(@"复读原生转发没有读取转发目标");
        return false;
    }
    return true;
#endif
}

enum class RepeatPayloadKind : uint8_t {
    Repeat = 0,
    Decrypt = 1,
    EmoticonSave = 2,
    ImageToEmoticon = 3,
};

/// MenuData 的 native copy/destroy pair. The storage itself must stay aligned
/// and uninitialized until MessageCopy runs.
struct RepeatPayload {
    RepeatPayloadKind kind = RepeatPayloadKind::Repeat;
    bool hasMessageCopy = false;
    std::string session;
    std::string bodyPayload;
    std::vector<std::string> candidatePaths;
    alignas(16) uint8_t message[kMessageDataBytes];
    uint32_t type = 0;
    uint32_t subtype = 0;
    uint64_t sourceID = 0;

    RepeatPayload(const void *source, std::string sourceSession,
                  RepeatPayloadKind payloadKind = RepeatPayloadKind::Repeat)
        : kind(payloadKind),
          hasMessageCopy(true),
          session(std::move(sourceSession)) {
        memset(message, 0, sizeof(message));
        reinterpret_cast<MessageCopyFn>(gMessageCopy)(message, source);
    }

    RepeatPayload(RepeatPayloadKind payloadKind, uint32_t msgType, uint32_t msgSubtype,
                  std::string body, std::vector<std::string> candidates)
        : kind(payloadKind),
          hasMessageCopy(false),
          bodyPayload(std::move(body)),
          candidatePaths(std::move(candidates)),
          type(msgType),
          subtype(msgSubtype) {
        memset(message, 0, sizeof(message));
    }

    ~RepeatPayload() {
        if (hasMessageCopy && gMessageDestroy) {
            reinterpret_cast<MessageDestroyFn>(gMessageDestroy)(message);
        }
    }
};

static void CopyMenuItem(void *destination, const void *source);
static void MoveMenuItem(void *destination, void *source);
static void DestroyMenuItem(void *item);

/// The menu model stores architecture-sized non-trivial items (0x190 on arm64,
/// 0x1c0 on x86_64). This wrapper has the same size and root layout.
struct MenuItem {
    alignas(16) uint8_t storage[kMenuItemStride];

    MenuItem(const MenuItem &other) {
        CopyMenuItem(storage, other.storage);
    }
    MenuItem(MenuItem &&other) noexcept {
        MoveMenuItem(storage, other.storage);
    }
    ~MenuItem() {
        DestroyMenuItem(storage);
    }
    MenuItem &operator=(const MenuItem &) = delete;
    MenuItem &operator=(MenuItem &&) = delete;
};

static_assert(sizeof(MenuItem) == kMenuItemStride, "message repeat menu item ABI mismatch");

static void CopyMenuItem(void *destination, const void *source) {
    if (gMenuItemCopy) reinterpret_cast<MessageCopyFn>(gMenuItemCopy)(destination, source);
}

static void MoveMenuItem(void *destination, void *source) {
    if (gMenuItemMove) reinterpret_cast<MessageCopyFn>(gMenuItemMove)(destination, source);
}

static void DestroyMenuItem(void *item) {
    if (gMenuItemDestroy) reinterpret_cast<MessageDestroyFn>(gMenuItemDestroy)(item);
}

static bool ReadLibcppStringAt(const void *message, size_t offset, size_t maxLength,
                               std::string *out) {
    if (!message || !out) return false;
    uint8_t raw[24] = {};
    if (!SafeRead(reinterpret_cast<const uint8_t *>(message) + offset, raw, sizeof(raw))) {
        return false;
    }
    WCRLibcppStringView view = WCRInspectLibcppString(raw);
    if (!view.valid || !view.data || view.length == 0 || view.length > maxLength) return false;
    if (view.isLong && !PlausiblePointer(reinterpret_cast<uintptr_t>(view.data))) return false;
    std::string buffer(view.length, '\0');
    if (!SafeRead(view.data, buffer.data(), view.length)) return false;
    *out = std::move(buffer);
    return true;
}

static bool ReadSessionString(const void *message, std::string *session) {
    if (!message || !session) return false;
    uint8_t raw[24] = {};
    if (!SafeRead(reinterpret_cast<const uint8_t *>(message) + kMessageSessionOffset,
                  raw, sizeof(raw))) return false;

    WCRLibcppStringView view = WCRInspectLibcppString(raw);
    if (!view.valid || !view.data || view.length == 0 || view.length > 128) return false;
    const size_t length = view.length;

    char buffer[128] = {};
    if (!SafeRead(view.data, buffer, length)) return false;
    for (size_t index = 0; index < length; ++index) {
        const unsigned char ch = static_cast<unsigned char>(buffer[index]);
        if (ch < 0x21 || ch > 0x7e || ch == '<' || ch == '>' || ch == '"' || ch == '\\') {
            return false;
        }
    }
    session->assign(buffer, length);
    return !session->empty();
}

static bool ReadMessageHeader(void *menuObject, uint32_t *typeOut, uint64_t *sourceIDOut,
                              std::string *sessionOut) {
    if (!menuObject || !typeOut || !sourceIDOut || !sessionOut) return false;
    auto *source = reinterpret_cast<uint8_t *>(menuObject) + kMessageDataOffset;

    uintptr_t vtable = 0;
    if (!SafeRead(source, &vtable, sizeof(vtable)) || !PlausiblePointer(vtable)) {
        LogLine(@"header: message vtable unreadable");
        return false;
    }
    const uintptr_t expected = gSlide.load(std::memory_order_acquire) +
        (gSites ? gSites->messageDataVtable : 0);
    if (vtable != expected) {
        LogLine([NSString stringWithFormat:@"header: vtable mismatch actual=%p expected=%p",
                 reinterpret_cast<void *>(vtable), reinterpret_cast<void *>(expected)]);
        return false;
    }

    uint32_t type = 0;
    uint64_t sourceID = 0;
    if (!SafeRead(source + kMessageTypeOffset, &type, sizeof(type)) ||
        !SafeRead(source + kMessageSourceIDOffset, &sourceID, sizeof(sourceID))) {
        LogLine(@"header: type or source ID unreadable");
        return false;
    }
    if (type == 0 || type >= 10000 || sourceID == 0) {
        LogLine([NSString stringWithFormat:@"header: invalid type=%u sourceID=0x%llx",
                 type, (unsigned long long)sourceID]);
        return false;
    }
    if (!ReadSessionString(source, sessionOut)) {
        LogLine([NSString stringWithFormat:@"header: invalid session type=%u", type]);
        return false;
    }

    *typeOut = type;
    *sourceIDOut = sourceID;
    return true;
}

static bool MenuHasKey(const uint8_t *begin, uint64_t count, uint32_t key,
                       uint8_t **itemOut) {
    for (uint64_t index = 0; index < count; ++index) {
        uint8_t *item = const_cast<uint8_t *>(begin + index * kMenuItemStride);
        uint32_t candidate = 0;
        if (!SafeRead(item, &candidate, sizeof(candidate))) return false;
        if (candidate == key) {
            if (itemOut) *itemOut = item;
            return true;
        }
    }
    return false;
}

static bool SetupCallableVtable(uintptr_t slide, NSError **error) {
    if (gCallableVtable) return true;

    uint8_t original[kVtableBytes] = {};
    const void *source = reinterpret_cast<const void *>(slide + gSites->actionVtable);
    if (!SafeRead(source, original, sizeof(original))) {
        if (error) *error = RepeatError(@"复读菜单动作表不可读");
        return false;
    }

    void *copy = mmap(nullptr, kVtableBytes, PROT_READ | PROT_WRITE,
                      MAP_ANON | MAP_PRIVATE, -1, 0);
    if (copy == MAP_FAILED) {
        if (error) *error = RepeatError(@"无法分配复读动作表");
        return false;
    }
    memcpy(copy, original, sizeof(original));

    uintptr_t originalClone = 0;
    uintptr_t originalInvoke = 0;
    memcpy(&originalClone, original + 0x10, sizeof(originalClone));
    memcpy(&originalInvoke, original + 0x30, sizeof(originalInvoke));
    if (!gSites || originalClone != slide + gSites->actionClone ||
        originalInvoke != slide + gSites->actionInvoke) {
        munmap(copy, kVtableBytes);
        if (error) *error = RepeatError(@"复读动作表布局不匹配");
        return false;
    }

    uintptr_t clone = reinterpret_cast<uintptr_t>(&WCRMessageRepeatClone);
#if defined(__x86_64__)
    uintptr_t invoke = reinterpret_cast<uintptr_t>(&WCRMessageRepeatOnInvoke);
#else
    uintptr_t invoke = reinterpret_cast<uintptr_t>(&WCRMessageRepeatInvokeStub);
#endif
    memcpy(reinterpret_cast<uint8_t *>(copy) + 0x10, &clone, sizeof(clone));
    memcpy(reinterpret_cast<uint8_t *>(copy) + 0x30, &invoke, sizeof(invoke));
    sys_icache_invalidate(copy, kVtableBytes);
    if (mprotect(copy, kVtableBytes, PROT_READ) != 0) {
        munmap(copy, kVtableBytes);
        if (error) *error = RepeatError(@"无法锁定复读动作表");
        return false;
    }

    gCallableVtable = copy;
    return true;
}

static void *CreateAction(void *menuObject, std::shared_ptr<RepeatPayload> payload) {
    if (!gTargetMalloc || !gCallableVtable || !payload) return nullptr;
    alignas(16) uint8_t *action = static_cast<uint8_t *>(
        reinterpret_cast<MallocFn>(gTargetMalloc)(kActionBytes));
    if (!action) return nullptr;
    memset(action, 0, kActionBytes);

    struct SharedPtrWords {
        void *object;
        void *control;
    };
    static_assert(sizeof(std::shared_ptr<RepeatPayload>) == sizeof(SharedPtrWords));
    SharedPtrWords words = {};
    memcpy(&words, &payload, sizeof(words));

    uintptr_t vtable = reinterpret_cast<uintptr_t>(gCallableVtable);
    uintptr_t self = reinterpret_cast<uintptr_t>(menuObject);
    memcpy(action + 0, &vtable, sizeof(vtable));
    memcpy(action + 8, &self, sizeof(self));
    memcpy(action + 0x10, &words.object, sizeof(words.object));
    memcpy(action + 0x18, &words.control, sizeof(words.control));
    if (words.control) {
        auto *owners = reinterpret_cast<std::atomic<uint64_t> *>(
            static_cast<uint8_t *>(words.control) + 8);
        owners->fetch_add(1, std::memory_order_relaxed);
    }
    return action;
}

static void DeleteAction(void *action) {
    if (!action || !gCallableVtable) return;
    uintptr_t deletingDestructor = 0;
    memcpy(&deletingDestructor, static_cast<uint8_t *>(gCallableVtable) + 0x28,
           sizeof(deletingDestructor));
    if (deletingDestructor) {
        reinterpret_cast<void (*)(void *)>(deletingDestructor)(action);
    } else if (gTargetFree) {
        reinterpret_cast<FreeFn>(gTargetFree)(action);
    }
}

static bool ReorderNativeItems(void *menuObject, uint32_t expectedKey) {
    auto *vector = reinterpret_cast<std::vector<MenuItem> *>(
        static_cast<uint8_t *>(menuObject) + 8);
    if (!vector || vector->size() < 2 ||
        vector->size() > static_cast<size_t>(kMaxMenuItems)) {
        return false;
    }

    uint32_t lastKey = 0;
    if (!SafeRead(&vector->back(), &lastKey, sizeof(lastKey)) || lastKey != expectedKey) {
        return false;
    }

    // Move the freshly appended item first, then preserve the host order of all
    // pre-existing items. The temporary vector destroys only moved-from hosts.
    std::vector<MenuItem> ordered;
    ordered.reserve(vector->size());
    ordered.emplace_back(std::move(vector->back()));
    for (size_t index = 0; index + 1 < vector->size(); ++index) {
        ordered.emplace_back(std::move((*vector)[index]));
    }
    vector->swap(ordered);
    return true;
}

static void AppendRepeatItem(void *menuObject) {
    auto *base = reinterpret_cast<uint8_t *>(menuObject);
    uintptr_t begin = 0;
    uintptr_t end = 0;
    if (!SafeRead(base + 8, &begin, sizeof(begin)) ||
        !SafeRead(base + 16, &end, sizeof(end)) ||
        !PlausiblePointer(begin) || end <= begin) {
        return;
    }
    const uint64_t span = end - begin;
    if (span % kMenuItemStride != 0) return;
    const uint64_t count = span / kMenuItemStride;
    if (count == 0 || count > static_cast<uint64_t>(kMaxMenuItems)) return;
    if (MenuHasKey(reinterpret_cast<const uint8_t *>(begin), count, kRepeatKey, nullptr)) return;

    uint32_t type = 0;
    uint64_t sourceID = 0;
    std::string session;
    if (!ReadMessageHeader(menuObject, &type, &sourceID, &session)) {
        LogLine(@"append: message header not recognized");
        return;
    }

    try {
        auto payload = std::make_shared<RepeatPayload>(
            static_cast<uint8_t *>(menuObject) + kMessageDataOffset, std::move(session));
        payload->type = type;
        payload->sourceID = sourceID;

        void *action = CreateAction(menuObject, payload);
        if (!action) {
            LogLine(@"append: action allocation failed");
            return;
        }

        static const char titleBytes[] = "复读";
        void *title = reinterpret_cast<MakeTitleFn>(gSlide.load() + gSites->makeTitle)(
            titleBytes, -1);
        if (!title) {
            DeleteAction(action);
            LogLine(@"append: title factory returned null");
            return;
        }

        uint8_t style[kMenuStyleBytes] = {};
        if (!gSites ||
            !SafeRead(reinterpret_cast<const void *>(gSlide.load() + gSites->menuStyle),
                      style, sizeof(style))) {
            ReleaseRefcounted(title);
            DeleteAction(action);
            LogLine(@"append: menu style unreadable");
            return;
        }

        alignas(16) uint8_t holder[kMenuHolderBytes] = {};
        const uintptr_t actionAddress = reinterpret_cast<uintptr_t>(action);
        memcpy(holder + kMenuHolderActionOffset, &actionAddress, sizeof(actionAddress));

        int flags = kMenuFlags;
        reinterpret_cast<AddMenuItemFn>(gSlide.load() + gSites->addMenuItem)(
            menuObject, kRepeatKey, &title, &flags, holder, style);
        ReleaseRefcounted(title);
        DeleteAction(action);

        uintptr_t updatedBegin = 0;
        uintptr_t updatedEnd = 0;
        if (!SafeRead(base + 8, &updatedBegin, sizeof(updatedBegin)) ||
            !SafeRead(base + 16, &updatedEnd, sizeof(updatedEnd)) ||
            updatedEnd <= updatedBegin ||
            (updatedEnd - updatedBegin) % kMenuItemStride != 0) {
            LogLine(@"append: native menu bounds became invalid");
            return;
        }
        const uint64_t updatedCount = (updatedEnd - updatedBegin) / kMenuItemStride;
        if (updatedCount == 0 || updatedCount > static_cast<uint64_t>(kMaxMenuItems)) {
            LogLine(@"append: native menu count became invalid");
            return;
        }
        uint8_t *reordered = nullptr;
        if (!MenuHasKey(reinterpret_cast<const uint8_t *>(updatedBegin), updatedCount,
                        kRepeatKey, &reordered)) {
            LogLine(@"append: native item was rejected");
            return;
        }
        if (!ReorderNativeItems(menuObject, kRepeatKey)) {
            reinterpret_cast<std::vector<MenuItem> *>(base + 8)->pop_back();
            LogLine(@"append: repeat item removed because it could not be moved to top");
            return;
        }
        LogLine([NSString stringWithFormat:@"append: repeat item added type=%u", type]);
    } catch (...) {
        LogLine(@"append: native allocation or snapshot failed");
    }
}

static std::vector<std::string> CollectMessagePathCandidates(const uint8_t *source) {
    std::vector<std::string> candidates;
    if (!source) return candidates;
    static const size_t kCandidateOffsetsPre270690[] = {
        0xD0, 0x108, 0x120, 0x140, 0x158, 0x170, 0x188, 0x1A0, 0x1B8,
        0x1E0, 0x1F8, 0x248, 0x260, 0x278, 0x290, 0x2A8, 0x2C0, 0x2D8
    };
    static const size_t kCandidateOffsets270690[] = {
        0xD0, 0x108, 0x120, 0x140, 0x158, 0x170, 0x188, 0x1A0, 0x1B8,
        0x1E0, 0x1F8, 0x248, 0x260, 0x278, 0x290, 0x2A8, 0x2C0, 0x2E0, 0x2F8
    };
    const bool is270690 = Uses270690MessageLayout(gSites ? gSites->build : nullptr);
    const size_t *offsets = is270690 ? kCandidateOffsets270690 : kCandidateOffsetsPre270690;
    const size_t countOffsets = is270690
        ? (sizeof(kCandidateOffsets270690) / sizeof(kCandidateOffsets270690[0]))
        : (sizeof(kCandidateOffsetsPre270690) / sizeof(kCandidateOffsetsPre270690[0]));
    for (size_t i = 0; i < countOffsets; ++i) {
        std::string value;
        if (ReadLibcppStringAt(source, offsets[i], 2048, &value) &&
            !value.empty() && value[0] == '/') {
            candidates.push_back(std::move(value));
        }
    }
    return candidates;
}

static bool ReadStrictLibcppStringAt(const void *base, size_t offset, size_t maxLength,
                                     std::string *out) {
    if (!base || !out) return false;
    uint8_t raw[24] = {};
    if (!SafeRead(reinterpret_cast<const uint8_t *>(base) + offset, raw, sizeof(raw))) {
        return false;
    }
    WCRLibcppStringView view = WCRInspectLibcppString(raw);
    if (!view.valid || !view.data) return false;
    const size_t length = view.length;
    if (view.isLong) {
        uint64_t rawCap = 0;
#if defined(__x86_64__)
        memcpy(&rawCap, raw, sizeof(rawCap));
        uint64_t cap = rawCap & ~uint64_t{1};
#else
        memcpy(&rawCap, raw + 16, sizeof(rawCap));
        uint64_t cap = rawCap & 0x7FFFFFFFFFFFFFFFULL;
#endif
        if (!PlausiblePointer(reinterpret_cast<uintptr_t>(view.data))) return false;
        if (length == 0 || length > maxLength || cap <= length || cap > 16 * 1024 * 1024) {
            return false;
        }
    } else {
        if (length == 0 || length > 22 || length > maxLength) return false;
        if (view.data[length] != '\0') return false;
    }
    std::string buffer(length, '\0');
    if (!SafeRead(view.data, buffer.data(), length)) return false;
    // 长字符串结尾也必须是 NUL
    if (view.isLong) {
        char nul = 1;
        if (!SafeRead(reinterpret_cast<const uint8_t *>(view.data) + length, &nul, 1) || nul != '\0') {
            return false;
        }
    }
    *out = std::move(buffer);
    return true;
}

static bool IsInterestingEmoticonString(const std::string &value) {
    if (value.empty()) return false;
    if (value.find("<emoji") != std::string::npos || value.find("<EMOJI") != std::string::npos) {
        return true;
    }
    if (value.rfind("http://", 0) == 0 || value.rfind("https://", 0) == 0) {
        return true;
    }
    if (value.size() == 32) {
        for (unsigned char c : value) {
            bool hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
            if (!hex) return false;
        }
        return true;
    }
    if (value[0] == '/' && value.size() >= 4 && value.size() <= 1024) {
        for (unsigned char c : value) {
            if (c < 0x20 || c == 0x7F) return false;
        }
        return true;
    }
    return false;
}

static void ScanObjectForEmoticonStrings(const void *obj,
                                         const char *tag,
                                         size_t maxBytes,
                                         std::string *xmlOut,
                                         std::vector<std::string> *extrasOut,
                                         NSMutableString *debugSummary) {
    if (!obj || !PlausiblePointer(reinterpret_cast<uintptr_t>(obj))) return;

    // 1. 优先尝试 EmoticonObj 已验证的精确偏移（aeskey/md5/cdnurl/encrypturl/thumburl/externurl）
    struct NamedOffset {
        const char *key;
        size_t offset;
    };
    static const NamedOffset kKnownEmoticonFields[] = {
        {"aeskey", 0x190},
        {"md5", 0x1b0},
        {"cdnurl", 0x1e0},
        {"encrypturl", 0x1f8},
        {"thumburl", 0x228},
        {"externurl", 0x250},
    };
    for (const NamedOffset &field : kKnownEmoticonFields) {
        if (field.offset + 24 > maxBytes) continue;
        std::string value;
        if (ReadStrictLibcppStringAt(obj, field.offset, 4096, &value) &&
            IsInterestingEmoticonString(value)) {
            if (extrasOut) {
                extrasOut->push_back(std::string(field.key) + "=" + value);
            }
            if (debugSummary) {
                [debugSummary appendFormat:@" [%s+0x%zx %s len=%zu]",
                 tag, field.offset, field.key, value.size()];
            }
        }
    }

    // 2. 通用 8 字节步长扫描，捕获其他偏移或不同版本的 URL / XML / MD5 / 路径
    for (size_t off = 0; off + 24 <= maxBytes; off += 8) {
        std::string value;
        if (!ReadStrictLibcppStringAt(obj, off, 65536, &value)) continue;
        if (!IsInterestingEmoticonString(value)) continue;
        if (xmlOut && xmlOut->empty() &&
            (value.find("<emoji") != std::string::npos || value.find("<EMOJI") != std::string::npos)) {
            *xmlOut = value;
            if (debugSummary) {
                [debugSummary appendFormat:@" [%s+0x%zx XML len=%zu]", tag, off, value.size()];
            }
            continue;
        }
        if (extrasOut && value.size() <= 4096) {
            extrasOut->push_back(value);
            if (debugSummary) {
                [debugSummary appendFormat:@" [%s+0x%zx len=%zu]", tag, off, value.size()];
            }
        }
    }
}

static void CollectEmoticonFields(void *menuObject,
                                  const uint8_t *source,
                                  std::string *xmlOut,
                                  std::vector<std::string> *extrasOut,
                                  NSMutableString *debugSummary) {
    if (!source) return;
    static const size_t kOffsetsPre270690[] = {
        0x10, 0x28, 0x40, 0x78, 0xB8, 0xD0, 0x108, 0x120, 0x140, 0x158, 0x170, 0x188,
        0x1A0, 0x1B8, 0x1E0, 0x1F8, 0x248, 0x260, 0x278, 0x290, 0x2A8, 0x2C0, 0x2D8
    };
    static const size_t kOffsets270690[] = {
        0x10, 0x28, 0x40, 0x78, 0xB8, 0xD0, 0x108, 0x120, 0x140, 0x158, 0x170, 0x188,
        0x1A0, 0x1B8, 0x1E0, 0x1F8, 0x248, 0x260, 0x278, 0x290, 0x2A8, 0x2C0, 0x2E0, 0x2F8
    };
    const bool is270690 = Uses270690MessageLayout(gSites ? gSites->build : nullptr);
    const size_t *offsets = is270690 ? kOffsets270690 : kOffsetsPre270690;
    const size_t countOffsets = is270690
        ? (sizeof(kOffsets270690) / sizeof(kOffsets270690[0]))
        : (sizeof(kOffsetsPre270690) / sizeof(kOffsetsPre270690[0]));

    for (size_t i = 0; i < countOffsets; ++i) {
        std::string value;
        if (!ReadStrictLibcppStringAt(source, offsets[i], 2 * 1024 * 1024, &value) || value.empty()) {
            continue;
        }
        if (xmlOut && xmlOut->empty()) {
            if (value.find("<emoji") != std::string::npos || value.find("<EMOJI") != std::string::npos) {
                *xmlOut = value;
                if (debugSummary) {
                    [debugSummary appendFormat:@" [msg+0x%zx XML len=%zu]", offsets[i], value.size()];
                }
                continue;
            }
        }
        if (IsInterestingEmoticonString(value) && extrasOut && value.size() <= 4096) {
            extrasOut->push_back(value);
            if (debugSummary) {
                [debugSummary appendFormat:@" [msg+0x%zx len=%zu]", offsets[i], value.size()];
            }
        }
    }

    // 扫描 MessageData 中的 shared_ptr 子对象（+0x218 / +0x228 / +0x238）
    static const size_t kSubPtrOffsets[] = {0x218, 0x228, 0x238};
    for (size_t ptrOff : kSubPtrOffsets) {
        uintptr_t subPtr = 0;
        if (SafeRead(source + ptrOff, &subPtr, sizeof(subPtr)) && PlausiblePointer(subPtr)) {
            char tag[32];
            snprintf(tag, sizeof(tag), "sub0x%zx", ptrOff);
            ScanObjectForEmoticonStrings(reinterpret_cast<const void *>(subPtr),
                                         tag, 0x380, xmlOut, extrasOut, debugSummary);
        }
    }

    // 若尚未找到，检查 menuObject 头部（0x20..0x118）可能持有的 ViewModel / Emoticon 指针
    if (menuObject && (!xmlOut || xmlOut->empty()) && (!extrasOut || extrasOut->empty())) {
        auto *menuBase = reinterpret_cast<const uint8_t *>(menuObject);
        for (size_t off = 0x20; off + 8 <= kMessageDataOffset; off += 8) {
            uintptr_t ptr = 0;
            if (!SafeRead(menuBase + off, &ptr, sizeof(ptr)) || !PlausiblePointer(ptr)) continue;
            char tag[32];
            snprintf(tag, sizeof(tag), "menu0x%zx", off);
            ScanObjectForEmoticonStrings(reinterpret_cast<const void *>(ptr),
                                         tag, 0x380, xmlOut, extrasOut, debugSummary);
        }
    }
}

static void AppendDecryptItem(void *menuObject) {
    auto *base = reinterpret_cast<uint8_t *>(menuObject);
    uintptr_t begin = 0;
    uintptr_t end = 0;
    if (!SafeRead(base + 8, &begin, sizeof(begin)) ||
        !SafeRead(base + 16, &end, sizeof(end)) ||
        !PlausiblePointer(begin) || end <= begin) {
        return;
    }
    const uint64_t span = end - begin;
    if (span % kMenuItemStride != 0) return;
    const uint64_t count = span / kMenuItemStride;
    if (count == 0 || count > static_cast<uint64_t>(kMaxMenuItems)) return;
    if (MenuHasKey(reinterpret_cast<const uint8_t *>(begin), count, kDecryptKey, nullptr)) return;

    uint32_t type = 0;
    uint64_t sourceID = 0;
    std::string session;
    if (!ReadMessageHeader(menuObject, &type, &sourceID, &session)) {
        return;
    }
    auto *source = base + kMessageDataOffset;
    uint32_t subtype = 0;
    SafeRead(source + kMessageSubtypeOffset, &subtype, sizeof(subtype));

    std::string body;
    ReadLibcppStringAt(source, kMessageBodyOffset, 2 * 1024 * 1024, &body);
    NSString *nsBody = body.empty()
        ? @""
        : [[NSString alloc] initWithBytes:body.data() length:body.size() encoding:NSUTF8StringEncoding];
    if (!nsBody) nsBody = @"";

    BOOL isFileAppMsg = WCRMessageDecryptIsFileAppMsg(type, subtype, nsBody);
    BOOL eligible = NO;
    if (type == 1) {
        eligible = WCRMessageDecryptLooksLikeEncryptedText(nsBody);
    } else if (isFileAppMsg) {
        eligible = YES;
    } else if (type == 49 && WCRMessageDecryptLooksLikeEncryptedText(nsBody)) {
        eligible = YES;
    }
    if (!eligible) return;

    std::vector<std::string> candidates;
    if (isFileAppMsg) {
        candidates = CollectMessagePathCandidates(source);
    }

    try {
        auto payload = std::make_shared<RepeatPayload>(
            RepeatPayloadKind::Decrypt, type, subtype, std::move(body), std::move(candidates));
        void *action = CreateAction(menuObject, payload);
        if (!action) return;

        static const char titleBytes[] = "解密";
        void *title = reinterpret_cast<MakeTitleFn>(gSlide.load() + gSites->makeTitle)(
            titleBytes, -1);
        if (!title) {
            DeleteAction(action);
            return;
        }

        uint8_t style[kMenuStyleBytes] = {};
        if (!gSites ||
            !SafeRead(reinterpret_cast<const void *>(gSlide.load() + gSites->menuStyle),
                      style, sizeof(style))) {
            ReleaseRefcounted(title);
            DeleteAction(action);
            return;
        }

        alignas(16) uint8_t holder[kMenuHolderBytes] = {};
        const uintptr_t actionAddress = reinterpret_cast<uintptr_t>(action);
        memcpy(holder + kMenuHolderActionOffset, &actionAddress, sizeof(actionAddress));

        int flags = kMenuFlags;
        reinterpret_cast<AddMenuItemFn>(gSlide.load() + gSites->addMenuItem)(
            menuObject, kDecryptKey, &title, &flags, holder, style);
        ReleaseRefcounted(title);
        DeleteAction(action);

        uintptr_t updatedBegin = 0;
        uintptr_t updatedEnd = 0;
        if (!SafeRead(base + 8, &updatedBegin, sizeof(updatedBegin)) ||
            !SafeRead(base + 16, &updatedEnd, sizeof(updatedEnd)) ||
            updatedEnd <= updatedBegin ||
            (updatedEnd - updatedBegin) % kMenuItemStride != 0) {
            return;
        }
        const uint64_t updatedCount = (updatedEnd - updatedBegin) / kMenuItemStride;
        if (updatedCount == 0 || updatedCount > static_cast<uint64_t>(kMaxMenuItems)) return;
        if (!MenuHasKey(reinterpret_cast<const uint8_t *>(updatedBegin), updatedCount,
                        kDecryptKey, nullptr)) {
            return;
        }
        if (!ReorderNativeItems(menuObject, kDecryptKey)) {
            reinterpret_cast<std::vector<MenuItem> *>(base + 8)->pop_back();
            return;
        }
        LogLine([NSString stringWithFormat:@"append: decrypt item added type=%u subtype=%u",
                 type, subtype]);
    } catch (...) {
        LogLine(@"append: decrypt item failed");
    }
}

static void AppendEmoticonSaveItem(void *menuObject) {
    auto *base = reinterpret_cast<uint8_t *>(menuObject);
    uintptr_t begin = 0;
    uintptr_t end = 0;
    if (!SafeRead(base + 8, &begin, sizeof(begin)) ||
        !SafeRead(base + 16, &end, sizeof(end)) ||
        !PlausiblePointer(begin) || end <= begin) {
        return;
    }
    const uint64_t span = end - begin;
    if (span % kMenuItemStride != 0) return;
    const uint64_t count = span / kMenuItemStride;
    if (count == 0 || count > static_cast<uint64_t>(kMaxMenuItems)) return;
    if (MenuHasKey(reinterpret_cast<const uint8_t *>(begin), count, kEmoticonSaveKey, nullptr)) return;

    uint32_t type = 0;
    uint64_t sourceID = 0;
    std::string session;
    if (!ReadMessageHeader(menuObject, &type, &sourceID, &session)) {
        return;
    }
    if (type != kMessageTypeEmoticon) return;

    auto *source = base + kMessageDataOffset;
    uint32_t subtype = 0;
    SafeRead(source + kMessageSubtypeOffset, &subtype, sizeof(subtype));

    std::string body;
    std::vector<std::string> candidates;
    NSMutableString *debugSummary = [NSMutableString string];
    CollectEmoticonFields(menuObject, source, &body, &candidates, debugSummary);
    if (body.empty()) {
        ReadLibcppStringAt(source, kMessageBodyOffset, 2 * 1024 * 1024, &body);
    }

    try {
        auto payload = std::make_shared<RepeatPayload>(
            RepeatPayloadKind::EmoticonSave, type, subtype, std::move(body), std::move(candidates));
        void *action = CreateAction(menuObject, payload);
        if (!action) return;

        static const char titleBytes[] = "保存本地";
        void *title = reinterpret_cast<MakeTitleFn>(gSlide.load() + gSites->makeTitle)(
            titleBytes, -1);
        if (!title) {
            DeleteAction(action);
            return;
        }

        uint8_t style[kMenuStyleBytes] = {};
        if (!gSites ||
            !SafeRead(reinterpret_cast<const void *>(gSlide.load() + gSites->menuStyle),
                      style, sizeof(style))) {
            ReleaseRefcounted(title);
            DeleteAction(action);
            return;
        }

        alignas(16) uint8_t holder[kMenuHolderBytes] = {};
        const uintptr_t actionAddress = reinterpret_cast<uintptr_t>(action);
        memcpy(holder + kMenuHolderActionOffset, &actionAddress, sizeof(actionAddress));

        int flags = kMenuFlags;
        reinterpret_cast<AddMenuItemFn>(gSlide.load() + gSites->addMenuItem)(
            menuObject, kEmoticonSaveKey, &title, &flags, holder, style);
        ReleaseRefcounted(title);
        DeleteAction(action);

        uintptr_t updatedBegin = 0;
        uintptr_t updatedEnd = 0;
        if (!SafeRead(base + 8, &updatedBegin, sizeof(updatedBegin)) ||
            !SafeRead(base + 16, &updatedEnd, sizeof(updatedEnd)) ||
            updatedEnd <= updatedBegin ||
            (updatedEnd - updatedBegin) % kMenuItemStride != 0) {
            return;
        }
        const uint64_t updatedCount = (updatedEnd - updatedBegin) / kMenuItemStride;
        if (updatedCount == 0 || updatedCount > static_cast<uint64_t>(kMaxMenuItems)) return;
        if (!MenuHasKey(reinterpret_cast<const uint8_t *>(updatedBegin), updatedCount,
                        kEmoticonSaveKey, nullptr)) {
            return;
        }
        if (!ReorderNativeItems(menuObject, kEmoticonSaveKey)) {
            reinterpret_cast<std::vector<MenuItem> *>(base + 8)->pop_back();
            return;
        }
        LogLine([NSString stringWithFormat:@"append: emoticon save item added subtype=%u fields=%@",
                 subtype, debugSummary]);
    } catch (...) {
        LogLine(@"append: emoticon save item failed");
    }
}

static void AppendImageToEmoticonItem(void *menuObject) {
    if (!gMessageCopy) return;
    auto *base = reinterpret_cast<uint8_t *>(menuObject);
    uintptr_t begin = 0;
    uintptr_t end = 0;
    if (!SafeRead(base + 8, &begin, sizeof(begin)) ||
        !SafeRead(base + 16, &end, sizeof(end)) ||
        !PlausiblePointer(begin) || end <= begin) {
        return;
    }
    const uint64_t span = end - begin;
    if (span % kMenuItemStride != 0) return;
    const uint64_t count = span / kMenuItemStride;
    if (count == 0 || count > static_cast<uint64_t>(kMaxMenuItems)) return;
    if (MenuHasKey(reinterpret_cast<const uint8_t *>(begin), count, kImageToEmoticonKey, nullptr)) return;

    uint32_t type = 0;
    uint64_t sourceID = 0;
    std::string session;
    if (!ReadMessageHeader(menuObject, &type, &sourceID, &session)) {
        return;
    }
    if (type != kMessageTypeImage) return;

    try {
        auto payload = std::make_shared<RepeatPayload>(
            static_cast<uint8_t *>(menuObject) + kMessageDataOffset,
            std::move(session),
            RepeatPayloadKind::ImageToEmoticon);
        payload->type = type;
        payload->sourceID = sourceID;

        void *action = CreateAction(menuObject, payload);
        if (!action) return;

        static const char titleBytes[] = "转表情";
        void *title = reinterpret_cast<MakeTitleFn>(gSlide.load() + gSites->makeTitle)(
            titleBytes, -1);
        if (!title) {
            DeleteAction(action);
            return;
        }

        uint8_t style[kMenuStyleBytes] = {};
        if (!gSites ||
            !SafeRead(reinterpret_cast<const void *>(gSlide.load() + gSites->menuStyle),
                      style, sizeof(style))) {
            ReleaseRefcounted(title);
            DeleteAction(action);
            return;
        }

        alignas(16) uint8_t holder[kMenuHolderBytes] = {};
        const uintptr_t actionAddress = reinterpret_cast<uintptr_t>(action);
        memcpy(holder + kMenuHolderActionOffset, &actionAddress, sizeof(actionAddress));

        int flags = kMenuFlags;
        reinterpret_cast<AddMenuItemFn>(gSlide.load() + gSites->addMenuItem)(
            menuObject, kImageToEmoticonKey, &title, &flags, holder, style);
        ReleaseRefcounted(title);
        DeleteAction(action);

        uintptr_t updatedBegin = 0;
        uintptr_t updatedEnd = 0;
        if (!SafeRead(base + 8, &updatedBegin, sizeof(updatedBegin)) ||
            !SafeRead(base + 16, &updatedEnd, sizeof(updatedEnd)) ||
            updatedEnd <= updatedBegin ||
            (updatedEnd - updatedBegin) % kMenuItemStride != 0) {
            return;
        }
        const uint64_t updatedCount = (updatedEnd - updatedBegin) / kMenuItemStride;
        if (updatedCount == 0 || updatedCount > static_cast<uint64_t>(kMaxMenuItems)) return;
        if (!MenuHasKey(reinterpret_cast<const uint8_t *>(updatedBegin), updatedCount,
                        kImageToEmoticonKey, nullptr)) {
            return;
        }
        if (!ReorderNativeItems(menuObject, kImageToEmoticonKey)) {
            reinterpret_cast<std::vector<MenuItem> *>(base + 8)->pop_back();
            return;
        }
        LogLine(@"append: image-to-emoticon item added");
    } catch (...) {
        LogLine(@"append: image-to-emoticon item failed");
    }
}

static bool SubmitMessage(RepeatPayload *payload) {
    if (!payload || !gAddRecipient || !gForwardMessage || payload->type == 0 ||
        payload->sourceID == 0 || payload->session.empty()) {
        return false;
    }
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    if (!slide || !gSites || !VerifyForwardEntry(slide, nil)) {
        LogLine(@"invoke: native forward entry changed; skipped");
        return false;
    }
    try {
        ForwardTargets targets;
        std::string recipient = payload->session;
        reinterpret_cast<AddRecipientFn>(gAddRecipient)(&targets, 2, &recipient);

        const auto found = targets.accounts.find(2);
        if (targets.accounts.size() != 1 || found == targets.accounts.end() ||
            found->second.size() != 1 || *found->second.begin() != recipient ||
            !targets.additionalItems.empty() || !targets.wxworkRecipient.empty()) {
            LogLine(@"invoke: target validation failed");
            return false;
        }

        uintptr_t source[16] = {};
        ForwardCallbacks callbacks;
        auto noop = [] {};
        callbacks.first = noop;
        callbacks.second = noop;
        callbacks.third = noop;
        ForwardSubscription subscription = reinterpret_cast<ForwardMessageFn>(gForwardMessage)(
            &targets,
            payload->message,
            source,
            reinterpret_cast<const uintptr_t *>(&callbacks));
        const bool submitted = subscription.identifier != 0 && subscription.cancellation != nullptr;
        LogLine([NSString stringWithFormat:
            @"invoke: native forward submitted=%d type=%u", submitted ? 1 : 0, payload->type]);
        return submitted;
    } catch (...) {
        LogLine(@"invoke: native forward threw");
        return false;
    }
}

}  // namespace

extern "C" void *WCRMessageRepeatClone(void *self) {
    if (!self || !gTargetMalloc) return nullptr;
    auto *source = static_cast<uint8_t *>(self);
    auto *copy = static_cast<uint8_t *>(reinterpret_cast<MallocFn>(gTargetMalloc)(kActionBytes));
    if (!copy) return nullptr;
    memcpy(copy, source, kActionBytes);
    uintptr_t vtable = reinterpret_cast<uintptr_t>(gCallableVtable);
    memcpy(copy, &vtable, sizeof(vtable));

    void *control = nullptr;
    memcpy(&control, copy + 0x18, sizeof(control));
    if (control) {
        auto *owners = reinterpret_cast<std::atomic<uint64_t> *>(
            static_cast<uint8_t *>(control) + 8);
        owners->fetch_add(1, std::memory_order_relaxed);
    }
    return copy;
}

static bool ReadQStringAt(const void *slot, NSString **out) {
    if (!slot || !out) return false;
    void *dataPtr = nullptr;
    if (!SafeRead(slot, &dataPtr, sizeof(dataPtr)) ||
        !PlausiblePointer(reinterpret_cast<uintptr_t>(dataPtr))) {
        return false;
    }
    int32_t length = 0;
    int64_t byteOffset = 0;
    const auto *header = static_cast<const uint8_t *>(dataPtr);
    if (!SafeRead(header + 4, &length, sizeof(length)) ||
        !SafeRead(header + 16, &byteOffset, sizeof(byteOffset))) {
        return false;
    }
    if (length < 0 || length > 256 || byteOffset < 16 || byteOffset > 64) {
        return false;
    }
    if (length == 0) {
        *out = @"";
        return true;
    }
    std::vector<unichar> chars(static_cast<size_t>(length));
    if (!SafeRead(header + byteOffset, chars.data(), static_cast<size_t>(length) * sizeof(unichar))) {
        return false;
    }
    *out = [NSString stringWithCharacters:chars.data() length:static_cast<NSUInteger>(length)];
    return true;
}

static bool HasBuiltinWeChatIcon(uint32_t key) {
    switch (key) {
        case 1002: case 1011: case 1013: case 1015: case 1019: case 1022: case 1023:
        case 2001: case 2002: case 2005: case 2006: case 2009: case 2010: case 2012:
        case 3001: case 3004:
        case 4001: case 4003:
            return true;
        default:
            return false;
    }
}

static const char *NativeFallbackIconPathForMenuItem(uint32_t key, NSString *title) {
    if (HasBuiltinWeChatIcon(key) || title.length == 0) return nullptr;

    // 补齐微信自身未配置图标的右键菜单项（全部复用微信内置 :/wedesign/common/*_medium.svg 资源）。
    if ([title hasPrefix:@"复制"] || [title isEqualToString:@"Copy"]) {
        return ":/wedesign/common/copy_medium.svg";
    }
    if ([title hasPrefix:@"多选"] || [title isEqualToString:@"Select"]) {
        return ":/wedesign/common/checkmark_circle_medium.svg";
    }
    if ([title hasPrefix:@"提醒"] || [title isEqualToString:@"Remind"]) {
        return ":/wedesign/common/bell_on_medium.svg";
    }
    if ([title containsString:@"访达"] || [title isEqualToString:@"Show in Finder"]) {
        return ":/wedesign/common/folder_medium.svg";
    }
    if ([title hasPrefix:@"另存为"] || [title hasPrefix:@"Save As"]) {
        return ":/wedesign/common/download_medium.svg";
    }
    if ([title hasPrefix:@"打开方式"] || [title hasPrefix:@"Open With"]) {
        return ":/wedesign/common/square_arrow_up_medium.svg";
    }
    if ([title isEqualToString:@"打开"] || [title isEqualToString:@"Open"]) {
        return ":/wedesign/common/arrow_up_right_medium.svg";
    }
    if ([title hasPrefix:@"搜一搜"] || [title hasPrefix:@"Search"]) {
        return ":/wedesign/common/search_medium.svg";
    }
    if ([title containsString:@"表情"] || [title containsString:@"Sticker"]) {
        return ":/wedesign/common/smile_medium.svg";
    }
    if ([title hasPrefix:@"放大阅读"] || [title hasPrefix:@"Zoom"]) {
        return ":/wedesign/common/magnifying_glass_medium.svg";
    }
    if ([title hasPrefix:@"重新发送"] || [title hasPrefix:@"Resend"]) {
        return ":/wedesign/common/sending_medium.svg";
    }
    if ([title containsString:@"定位"]) {
        return ":/wedesign/common/location_medium.svg";
    }
    if ([title containsString:@"待办"]) {
        return ":/wedesign/common/todo_square_medium.svg";
    }
    if ([title hasPrefix:@"朗读"] || [title containsString:@"播放"]) {
        return ":/wedesign/common/audio_medium.svg";
    }
    return nullptr;
}

static void SetMenuItemIconIfEmpty(uint8_t *item, const char *iconPath) {
    if (!item || !iconPath || !gSites) return;
    void *oldIcon = nullptr;
    if (!SafeRead(item + 0x18, &oldIcon, sizeof(oldIcon)) ||
        !PlausiblePointer(reinterpret_cast<uintptr_t>(oldIcon))) {
        return;
    }
    int32_t oldRef = 0;
    int32_t oldLen = 0;
    const auto *header = static_cast<const uint8_t *>(oldIcon);
    if (!SafeRead(header, &oldRef, sizeof(oldRef)) ||
        !SafeRead(header + 4, &oldLen, sizeof(oldLen))) {
        return;
    }
    if (oldLen != 0) return;
    if (oldRef != -1 && (oldRef <= 0 || oldRef > 100000)) return;

    void *newIcon = reinterpret_cast<MakeTitleFn>(gSlide.load() + gSites->makeTitle)(iconPath, -1);
    if (!newIcon) return;
    memcpy(item + 0x18, &newIcon, sizeof(newIcon));
    ReleaseRefcounted(oldIcon);
}

static void FillMenuIcons(void *menuObject, bool fillNativeItems) {
    if (!menuObject || !gSites) return;
    auto *base = reinterpret_cast<uint8_t *>(menuObject);
    uintptr_t begin = 0;
    uintptr_t end = 0;
    if (!SafeRead(base + 8, &begin, sizeof(begin)) ||
        !SafeRead(base + 16, &end, sizeof(end)) ||
        !PlausiblePointer(begin) || end <= begin) {
        return;
    }
    const uint64_t span = end - begin;
    if (span % kMenuItemStride != 0) return;
    const uint64_t count = span / kMenuItemStride;
    if (count == 0 || count > static_cast<uint64_t>(kMaxMenuItems)) return;

    for (uint64_t index = 0; index < count; ++index) {
        uint8_t *item = reinterpret_cast<uint8_t *>(begin + index * kMenuItemStride);
        uint32_t key = 0;
        if (!SafeRead(item, &key, sizeof(key))) continue;
        if (key == kDecryptKey) {
            SetMenuItemIconIfEmpty(item, ":/wedesign/common/lock_medium.svg");
            continue;
        }
        if (key == kRepeatKey) {
            SetMenuItemIconIfEmpty(item, ":/wedesign/common/refresh_medium.svg");
            continue;
        }
        if (key == kEmoticonSaveKey) {
            SetMenuItemIconIfEmpty(item, ":/wedesign/common/download_medium.svg");
            continue;
        }
        if (key == kImageToEmoticonKey) {
            SetMenuItemIconIfEmpty(item, ":/wedesign/common/smile_medium.svg");
            continue;
        }
        if (!fillNativeItems) continue;
        NSString *title = nil;
        ReadQStringAt(item + 0x08, &title);
        const char *iconPath = NativeFallbackIconPathForMenuItem(key, title);
        if (iconPath) {
            SetMenuItemIconIfEmpty(item, iconPath);
        }
    }
}

extern "C" void WCRMessageRepeatBuilderHook(void *menuObject, void *menu, uintptr_t fillNames) {
    (void)menu;
    const bool wantRepeat = gEnabled.load(std::memory_order_acquire);
    const bool wantDecrypt = gDecryptEnabled.load(std::memory_order_acquire);
    const bool wantEmoticonSave = gEmoticonSaveEnabled.load(std::memory_order_acquire);
    const bool wantImageToEmoticon = gImageToEmoticonEnabled.load(std::memory_order_acquire);
    const bool wantIconFill = gMenuIconFillEnabled.load(std::memory_order_acquire);
    if ((!wantRepeat && !wantDecrypt && !wantEmoticonSave && !wantImageToEmoticon && !wantIconFill) ||
        !menuObject || fillNames != 1) {
        return;
    }
    if (gInBuilderHook) return;
    gInBuilderHook = true;
    @try {
        if (wantImageToEmoticon) AppendImageToEmoticonItem(menuObject);
        if (wantEmoticonSave) AppendEmoticonSaveItem(menuObject);
        if (wantDecrypt) AppendDecryptItem(menuObject);
        if (wantRepeat) AppendRepeatItem(menuObject);
        FillMenuIcons(menuObject, wantIconFill);
    } @catch (NSException *exception) {
        LogLine([NSString stringWithFormat:@"append: exception %@", exception.reason ?: @"unknown"]);
    } @catch (...) {
        LogLine(@"append: unknown exception");
    }
    gInBuilderHook = false;
}

#if defined(__x86_64__)
extern "C" void WCRMessageRepeatBuilderHookX86(void *menuObject, void *menu,
                                                uintptr_t fillNames) {
    WCRMessageRepeatBuilderHook(menuObject, menu, fillNames);
    auto original = gX86BuilderHook.original<BuildMenuX86Fn>();
    if (original) original(menuObject, menu, fillNames);
}
#endif

/// 微信菜单入口：保留参数寄存器，先追加菜单项，再跳回原函数第 4 条指令后。
#if defined(__arm64__)
__attribute__((naked)) extern "C" void WCRMessageRepeatBuilderStub(void) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-128]!\n"
        "stp x0, x1, [sp, #16]\n"
        "stp x2, x3, [sp, #32]\n"
        "stp x4, x5, [sp, #48]\n"
        "stp x6, x7, [sp, #64]\n"
        "str x8, [sp, #80]\n"
        "bl _WCRMessageRepeatBuilderHook\n"
        "ldp x0, x1, [sp, #16]\n"
        "ldp x2, x3, [sp, #32]\n"
        "ldp x4, x5, [sp, #48]\n"
        "ldp x6, x7, [sp, #64]\n"
        "ldr x8, [sp, #80]\n"
        "ldp x29, x30, [sp], #128\n"
        "adrp x16, _gWCRMessageRepeatTrampoline@PAGE\n"
        "ldr x16, [x16, _gWCRMessageRepeatTrampoline@PAGEOFF]\n"
        "br x16\n");
}
#else
extern "C" void WCRMessageRepeatBuilderStub(void) {}
#endif

extern "C" void WCRMessageRepeatOnInvoke(void *action) {
    if (!gInstalled.load() || !action) return;
    if (![NSThread isMainThread]) {
        LogLine(@"invoke: ignored off-main-thread click");
        return;
    }
    if (gInFlight.exchange(true)) return;
    void *rawPayload = nullptr;
    memcpy(&rawPayload, static_cast<uint8_t *>(action) + 0x10, sizeof(rawPayload));
    if (!rawPayload) {
        gInFlight.store(false);
        return;
    }
    @try {
        auto *payload = static_cast<RepeatPayload *>(rawPayload);
        if (payload->kind == RepeatPayloadKind::Decrypt) {
            if (gDecryptEnabled.load(std::memory_order_acquire)) {
                NSString *body = payload->bodyPayload.empty()
                    ? @""
                    : [[NSString alloc] initWithBytes:payload->bodyPayload.data()
                                               length:payload->bodyPayload.size()
                                             encoding:NSUTF8StringEncoding];
                NSMutableArray<NSString *> *candidates =
                    [NSMutableArray arrayWithCapacity:payload->candidatePaths.size()];
                for (const std::string &item : payload->candidatePaths) {
                    NSString *str = [[NSString alloc] initWithBytes:item.data()
                                                             length:item.size()
                                                           encoding:NSUTF8StringEncoding];
                    if (str.length > 0) [candidates addObject:str];
                }
                WCRMessageDecryptHandleChatMessage(payload->type, payload->subtype, body ?: @"", candidates);
            }
        } else if (payload->kind == RepeatPayloadKind::EmoticonSave) {
            if (gEmoticonSaveEnabled.load(std::memory_order_acquire)) {
                NSString *body = payload->bodyPayload.empty()
                    ? @""
                    : [[NSString alloc] initWithBytes:payload->bodyPayload.data()
                                               length:payload->bodyPayload.size()
                                             encoding:NSUTF8StringEncoding];
                NSMutableArray<NSString *> *candidates =
                    [NSMutableArray arrayWithCapacity:payload->candidatePaths.size()];
                for (const std::string &item : payload->candidatePaths) {
                    NSString *str = [[NSString alloc] initWithBytes:item.data()
                                                             length:item.size()
                                                           encoding:NSUTF8StringEncoding];
                    if (str.length > 0) [candidates addObject:str];
                }
                WCREmoticonSaveHandleChatMessage(body ?: @"", candidates);
            }
        } else if (payload->kind == RepeatPayloadKind::ImageToEmoticon) {
            if (gImageToEmoticonEnabled.load(std::memory_order_acquire)) {
                NSString *session = payload->session.empty()
                    ? @""
                    : [[NSString alloc] initWithBytes:payload->session.data()
                                               length:payload->session.size()
                                             encoding:NSUTF8StringEncoding];
                WCRImageToEmoticonHandleChatMessage(payload->message, session);
            }
        } else if (gEnabled.load(std::memory_order_acquire)) {
            SubmitMessage(payload);
        }
    } @catch (NSException *exception) {
        LogLine([NSString stringWithFormat:@"invoke: exception %@", exception.reason ?: @"unknown"]);
    } @catch (...) {
        LogLine(@"invoke: unknown exception");
    }
    gInFlight.store(false);
}

/// 自定义 action 的调用槽。x0 是 action 对象，转发完成后直接返回。
#if defined(__arm64__)
__attribute__((naked)) extern "C" void WCRMessageRepeatInvokeStub(void) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-16]!\n"
        "bl _WCRMessageRepeatOnInvoke\n"
        "ldp x29, x30, [sp], #16\n"
        "ret\n");
}
#else
extern "C" void WCRMessageRepeatInvokeStub(void) {}
#endif

#if defined(__x86_64__)
BOOL WCRVerifyIntel421Forward(uintptr_t slide, const char *build, uint64_t copy, uint64_t destroy,
                              uint64_t recipient, uint64_t forward, uint64_t vtable, NSError **error) {
    const RepeatSites *sites = RepeatSitesFor(build);
    const bool appStore = build && strcmp(build, "270627") == 0;
    const bool supportedWeb = build && (strcmp(build, "270692") == 0 || strcmp(build, "270860") == 0 ||
                                      strcmp(build, "270861") == 0);
    if (!slide || !sites || (!appStore && !supportedWeb) ||
        sites->messageCopy != copy || sites->messageDestroy != destroy ||
        sites->addRecipient != recipient || sites->forwardMessage != forward ||
        sites->messageDataVtable != vtable) {
        if (error) *error = RepeatError(@"转发入口与当前构建不一致");
        return NO;
    }
    const uint32_t copyHead[] = {0xE5894855, 0x56415741, 0x54415541, 0x89495053};
    const uint32_t destroyHead[] = {0xE5894855, 0x48535641, 0x8B4CFB89,
                                    appStore ? 0x000300B7u : 0x000320B7u};
    uint8_t copyProbe[] = {0x48, 0x8d, 0x05, 0, 0, 0, 0, 0x48, 0x89, 0x07};
    const int32_t vtableDelta = static_cast<int32_t>(vtable - (copy + 0x1b));
    memcpy(copyProbe + 3, &vtableDelta, sizeof(vtableDelta));
    uint8_t recipientProbe[] = {0xbf, 0x40, 0, 0, 0, 0xe8, 0, 0, 0, 0};
    const int32_t allocationDelta = static_cast<int32_t>(sites->targetMalloc - (recipient + 0x10d));
    memcpy(recipientProbe + 6, &allocationDelta, sizeof(allocationDelta));
    return VerifyEntry(slide, copy, copyHead, "消息复制", error) &&
           VerifyX86Probe(slide, copy, 0x14, copyProbe, sizeof(copyProbe), "消息虚表", error) &&
           VerifyEntry(slide, destroy, destroyHead, "消息析构", error) &&
           VerifyEntry(slide, recipient, kAddRecipientPrologue270416, "目标插入", error) &&
           VerifyX86StackFrame(slide, recipient, 0x38, false, "目标插入", error) &&
           VerifyX86Probe(slide, recipient, 0x103, recipientProbe, sizeof(recipientProbe), "收件人分配", error) &&
           VerifyEntry(slide, forward, kForwardMessagePrologue270416, "原生转发", error) &&
           VerifyX86StackFrame(slide, forward, 0x168, true, "原生转发", error) &&
           VerifyX86ForwardProbe(slide, forward, error);
}
#endif

BOOL WCRMessageRepeatSupportsProfile(const WCRPatchProfile *profile) {
#if defined(__x86_64__)
    if (!profile || !profile->buildVersion) return NO;
    const RepeatSites *sites = RepeatSitesFor(profile->buildVersion);
    return sites && profile->repeatMenuBuilderAddress != 0 &&
           profile->repeatMenuBuilderAddress == sites->buildMenu;
#else
    return profile && profile->repeatMenuBuilderAddress != 0 &&
           RepeatSitesFor(profile->buildVersion) != nullptr;
#endif
}

static BOOL EnsureMenuHookInstalled(const WCRPatchProfile *profile, NSError **error) {
    if (gInstalled.load()) return YES;
    if (!WCRMessageRepeatSupportsProfile(profile)) {
        if (error) *error = RepeatError(@"当前微信构建没有消息菜单所需的入口");
        return NO;
    }
    gSites = RepeatSitesFor(profile->buildVersion);
    if (!gSites) {
        if (error) *error = RepeatError(@"当前微信构建没有消息菜单站点表");
        return NO;
    }

    uintptr_t slide = CurrentWeChatSlide();
    if (!slide) {
        if (error) *error = RepeatError(@"wechat.dylib 尚未加载");
        return NO;
    }

    uint64_t builderOffset = gSites->buildMenu;
    const uint32_t *builderPrologue = nullptr;
#if defined(__x86_64__)
    if (strcmp(gSites->build, "270416") == 0) {
        builderPrologue = kBuildMenuPrologue270416;
    } else if (profile->repeatMenuBuilderAddress != 0) {
        builderOffset = profile->repeatMenuBuilderAddress;
        builderPrologue = profile->repeatMenuBuilderPrologue;
    }
#else
    builderPrologue = profile->repeatMenuBuilderPrologue;
#endif
    if (!builderOffset || !builderPrologue) {
        if (error) *error = RepeatError(@"消息菜单入口序言未登记");
        return NO;
    }

    uint8_t expectedBuilderPrologue[16] = {};
    for (int index = 0; index < 4; ++index) {
        memcpy(expectedBuilderPrologue + index * 4, &builderPrologue[index], 4);
    }

    auto *entry = reinterpret_cast<uint8_t *>(slide + builderOffset);
    uint8_t current[16] = {};
    if (!SafeRead(entry, current, sizeof(current))) {
        if (error) *error = RepeatError(@"无法读取消息菜单入口");
        return NO;
    }
    if (memcmp(current, expectedBuilderPrologue, sizeof(current)) != 0) {
        NSMutableString *actual = [NSMutableString string];
        for (uint8_t byte : current) [actual appendFormat:@"%02x", byte];
        LogLine([NSString stringWithFormat:@"install: prologue mismatch %@", actual]);
        if (error) *error = RepeatError([NSString stringWithFormat:
            @"消息菜单入口字节不匹配（当前 %@）", actual]);
        return NO;
    }

#if defined(__x86_64__)
    static const uint8_t kMessageCopyProbe[11] = {
        0x48, 0x8D, 0x05, 0xDF, 0x13, 0xE7, 0x09, 0x48, 0x83, 0xC0, 0x10};
    static const uint8_t kAddRecipientProbe[10] = {
        0xBF, 0x40, 0x00, 0x00, 0x00, 0xE8, 0x8A, 0x2E, 0xCA, 0x05};
    const bool legacyIntel = strcmp(gSites->build, "270416") == 0;
    const bool is270860 = strcmp(gSites->build, "270860") == 0;
    const bool is270861 = strcmp(gSites->build, "270861") == 0;
    const uint32_t title421[] = {0xE5894855, 0x89485053, 0xFF8548FB, 0x83C0940F};
    const uint32_t free421Store[] = {0xE5894855, 0xAD058D48, 0x480190CA, 0x0674C739};
    const uint32_t free421Web[] = {0xE5894855, 0x2D058D48, 0x480197D6, 0x0674C739};
    const uint32_t free422[] = {0xE5894855, 0x1D058D48, 0x4801A99D, 0x0674C739};
    const uint32_t free270861[] = {0xE5894855, 0x9D058D48, 0x4801A97B, 0x0674C739};
    const uint32_t menuItemCopyPrologue270860[] = {
        0xE5894855, 0x56415741, 0x54415541, 0x89495053};
    const uint32_t *free421 = is270861 ? free270861
                                       : (is270860 ? free422
                                                   : (strcmp(gSites->build, "270627") == 0 ? free421Store : free421Web));
    const uint32_t *menuItemCopyPrologue = (is270860 || is270861) ? menuItemCopyPrologue270860
                                                                  : kMenuItemCopyPrologue270416;
    if (!VerifyEntry(slide, gSites->addMenuItem, kAddMenuItemPrologue270416,
                     "复读添加菜单项", error) ||
        !VerifyX86StackFrame(slide, gSites->addMenuItem, 0x288, true,
                             "复读添加菜单项", error) ||
        !VerifyEntry(slide, gSites->makeTitle, legacyIntel ? kMakeTitlePrologue270416 : title421,
                     "复读标题构造", error) ||
        (legacyIntel && (!VerifyEntry(slide, gSites->messageCopy, kMessageCopyPrologue270416,
                     "复读消息快照", error) ||
        !VerifyX86StackFrame(slide, gSites->messageCopy, 0xA8, true,
                             "复读消息快照", error) ||
        !VerifyX86Probe(slide, gSites->messageCopy, kMessageCopyProbeOffset270416,
                        kMessageCopyProbe, sizeof(kMessageCopyProbe),
                        "复读消息快照", error) ||
        !VerifyEntry(slide, gSites->messageDestroy, kMessageDestroyPrologue270416,
                     "复读消息快照析构", error) ||
        !VerifyEntry(slide, gSites->addRecipient, kAddRecipientPrologue270416,
                     "复读目标插入", error) ||
        !VerifyX86StackFrame(slide, gSites->addRecipient, 0x28, false,
                             "复读目标插入", error) ||
        !VerifyX86Probe(slide, gSites->addRecipient, kAddRecipientProbeOffset270416,
                        kAddRecipientProbe, sizeof(kAddRecipientProbe),
                        "复读目标插入", error))) ||
        !VerifyEntry(slide, gSites->qstringFree, legacyIntel ? kQStringFreePrologue270416 : free421,
                     "复读标题释放", error) ||
        !VerifyForwardEntry(slide, error) ||
        !VerifyEntry(slide, gSites->menuItemCopy, menuItemCopyPrologue,
                     "复读菜单项复制", error) ||
        !VerifyEntry(slide, gSites->menuItemMove, kMenuItemMovePrologue270416,
                     "复读菜单项移动", error) ||
        !VerifyEntry(slide, gSites->menuItemDestroy, kMenuItemDestroyPrologue270416,
                     "复读菜单项析构", error) ||
        !VerifyX86StackFrame(slide, builderOffset, legacyIntel ? 0x228 : 0x238, true,
                             "消息菜单入口", error)) {
        return NO;
    }
#else
    static const uint32_t menuPrologue[4] = {0xa9bb67fa, 0xa9015ff8, 0xa90257f6, 0xa9034ff4};
    // 270604 的菜单项添加函数改成 6 个寄存器一起入栈。
    static const uint32_t menuPrologue270604[4] = {
        0xa9ba6ffc, 0xa90167fa, 0xa9025ff8, 0xa90357f6};
    static const uint32_t titlePrologue[4] = {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
    // 前 16 字节和对象方法 0x1dd89d0 相同。后面这 4 条才是 fromUtf8：
    // 270604..270692 为 cbz x0 / cmn w1,#-1 / b.ne / mov x19,x0；
    // 270860 编译器改写成 cmn w1,#1 / ccmp x0,#0,#4,eq / b.eq / mov x19,x0。
    static const uint32_t titleFollow270604[4] = {
        0xb4000100, 0x3100043f, 0x540000c1, 0xaa0003f3};
    static const uint32_t titleFollow270860[4] = {
        0x3100043f, 0xfa400804, 0x540000c0, 0xaa0003f3};
    static const uint32_t messageCopyPrologue[4] = {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
    // 270604 的消息复制序言不同：x20 直接接在 x19 后面入栈。
    static const uint32_t messageCopyPrologue270604[4] = {
        0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0103f4};
    static const uint32_t messageDestroyPrologue[4] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f3};
    static const uint32_t addRecipientPrologue[4] = {0xd10183ff, 0xa9025ff8, 0xa90357f6, 0xa9044ff4};
    // 270390 的收件人多留了 0x10 栈。x0/x1/x2 的用法没变，前 4 条因此不同。
    static const uint32_t addRecipientPrologue270390[4] = {
        0xd101c3ff, 0xa9035ff8, 0xa90457f6, 0xa9054ff4};
    const uint32_t *addPrologue = addRecipientPrologue;
    const uint32_t *addMenuPrologue = menuPrologue;
    const uint32_t *copyPrologue = messageCopyPrologue;
    if (strcmp(gSites->build, "270390") == 0 || Is421Build(gSites->build)) {
        addPrologue = addRecipientPrologue270390;
    }
    if (Is421Build(gSites->build)) {
        addMenuPrologue = menuPrologue270604;
        copyPrologue = messageCopyPrologue270604;
    }
    // 0xcf5264 复制 0x190 字节菜单项，序言与 0xcf4058 相同；不能套用
    // 附近 vector 搬运函数的较短序言。
    static const uint32_t itemCopyPrologue[4] = {0xa9bb67fa, 0xa9015ff8, 0xa90257f6, 0xa9034ff4};
    static const uint32_t itemMovePrologue[4] = {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd, 0x910083fd};
    static const uint32_t itemDestroyPrologue[4] = {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0003f3};

    if (!VerifyEntry(slide, gSites->addMenuItem, addMenuPrologue, "复读添加菜单项", error) ||
        !VerifyEntry(slide, gSites->makeTitle, titlePrologue, "复读标题构造", error) ||
        !VerifyEntry(slide, gSites->messageCopy, copyPrologue, "复读消息快照", error) ||
        !VerifyEntry(slide, gSites->messageDestroy, messageDestroyPrologue, "复读消息快照析构", error) ||
        !VerifyEntry(slide, gSites->addRecipient, addPrologue, "复读目标插入", error) ||
        !VerifyForwardEntry(slide, error) ||
        !VerifyEntry(slide, gSites->menuItemCopy, itemCopyPrologue, "复读菜单项复制", error) ||
        !VerifyEntry(slide, gSites->menuItemMove, itemMovePrologue, "复读菜单项移动", error) ||
        !VerifyEntry(slide, gSites->menuItemDestroy, itemDestroyPrologue, "复读菜单项析构", error)) {
        return NO;
    }
    const uint32_t *titleFollow =
        (strcmp(gSites->build, "270860") == 0 || strcmp(gSites->build, "270861") == 0)
            ? titleFollow270860 : titleFollow270604;
    if (Is421Build(gSites->build) &&
        !VerifyEntry(slide, gSites->makeTitle + 16, titleFollow, "复读标题构造", error)) {
        return NO;
    }
#endif

    NSError *vtableError = nil;
    if (!SetupCallableVtable(slide, &vtableError)) {
        if (error) *error = vtableError;
        return NO;
    }

#if defined(__x86_64__)
    gSlide.store(slide);
    gTargetMalloc = reinterpret_cast<void *>(slide + gSites->targetMalloc);
    gTargetFree = reinterpret_cast<void *>(slide + gSites->targetFree);
    gQStringFree = reinterpret_cast<void *>(slide + gSites->qstringFree);
    gMessageCopy = reinterpret_cast<void *>(slide + gSites->messageCopy);
    gMessageDestroy = reinterpret_cast<void *>(slide + gSites->messageDestroy);
    gAddRecipient = reinterpret_cast<void *>(slide + gSites->addRecipient);
    gForwardMessage = reinterpret_cast<void *>(slide + gSites->forwardMessage);
    gMenuItemCopy = reinterpret_cast<void *>(slide + gSites->menuItemCopy);
    gMenuItemMove = reinterpret_cast<void *>(slide + gSites->menuItemMove);
    gMenuItemDestroy = reinterpret_cast<void *>(slide + gSites->menuItemDestroy);

    if (!WCRX86HookInstall(&gX86BuilderHook, entry, expectedBuilderPrologue,
                           sizeof(expectedBuilderPrologue), 13,
                           reinterpret_cast<void *>(&WCRMessageRepeatBuilderHookX86),
                           error)) {
        gSlide.store(0);
        return NO;
    }
    memcpy(gSavedPrologue, current, sizeof(current));
    gBuilderEntry = entry;
#else
    void *trampoline = mmap(nullptr, kTrampolineBytes, PROT_READ | PROT_WRITE,
                            MAP_ANON | MAP_PRIVATE, -1, 0);
    if (trampoline == MAP_FAILED) {
        if (error) *error = RepeatError(@"无法分配复读跳板");
        return NO;
    }
    auto *bytes = static_cast<uint8_t *>(trampoline);
    memcpy(bytes, current, 16);
    uint32_t tail[2] = {0x58000050u, 0xD61F0200u};  // ldr x16,#8; br x16
    memcpy(bytes + 16, tail, sizeof(tail));
    uint64_t continueAddress = reinterpret_cast<uint64_t>(entry) + 16;
    memcpy(bytes + 24, &continueAddress, sizeof(continueAddress));
    sys_icache_invalidate(bytes, kTrampolineBytes);
    if (mprotect(trampoline, kTrampolineBytes, PROT_READ | PROT_EXEC) != 0) {
        munmap(trampoline, kTrampolineBytes);
        if (error) *error = RepeatError(@"无法将复读跳板设为可执行");
        return NO;
    }

    uint8_t patch[16] = {};
    memcpy(patch, tail, sizeof(tail));
    uint64_t hookAddress = reinterpret_cast<uint64_t>(&WCRMessageRepeatBuilderStub);
    memcpy(patch + 8, &hookAddress, sizeof(hookAddress));

    gSlide.store(slide);
    gTargetMalloc = reinterpret_cast<void *>(slide + gSites->targetMalloc);
    gTargetFree = reinterpret_cast<void *>(slide + gSites->targetFree);
    gQStringFree = reinterpret_cast<void *>(slide + gSites->qstringFree);
    gMessageCopy = reinterpret_cast<void *>(slide + gSites->messageCopy);
    gMessageDestroy = reinterpret_cast<void *>(slide + gSites->messageDestroy);
    gAddRecipient = reinterpret_cast<void *>(slide + gSites->addRecipient);
    gForwardMessage = reinterpret_cast<void *>(slide + gSites->forwardMessage);
    gMenuItemCopy = reinterpret_cast<void *>(slide + gSites->menuItemCopy);
    gMenuItemMove = reinterpret_cast<void *>(slide + gSites->menuItemMove);
    gMenuItemDestroy = reinterpret_cast<void *>(slide + gSites->menuItemDestroy);
    gWCRMessageRepeatTrampoline = trampoline;

    NSError *patchError = nil;
    if (!WCRPatchCodeBytes(entry, patch, sizeof(patch), &patchError)) {
        gWCRMessageRepeatTrampoline = nullptr;
        gSlide.store(0);
        munmap(trampoline, kTrampolineBytes);
        if (error) *error = patchError;
        return NO;
    }

    memcpy(gSavedPrologue, current, sizeof(current));
    gBuilderEntry = entry;
#endif
    gInstalled.store(true);
    LogLine([NSString stringWithFormat:@"install: ok entry=%p slide=0x%llx",
             entry, (unsigned long long)slide]);
    return YES;
}

static BOOL UninstallMenuHookIfIdle(NSError **error) {
    if (gEnabled.load() || gDecryptEnabled.load() ||
        gEmoticonSaveEnabled.load() || gImageToEmoticonEnabled.load() ||
        gMenuIconFillEnabled.load()) {
        return YES;
    }
    if (!gInstalled.load()) return YES;

#if defined(__x86_64__)
    if (WCRX86HookIsInstalled(&gX86BuilderHook) &&
        !WCRX86HookUninstall(&gX86BuilderHook, error)) {
        return NO;
    }
#else
    NSError *patchError = nil;
    if (gBuilderEntry &&
        !WCRPatchCodeBytes(gBuilderEntry, gSavedPrologue, sizeof(gSavedPrologue), &patchError)) {
        if (error) *error = patchError;
        return NO;
    }
    if (gWCRMessageRepeatTrampoline) {
        mprotect(gWCRMessageRepeatTrampoline, kTrampolineBytes, PROT_READ | PROT_WRITE);
        munmap(gWCRMessageRepeatTrampoline, kTrampolineBytes);
        gWCRMessageRepeatTrampoline = nullptr;
    }
#endif
    gBuilderEntry = nullptr;
    gSlide.store(0);
    gInstalled.store(false);
    LogLine(@"uninstall: ok");
    return YES;
}

static BOOL DisableMenuFeature(std::atomic_bool &enabled, NSError **error) {
    const bool previous = enabled.exchange(false);
    if (UninstallMenuHookIfIdle(error)) return YES;
    enabled.store(previous);
    return NO;
}

BOOL WCRMessageRepeatInstall(const WCRPatchProfile *profile, NSError **error) {
    if (!EnsureMenuHookInstalled(profile, error)) return NO;
    gEnabled.store(true);
    return YES;
}

BOOL WCRMessageRepeatUninstall(NSError **error) {
    return DisableMenuFeature(gEnabled, error);
}

BOOL WCRMessageRepeatIsInstalled(void) {
    return gInstalled.load() && gEnabled.load();
}

BOOL WCRMessageRepeatInstallDecrypt(const WCRPatchProfile *profile, NSError **error) {
    if (!EnsureMenuHookInstalled(profile, error)) return NO;
    gDecryptEnabled.store(true);
    return YES;
}

BOOL WCRMessageRepeatUninstallDecrypt(NSError **error) {
    return DisableMenuFeature(gDecryptEnabled, error);
}

BOOL WCRMessageRepeatIsDecryptInstalled(void) {
    return gInstalled.load() && gDecryptEnabled.load();
}

BOOL WCRMessageRepeatInstallEmoticonSave(const WCRPatchProfile *profile, NSError **error) {
    if (!EnsureMenuHookInstalled(profile, error)) return NO;
    gEmoticonSaveEnabled.store(true);
    return YES;
}

BOOL WCRMessageRepeatUninstallEmoticonSave(NSError **error) {
    return DisableMenuFeature(gEmoticonSaveEnabled, error);
}

BOOL WCRMessageRepeatIsEmoticonSaveInstalled(void) {
    return gInstalled.load() && gEmoticonSaveEnabled.load();
}

BOOL WCRMessageRepeatInstallImageToEmoticon(const WCRPatchProfile *profile, NSError **error) {
    if (!WCRImageToEmoticonPrepare(profile, error)) return NO;
    if (!EnsureMenuHookInstalled(profile, error)) return NO;
    gImageToEmoticonEnabled.store(true);
    return YES;
}

BOOL WCRMessageRepeatUninstallImageToEmoticon(NSError **error) {
    return DisableMenuFeature(gImageToEmoticonEnabled, error);
}

BOOL WCRMessageRepeatIsImageToEmoticonInstalled(void) {
    return gInstalled.load() && gImageToEmoticonEnabled.load();
}

BOOL WCRMessageRepeatInstallMenuIconFill(const WCRPatchProfile *profile, NSError **error) {
    if (!EnsureMenuHookInstalled(profile, error)) return NO;
    gMenuIconFillEnabled.store(true);
    return YES;
}

BOOL WCRMessageRepeatUninstallMenuIconFill(NSError **error) {
    return DisableMenuFeature(gMenuIconFillEnabled, error);
}

BOOL WCRMessageRepeatIsMenuIconFillInstalled(void) {
    return gInstalled.load() && gMenuIconFillEnabled.load();
}
