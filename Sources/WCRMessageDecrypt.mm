#import "WCRMessageDecrypt.h"

#import <AVFoundation/AVFoundation.h>
#import <AVKit/AVKit.h>
#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonCryptor.h>
#import <CommonCrypto/CommonHMAC.h>

#import <cstring>

@implementation WCRDecryptResult
@end

namespace {

constexpr NSInteger kWCRRunMin = 80;
constexpr NSInteger kWCRHiddenMin = 48;
constexpr unichar kWCRHiddenChars[8] = {
    0x200B, 0x200C, 0x200D, 0x2060, 0x2061, 0x2062, 0x2063, 0x2064
};
constexpr NSUInteger kWCRMaxBytes = 100 * 1024 * 1024;
constexpr unsigned long long kForeignMaxBytes = 500ull * 1024ull * 1024ull;

constexpr uint8_t kWCRKeyA[16] = {
    0x13, 0xC7, 0x4A, 0x91, 0x6E, 0x22, 0xD8, 0x05, 0xB4, 0x7F, 0x31, 0xAA, 0x58, 0xE3, 0x19, 0x60
};
constexpr uint8_t kWCRKeyB[16] = {
    0x8C, 0x47, 0xD1, 0x0B, 0xF6, 0x93, 0x2A, 0x74, 0x5E, 0xC0, 0x18, 0xBB, 0x67, 0x3D, 0xE9, 0x04
};

static NSString *const kForeignIV = @"qw28f08dmf1mklfo";
static NSString *const kForeignKeyA = @"h2jks3lpshii86j5";
static NSString *const kForeignKeyB = @"h6jky9loshei10j3";

static NSError *DecryptError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.MessageDecrypt"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"解密失败"}];
}

static NSData *WCRMasterKey(void) {
    static NSData *key = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        uint8_t raw[32];
        for (NSInteger i = 0; i < 16; i++) {
            raw[i] = static_cast<uint8_t>(kWCRKeyA[i] ^ 0xA5);
            raw[i + 16] = static_cast<uint8_t>(kWCRKeyB[i] ^ 0x5A);
        }
        key = [NSData dataWithBytes:raw length:32];
    });
    return key;
}

static NSInteger WCRStyleOfChar(unichar ch) {
    if (ch >= 0x2801 && ch <= 0x2840) return 0;
    if (ch >= 0xA490 && ch <= 0xA4CF) return 1;
    if (ch >= 0x25A0 && ch <= 0x25DF) return 2;
    if (ch >= 0x2600 && ch <= 0x263F) return 3;
    return -1;
}

static NSInteger WCRIndexOfChar(unichar ch, NSInteger style) {
    static const unichar starts[4] = {0x2801, 0xA490, 0x25A0, 0x2600};
    if (style < 0 || style > 3) return -1;
    unichar start = starts[style];
    if (ch < start || ch >= start + 64) return -1;
    return static_cast<NSInteger>(ch - start);
}

static NSRange WCRLongestRun(NSString *text) {
    NSRange best = NSMakeRange(NSNotFound, 0);
    NSInteger currentStyle = -2;
    NSUInteger start = 0;
    NSUInteger length = text.length;
    for (NSUInteger i = 0; i <= length; i++) {
        NSInteger style = (i < length) ? WCRStyleOfChar([text characterAtIndex:i]) : -1;
        if (style >= 0 && style == currentStyle) continue;
        if (currentStyle >= 0) {
            NSUInteger run = i - start;
            if (run >= static_cast<NSUInteger>(kWCRRunMin) && run > best.length) {
                best = NSMakeRange(start, run);
            }
        }
        currentStyle = style;
        start = i;
    }
    return best;
}

static NSData *WCRDecodeRun(NSString *text, NSRange range) {
    if (range.location == NSNotFound ||
        range.length < static_cast<NSUInteger>(kWCRRunMin) ||
        NSMaxRange(range) > text.length) {
        return nil;
    }
    NSInteger style = WCRStyleOfChar([text characterAtIndex:range.location]);
    if (style < 0) return nil;
    NSMutableData *decoded = [NSMutableData dataWithCapacity:(range.length * 3) / 4 + 4];
    int accumulator = 0;
    int bits = 0;
    for (NSUInteger i = 0; i < range.length; i++) {
        NSInteger index = WCRIndexOfChar([text characterAtIndex:range.location + i], style);
        if (index < 0) return nil;
        accumulator = (accumulator << 6) | static_cast<int>(index);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            uint8_t byte = static_cast<uint8_t>((accumulator >> bits) & 0xff);
            [decoded appendBytes:&byte length:1];
        }
    }
    if (decoded.length < 8) return nil;
    const auto *bytes = static_cast<const uint8_t *>(decoded.bytes);
    uint32_t length = (static_cast<uint32_t>(bytes[0]) << 24) |
                      (static_cast<uint32_t>(bytes[1]) << 16) |
                      (static_cast<uint32_t>(bytes[2]) << 8) |
                      static_cast<uint32_t>(bytes[3]);
    if (length < 88 || static_cast<NSUInteger>(length) + 4 > decoded.length) return nil;
    return [decoded subdataWithRange:NSMakeRange(4, length)];
}

static NSInteger WCRHiddenIndex(unichar ch) {
    for (NSInteger i = 0; i < 8; i++) {
        if (kWCRHiddenChars[i] == ch) return i;
    }
    return -1;
}

static NSRange WCRHiddenRun(NSString *text) {
    NSRange best = NSMakeRange(NSNotFound, 0);
    NSUInteger start = 0;
    BOOL inside = NO;
    NSUInteger length = text.length;
    for (NSUInteger i = 0; i <= length; i++) {
        BOOL hidden = (i < length) && (WCRHiddenIndex([text characterAtIndex:i]) >= 0);
        if (hidden) {
            if (!inside) start = i;
            inside = YES;
            continue;
        }
        if (!inside) continue;
        NSUInteger run = i - start;
        run -= run % 3;
        if (run >= static_cast<NSUInteger>(kWCRHiddenMin) && run > best.length) {
            best = NSMakeRange(start, run);
        }
        inside = NO;
    }
    return best;
}

static NSData *WCRDecodeHidden(NSString *text, NSRange range) {
    if (range.location == NSNotFound ||
        range.length < static_cast<NSUInteger>(kWCRHiddenMin) ||
        (range.length % 3) != 0 ||
        NSMaxRange(range) > text.length) {
        return nil;
    }
    NSMutableData *decoded = [NSMutableData dataWithCapacity:range.length / 3];
    for (NSUInteger i = 0; i < range.length; i += 3) {
        NSInteger high = WCRHiddenIndex([text characterAtIndex:range.location + i]);
        NSInteger mid = WCRHiddenIndex([text characterAtIndex:range.location + i + 1]);
        NSInteger low = WCRHiddenIndex([text characterAtIndex:range.location + i + 2]);
        if (high < 0 || mid < 0 || low < 0) return nil;
        uint8_t byte = static_cast<uint8_t>((high << 6) | (mid << 3) | low);
        [decoded appendBytes:&byte length:1];
    }
    if (decoded.length < 8) return nil;
    const auto *bytes = static_cast<const uint8_t *>(decoded.bytes);
    uint32_t length = (static_cast<uint32_t>(bytes[0]) << 24) |
                      (static_cast<uint32_t>(bytes[1]) << 16) |
                      (static_cast<uint32_t>(bytes[2]) << 8) |
                      static_cast<uint32_t>(bytes[3]);
    if (length < 88 || static_cast<NSUInteger>(length) + 4 > decoded.length) return nil;
    return [decoded subdataWithRange:NSMakeRange(4, length)];
}

