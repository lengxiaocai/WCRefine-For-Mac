#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 在微信线程上读群名并写进联系人缓存。非群会话或读不到时不做修改。
/// 普通群是数字@chatroom，互通群还有 @im.chatroom 和 @openim。
void WCRGroupNameLearn(NSString * _Nullable sessionID);

/// 缓存或当场读到的群名。读不到、或结果仍是会话 ID 时返回 nil。
NSString * _Nullable WCRGroupNameTitle(NSString * _Nullable sessionID);

/// 从微信内存联系人缓存同步读取联系人/群展示名（不触发 SQLite/协程，主线程及任意线程安全）。
/// 优先顺序：备注 > 昵称 > 微信号（仅好友/本人）。
/// 未登录、缓存未命中、未知用户名或结果为空/与 userName 相同时返回 nil。
/// 只读，不写入 WCRContactName 持久化缓存（可安全用于私密好友 UI）。
NSString * _Nullable WCRContactShowNameLive(NSString * _Nullable userName);

NS_ASSUME_NONNULL_END
