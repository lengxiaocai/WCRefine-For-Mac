#import <Foundation/Foundation.h>

#import "WCRPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 两处转发选择器入口都登记了才返回 YES。缺任一处时菜单置灰，不猜地址。
BOOL WCRForwardLimitSupportsProfile(const WCRPatchProfile *profile);

/// 把转发弹窗的会话多选上限从 9 改成 0（不设上限）。
/// 微信选择器内部在 maxSelectCount == 0 时会跳过上限校验；
/// 4.2.1 起紧跟 csinc，把 mov w9, #9 改成 mov w9, #0 后多选为 0、单选仍保持 1。
/// 序言窗口不对、构建未登记或 wechat.dylib 还没加载时不写内存。
BOOL WCRForwardLimitInstall(const WCRPatchProfile *profile, NSError **error);

/// 把两处指令恢复成进入前的字节。
BOOL WCRForwardLimitUninstall(NSError **error);

BOOL WCRForwardLimitIsInstalled(void);

NS_ASSUME_NONNULL_END