static BOOL WCRMACMatches(NSData *packet, NSData *key) {
    if (packet.length < 72 || key.length == 0) return NO;
    NSMutableData *message = [packet mutableCopy];
    memset(static_cast<uint8_t *>(message.mutableBytes) + 40, 0, 32);
    uint8_t mac[CC_SHA256_DIGEST_LENGTH];
    CCHmac(kCCHmacAlgSHA256, key.bytes, key.length, message.bytes, message.length, mac);
    const auto *expected = static_cast<const uint8_t *>(packet.bytes) + 40;
    uint8_t diff = 0;
    for (NSInteger i = 0; i < 32; i++) diff |= static_cast<uint8_t>(mac[i] ^ expected[i]);
    return diff == 0;
}

static NSData *WCRDecryptAES256(const void *input, size_t length, NSData *key, NSData *iv) {
    if (!input || length == 0 || length > kWCRMaxBytes || key.length != 32 || iv.length != 16) {
        return nil;
    }
    size_t capacity = length + kCCBlockSizeAES128;
    NSMutableData *output = [NSMutableData dataWithLength:capacity];
    size_t moved = 0;
    CCCryptorStatus status = CCCrypt(kCCDecrypt,
                                     kCCAlgorithmAES,
                                     kCCOptionPKCS7Padding,
                                     key.bytes,
                                     key.length,
                                     iv.bytes,
                                     input,
                                     length,
                                     output.mutableBytes,
                                     capacity,
                                     &moved);
    if (status != kCCSuccess || moved == 0) return nil;
    output.length = moved;
    return output;
}

static BOOL WCRReadInner(NSData *plain, NSString **nameOut, NSData **bodyOut) {
    if (plain.length < 4) return NO;
    const auto *bytes = static_cast<const uint8_t *>(plain.bytes);
    uint32_t jsonLength = (static_cast<uint32_t>(bytes[0]) << 24) |
                          (static_cast<uint32_t>(bytes[1]) << 16) |
                          (static_cast<uint32_t>(bytes[2]) << 8) |
                          static_cast<uint32_t>(bytes[3]);
    if (static_cast<NSUInteger>(jsonLength) + 4 > plain.length) return NO;
    NSData *jsonData = [plain subdataWithRange:NSMakeRange(4, jsonLength)];
    id json = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:nil];
    if (![json isKindOfClass:[NSDictionary class]]) return NO;
    id rawName = ((NSDictionary *)json)[@"n"];
    if (nameOut) *nameOut = [rawName isKindOfClass:[NSString class]] ? (NSString *)rawName : @"";
    if (bodyOut) {
        *bodyOut = [plain subdataWithRange:NSMakeRange(4 + jsonLength, plain.length - 4 - jsonLength)];
    }
    return YES;
}

static WCRDecryptContentKind DetectMediaKind(NSData *data) {
    if (data.length < 8) return WCRDecryptContentKindUnknown;
    const auto *bytes = static_cast<const uint8_t *>(data.bytes);
    if (bytes[0] == 0xFF && bytes[1] == 0xD8) return WCRDecryptContentKindImage;
    if (bytes[0] == 0x89 && bytes[1] == 'P' && bytes[2] == 'N' && bytes[3] == 'G') {
        return WCRDecryptContentKindImage;
    }
    if (bytes[0] == 'G' && bytes[1] == 'I' && bytes[2] == 'F') return WCRDecryptContentKindImage;
    if (data.length >= 12 && memcmp(bytes + 4, "ftyp", 4) == 0) return WCRDecryptContentKindVideo;
    return WCRDecryptContentKindUnknown;
}

static NSString *DefaultExtensionForData(NSData *data, WCRDecryptContentKind kind) {
    if (data.length >= 4) {
        const auto *bytes = static_cast<const uint8_t *>(data.bytes);
        if (bytes[0] == 0xFF && bytes[1] == 0xD8) return @"jpg";
        if (bytes[0] == 0x89 && bytes[1] == 'P' && bytes[2] == 'N' && bytes[3] == 'G') return @"png";
        if (bytes[0] == 'G' && bytes[1] == 'I' && bytes[2] == 'F') return @"gif";
        if (data.length >= 12 && memcmp(bytes + 4, "ftyp", 4) == 0) return @"mp4";
    }
    switch (kind) {
        case WCRDecryptContentKindImage: return @"jpg";
        case WCRDecryptContentKindVideo: return @"mp4";
        case WCRDecryptContentKindText: return @"txt";
        default: return @"bin";
    }
}

static NSString *SanitizeFileName(NSString *name, NSString *fallback) {
    NSString *trimmed = [name stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length == 0) return fallback;
    NSString *leaf = trimmed.lastPathComponent;
    leaf = [leaf stringByReplacingOccurrencesOfString:@"/" withString:@"_"];
    leaf = [leaf stringByReplacingOccurrencesOfString:@":" withString:@"_"];
    if (leaf.length == 0 || [leaf isEqualToString:@"."] || [leaf isEqualToString:@".."]) {
        return fallback;
    }
    return leaf;
}

static NSString *NormalizeMediaFileName(NSString *name, WCRDecryptContentKind kind, NSData *data) {
    NSString *defaultExt = DefaultExtensionForData(data, kind);
    NSString *fallback = [NSString stringWithFormat:@"%@.%@",
                          kind == WCRDecryptContentKindVideo ? @"video" :
                          kind == WCRDecryptContentKindImage ? @"image" : @"file",
                          defaultExt];
    NSString *safe = SanitizeFileName(name, fallback);
    if (kind != WCRDecryptContentKindImage && kind != WCRDecryptContentKindVideo) {
        return safe;
    }
    NSString *ext = safe.pathExtension.lowercaseString;
    NSSet<NSString *> *validExts = (kind == WCRDecryptContentKindVideo)
        ? [NSSet setWithObjects:@"mp4", @"mov", @"m4v", nil]
        : [NSSet setWithObjects:@"jpg", @"jpeg", @"png", @"gif", @"webp", @"heic", nil];
    if ([validExts containsObject:ext]) {
        return safe;
    }
    NSString *stem = safe.stringByDeletingPathExtension;
    if (stem.length == 0) stem = (kind == WCRDecryptContentKindVideo ? @"video" : @"image");
    return SanitizeFileName([NSString stringWithFormat:@"%@.%@", stem, defaultExt], fallback);
}

static void PruneStaleTempFiles(NSString *root) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:root error:nil];
    if (entries.count == 0) return;
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-24 * 60 * 60];
    for (NSString *entry in entries) {
        NSString *full = [root stringByAppendingPathComponent:entry];
        NSDictionary *attrs = [fm attributesOfItemAtPath:full error:nil];
        NSDate *mtime = attrs[NSFileModificationDate];
        if (mtime && [mtime compare:cutoff] == NSOrderedAscending) {
            [fm removeItemAtPath:full error:nil];
        }
    }
}

static NSString *WriteTempDecryptedFile(NSData *data, NSString *fileName) {
    if (data.length == 0) return nil;
    NSString *root = [NSTemporaryDirectory() stringByAppendingPathComponent:@"WCRefineMacDecrypt"];
    PruneStaleTempFiles(root);
    NSString *dir = [root stringByAppendingPathComponent:[NSUUID UUID].UUIDString];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:dir
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:nil]) {
        return nil;
    }
    NSString *safeName = SanitizeFileName(fileName, @"decrypted.bin");
    NSString *path = [dir stringByAppendingPathComponent:safeName];
    if (![data writeToFile:path atomically:YES]) return nil;
    return path;
}

