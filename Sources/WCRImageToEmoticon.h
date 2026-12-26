#import <Foundation/Foundation.h>

#import "WCRPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 当前微信构建与架构是否已核实图片转表情所需的原生入口。
BOOL WCRImageToEmoticonSupportsProfile(const WCRPatchProfile * _Nullable profile);

/// 校验并缓存当前构建的图片读取/解密与表情发送入口。
/// 任一入口序言不匹配时拒绝安装，不调用未核实地址。
BOOL WCRImageToEmoticonPrepare(const WCRPatchProfile * _Nullable profile, NSError **error);

/// 将图片数据（PNG / JPG / GIF / WebP / HEIC / BMP）转换为符合微信 type 47 表情发送限制的 GIF
/// （不超过 1MB，宽高不超过 1024px；默认最大边 480px，保留动图帧、透明通道与 EXIF 方向）。
NSData * _Nullable WCRImageToEmoticonConvertImageDataToGIF(NSData * _Nullable imageData,
                                                           uint32_t * _Nullable widthOut,
                                                           uint32_t * _Nullable heightOut,
                                                           NSError **error);

/// 处理聊天图片消息右键点击「转表情」：
/// 在主线程提取图片本地路径，后台解密并转为 GIF 表情后，通过微信原生发送链发回当前会话（不加入表情收藏）。
void WCRImageToEmoticonHandleChatMessage(const void * _Nullable messageData,
                                         NSString * _Nullable session);

NS_ASSUME_NONNULL_END
