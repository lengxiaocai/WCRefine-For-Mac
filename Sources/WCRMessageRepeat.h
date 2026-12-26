#import <Foundation/Foundation.h>

#import "WCRPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 消息复读：在 270135 的消息长按菜单顶部追加「复读」。
/// 构建菜单时复制当前 MessageData 快照，点击后交给微信原生转发提交链，
/// 将文字、语音、图片、视频、文件/链接、表情等原消息发回当前会话。
BOOL WCRMessageRepeatSupportsProfile(const WCRPatchProfile * _Nullable profile);
BOOL WCRMessageRepeatInstall(const WCRPatchProfile *profile, NSError **error);
BOOL WCRMessageRepeatUninstall(NSError **error);
BOOL WCRMessageRepeatIsInstalled(void);

#if defined(__x86_64__)
BOOL WCRVerifyIntel421Forward(uintptr_t slide, const char *build, uint64_t copy, uint64_t destroy,
                              uint64_t recipient, uint64_t forward, uint64_t vtable, NSError **error);
#endif

/// 消息解密复用同一个消息右键菜单构建 Hook，避免与消息复读冲突。
BOOL WCRMessageRepeatInstallDecrypt(const WCRPatchProfile *profile, NSError **error);
BOOL WCRMessageRepeatUninstallDecrypt(NSError **error);
BOOL WCRMessageRepeatIsDecryptInstalled(void);

/// 补全聊天右键菜单缺失图标，独立开关控制，复用同一个菜单构建 Hook。
BOOL WCRMessageRepeatInstallMenuIconFill(const WCRPatchProfile *profile, NSError **error);
BOOL WCRMessageRepeatUninstallMenuIconFill(NSError **error);
BOOL WCRMessageRepeatIsMenuIconFillInstalled(void);

/// 表情保存本地同样复用同一个消息右键菜单构建 Hook，在表情消息右键菜单中追加「保存本地」。
BOOL WCRMessageRepeatInstallEmoticonSave(const WCRPatchProfile *profile, NSError **error);
BOOL WCRMessageRepeatUninstallEmoticonSave(NSError **error);
BOOL WCRMessageRepeatIsEmoticonSaveInstalled(void);

/// 图片转表情同样复用同一个消息右键菜单构建 Hook，在图片消息右键菜单中追加「转表情」。
BOOL WCRMessageRepeatInstallImageToEmoticon(const WCRPatchProfile *profile, NSError **error);
BOOL WCRMessageRepeatUninstallImageToEmoticon(NSError **error);
BOOL WCRMessageRepeatIsImageToEmoticonInstalled(void);

NS_ASSUME_NONNULL_END