static BOOL WCRHasPacketHeader(NSData *packet) {
    if (packet.length < 88) return NO;
    const auto *bytes = static_cast<const uint8_t *>(packet.bytes);
    if (bytes[0] != 'W' || bytes[1] != 'C' || bytes[2] != 'R' || bytes[3] != '1' || bytes[4] != 1) {
        return NO;
    }
    return bytes[5] <= 2 && bytes[6] >= 1 && bytes[6] <= 4;
}

static NSString *StripWeChatGroupSenderPrefix(NSString *text) {
    if (text.length < 6) return text ?: @"";
    NSRange sep = [text rangeOfString:@":\n"];
    if (sep.location == NSNotFound || sep.location == 0 || sep.location > 80) return text;
    NSString *prefix = [text substringToIndex:sep.location];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_@.-"];
    if ([prefix rangeOfCharacterFromSet:allowed.invertedSet].location != NSNotFound) {
        return text;
    }
    return [text substringFromIndex:NSMaxRange(sep)];
}

static WCRDecryptResult *DecryptWCRPacketData(NSData *packet, NSError **error) {
    if (packet.length < 88) return nil;
    const auto *bytes = static_cast<const uint8_t *>(packet.bytes);
    if (bytes[0] != 'W' || bytes[1] != 'C' || bytes[2] != 'R' || bytes[3] != '1' || bytes[4] != 1) {
        return nil;
    }
    uint8_t mode = bytes[5];
    uint8_t kind = bytes[6];
    if (mode > 2 || kind < 1 || kind > 4) return nil;

    if (mode == 1) {
        if (error) *error = DecryptError(101, @"该内容为指定用户加密，电脑版仅支持普通加密。");
        return nil;
    }
    if (mode == 2) {
        if (error) *error = DecryptError(102, @"该内容为密码加密，电脑版仅支持普通加密。");
        return nil;
    }

    NSData *key = WCRMasterKey();
    if (!WCRMACMatches(packet, key)) {
        if (error) *error = DecryptError(103, @"密文校验失败，文件可能已损坏或不完整。");
        return nil;
    }
    NSData *iv = [packet subdataWithRange:NSMakeRange(24, 16)];
    NSData *plain = WCRDecryptAES256(bytes + 72, packet.length - 72, key, iv);
    if (!plain) {
        if (error) *error = DecryptError(104, @"密文解密失败。");
        return nil;
    }
    NSString *name = nil;
    NSData *body = nil;
    if (!WCRReadInner(plain, &name, &body)) {
        if (error) *error = DecryptError(105, @"密文内部结构无效。");
        return nil;
    }

    WCRDecryptResult *result = [[WCRDecryptResult alloc] init];
    result.format = WCRDecryptSourceFormatWCR;
    result.data = body;
    result.fileSize = body.length;
    switch (kind) {
        case 1:
            result.kind = WCRDecryptContentKindText;
            result.text = [[NSString alloc] initWithData:body encoding:NSUTF8StringEncoding] ?: @"";
            result.suggestedFileName = SanitizeFileName(name, @"decrypted.txt");
            break;
        case 2:
            result.kind = WCRDecryptContentKindImage;
            result.suggestedFileName = NormalizeMediaFileName(name, WCRDecryptContentKindImage, body);
            break;
        case 3:
            result.kind = WCRDecryptContentKindVideo;
            result.suggestedFileName = NormalizeMediaFileName(name, WCRDecryptContentKindVideo, body);
            break;
        default: {
            WCRDecryptContentKind detected = DetectMediaKind(body);
            result.kind = detected != WCRDecryptContentKindUnknown ? detected : WCRDecryptContentKindFile;
            result.suggestedFileName = NormalizeMediaFileName(name, result.kind, body);
            break;
        }
    }
    return result;
}

// --- 兼容格式普通加密解密（AES-128-CBC 默认密钥） ---

static BOOL ForeignAllowed(unichar ch) {
    if (ch >= 'A' && ch <= 'Z') return YES;
    if (ch >= 'a' && ch <= 'z') return YES;
    if (ch >= '0' && ch <= '9') return YES;
    switch (ch) {
        case '%': case '+': case '/': case '=': case '-': case '_': case '.': case '~':
            return YES;
        default:
            return NO;
    }
}

static int ForeignHex(uint8_t ch) {
    if (ch >= '0' && ch <= '9') return ch - '0';
    if (ch >= 'A' && ch <= 'F') return ch - 'A' + 10;
    if (ch >= 'a' && ch <= 'f') return ch - 'a' + 10;
    return -1;
}

static NSData *ForeignStripSpace(NSData *data) {
    if (data.length == 0) return data;
    const auto *bytes = static_cast<const uint8_t *>(data.bytes);
    NSUInteger count = data.length;
    NSMutableData *out = [NSMutableData dataWithLength:count];
    auto *dst = static_cast<uint8_t *>(out.mutableBytes);
    NSUInteger written = 0;
    for (NSUInteger i = 0; i < count; i++) {
        uint8_t ch = bytes[i];
        if (ch == ' ' || ch == '\t' || ch == '\n' || ch == '\r') continue;
        dst[written++] = ch;
    }
    out.length = written;
    return out;
}

static NSData *ForeignPercentDecode(NSData *data) {
    if (data.length == 0) return nil;
    const auto *bytes = static_cast<const uint8_t *>(data.bytes);
    NSUInteger count = data.length;
    NSMutableData *out = [NSMutableData dataWithLength:count];
    auto *dst = static_cast<uint8_t *>(out.mutableBytes);
    NSUInteger written = 0;
    for (NSUInteger i = 0; i < count; i++) {
        uint8_t ch = bytes[i];
        if (ch != '%') {
            dst[written++] = ch;
            continue;
        }
        if (i + 2 >= count) return nil;
        int hi = ForeignHex(bytes[i + 1]);
        int lo = ForeignHex(bytes[i + 2]);
        if (hi < 0 || lo < 0) return nil;
        dst[written++] = static_cast<uint8_t>((hi << 4) | lo);
        i += 2;
    }
    out.length = written;
    return out;
}

static NSData *ForeignAES128Decrypt(NSData *cipher, NSString *key) {
    if (cipher.length < 16 || (cipher.length % 16) != 0 || key.length < 16) return nil;
    NSData *keyData = [key dataUsingEncoding:NSUTF8StringEncoding];
    NSData *ivData = [kForeignIV dataUsingEncoding:NSUTF8StringEncoding];
    if (keyData.length < 16 || ivData.length < 16) return nil;
    NSMutableData *out = [NSMutableData dataWithLength:cipher.length + 16];
    size_t moved = 0;
    CCCryptorStatus status = CCCrypt(kCCDecrypt,
                                     kCCAlgorithmAES,
                                     kCCOptionPKCS7Padding,
                                     keyData.bytes,
                                     16,
                                     ivData.bytes,
                                     cipher.bytes,
                                     cipher.length,
                                     out.mutableBytes,
                                     out.length,
                                     &moved);
    if (status != kCCSuccess || moved == 0) return nil;
    out.length = moved;
    return out;
}

static NSData *ForeignDecodeCipher(NSData *payload) {
    if (payload.length < 16 || payload.length > kForeignMaxBytes) return nil;
    NSData *compact = ForeignStripSpace(payload);
    if (compact.length < 16) return nil;
    NSData *decoded = ForeignPercentDecode(compact);
    NSData *source = decoded ?: compact;
    NSData *cipher = [[NSData alloc] initWithBase64EncodedData:source
                                                       options:NSDataBase64DecodingIgnoreUnknownCharacters];
    if (cipher.length < 16 || (cipher.length % 16) != 0) return nil;
    return cipher;
}

