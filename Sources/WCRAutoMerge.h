#import <Foundation/Foundation.h>

#import "WCRPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 显示阈值、默认勾选、发送合并校验三处都登记了才返回 YES。缺任一处时菜单置灰，不猜地址。
BOOL WCRAutoMergeSupportsProfile(const WCRPatchProfile *profile);

/// 把「发送后合并展示照片」从 3 张改成 2 张，并让还没手动取消过的会话默认勾选。
/// 显示：cmp wR, #2 / cset gt 改成 cmp #1，count >= 2 才出现勾选框，1 张仍然不出现。
/// 默认勾选：m_sessionMergeMap 未命中时 mov wR, #0 改成 mov #1。会话里已记下的选择不动。
/// 发送：cmp wR, #2 / csel le 改成 cmp #1，count >= 2 且已勾选才走合并分组。
/// 序言窗口不对、构建未登记或 wechat.dylib 还没加载时不写内存。
BOOL WCRAutoMergeInstall(const WCRPatchProfile *profile, NSError **error);

/// 把三处指令恢复成进入前的字节。
BOOL WCRAutoMergeUninstall(NSError **error);

BOOL WCRAutoMergeIsInstalled(void);

NS_ASSUME_NONNULL_END
