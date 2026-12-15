#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 从表情消息 XML（type == 47）解析出的关键信息。
@interface WCREmoticonInfo : NSObject
@property (nonatomic, copy, nullable) NSString *md5;
@property (nonatomic, copy, nullable) NSString *cdnURL;
@property (nonatomic, copy, nullable) NSString *encryptURL;
@property (nonatomic, copy, nullable) NSString *aesKey;
@property (nonatomic, copy, nullable) NSString *externURL;
@property (nonatomic, copy, nullable) NSString *thumbURL;
@property (nonatomic, copy, nullable) NSString *desc;
@property (nonatomic, copy, nullable) NSString *productID;
@property (nonatomic, assign) NSInteger emojiType;
@end

/// 判断一段 XML/文本是否包含有效的 <emoji ...> 标签。
BOOL WCREmoticonSaveLooksLikeEmoticonXML(NSString * _Nullable body);

/// 解析微信表情消息 XML（兼容群聊 sender:\n 前缀与 HTML 实体转义）。
WCREmoticonInfo * _Nullable WCREmoticonSaveParseXML(NSString * _Nullable body);

/// 按文件头魔数识别图片扩展名（gif / png / jpg / webp / bmp），不识别则返回 nil。
NSString * _Nullable WCREmoticonSaveDetectImageExtension(NSData * _Nullable data);

/// 使用微信表情 32 位十六进制 aeskey 做 AES-128-CBC（IV = Key）解密。
NSData * _Nullable WCREmoticonSaveDecryptAES128CBC(NSData * _Nullable cipherData,
                                                   NSString * _Nullable hexAESKey);

/// 根据表情信息与真实扩展名生成安全的默认文件名。
NSString *WCREmoticonSaveSuggestedFileName(WCREmoticonInfo * _Nullable info,
                                           NSString *extension);

/// 处理聊天右键菜单点击「保存本地」：获取/解密表情原图并弹出保存面板。
void WCREmoticonSaveHandleChatMessage(NSString * _Nullable body,
                                      NSArray<NSString *> * _Nullable candidatePaths);

NS_ASSUME_NONNULL_END