static NSString *ForeignTextFromPlain(NSData *plain) {
    if (!plain.length || DetectMediaKind(plain) != WCRDecryptContentKindUnknown) return nil;
    if ([plain rangeOfData:[NSData dataWithBytes:"\0" length:1]
                   options:0
                     range:NSMakeRange(0, plain.length)].location != NSNotFound) {
        return nil;
    }
    NSString *text = [[NSString alloc] initWithData:plain encoding:NSUTF8StringEncoding];
    if (text.length == 0) return nil;
    NSUInteger controls = 0;
    for (NSUInteger i = 0; i < text.length; i++) {
        unichar ch = [text characterAtIndex:i];
        if (ch < 0x20 && ch != '\n' && ch != '\r' && ch != '\t') controls++;
    }
    if (controls * 20 > text.length) return nil;
    return text;
}

/// 逐一尝试 KeyA 与 KeyB，只有通过 UTF-8 文本校验的结果才采纳，避免误命中 1/256 的随机 PKCS7 填充。
static NSString *ForeignDecryptTextBytes(NSData *payload) {
    NSData *cipher = ForeignDecodeCipher(payload);
    if (!cipher) return nil;
    NSArray<NSString *> *keys = @[kForeignKeyA, kForeignKeyB];
    for (NSString *key in keys) {
        NSData *plain = ForeignAES128Decrypt(cipher, key);
        if (!plain.length) continue;
        NSString *text = ForeignTextFromPlain(plain);
        if (text.length > 0) return text;
    }
    return nil;
}

/// 逐一尝试 KeyA 与 KeyB，按「媒体魔数 → 内层 Base64 媒体魔数 → UTF-8 文本」校验后采纳。
static BOOL ForeignDecryptFilePayload(NSData *payload,
                                      WCRDecryptContentKind *kindOut,
                                      NSData **dataOut,
                                      NSString **textOut) {
    NSData *cipher = ForeignDecodeCipher(payload);
    if (!cipher) return NO;
    NSArray<NSString *> *keys = @[kForeignKeyA, kForeignKeyB];
    for (NSString *key in keys) {
        NSData *plain = ForeignAES128Decrypt(cipher, key);
        if (!plain.length) continue;

        WCRDecryptContentKind mediaKind = DetectMediaKind(plain);
        if (mediaKind != WCRDecryptContentKindUnknown) {
            if (kindOut) *kindOut = mediaKind;
            if (dataOut) *dataOut = plain;
            return YES;
        }
        if (plain.length >= 16) {
            NSData *inner = [[NSData alloc] initWithBase64EncodedData:plain
                                                              options:NSDataBase64DecodingIgnoreUnknownCharacters];
            mediaKind = DetectMediaKind(inner);
            if (mediaKind != WCRDecryptContentKindUnknown) {
                if (kindOut) *kindOut = mediaKind;
                if (dataOut) *dataOut = inner;
                return YES;
            }
            NSString *innerText = ForeignTextFromPlain(inner);
            if (innerText.length > 0 && !ForeignTextFromPlain(plain)) {
                if (kindOut) *kindOut = WCRDecryptContentKindText;
                if (textOut) *textOut = innerText;
                return YES;
            }
        }
        NSString *text = ForeignTextFromPlain(plain);
        if (text.length > 0) {
            if (kindOut) *kindOut = WCRDecryptContentKindText;
            if (textOut) *textOut = text;
            return YES;
        }
    }
    return NO;
}

static NSString *ForeignDecryptSpan(NSString *text, NSRange *replacedOut) {
    if (replacedOut) *replacedOut = NSMakeRange(NSNotFound, 0);
    if (text.length < 20) return nil;
    NSUInteger cursor = 0;
    NSUInteger tries = 0;
    while (cursor < text.length && tries < 6) {
        NSRange open = [text rangeOfString:@"[" options:0 range:NSMakeRange(cursor, text.length - cursor)];
        if (open.location == NSNotFound) return nil;
        NSUInteger markStart = open.location + 1;
        if (markStart >= text.length) return nil;
        NSRange close = [text rangeOfString:@"]"
                                    options:0
                                      range:NSMakeRange(markStart, MIN((NSUInteger)24, text.length - markStart))];
        if (close.location == NSNotFound || close.location == markStart) {
            cursor = markStart;
            continue;
        }
        NSString *marker = [text substringWithRange:NSMakeRange(markStart, close.location - markStart)];
        cursor = close.location + 1;
        if ([marker hasSuffix:@"Diy"] || [marker hasSuffix:@"Pro"]) continue;
        NSUInteger payStart = close.location + 1;
        NSUInteger payEnd = payStart;
        while (payEnd < text.length && ForeignAllowed([text characterAtIndex:payEnd])) payEnd++;
        if (payEnd - payStart < 16) continue;
        tries++;
        NSString *payload = [text substringWithRange:NSMakeRange(payStart, payEnd - payStart)];
        NSString *plain = ForeignDecryptTextBytes([payload dataUsingEncoding:NSUTF8StringEncoding]);
        if (!plain) continue;
        if (replacedOut) *replacedOut = NSMakeRange(open.location, payEnd - open.location);
        return plain;
    }
    return nil;
}

