#import "WCRPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 重新查询当前微信账号，不改变收款绑定。
NSString * _Nullable WCRCurrentReplyAccount(void);

FOUNDATION_EXPORT NSString *const kWCRRedPacketPrivateKey;
FOUNDATION_EXPORT NSString *const kWCRRedPacketGroupKey;
FOUNDATION_EXPORT NSString *const kWCRTransferAccountKey;
FOUNDATION_EXPORT NSString *const kWCRTransferPrivateAccountKey;
FOUNDATION_EXPORT NSString *const kWCRTransferGroupAccountKey;
/// 领取延迟（毫秒，NSNumber）。
FOUNDATION_EXPORT NSString *const kWCRAutoReceiveDelayKey;
/// 领取成功后自动回复文本（NSString）。红包和转账各自独立，空表示不回复。
FOUNDATION_EXPORT NSString *const kWCRAutoReceivePacketReplyKey;
FOUNDATION_EXPORT NSString *const kWCRAutoReceiveTransferReplyKey;

BOOL WCRAutoReceiveSupportsProfile(const WCRPatchProfile * _Nullable profile);
BOOL WCRTransferReceiveSupportsProfile(const WCRPatchProfile * _Nullable profile);
BOOL WCRAutoReceiveEnabledForKey(NSString *key);
NSData * _Nullable WCRAutoReceiveAccountToken(void);
/// 同上，但把失败原因写入 error，便于菜单给出准确提示。
NSData * _Nullable WCRAutoReceiveAccountTokenWithError(NSError * _Nullable * _Nullable error);
/// 读取/写入领取延迟与自动回复；写入在主线程调用。
int64_t WCRAutoReceiveDelayMilliseconds(void);
void WCRAutoReceiveSetDelayMilliseconds(int64_t milliseconds);
NSString * _Nullable WCRAutoReceiveReplyText(BOOL transfer);
void WCRAutoReceiveSetReplyText(NSString * _Nullable text, BOOL transfer);
/// 最近一次红包/转账处理状态（用于菜单提示），没有记录时返回 nil。
NSString * _Nullable WCRAutoReceiveStatusText(BOOL transfer);
BOOL WCRAutoReceiveConfigure(const WCRPatchProfile * _Nullable profile,
                             NSData * _Nullable privatePacketAccount,
                             NSData * _Nullable groupPacketAccount,
                             NSData * _Nullable privateTransferAccount,
                             NSData * _Nullable groupTransferAccount,
                             NSError * _Nullable * _Nullable error);
void WCRAutoReceiveObserveFinalizedObject(const void *object, uint32_t mode);
/// 写入自动收款诊断日志（沙箱临时目录 wcrefine-autoreceive.log）。
void WCRAutoReceiveDebugLog(NSString *message);

NS_ASSUME_NONNULL_END
