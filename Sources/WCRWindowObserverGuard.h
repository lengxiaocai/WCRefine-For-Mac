#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 微信 4.2.1.100（270692）/ 4.2.2.12（270860）/ 4.2.2.13（270861）mmui 子窗口（内置浏览器 / 小程序等）的
/// WindowObserver 把 C++ subscriber 以裸指针保存，关闭按钮和 NSWindow
/// 代理回调都会直接读 subscriber + 0xb0 的 std::function 并调用。
/// 子窗口控制器已释放时该指针悬空，点关闭按钮会跳进非法地址闪退。
///
/// 给 WindowObserver 的 subscriber getter 加防护：指针或回调不可用时返回
/// 一个全零的假对象，让所有代理回调安全变成空操作；关闭按钮动作在同样
/// 情况下改为直接关掉 NSWindow。只在本机指令指纹匹配时安装。
/// 可重复调用。
void WCRWindowObserverGuardInstall(void);

NS_ASSUME_NONNULL_END