static NSString *ExtractXMLTagValue(NSString *xml, NSString *tag) {
    if (xml.length == 0 || tag.length == 0) return nil;
    NSString *openTag = [NSString stringWithFormat:@"<%@>", tag];
    NSString *closeTag = [NSString stringWithFormat:@"</%@>", tag];
    NSRange start = [xml rangeOfString:openTag];
    if (start.location == NSNotFound) return nil;
    NSUInteger valueStart = NSMaxRange(start);
    NSRange end = [xml rangeOfString:closeTag options:0 range:NSMakeRange(valueStart, xml.length - valueStart)];
    if (end.location == NSNotFound) return nil;
    NSString *value = [xml substringWithRange:NSMakeRange(valueStart, end.location - valueStart)];
    if ([value hasPrefix:@"<![CDATA["] && [value hasSuffix:@"]]>"] && value.length >= 12) {
        value = [value substringWithRange:NSMakeRange(9, value.length - 12)];
    }
    value = [value stringByReplacingOccurrencesOfString:@"&amp;" withString:@"&"];
    value = [value stringByReplacingOccurrencesOfString:@"&lt;" withString:@"<"];
    value = [value stringByReplacingOccurrencesOfString:@"&gt;" withString:@">"];
    value = [value stringByReplacingOccurrencesOfString:@"&quot;" withString:@"\""];
    value = [value stringByReplacingOccurrencesOfString:@"&#39;" withString:@"'"];
    value = [value stringByReplacingOccurrencesOfString:@"&apos;" withString:@"'"];
    return [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static BOOL NameMatchesWithOptionalDuplicateSuffix(NSString *candidate, NSString *expected) {
    if ([candidate isEqualToString:expected]) return YES;
    NSString *ext = expected.pathExtension;
    NSString *stem = expected.stringByDeletingPathExtension;
    if (stem.length == 0) return NO;
    NSString *candExt = candidate.pathExtension;
    if (ext.length > 0 && [candExt caseInsensitiveCompare:ext] != NSOrderedSame) return NO;
    NSString *candStem = candidate.stringByDeletingPathExtension;
    if (![candStem hasPrefix:stem]) return NO;
    NSString *suffix = [candStem substringFromIndex:stem.length];
    if (suffix.length < 3) return NO;
    if ([suffix characterAtIndex:0] != '(' || [suffix characterAtIndex:suffix.length - 1] != ')') {
        return NO;
    }
    NSString *digits = [suffix substringWithRange:NSMakeRange(1, suffix.length - 2)];
    if (digits.length == 0) return NO;
    return [digits rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet].invertedSet].location == NSNotFound;
}

static NSString *ResolveLocalFilePathForMessage(NSString *body, NSArray<NSString *> *candidateStrings) {
    NSFileManager *fm = [NSFileManager defaultManager];

    // 1. 优先检查 MessageData 中已存在的绝对文件路径。
    for (NSString *candidate in candidateStrings) {
        if (![candidate isKindOfClass:[NSString class]] || candidate.length < 4) continue;
        if (![candidate hasPrefix:@"/"]) continue;
        BOOL isDir = NO;
        if ([fm fileExistsAtPath:candidate isDirectory:&isDir] && !isDir) {
            return candidate;
        }
    }

    // 2. 从 appmsg XML 解析文件名和大小，在当前容器的 xwechat_files/*/msg/file/<YYYY-MM>/ 中查找。
    NSString *title = ExtractXMLTagValue(body, @"title");
    if (title.length == 0) return nil;
    NSString *totalLenStr = ExtractXMLTagValue(body, @"totallen");
    unsigned long long expectedSize = totalLenStr.length > 0 ? strtoull(totalLenStr.UTF8String, nullptr, 10) : 0;

    NSMutableArray<NSString *> *roots = [NSMutableArray array];
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    if (docs.length > 0) {
        [roots addObject:[docs stringByAppendingPathComponent:@"xwechat_files"]];
    }
    NSString *fallbackRoot = [@"~/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files"
        stringByExpandingTildeInPath];
    if (fallbackRoot.length > 0 && ![roots containsObject:fallbackRoot]) {
        [roots addObject:fallbackRoot];
    }

    NSString *bestPath = nil;
    NSDate *bestDate = nil;
    BOOL bestSizeMatched = NO;
    BOOL bestExactName = NO;

    for (NSString *xwechatRoot in roots) {
        NSArray<NSString *> *accounts = [fm contentsOfDirectoryAtPath:xwechatRoot error:nil];
        for (NSString *account in accounts) {
            if ([account isEqualToString:@"all_users"] || [account isEqualToString:@"Backup"] ||
                [account hasPrefix:@"."]) {
                continue;
            }
            NSString *fileRoot = [[xwechatRoot stringByAppendingPathComponent:account]
                stringByAppendingPathComponent:@"msg/file"];
            NSArray<NSString *> *months = [fm contentsOfDirectoryAtPath:fileRoot error:nil];
            if (months.count == 0) continue;
            NSArray<NSString *> *sortedMonths =
                [months sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
                    return [b compare:a];
                }];
            for (NSString *month in sortedMonths) {
                if ([month hasPrefix:@"."]) continue;
                NSString *monthDir = [fileRoot stringByAppendingPathComponent:month];
                NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:monthDir error:nil];
                for (NSString *entry in entries) {
                    if (!NameMatchesWithOptionalDuplicateSuffix(entry, title)) continue;
                    NSString *fullPath = [monthDir stringByAppendingPathComponent:entry];
                    NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
                    if (!attrs || [attrs[NSFileType] isEqualToString:NSFileTypeDirectory]) continue;
                    unsigned long long size = [attrs fileSize];
                    NSDate *mtime = attrs[NSFileModificationDate] ?: [NSDate distantPast];
                    BOOL sizeMatched = (expectedSize > 0 && size == expectedSize);
                    BOOL exactName = [entry isEqualToString:title];

                    BOOL better = NO;
                    if (!bestPath) {
                        better = YES;
                    } else if (sizeMatched != bestSizeMatched) {
                        better = sizeMatched;
                    } else if (exactName != bestExactName) {
                        better = exactName;
                    } else if ([mtime compare:bestDate] == NSOrderedDescending) {
                        better = YES;
                    }
                    if (better) {
                        bestPath = fullPath;
                        bestDate = mtime;
                        bestSizeMatched = sizeMatched;
                        bestExactName = exactName;
                    }
                }
            }
        }
    }
    return bestPath;
}

static NSString *FormatDisplayLabel(WCRDecryptSourceFormat format) {
    (void)format;
    return @"WCRefine 手机版普通加密";
}

static void ShowDecryptNotice(NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = title ?: @"消息解密";
        alert.informativeText = message ?: @"";
        [alert addButtonWithTitle:@"好"];
        [alert runModal];
    });
}

}  // namespace

// --- Native macOS Preview Window ---

@interface WCRDecryptPreviewController : NSWindowController <NSWindowDelegate>
@property (nonatomic, strong) WCRDecryptResult *result;
@property (nonatomic, strong, nullable) AVPlayer *player;
@property (nonatomic, strong, nullable) NSImage *previewImage;
+ (void)presentResult:(WCRDecryptResult *)result;
@end

static NSMutableSet<WCRDecryptPreviewController *> *WCRDecryptActiveControllers(void) {
    static NSMutableSet<WCRDecryptPreviewController *> *controllers = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        controllers = [NSMutableSet set];
    });
    return controllers;
}

@implementation WCRDecryptPreviewController

+ (void)presentResult:(WCRDecryptResult *)result {
    if (!result) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        WCRDecryptPreviewController *controller = [[WCRDecryptPreviewController alloc] initWithResult:result];
        [WCRDecryptActiveControllers() addObject:controller];
        [controller showWindow:nil];
        [controller.window center];
        [controller.window makeKeyAndOrderFront:nil];
        [NSApp activateIgnoringOtherApps:YES];
    });
}

