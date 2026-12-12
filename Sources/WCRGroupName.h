#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 在微信线程上读群名并写进联系人缓存。非群会话或读不到时不做修改。
/// 普通群是数字@chatroom，互通群还有 @im.chatroom 和 @openim。
void WCRGroupNameLearn(NSString * _Nullable sessionID);

/// 缓存或当场读到的群名。读不到、或结果仍是会话 ID 时返回 nil。
NSString * _Nullable WCRGroupNameTitle(NSString * _Nullable sessionID);

NS_ASSUME_NONNULL_END
