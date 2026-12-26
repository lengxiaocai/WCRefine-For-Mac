#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 卸载后仍留在磁盘上的一项。preferenceKeysOnly 为真时不删除文件，
/// 只从这份属性列表里去掉 WCRefineMac 开头的键。
@interface WCRLeftoverItem : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *detail;
@property(nonatomic, copy, nullable) NSURL *url;
@property(nonatomic, assign) unsigned long long byteSize;
@property(nonatomic, assign) BOOL selectedByDefault;
@property(nonatomic, assign) BOOL preferenceKeysOnly;
/// 目录内包含私密好友配置或备份文件。扫描时会默认取消勾选以免误删。
@property(nonatomic, assign) BOOL containsPrivateFriendConfig;
/// 清理前需要请这个 bundle id 自己退出。管理器自己的标识不会出现。
@property(nonatomic, copy, nullable) NSString *runningBundleIdentifier;
/// 共享扩展还在跑时，连同 com.wcrefine.mac.sharehost / entry.* / share.* 一起请退出。
@property(nonatomic, assign) BOOL quitsShareHelpers;
@end

@interface WCRLeftoverScanOptions : NSObject
@property(nonatomic, copy) NSURL *homeDirectory;
@property(nonatomic, copy) NSURL *applicationsDirectory;
/// 原版微信还在时，主副本留在共用容器里的目录默认不勾选。
@property(nonatomic, assign) BOOL officialWeChatInstalled;
/// 非空时只列出这个多开 bundle id 的残留。已经没有任何增强副本时，仍会带上共用的 WCRefine 文件。
@property(nonatomic, copy, nullable) NSString *onlyBundleIdentifier;
@end

NSString *WCRLeftoverRealHome(void);
NSString *WCRLeftoverFormatSize(unsigned long long bytes);

/// 路径能不能整份移到废纸篓。原版微信的容器、群组容器和偏好文件返回 NO。
BOOL WCRLeftoverPathIsSafeToTrash(NSString *path);

NSArray<WCRLeftoverItem *> *WCRLeftoverScan(WCRLeftoverScanOptions *options);

/// 只删除 WCRefineMac 前缀的键，文件本身留下。没有这种键时也返回 YES。
BOOL WCRLeftoverRemovePreferenceKeys(NSURL *plistURL, NSError *_Nullable *_Nullable error);

/// 从 Launch Services 和 pluginkit 去掉我们自己的 App / 扩展。失败不抛出。
void WCRLeftoverUnregister(NSURL *url);

/// 用户取消时返回 nil。确认后返回勾选的项，可以是空数组。
NSArray<WCRLeftoverItem *> *_Nullable WCRLeftoverConfirm(NSArray<WCRLeftoverItem *> *items,
                                                         NSString *message,
                                                         NSString *informative);

/// 移到废纸篓，或按 preferenceKeysOnly 改写偏好。不会直接删除。
BOOL WCRLeftoverTrash(WCRLeftoverItem *item, NSError *_Nullable *_Nullable error);

NS_ASSUME_NONNULL_END