- (instancetype)initWithResult:(WCRDecryptResult *)result {
    NSRect frame = NSMakeRect(0, 0, 560, 420);
    if (result.kind == WCRDecryptContentKindImage || result.kind == WCRDecryptContentKindVideo) {
        frame = NSMakeRect(0, 0, 720, 560);
    } else if (result.kind == WCRDecryptContentKindFile) {
        frame = NSMakeRect(0, 0, 460, 220);
    }
    NSWindow *window = [[NSWindow alloc]
        initWithContentRect:frame
                  styleMask:(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                             NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable)
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self = [super initWithWindow:window];
    if (!self) return nil;

    _result = result;
    window.delegate = self;
    window.releasedWhenClosed = NO;
    window.minSize = NSMakeSize(420, 260);
    NSString *kindName = @"消息";
    switch (result.kind) {
        case WCRDecryptContentKindText: kindName = @"文字"; break;
        case WCRDecryptContentKindImage: kindName = @"图片"; break;
        case WCRDecryptContentKindVideo: kindName = @"视频"; break;
        case WCRDecryptContentKindFile: kindName = @"文件"; break;
        default: break;
    }
    window.title = [NSString stringWithFormat:@"WCRefine 解密%@ · %@",
                    kindName, FormatDisplayLabel(result.format)];
    [self buildContentUI];
    return self;
}

- (void)buildContentUI {
    NSView *root = self.window.contentView;
    root.wantsLayer = YES;

    // 底部操作栏
    NSView *toolbar = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, root.bounds.size.width, 48)];
    toolbar.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:toolbar];

    NSString *subtitle = self.result.suggestedFileName.length > 0
        ? self.result.suggestedFileName
        : FormatDisplayLabel(self.result.format);
    if (self.result.kind == WCRDecryptContentKindImage && self.result.data.length > 0) {
        self.previewImage = [[NSImage alloc] initWithData:self.result.data];
        if (self.previewImage) {
            NSImageRep *rep = self.previewImage.representations.firstObject;
            NSInteger pxW = rep ? rep.pixelsWide : static_cast<NSInteger>(self.previewImage.size.width);
            NSInteger pxH = rep ? rep.pixelsHigh : static_cast<NSInteger>(self.previewImage.size.height);
            subtitle = [NSString stringWithFormat:@"%@  (%ld × %ld)", subtitle, (long)pxW, (long)pxH];
        }
    }

    NSTextField *infoLabel = [NSTextField labelWithString:subtitle];
    infoLabel.translatesAutoresizingMaskIntoConstraints = NO;
    infoLabel.font = [NSFont systemFontOfSize:12];
    infoLabel.textColor = [NSColor secondaryLabelColor];
    infoLabel.lineBreakMode = NSLineBreakByTruncatingMiddle;
    [toolbar addSubview:infoLabel];

    NSStackView *buttons = [[NSStackView alloc] init];
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    buttons.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    buttons.spacing = 8;
    [toolbar addSubview:buttons];

    if (self.result.kind == WCRDecryptContentKindText) {
        NSButton *copyBtn = [NSButton buttonWithTitle:@"复制文本" target:self action:@selector(copyText:)];
        copyBtn.bezelStyle = NSBezelStyleRounded;
        [buttons addArrangedSubview:copyBtn];
    } else if (self.result.kind == WCRDecryptContentKindImage) {
        NSButton *copyBtn = [NSButton buttonWithTitle:@"复制图片" target:self action:@selector(copyImage:)];
        copyBtn.bezelStyle = NSBezelStyleRounded;
        [buttons addArrangedSubview:copyBtn];
    }

    if (self.result.tempFilePath.length > 0) {
        NSButton *openBtn = [NSButton buttonWithTitle:@"默认应用打开" target:self action:@selector(openWithDefaultApp:)];
        openBtn.bezelStyle = NSBezelStyleRounded;
        [buttons addArrangedSubview:openBtn];

        NSButton *revealBtn = [NSButton buttonWithTitle:@"在访达中显示" target:self action:@selector(revealInFinder:)];
        revealBtn.bezelStyle = NSBezelStyleRounded;
        [buttons addArrangedSubview:revealBtn];
    }

    NSButton *saveBtn = [NSButton buttonWithTitle:@"保存到…" target:self action:@selector(saveToDisk:)];
    saveBtn.bezelStyle = NSBezelStyleRounded;
    saveBtn.keyEquivalent = @"s";
    saveBtn.keyEquivalentModifierMask = NSEventModifierFlagCommand;
    [buttons addArrangedSubview:saveBtn];

    // 主体内容区
    NSView *bodyView = nil;
    if (self.result.kind == WCRDecryptContentKindText) {
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSZeroRect];
        scroll.translatesAutoresizingMaskIntoConstraints = NO;
        scroll.hasVerticalScroller = YES;
        scroll.borderType = NSNoBorder;

        NSTextView *textView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 520, 340)];
        textView.editable = NO;
        textView.selectable = YES;
        textView.richText = NO;
        textView.font = [NSFont systemFontOfSize:14];
        textView.textContainerInset = NSMakeSize(14, 14);
        textView.string = self.result.text ?: @"";
        textView.autoresizingMask = NSViewWidthSizable;
        scroll.documentView = textView;
        bodyView = scroll;
    } else if (self.result.kind == WCRDecryptContentKindImage) {
        NSImageView *imageView = [[NSImageView alloc] initWithFrame:NSZeroRect];
        imageView.translatesAutoresizingMaskIntoConstraints = NO;
        imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
        [imageView setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                            forOrientation:NSLayoutConstraintOrientationHorizontal];
        [imageView setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                            forOrientation:NSLayoutConstraintOrientationVertical];
        [imageView setContentHuggingPriority:NSLayoutPriorityDefaultLow
                              forOrientation:NSLayoutConstraintOrientationHorizontal];
        [imageView setContentHuggingPriority:NSLayoutPriorityDefaultLow
                              forOrientation:NSLayoutConstraintOrientationVertical];
        imageView.image = self.previewImage ?: [[NSImage alloc] initWithContentsOfFile:self.result.tempFilePath ?: @""];
        imageView.wantsLayer = YES;
        imageView.layer.backgroundColor = [NSColor windowBackgroundColor].CGColor;
        bodyView = imageView;
    } else if (self.result.kind == WCRDecryptContentKindVideo && self.result.tempFilePath.length > 0) {
        AVPlayerView *playerView = [[AVPlayerView alloc] initWithFrame:NSZeroRect];
        playerView.translatesAutoresizingMaskIntoConstraints = NO;
        playerView.controlsStyle = AVPlayerViewControlsStyleInline;
        AVPlayer *player = [AVPlayer playerWithURL:[NSURL fileURLWithPath:self.result.tempFilePath]];
        playerView.player = player;
        self.player = player;
        [player play];
        bodyView = playerView;
    } else {
        NSView *container = [[NSView alloc] initWithFrame:NSZeroRect];
        container.translatesAutoresizingMaskIntoConstraints = NO;
        unsigned long long bytesCount = self.result.fileSize > 0
            ? self.result.fileSize : (unsigned long long)self.result.data.length;
        NSString *sizeText = [NSByteCountFormatter stringFromByteCount:(long long)bytesCount
                                                            countStyle:NSByteCountFormatterCountStyleFile];
        NSTextField *label = [NSTextField wrappingLabelWithString:
            [NSString stringWithFormat:@"已解密文件：%@\n大小：%@\n\n点击下方按钮可保存或在默认应用中打开。",
             self.result.suggestedFileName ?: @"decrypted.bin", sizeText]];
        label.translatesAutoresizingMaskIntoConstraints = NO;
        label.font = [NSFont systemFontOfSize:14];
        [container addSubview:label];
        [NSLayoutConstraint activateConstraints:@[
            [label.leadingAnchor constraintEqualToAnchor:container.leadingAnchor constant:24],
            [label.trailingAnchor constraintEqualToAnchor:container.trailingAnchor constant:-24],
            [label.centerYAnchor constraintEqualToAnchor:container.centerYAnchor],
        ]];
        bodyView = container;
    }

    [root addSubview:bodyView];

    NSBox *divider = [[NSBox alloc] initWithFrame:NSZeroRect];
    divider.translatesAutoresizingMaskIntoConstraints = NO;
    divider.boxType = NSBoxSeparator;
    [root addSubview:divider];

    [NSLayoutConstraint activateConstraints:@[
        [bodyView.topAnchor constraintEqualToAnchor:root.topAnchor],
        [bodyView.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [bodyView.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [bodyView.bottomAnchor constraintEqualToAnchor:divider.topAnchor],

        [divider.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [divider.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [divider.bottomAnchor constraintEqualToAnchor:toolbar.topAnchor],

        [toolbar.leadingAnchor constraintEqualToAnchor:root.leadingAnchor],
        [toolbar.trailingAnchor constraintEqualToAnchor:root.trailingAnchor],
        [toolbar.bottomAnchor constraintEqualToAnchor:root.bottomAnchor],
        [toolbar.heightAnchor constraintEqualToConstant:48],

        [infoLabel.leadingAnchor constraintEqualToAnchor:toolbar.leadingAnchor constant:14],
        [infoLabel.centerYAnchor constraintEqualToAnchor:toolbar.centerYAnchor],
        [infoLabel.trailingAnchor constraintLessThanOrEqualToAnchor:buttons.leadingAnchor constant:-12],

        [buttons.trailingAnchor constraintEqualToAnchor:toolbar.trailingAnchor constant:-14],
        [buttons.centerYAnchor constraintEqualToAnchor:toolbar.centerYAnchor],
    ]];
}

- (void)copyText:(id)sender {
    (void)sender;
    if (self.result.text.length == 0) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb setString:self.result.text forType:NSPasteboardTypeString];
}

- (void)copyImage:(id)sender {
    (void)sender;
    NSImage *image = self.previewImage ?: [[NSImage alloc] initWithContentsOfFile:self.result.tempFilePath ?: @""];
    if (!image) return;
    NSPasteboard *pb = [NSPasteboard generalPasteboard];
    [pb clearContents];
    [pb writeObjects:@[image]];
}

- (void)openWithDefaultApp:(id)sender {
    (void)sender;
    if (self.result.tempFilePath.length == 0) return;
    [[NSWorkspace sharedWorkspace] openURL:[NSURL fileURLWithPath:self.result.tempFilePath]];
}

- (void)revealInFinder:(id)sender {
    (void)sender;
    if (self.result.tempFilePath.length == 0) return;
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[
        [NSURL fileURLWithPath:self.result.tempFilePath]
    ]];
}

- (void)saveToDisk:(id)sender {
    (void)sender;
    NSSavePanel *panel = [NSSavePanel savePanel];
    panel.nameFieldStringValue = self.result.suggestedFileName ?: @"decrypted.bin";
    panel.canCreateDirectories = YES;
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse response) {
        if (response != NSModalResponseOK || !panel.URL) return;
        NSError *writeError = nil;
        BOOL ok = NO;
        if (self.result.tempFilePath.length > 0 &&
            [[NSFileManager defaultManager] fileExistsAtPath:self.result.tempFilePath]) {
            [[NSFileManager defaultManager] removeItemAtURL:panel.URL error:nil];
            ok = [[NSFileManager defaultManager] copyItemAtURL:[NSURL fileURLWithPath:self.result.tempFilePath]
                                                         toURL:panel.URL
                                                         error:&writeError];
        } else if (self.result.data.length > 0) {
            ok = [self.result.data writeToURL:panel.URL options:NSDataWritingAtomic error:&writeError];
        } else if (self.result.text.length > 0) {
            ok = [self.result.text writeToURL:panel.URL
                                   atomically:YES
                                     encoding:NSUTF8StringEncoding
                                        error:&writeError];
        }
        if (!ok) {
            ShowDecryptNotice(@"保存失败", writeError.localizedDescription ?: @"无法写入目标文件。");
        }
    }];
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    if (self.player) {
        [self.player pause];
        self.player = nil;
    }
    [WCRDecryptActiveControllers() removeObject:self];
}

@end

// --- Public API ---

BOOL WCRMessageDecryptIsFileAppMsg(uint32_t messageType,
                                   uint32_t messageSubtype,
                                   NSString *body) {
    if (messageType != 49) return NO;
    if (messageSubtype == 6) return YES;
    if (body.length == 0) return NO;
    NSRange referRange = [body rangeOfString:@"<refermsg"];
    NSString *outer = (referRange.location != NSNotFound)
        ? [body substringToIndex:referRange.location]
        : body;
    return [outer containsString:@"<type>6</type>"];
}

BOOL WCRMessageDecryptLooksLikeEncryptedText(NSString *text) {
    if (text.length < 20) return NO;
    NSRange run = WCRLongestRun(text);
    if (run.location != NSNotFound && WCRHasPacketHeader(WCRDecodeRun(text, run))) return YES;
    NSRange hidden = WCRHiddenRun(text);
    if (hidden.location != NSNotFound && WCRHasPacketHeader(WCRDecodeHidden(text, hidden))) return YES;
    if ([text containsString:@"["] && ForeignDecryptSpan(text, nullptr).length > 0) return YES;
    return NO;
}

WCRDecryptResult *WCRMessageDecryptText(NSString *text, NSError **error) {
    if (text.length == 0) {
        if (error) *error = DecryptError(1, @"消息内容为空。");
        return nil;
    }
    NSString *cleaned = StripWeChatGroupSenderPrefix(text);

    // 1. 尝试 WCR1 可见密文 / 零宽隐藏密文
    NSRange run = WCRLongestRun(cleaned);
    NSData *raw = (run.location != NSNotFound) ? WCRDecodeRun(cleaned, run) : nil;
    if (!raw) {
        raw = WCRDecodeHidden(cleaned, WCRHiddenRun(cleaned));
    }
    if (raw) {
        NSError *wcrError = nil;
        WCRDecryptResult *result = DecryptWCRPacketData(raw, &wcrError);
        if (result) return result;
        if (wcrError) {
            if (error) *error = wcrError;
            return nil;
        }
    }

    // 2. 尝试兼容格式带 [标记] 的普通加密文字
    NSRange span = NSMakeRange(NSNotFound, 0);
    NSString *foreignPlain = ForeignDecryptSpan(cleaned, &span);
    if (foreignPlain.length > 0 && span.location != NSNotFound) {
        WCRDecryptResult *result = [[WCRDecryptResult alloc] init];
        result.format = WCRDecryptSourceFormatForeign;
        result.kind = WCRDecryptContentKindText;
        if ([cleaned containsString:@"<appmsg"] || [cleaned containsString:@"<msg"]) {
            result.text = foreignPlain;
        } else {
            result.text = [cleaned stringByReplacingCharactersInRange:span withString:foreignPlain];
        }
        result.data = [result.text dataUsingEncoding:NSUTF8StringEncoding];
        result.fileSize = result.data.length;
        result.suggestedFileName = @"decrypted.txt";
        return result;
    }

    // 3. 兜底：整段兼容格式纯密文（不带 [标记]）
    NSString *trimmed = [cleaned stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (trimmed.length >= 24 && trimmed.length <= 1024 * 1024) {
        NSString *direct = ForeignDecryptTextBytes([trimmed dataUsingEncoding:NSUTF8StringEncoding]);
        if (direct.length > 0) {
            WCRDecryptResult *result = [[WCRDecryptResult alloc] init];
            result.format = WCRDecryptSourceFormatForeign;
            result.kind = WCRDecryptContentKindText;
            result.text = direct;
            result.data = [direct dataUsingEncoding:NSUTF8StringEncoding];
            result.fileSize = result.data.length;
            result.suggestedFileName = @"decrypted.txt";
            return result;
        }
    }

    if (error) *error = DecryptError(2, @"未识别为 WCRefine 手机版的普通加密文字。");
    return nil;
}

WCRDecryptResult *WCRMessageDecryptFileAtPath(NSString *path, NSError **error) {
    if (path.length == 0 || ![[NSFileManager defaultManager] fileExistsAtPath:path]) {
        if (error) *error = DecryptError(10, @"找不到对应的本地文件。");
        return nil;
    }
    NSDictionary *attrs = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    unsigned long long size = [attrs fileSize];
    if (size < 16) {
        if (error) *error = DecryptError(11, @"文件过小，不是有效的加密文件。");
        return nil;
    }
    if (size > kForeignMaxBytes) {
        if (error) *error = DecryptError(12, @"文件超过 500 MB 上限，无法解密。");
        return nil;
    }

    NSError *readError = nil;
    NSData *mapped = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:&readError];
    if (!mapped || mapped.length < 16) {
        if (error) *error = DecryptError(13, readError.localizedDescription ?: @"无法读取文件。");
        return nil;
    }

    // 1. 检查是否为 WCR1 二进制包
    if (mapped.length >= 88 && mapped.length <= kWCRMaxBytes) {
        const auto *bytes = static_cast<const uint8_t *>(mapped.bytes);
        if (bytes[0] == 'W' && bytes[1] == 'C' && bytes[2] == 'R' && bytes[3] == '1' && bytes[4] == 1) {
            NSError *wcrError = nil;
            WCRDecryptResult *result = DecryptWCRPacketData(mapped, &wcrError);
            if (result) {
                result.sourcePath = path;
                if (result.kind != WCRDecryptContentKindText && result.data.length > 0) {
                    result.tempFilePath = WriteTempDecryptedFile(result.data, result.suggestedFileName);
                    if (result.tempFilePath.length > 0 &&
                        (result.kind == WCRDecryptContentKindVideo || result.data.length > 16 * 1024 * 1024)) {
                        result.data = nil;
                    }
                }
                return result;
            }
            if (wcrError) {
                if (error) *error = wcrError;
                return nil;
            }
        }
    }

    // 2. 尝试兼容格式普通加密文件（AES-128-CBC + 可选内层 Base64）
    WCRDecryptContentKind foreignKind = WCRDecryptContentKindUnknown;
    NSData *foreignMedia = nil;
    NSString *foreignText = nil;
    if (ForeignDecryptFilePayload(mapped, &foreignKind, &foreignMedia, &foreignText)) {
        WCRDecryptResult *result = [[WCRDecryptResult alloc] init];
        result.format = WCRDecryptSourceFormatForeign;
        result.kind = foreignKind;
        result.sourcePath = path;
        if (foreignKind == WCRDecryptContentKindText && foreignText.length > 0) {
            result.text = foreignText;
            result.data = [foreignText dataUsingEncoding:NSUTF8StringEncoding];
            result.fileSize = result.data.length;
            NSString *stem = path.lastPathComponent.stringByDeletingPathExtension;
            result.suggestedFileName = SanitizeFileName(
                stem.length > 0 ? [stem stringByAppendingString:@".txt"] : @"decrypted.txt",
                @"decrypted.txt");
            return result;
        }
        if (foreignMedia.length > 0 && foreignKind != WCRDecryptContentKindUnknown) {
            result.fileSize = foreignMedia.length;
            NSString *ext = DefaultExtensionForData(foreignMedia, foreignKind);
            NSString *stem = path.lastPathComponent.stringByDeletingPathExtension;
            if (stem.length == 0) stem = (foreignKind == WCRDecryptContentKindVideo ? @"video" : @"image");
            result.suggestedFileName = SanitizeFileName([NSString stringWithFormat:@"%@.%@", stem, ext],
                                                        [NSString stringWithFormat:@"decrypted.%@", ext]);
            result.tempFilePath = WriteTempDecryptedFile(foreignMedia, result.suggestedFileName);
            if (foreignKind != WCRDecryptContentKindVideo && foreignMedia.length <= 16 * 1024 * 1024) {
                result.data = foreignMedia;
            }
            return result;
        }
    }

    // 3. 兜底：若文本文件内含 WCR1 文字密文
    if (mapped.length <= 2 * 1024 * 1024) {
        NSString *asText = [[NSString alloc] initWithData:mapped encoding:NSUTF8StringEncoding];
        if (asText.length > 0) {
            WCRDecryptResult *textResult = WCRMessageDecryptText(asText, nil);
            if (textResult) {
                textResult.sourcePath = path;
                return textResult;
            }
        }
    }

    if (error) {
        *error = DecryptError(14, @"无法解密该文件。仅支持 WCRefine 手机版的普通加密文字、图片、视频及文件。");
    }
    return nil;
}

void WCRMessageDecryptHandleChatMessage(uint32_t messageType,
                                        uint32_t messageSubtype,
                                        NSString *body,
                                        NSArray<NSString *> *candidateStrings) {
    NSString *safeBody = body ?: @"";
    NSArray<NSString *> *safeCandidates = [candidateStrings copy] ?: @[];

    // 1. 纯文本消息（type == 1）
    if (messageType == 1) {
        NSError *error = nil;
        WCRDecryptResult *result = WCRMessageDecryptText(safeBody, &error);
        if (result) {
            [WCRDecryptPreviewController presentResult:result];
        } else {
            ShowDecryptNotice(@"无法解密该文字消息", error.localizedDescription ?: @"未识别为普通加密文字。");
        }
        return;
    }

    // 2. 文件消息（type == 49 && subtype == 6 或外层 XML <type>6</type>）
    BOOL isFileAppMsg = WCRMessageDecryptIsFileAppMsg(messageType, messageSubtype, safeBody);
    if (!isFileAppMsg && WCRMessageDecryptLooksLikeEncryptedText(safeBody)) {
        NSError *error = nil;
        WCRDecryptResult *result = WCRMessageDecryptText(safeBody, &error);
        if (result) {
            [WCRDecryptPreviewController presentResult:result];
            return;
        }
    }

    if (isFileAppMsg) {
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSString *filePath = ResolveLocalFilePathForMessage(safeBody, safeCandidates);
            if (filePath.length == 0) {
                ShowDecryptNotice(@"找不到已下载的文件",
                                  @"请先在微信中点击下载该文件，下载完成后再右键选择「解密」。");
                return;
            }
            NSError *error = nil;
            WCRDecryptResult *result = WCRMessageDecryptFileAtPath(filePath, &error);
            if (result) {
                [WCRDecryptPreviewController presentResult:result];
            } else {
                ShowDecryptNotice(@"文件解密失败", error.localizedDescription ?: @"不是受支持的普通加密文件。");
            }
        });
        return;
    }

    ShowDecryptNotice(@"不支持的消息类型", @"请右键点击 WCRefine 手机版的普通加密文字或文件消息。");
}

void WCRMessageDecryptPresentOpenFilePanel(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSOpenPanel *panel = [NSOpenPanel openPanel];
        panel.title = @"选择要解密的普通加密文件";
        panel.message = @"支持解密 WCRefine 手机版的普通加密文字、图片、视频及文件。";
        panel.canChooseFiles = YES;
        panel.canChooseDirectories = NO;
        panel.allowsMultipleSelection = NO;
        [NSApp activateIgnoringOtherApps:YES];
        if ([panel runModal] != NSModalResponseOK || !panel.URL) return;
        NSString *path = panel.URL.path;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSError *error = nil;
            WCRDecryptResult *result = WCRMessageDecryptFileAtPath(path, &error);
            if (result) {
                [WCRDecryptPreviewController presentResult:result];
            } else {
                ShowDecryptNotice(@"文件解密失败", error.localizedDescription ?: @"无法解密所选文件。");
            }
        });
    });
}

void WCRMessageDecryptPresentClipboardText(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *text = [[NSPasteboard generalPasteboard] stringForType:NSPasteboardTypeString];
        if (text.length == 0) {
            ShowDecryptNotice(@"剪贴板为空", @"请先复制一段 WCRefine 手机版的普通加密文字。");
            return;
        }
        NSError *error = nil;
        WCRDecryptResult *result = WCRMessageDecryptText(text, &error);
        if (result) {
            [WCRDecryptPreviewController presentResult:result];
        } else {
            ShowDecryptNotice(@"剪贴板解密失败", error.localizedDescription ?: @"未识别为普通加密文字。");
        }
    });
}
