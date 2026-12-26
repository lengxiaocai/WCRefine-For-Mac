#import "WCRPrivateFriendImporter.h"

#import "WCRPrivateFriendStore.h"

#import <CommonCrypto/CommonCrypto.h>
#import <zlib.h>

#include <algorithm>
#include <cerrno>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <fcntl.h>
#include <limits>
#include <sys/stat.h>
#include <unistd.h>
#include <vector>

static NSString *const kImporterErrorDomain = @"com.wcrefine.mac.private-friend-import";
static NSString *const kPendingAccountKey = @"__pending_account__";
static NSString *const kMacExportSchema = @"wcrefine.private-friend.v1";
static NSString *const kPreferredZipPlistName = @"com.qimiao.WCRefine.plist";
static NSString *const kDefaultPasswordPlain = @"0000";
static NSString *const kDefaultPasswordSHA256Hex =
    @"9af15b336e6a9619928537df30b2e6a2376569fcf9d7e773eccede65606529a0";

static const NSUInteger kMaxSelectedUsernames = 512;
static const NSUInteger kMaxParsedUsernames = 4096;
static const NSUInteger kMaxDisplayNameChars = 128;
static const NSUInteger kMaxDisguiseTitleChars = 64;
static const NSUInteger kMaxDisguiseBodyChars = 160;
static const uint32_t kMinPBKDF2Iterations = 10000;
static const uint32_t kMaxPBKDF2Iterations = 1000000;
static const size_t kVerifierHashLength = 32;
static const NSInteger kMaxResignDelaySeconds = 86400;
static const NSInteger kMaxIdleLockMinutes = 1440;
static const size_t kMaxZipDecompressedBytes = 16U * 1024U * 1024U;
static const size_t kMaxNonZipImportBytes = 16U * 1024U * 1024U;
static const size_t kMaxImportTextBytes = 4U * 1024U * 1024U;
static const unsigned long long kMaxImportFileBytes = 64ULL * 1024ULL * 1024ULL;
static const size_t kZipEOCDMinSize = 22;
static const size_t kZipEOCDMaxSearch = 65557;
static const uint32_t kZipEOCDSignature = 0x06054b50U;
static const uint32_t kZipCDHeaderSignature = 0x02014b50U;
static const uint32_t kZipLocalHeaderSignature = 0x04034b50U;
static const uint16_t kZipMethodStored = 0;
static const uint16_t kZipMethodDeflate = 8;
static const uint16_t kZipFlagEncrypted = 0x0001;

enum : NSInteger {
    kImportErrInvalidArgument = 1,
    kImportErrFileIO = 2,
    kImportErrZipInvalid = 3,
    kImportErrFormatInvalid = 4,
    kImportErrInvalidHash = 5,
    kImportErrNoData = 6,
    kImportErrApplyFailed = 7,
};

@implementation WCRPrivateFriendImportAccount

- (instancetype)init {
    self = [super init];
    if (self) {
        _ownerKey = @"";
        _maskedOwner = @"";
        _usernames = @[];
        _displayNames = @{};
    }
    return self;
}

- (BOOL)hasAnyPassword {
    return self.plaintextPassword.length > 0 ||
           self.passwordHashHex.length > 0 ||
           self.passwordVerifierDict != nil;
}

@end

@implementation WCRPrivateFriendImportPreview

- (instancetype)init {
    self = [super init];
    if (self) {
        _sourceDescription = @"";
        _accounts = @[];
    }
    return self;
}

@end

#pragma mark - Helpers

static NSError *ImportError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:kImporterErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"导入失败"}];
}

static NSString * _Nullable TrimString(id _Nullable value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    return [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *TruncateString(NSString *str, NSUInteger maxUTF16Len) {
    if (!str || str.length <= maxUTF16Len) return str;
    if (maxUTF16Len == 0) return @"";
    NSRange range = [str rangeOfComposedCharacterSequencesForRange:NSMakeRange(0, maxUTF16Len)];
    if (range.length > maxUTF16Len) {
        NSRange spanning = [str rangeOfComposedCharacterSequenceAtIndex:maxUTF16Len - 1];
        return [str substringToIndex:spanning.location];
    }
    return [str substringToIndex:range.length];
}

static NSString * _Nullable CleanDisplayName(id _Nullable rawValue) {
    if (![rawValue isKindOfClass:[NSString class]]) return nil;
    NSArray<NSString *> *lines = [(NSString *)rawValue
        componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
    for (NSString *line in lines) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmed.length > 0) {
            return TruncateString(trimmed, kMaxDisplayNameChars);
        }
    }
    return nil;
}

static BOOL IsNullOrNil(id _Nullable value) {
    return value == nil || value == [NSNull null];
}

static BOOL ExtractBool(id _Nullable value, BOOL * _Nullable outFound) {
    if ([value isKindOfClass:[NSNumber class]]) {
        if (outFound) *outFound = YES;
        return [(NSNumber *)value boolValue];
    }
    if ([value isKindOfClass:[NSString class]]) {
        NSString *lower = [TrimString(value) lowercaseString];
        if ([lower isEqualToString:@"true"] || [lower isEqualToString:@"yes"] ||
            [lower isEqualToString:@"1"]) {
            if (outFound) *outFound = YES;
            return YES;
        }
        if ([lower isEqualToString:@"false"] || [lower isEqualToString:@"no"] ||
            [lower isEqualToString:@"0"]) {
            if (outFound) *outFound = YES;
            return NO;
        }
    }
    if (outFound) *outFound = NO;
    return NO;
}

static BOOL IsValidSHA256Hex(NSString * _Nullable value) {
    if (!value || value.length != 64) return NO;
    for (NSUInteger i = 0; i < 64; ++i) {
        unichar ch = [value characterAtIndex:i];
        BOOL ok = (ch >= '0' && ch <= '9') ||
                  (ch >= 'a' && ch <= 'f') ||
                  (ch >= 'A' && ch <= 'F');
        if (!ok) return NO;
    }
    return YES;
}

static BOOL IsNonBoolFiniteNumber(id _Nullable raw) {
    if (![raw isKindOfClass:[NSNumber class]]) return NO;
    if (CFGetTypeID((__bridge CFTypeRef)raw) == CFBooleanGetTypeID()) return NO;
    return std::isfinite([(NSNumber *)raw doubleValue]) ? YES : NO;
}

static NSString *SHA256HexOfString(NSString *text) {
    NSData *utf8 = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8) return @"";
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(utf8.bytes, (CC_LONG)utf8.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
        [hex appendFormat:@"%02x", digest[i]];
    }
    (void)memset_s(digest, sizeof(digest), 0, sizeof(digest));
    return hex;
}

static NSString *MaskOwnerKey(NSString * _Nullable ownerKey) {
    if (ownerKey.length == 0 || [ownerKey isEqualToString:kPendingAccountKey]) {
        return @"默认账号";
    }
    if (ownerKey.length >= 10) {
        return [NSString stringWithFormat:@"%@***%@",
            [ownerKey substringToIndex:6],
            [ownerKey substringFromIndex:ownerKey.length - 2]];
    }
    return @"***";
}

static NSInteger ExtractClampedUnreadDotSize(id _Nullable raw, BOOL *outFound) {
    if (outFound) *outFound = NO;
    if (IsNonBoolFiniteNumber(raw)) {
        double d = [(NSNumber *)raw doubleValue];
        if (outFound) *outFound = YES;
        if (d <= 1.0) return 1;
        if (d >= 15.0) return 15;
        return static_cast<NSInteger>(llround(d));
    }
    if ([raw isKindOfClass:[NSString class]]) {
        NSString *trimmed = TrimString(raw);
        if (trimmed.length == 0) return 0;
        NSScanner *scanner = [NSScanner scannerWithString:trimmed];
        scanner.charactersToBeSkipped = nil;
        double d = 0.0;
        if ([scanner scanDouble:&d] && [scanner isAtEnd] && std::isfinite(d)) {
            if (outFound) *outFound = YES;
            if (d <= 1.0) return 1;
            if (d >= 15.0) return 15;
            return static_cast<NSInteger>(llround(d));
        }
    }
    return 0;
}

static NSString * _Nullable NormalizedHexColor(id _Nullable raw) {
    NSString *trimmed = TrimString(raw);
    if (!trimmed) return nil;
    if ([trimmed hasPrefix:@"#"]) {
        trimmed = [trimmed substringFromIndex:1];
    }
    if (trimmed.length != 6 && trimmed.length != 8) return nil;
    for (NSUInteger i = 0; i < trimmed.length; ++i) {
        unichar ch = [trimmed characterAtIndex:i];
        BOOL ok = (ch >= '0' && ch <= '9') ||
                  (ch >= 'a' && ch <= 'f') ||
                  (ch >= 'A' && ch <= 'F');
        if (!ok) return nil;
    }
    return [@"#" stringByAppendingString:[trimmed uppercaseString]];
}

static BOOL IsIOSOnlyKey(NSString *key) {
    if ([key isEqualToString:@"titleLongPressAutoHide"] ||
        [key isEqualToString:@"unreadDot"] ||
        [key isEqualToString:@"unreadDotEnabled"] ||
        [key isEqualToString:@"unreadDotSize"] ||
        [key isEqualToString:@"unreadDotColorLight"] ||
        [key isEqualToString:@"unreadDotColorDark"]) {
        return NO;
    }
    static NSArray<NSString *> *kPrefixes = nil;
    static NSSet<NSString *> *kExactKeys = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        kPrefixes = @[
            @"shake",
            @"titleLongPress",
            @"plusLongPress",
            @"hangupAutoReply",
            @"messageHaptic",
            @"yuanbaoAssist",
            @"unreadDot",
            @"disguiseIdentity",
        ];
        kExactKeys = [NSSet setWithArray:@[
            @"titleDoubleTap",
            @"disguiseIconKind",
            @"disguiseAvatarFile",
            @"hiddenMuteSync",
            @"muteRestoreNotifyOpen",
            @"skipMutedChatRoomReminder",
        ]];
    });
    if ([kExactKeys containsObject:key]) return YES;
    for (NSString *prefix in kPrefixes) {
        if ([key hasPrefix:prefix]) return YES;
    }
    return NO;
}

static NSUInteger CountIOSOnlyKeysInDict(NSDictionary *dict) {
    NSUInteger count = 0;
    for (id rawKey in dict) {
        if ([rawKey isKindOfClass:[NSString class]] && IsIOSOnlyKey((NSString *)rawKey)) {
            ++count;
        }
    }
    return count;
}

static NSString *DescriptionForSourceKind(WCRPrivateFriendImportSourceKind kind) {
    switch (kind) {
        case WCRPrivateFriendImportSourceKindWCRefineSZip:
            return @"WCRefine-S 备份压缩包";
        case WCRPrivateFriendImportSourceKindWCRefineSPlist:
            return @"WCRefine-S 配置文件";
        case WCRPrivateFriendImportSourceKindWCRefineSSnapshot:
            return @"WCRefine-S 密友快照";
        case WCRPrivateFriendImportSourceKindMacExport:
            return @"WCRefine Mac 导出文件";
        case WCRPrivateFriendImportSourceKindStandaloneJSON:
            return @"JSON 密友列表";
        case WCRPrivateFriendImportSourceKindPlainTextList:
            return @"文本微信号列表";
        case WCRPrivateFriendImportSourceKindUnknown:
        default:
            return @"未知格式";
    }
}

static BOOL IsNoSuchFileError(NSError * _Nullable error) {
    if (!error) return NO;
    if ([error.domain isEqualToString:WCRPrivateFriendErrorDomain] &&
        error.code == WCRPrivateFriendErrorBackupMissing) {
        return YES;
    }
    if ([error.domain isEqualToString:NSCocoaErrorDomain] &&
        (error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError)) {
        return YES;
    }
    if ([error.domain isEqualToString:NSPOSIXErrorDomain] && error.code == ENOENT) {
        return YES;
    }
    id underlying = error.userInfo[NSUnderlyingErrorKey];
    if ([underlying isKindOfClass:[NSError class]] && IsNoSuchFileError((NSError *)underlying)) {
        return YES;
    }
    NSString *desc = [error.localizedDescription lowercaseString] ?: @"";
    return [desc containsString:@"no such file"] || [desc containsString:@"不存在"];
}

#pragma mark - In-Memory ZIP Extraction (zlib)

static uint16_t ReadLE16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t ReadLE32(const uint8_t *p) {
    return (uint32_t)p[0] |
           ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) |
           ((uint32_t)p[3] << 24);
}

struct ZipEntry {
    NSString *name;
    size_t rawNameOffset;
    uint16_t nameLen;
    uint16_t flags;
    uint16_t method;
    uint32_t crc;
    uint32_t compSize;
    uint32_t uncompSize;
    uint32_t localHeaderOffset;
};

static BOOL IsSafeZipEntryName(const uint8_t *rawName, uint16_t rawLen, NSString * _Nullable * _Nullable outName) {
    if (rawLen == 0) return NO;
    if (std::memchr(rawName, '\0', rawLen) != nullptr) return NO;
    for (uint16_t i = 0; i < rawLen; ++i) {
        if (rawName[i] == '\\') return NO;
    }
    if (rawName[0] == '/') return NO;

    NSString *name = [[NSString alloc] initWithBytes:rawName
                                              length:rawLen
                                            encoding:NSUTF8StringEncoding];
    if (!name) {
        name = [[NSString alloc] initWithBytes:rawName
                                        length:rawLen
                                      encoding:NSISOLatin1StringEncoding];
    }
    if (!name || name.length == 0) return NO;
    if ([name hasPrefix:@"/"] || [name containsString:@"\\"]) {
        return NO;
    }
    NSArray<NSString *> *parts = [name componentsSeparatedByString:@"/"];
    for (NSString *part in parts) {
        if ([part isEqualToString:@".."]) return NO;
    }
    if (outName) *outName = name;
    return YES;
}

static BOOL VerifyZipCRC32(const uint8_t *bytes, size_t length, uint32_t expectedCRC) {
    uLong crc = crc32(0L, Z_NULL, 0);
    size_t offset = 0;
    const size_t kChunk = 1U << 20;
    while (offset < length) {
        uInt chunk = (uInt)std::min(kChunk, length - offset);
        crc = crc32(crc, bytes + offset, chunk);
        offset += chunk;
    }
    return (uint32_t)(crc & 0xFFFFFFFFUL) == expectedCRC;
}

static NSData * _Nullable ExtractWCRefinePlistFromZip(NSData *zipData, NSError * _Nullable * _Nullable error) {
    const uint8_t *bytes = (const uint8_t *)zipData.bytes;
    const size_t len = zipData.length;
    if (!bytes || len < kZipEOCDMinSize) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 文件格式无效或已损坏");
        return nil;
    }

    const size_t maxBack = std::min(len, kZipEOCDMaxSearch);
    const size_t minOffset = len - maxBack;
    bool foundEOCD = false;
    uint16_t totalEntries = 0;
    uint32_t cdSize = 0;
    uint32_t cdOffset = 0;

    for (size_t pos = len - kZipEOCDMinSize; ; --pos) {
        if (ReadLE32(bytes + pos) == kZipEOCDSignature) {
            uint16_t commentLen = ReadLE16(bytes + pos + 20);
            if (pos + kZipEOCDMinSize + commentLen == len) {
                uint16_t diskNum = ReadLE16(bytes + pos + 4);
                uint16_t cdDiskNum = ReadLE16(bytes + pos + 6);
                uint16_t entriesOnDisk = ReadLE16(bytes + pos + 8);
                uint16_t entriesTotal = ReadLE16(bytes + pos + 10);
                uint32_t candCDSize = ReadLE32(bytes + pos + 12);
                uint32_t candCDOffset = ReadLE32(bytes + pos + 16);

                if (entriesTotal == 0xFFFF || candCDSize == 0xFFFFFFFFU || candCDOffset == 0xFFFFFFFFU) {
                    if (error) *error = ImportError(kImportErrZipInvalid, @"不支持 ZIP64 格式备份文件");
                    return nil;
                }
                if (diskNum != 0 || cdDiskNum != 0 || entriesOnDisk != entriesTotal) {
                    if (error) *error = ImportError(kImportErrZipInvalid, @"不支持分卷 ZIP 备份文件");
                    return nil;
                }
                if (candCDOffset <= pos && candCDSize <= pos - candCDOffset) {
                    foundEOCD = true;
                    totalEntries = entriesTotal;
                    cdSize = candCDSize;
                    cdOffset = candCDOffset;
                    break;
                }
            }
        }
        if (pos == minOffset) break;
    }

    if (!foundEOCD) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"未找到 ZIP 中央目录，文件可能已损坏");
        return nil;
    }

    const size_t cdEnd = (size_t)cdOffset + (size_t)cdSize;
    size_t cursor = (size_t)cdOffset;
    bool hasRootExact = false;
    bool hasBaseExact = false;
    bool hasFallback = false;
    ZipEntry rootExactEntry{};
    ZipEntry baseExactEntry{};
    ZipEntry fallbackEntry{};

    for (uint16_t i = 0; i < totalEntries; ++i) {
        if (cursor > cdEnd || cdEnd - cursor < 46) {
            if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 中央目录长度无效");
            return nil;
        }
        const uint8_t *hdr = bytes + cursor;
        if (ReadLE32(hdr) != kZipCDHeaderSignature) {
            if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 中央目录条目损坏");
            return nil;
        }

        uint16_t flags = ReadLE16(hdr + 8);
        uint16_t method = ReadLE16(hdr + 10);
        uint32_t crc = ReadLE32(hdr + 16);
        uint32_t compSize = ReadLE32(hdr + 20);
        uint32_t uncompSize = ReadLE32(hdr + 24);
        uint16_t nameLen = ReadLE16(hdr + 28);
        uint16_t extraLen = ReadLE16(hdr + 30);
        uint16_t commentLen = ReadLE16(hdr + 32);
        uint32_t externalAttr = ReadLE32(hdr + 38);
        uint32_t localOffset = ReadLE32(hdr + 42);

        const size_t recordLen = 46U + (size_t)nameLen + (size_t)extraLen + (size_t)commentLen;
        if (recordLen > cdEnd - cursor) {
            if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 条目越界");
            return nil;
        }

        const size_t rawNameOffset = cursor + 46U;
        NSString *entryName = nil;
        if (!IsSafeZipEntryName(bytes + rawNameOffset, nameLen, &entryName)) {
            if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 包含不安全的路径条目，已拒绝导入");
            return nil;
        }

        cursor += recordLen;

        // Skip directories and symlinks.
        if ([entryName hasSuffix:@"/"]) continue;
        uint32_t unixMode = (externalAttr >> 16) & 0170000U;
        if (unixMode == 0120000U) continue;
        if ([entryName hasPrefix:@"__MACOSX/"]) continue;
        NSString *baseName = [entryName lastPathComponent];
        if ([baseName hasPrefix:@"._"]) continue;

        ZipEntry candidate{
            .name = entryName,
            .rawNameOffset = rawNameOffset,
            .nameLen = nameLen,
            .flags = flags,
            .method = method,
            .crc = crc,
            .compSize = compSize,
            .uncompSize = uncompSize,
            .localHeaderOffset = localOffset,
        };

        if (!hasRootExact && [entryName isEqualToString:kPreferredZipPlistName]) {
            rootExactEntry = candidate;
            hasRootExact = true;
        } else if (!hasBaseExact && [baseName isEqualToString:kPreferredZipPlistName]) {
            baseExactEntry = candidate;
            hasBaseExact = true;
        } else if (!hasFallback) {
            NSString *lowerBase = [baseName lowercaseString];
            if ([lowerBase hasSuffix:@".plist"] && [lowerBase containsString:@"wcrefine"]) {
                fallbackEntry = candidate;
                hasFallback = true;
            }
        }
    }

    if (!hasRootExact && !hasBaseExact && !hasFallback) {
        if (error) {
            *error = ImportError(kImportErrZipInvalid, @"ZIP 压缩包中未找到 com.qimiao.WCRefine.plist");
        }
        return nil;
    }

    const ZipEntry target =
        hasRootExact ? rootExactEntry : (hasBaseExact ? baseExactEntry : fallbackEntry);
    if ((target.flags & kZipFlagEncrypted) != 0) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"不支持加密的 ZIP 备份文件");
        return nil;
    }
    if (target.compSize == 0xFFFFFFFFU || target.uncompSize == 0xFFFFFFFFU) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"不支持 ZIP64 条目大小");
        return nil;
    }
    if (target.method != kZipMethodStored && target.method != kZipMethodDeflate) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"不支持的 ZIP 压缩算法");
        return nil;
    }
    if ((size_t)target.uncompSize > kMaxZipDecompressedBytes) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 内备份文件超过 16 MB 安全上限");
        return nil;
    }

    const size_t localOff = (size_t)target.localHeaderOffset;
    if (localOff > len || len - localOff < 30) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 本地文件头越界");
        return nil;
    }
    const uint8_t *lhdr = bytes + localOff;
    if (ReadLE32(lhdr) != kZipLocalHeaderSignature) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 本地文件头签名无效");
        return nil;
    }
    uint16_t localFlags = ReadLE16(lhdr + 6);
    uint16_t localMethod = ReadLE16(lhdr + 8);
    uint16_t localNameLen = ReadLE16(lhdr + 26);
    uint16_t localExtraLen = ReadLE16(lhdr + 28);
    if ((localFlags & kZipFlagEncrypted) != 0 || localMethod != target.method) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 条目头部信息不一致");
        return nil;
    }
    const size_t localHeaderTotal = 30U + (size_t)localNameLen + (size_t)localExtraLen;
    if (localHeaderTotal > len - localOff) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 本地文件头长度无效");
        return nil;
    }
    if (localNameLen != target.nameLen ||
        std::memcmp(lhdr + 30U, bytes + target.rawNameOffset, target.nameLen) != 0) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 本地文件名与目录记录不一致");
        return nil;
    }

    const size_t payloadOff = localOff + localHeaderTotal;
    if ((size_t)target.compSize > len - payloadOff) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 压缩数据长度越界");
        return nil;
    }

    NSData *output = nil;
    if (target.method == kZipMethodStored) {
        if (target.compSize != target.uncompSize) {
            if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 未压缩条目长度不一致");
            return nil;
        }
        output = [NSData dataWithBytes:bytes + payloadOff length:target.compSize];
    } else {
        z_stream zs{};
        int initRet = inflateInit2(&zs, -MAX_WBITS);
        if (initRet != Z_OK) {
            if (error) *error = ImportError(kImportErrZipInvalid, @"初始化解压器失败");
            return nil;
        }

        const size_t initialCap = std::min((size_t)std::max<uint32_t>(target.uncompSize, 1024U),
                                           kMaxZipDecompressedBytes);
        NSMutableData *inflated = [NSMutableData dataWithCapacity:initialCap];
        std::vector<uint8_t> scratch(64U * 1024U);

        size_t inRemaining = (size_t)target.compSize;
        const uint8_t *inPtr = bytes + payloadOff;
        size_t totalOut = 0;
        int ret = Z_OK;
        BOOL failed = NO;
        NSString *failMsg = nil;

        while (ret != Z_STREAM_END) {
            if (zs.avail_in == 0 && inRemaining > 0) {
                uInt feed = (uInt)std::min<size_t>(inRemaining, 1U << 20);
                zs.next_in = const_cast<Bytef *>(inPtr);
                zs.avail_in = feed;
                inPtr += feed;
                inRemaining -= feed;
            }

            zs.next_out = scratch.data();
            zs.avail_out = (uInt)scratch.size();
            ret = inflate(&zs, Z_NO_FLUSH);

            if (ret != Z_OK && ret != Z_STREAM_END) {
                failed = YES;
                failMsg = @"ZIP 数据解压失败";
                break;
            }

            size_t produced = scratch.size() - (size_t)zs.avail_out;
            if (produced > kMaxZipDecompressedBytes - totalOut) {
                failed = YES;
                failMsg = @"ZIP 解压结果超过 16 MB 安全上限";
                break;
            }
            if (produced > 0) {
                [inflated appendBytes:scratch.data() length:produced];
                totalOut += produced;
            }

            if (ret == Z_OK && zs.avail_in == 0 && inRemaining == 0 && produced == 0) {
                failed = YES;
                failMsg = @"ZIP 压缩流不完整";
                break;
            }
        }

        inflateEnd(&zs);

        if (failed) {
            if (error) *error = ImportError(kImportErrZipInvalid, failMsg ?: @"ZIP 解压失败");
            return nil;
        }
        if (totalOut != (size_t)target.uncompSize) {
            if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 解压长度与目录记录不一致");
            return nil;
        }
        output = inflated;
    }

    if (!output || !VerifyZipCRC32((const uint8_t *)output.bytes, output.length, target.crc)) {
        if (error) *error = ImportError(kImportErrZipInvalid, @"ZIP 内备份文件 CRC-32 校验失败");
        return nil;
    }
    return output;
}

#pragma mark - Store Dictionary Parsing

static NSDictionary * _Nullable ValidatedVerifierDictCopy(id _Nullable raw,
                                                          NSString *label,
                                                          NSError * _Nullable * _Nullable error) {
    if (![raw isKindOfClass:[NSDictionary class]]) {
        if (error) *error = ImportError(kImportErrInvalidHash,
                                        [NSString stringWithFormat:@"%@校验器格式无效", label]);
        return nil;
    }
    NSDictionary *dict = (NSDictionary *)raw;
    id mode = dict[@"mode"];
    id salt = dict[@"salt"];
    id iterations = dict[@"iterations"];
    id hash = dict[@"hash"];
    if (![mode isKindOfClass:[NSString class]] ||
        (![mode isEqualToString:@"pbkdf2-sha256-v1"] &&
         ![mode isEqualToString:@"wcr-s-sha256+pbkdf2-v1"])) {
        if (error) *error = ImportError(kImportErrInvalidHash,
                                        [NSString stringWithFormat:@"%@校验器算法不受支持", label]);
        return nil;
    }
    if (![salt isKindOfClass:[NSData class]]) {
        if (error) *error = ImportError(kImportErrInvalidHash,
                                        [NSString stringWithFormat:@"%@校验器盐值无效", label]);
        return nil;
    }
    NSUInteger saltLen = ((NSData *)salt).length;
    if (saltLen < 8 || saltLen > 64) {
        if (error) *error = ImportError(kImportErrInvalidHash,
                                        [NSString stringWithFormat:@"%@校验器盐值长度无效", label]);
        return nil;
    }
    if (!IsNonBoolFiniteNumber(iterations)) {
        if (error) *error = ImportError(kImportErrInvalidHash,
                                        [NSString stringWithFormat:@"%@校验器迭代次数无效", label]);
        return nil;
    }
    long long iters = [(NSNumber *)iterations longLongValue];
    if (iters < static_cast<long long>(kMinPBKDF2Iterations) ||
        iters > static_cast<long long>(kMaxPBKDF2Iterations)) {
        if (error) *error = ImportError(kImportErrInvalidHash,
                                        [NSString stringWithFormat:@"%@校验器迭代次数超出安全范围", label]);
        return nil;
    }
    if (![hash isKindOfClass:[NSData class]] || ((NSData *)hash).length != kVerifierHashLength) {
        if (error) *error = ImportError(kImportErrInvalidHash,
                                        [NSString stringWithFormat:@"%@校验器摘要长度无效", label]);
        return nil;
    }

    NSMutableDictionary *copy = [@{
        @"mode": [mode copy],
        @"salt": [salt copy],
        @"iterations": @((uint32_t)iters),
        @"hash": [hash copy],
    } mutableCopy];
    id isDefault = dict[@"isDefault"];
    if ([isDefault isKindOfClass:[NSNumber class]]) {
        copy[@"isDefault"] = @([(NSNumber *)isDefault boolValue]);
    }
    return [copy copy];
}

static BOOL VerifierDictsIdentical(NSDictionary * _Nullable a, NSDictionary * _Nullable b) {
    if (!a || !b) return NO;
    return [a[@"mode"] isEqual:b[@"mode"]] &&
           [a[@"salt"] isEqual:b[@"salt"]] &&
           [a[@"iterations"] isEqual:b[@"iterations"]] &&
           [a[@"hash"] isEqual:b[@"hash"]];
}

static BOOL CopySecretUTF8(NSString *trimmed,
                           uint8_t *stackBuf,
                           size_t stackCap,
                           const uint8_t **outPtr,
                           size_t *outLen,
                           NSMutableData **outHeapBuf) {
    *outPtr = nullptr;
    *outLen = 0;
    *outHeapBuf = nil;

    NSUInteger used = 0;
    NSRange remaining = NSMakeRange(0, 0);
    BOOL ok = [trimmed getBytes:stackBuf
                      maxLength:stackCap
                     usedLength:&used
                       encoding:NSUTF8StringEncoding
                        options:0
                          range:NSMakeRange(0, trimmed.length)
                 remainingRange:&remaining];
    if (ok && remaining.length == 0 && used > 0) {
        *outPtr = stackBuf;
        *outLen = used;
        return YES;
    }

    NSUInteger maxBytes = [trimmed maximumLengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    if (maxBytes == 0) return NO;
    NSMutableData *heap = [NSMutableData dataWithLength:maxBytes];
    if (!heap) return NO;
    ok = [trimmed getBytes:heap.mutableBytes
                 maxLength:maxBytes
                usedLength:&used
                  encoding:NSUTF8StringEncoding
                   options:0
                     range:NSMakeRange(0, trimmed.length)
            remainingRange:&remaining];
    if (!ok || remaining.length != 0 || used == 0) {
        (void)memset_s(heap.mutableBytes, heap.length, 0, heap.length);
        return NO;
    }
    *outHeapBuf = heap;
    *outPtr = static_cast<const uint8_t *>(heap.mutableBytes);
    *outLen = used;
    return YES;
}

static BOOL VerifySecretMatchesVerifier(NSString * _Nullable plaintext,
                                        NSString * _Nullable sha256Hex,
                                        NSDictionary * _Nullable verifier) {
    if (![verifier isKindOfClass:[NSDictionary class]]) return NO;
    id modeObj = verifier[@"mode"];
    id saltObj = verifier[@"salt"];
    id itersObj = verifier[@"iterations"];
    id hashObj = verifier[@"hash"];
    if (![modeObj isKindOfClass:[NSString class]]) return NO;
    if (![saltObj isKindOfClass:[NSData class]]) return NO;
    if (!IsNonBoolFiniteNumber(itersObj)) return NO;
    if (![hashObj isKindOfClass:[NSData class]]) return NO;

    NSString *mode = (NSString *)modeObj;
    NSData *salt = (NSData *)saltObj;
    NSData *expectedHash = (NSData *)hashObj;
    if (salt.length < 8 || salt.length > 64) return NO;
    if (expectedHash.length != kVerifierHashLength) return NO;

    long long iters = [(NSNumber *)itersObj longLongValue];
    if (iters < static_cast<long long>(kMinPBKDF2Iterations) ||
        iters > static_cast<long long>(kMaxPBKDF2Iterations)) {
        return NO;
    }
    const uint32_t iterations = static_cast<uint32_t>(iters);

    NSString *trimmedPlain = TrimString(plaintext);
    BOOL hasPlain = (trimmedPlain.length >= 4 && trimmedPlain.length <= 32);
    NSString *trimmedHash = TrimString(sha256Hex);
    NSString *lowerHash = IsValidSHA256Hex(trimmedHash) ? [trimmedHash lowercaseString] : nil;

    uint8_t derived[kVerifierHashLength];
    int kdfStatus = kCCParamError;

    if ([mode isEqualToString:@"pbkdf2-sha256-v1"]) {
        if (!hasPlain) return NO;
        uint8_t stackPwd[256];
        const uint8_t *pwdPtr = nullptr;
        size_t pwdLen = 0;
        NSMutableData *heapPwd = nil;
        if (!CopySecretUTF8(trimmedPlain, stackPwd, sizeof(stackPwd), &pwdPtr, &pwdLen, &heapPwd)) {
            (void)memset_s(stackPwd, sizeof(stackPwd), 0, sizeof(stackPwd));
            return NO;
        }
        kdfStatus = CCKeyDerivationPBKDF(kCCPBKDF2,
                                         reinterpret_cast<const char *>(pwdPtr),
                                         pwdLen,
                                         static_cast<const uint8_t *>(salt.bytes),
                                         salt.length,
                                         kCCPRFHmacAlgSHA256,
                                         iterations,
                                         derived,
                                         sizeof(derived));
        (void)memset_s(stackPwd, sizeof(stackPwd), 0, sizeof(stackPwd));
        if (heapPwd && heapPwd.length > 0) {
            (void)memset_s(heapPwd.mutableBytes, heapPwd.length, 0, heapPwd.length);
        }
    } else if ([mode isEqualToString:@"wcr-s-sha256+pbkdf2-v1"]) {
        char hexBuf[65];
        BOOL haveHex = NO;
        if (lowerHash.length == 64) {
            haveHex = [lowerHash getCString:hexBuf
                                  maxLength:sizeof(hexBuf)
                                   encoding:NSASCIIStringEncoding];
        } else if (hasPlain) {
            uint8_t stackPwd[256];
            const uint8_t *pwdPtr = nullptr;
            size_t pwdLen = 0;
            NSMutableData *heapPwd = nil;
            if (CopySecretUTF8(trimmedPlain, stackPwd, sizeof(stackPwd), &pwdPtr, &pwdLen, &heapPwd)) {
                unsigned char digest[CC_SHA256_DIGEST_LENGTH];
                CC_SHA256(pwdPtr, static_cast<CC_LONG>(pwdLen), digest);
                static const char kHex[] = "0123456789abcdef";
                for (size_t i = 0; i < CC_SHA256_DIGEST_LENGTH; ++i) {
                    hexBuf[i * 2] = kHex[(digest[i] >> 4) & 0x0f];
                    hexBuf[i * 2 + 1] = kHex[digest[i] & 0x0f];
                }
                hexBuf[64] = '\0';
                (void)memset_s(digest, sizeof(digest), 0, sizeof(digest));
                haveHex = YES;
            }
            (void)memset_s(stackPwd, sizeof(stackPwd), 0, sizeof(stackPwd));
            if (heapPwd && heapPwd.length > 0) {
                (void)memset_s(heapPwd.mutableBytes, heapPwd.length, 0, heapPwd.length);
            }
        }
        if (!haveHex) {
            (void)memset_s(hexBuf, sizeof(hexBuf), 0, sizeof(hexBuf));
            return NO;
        }
        kdfStatus = CCKeyDerivationPBKDF(kCCPBKDF2,
                                         hexBuf,
                                         64,
                                         static_cast<const uint8_t *>(salt.bytes),
                                         salt.length,
                                         kCCPRFHmacAlgSHA256,
                                         iterations,
                                         derived,
                                         sizeof(derived));
        (void)memset_s(hexBuf, sizeof(hexBuf), 0, sizeof(hexBuf));
    } else {
        return NO;
    }

    BOOL matched = (kdfStatus == kCCSuccess) &&
                   (timingsafe_bcmp(derived, expectedHash.bytes, kVerifierHashLength) == 0);
    (void)memset_s(derived, sizeof(derived), 0, sizeof(derived));
    return matched;
}

static BOOL ParsePasswordFields(NSDictionary *dict,
                                WCRPrivateFriendImportAccount *account,
                                NSError * _Nullable * _Nullable error) {
    NSString *plainCandidate = nil;
    id rawPassword = dict[@"password"];
    if (!IsNullOrNil(rawPassword)) {
        if ([rawPassword isKindOfClass:[NSString class]]) {
            NSString *trimmed = TrimString(rawPassword);
            if (trimmed.length >= 4 && trimmed.length <= 32) {
                plainCandidate = trimmed;
            }
        }
    }

    NSString *hashCandidate = nil;
    id rawHash = dict[@"passwordHash"];
    if (!IsNullOrNil(rawHash)) {
        if (![rawHash isKindOfClass:[NSString class]]) {
            if (error) *error = ImportError(kImportErrInvalidHash, @"密友密码哈希格式无效");
            return NO;
        }
        NSString *trimmed = TrimString(rawHash);
        if (trimmed.length > 0) {
            if (!IsValidSHA256Hex(trimmed)) {
                if (error) *error = ImportError(kImportErrInvalidHash, @"密友密码哈希必须是 64 位十六进制 SHA-256");
                return NO;
            }
            hashCandidate = [trimmed lowercaseString];
        }
    }

    NSString *disableHashCandidate = nil;
    id rawDisableHash = dict[@"disablePasswordHash"];
    if (!IsNullOrNil(rawDisableHash)) {
        if (![rawDisableHash isKindOfClass:[NSString class]]) {
            if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码哈希格式无效");
            return NO;
        }
        NSString *trimmed = TrimString(rawDisableHash);
        if (trimmed.length > 0) {
            if (!IsValidSHA256Hex(trimmed)) {
                if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码哈希必须是 64 位十六进制 SHA-256");
                return NO;
            }
            disableHashCandidate = [trimmed lowercaseString];
        }
    }

    if (plainCandidate && hashCandidate) {
        NSString *computed = SHA256HexOfString(plainCandidate);
        if ([computed isEqualToString:hashCandidate]) {
            account.plaintextPassword = plainCandidate;
            account.passwordHashHex = hashCandidate;
        } else {
            // Trust authoritative WCRefine-S hash on mismatch.
            account.plaintextPassword = nil;
            account.passwordHashHex = hashCandidate;
        }
    } else if (plainCandidate) {
        account.plaintextPassword = plainCandidate;
        account.passwordHashHex = nil;
    } else if (hashCandidate) {
        account.plaintextPassword = nil;
        account.passwordHashHex = hashCandidate;
    }

    NSDictionary *pwdVerifier = nil;
    id rawPwdVerifier = dict[@"passwordVerifier"];
    if (!IsNullOrNil(rawPwdVerifier)) {
        pwdVerifier = ValidatedVerifierDictCopy(rawPwdVerifier, @"密友密码", error);
        if (!pwdVerifier) return NO;
    }

    NSDictionary *disableVerifier = nil;
    id rawDisableVerifier = dict[@"disableVerifier"];
    if (!IsNullOrNil(rawDisableVerifier)) {
        disableVerifier = ValidatedVerifierDictCopy(rawDisableVerifier, @"禁用密码", error);
        if (!disableVerifier) return NO;
    }

    if (VerifierDictsIdentical(pwdVerifier, disableVerifier)) {
        if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
        return NO;
    }

    if (pwdVerifier) {
        account.plaintextPassword = nil;
        account.passwordHashHex = nil;
    }
    if (disableVerifier) {
        disableHashCandidate = nil;
    }

    if (disableHashCandidate.length > 0) {
        NSString *effectiveHash = account.passwordHashHex;
        if (effectiveHash.length == 0 && account.plaintextPassword.length > 0) {
            effectiveHash = SHA256HexOfString(account.plaintextPassword);
        }
        if (effectiveHash.length > 0 && [disableHashCandidate isEqualToString:effectiveHash]) {
            if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
            return NO;
        }
    }

    if (disableVerifier &&
        (account.plaintextPassword.length > 0 || account.passwordHashHex.length > 0) &&
        VerifySecretMatchesVerifier(account.plaintextPassword,
                                    account.passwordHashHex,
                                    disableVerifier)) {
        if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
        return NO;
    }

    if (pwdVerifier && disableHashCandidate.length > 0 &&
        VerifySecretMatchesVerifier(nil, disableHashCandidate, pwdVerifier)) {
        if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
        return NO;
    }

    account.disablePasswordHashHex = disableHashCandidate;
    account.passwordVerifierDict = pwdVerifier;
    account.disableVerifierDict = disableVerifier;
    account.isDefaultPassword =
        [account.plaintextPassword isEqualToString:kDefaultPasswordPlain] ||
        [account.passwordHashHex isEqualToString:kDefaultPasswordSHA256Hex] ||
        [pwdVerifier[@"isDefault"] boolValue];
    return YES;
}

static WCRPrivateFriendImportAccount * _Nullable ParseStoreDict(NSDictionary *dict,
                                                                NSString *ownerKey,
                                                                NSUInteger extraIOSKeys,
                                                                NSError * _Nullable * _Nullable error) {
    WCRPrivateFriendImportAccount *account = [[WCRPrivateFriendImportAccount alloc] init];
    NSString *cleanOwner = TrimString(ownerKey);
    if (cleanOwner.length == 0) cleanOwner = kPendingAccountKey;
    account.ownerKey = cleanOwner;
    account.maskedOwner = MaskOwnerKey(cleanOwner);
    account.ignoredIOSKeyCount = CountIOSOnlyKeysInDict(dict) + extraIOSKeys;

    NSUInteger skippedInvalid = 0;
    NSMutableArray<NSString *> *usernames = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    id rawUsernames = dict[@"usernames"];
    if (!IsNullOrNil(rawUsernames)) {
        if (![rawUsernames isKindOfClass:[NSArray class]]) {
            if (error) *error = ImportError(kImportErrFormatInvalid, @"usernames 字段必须是数组");
            return nil;
        }
        for (id item in (NSArray *)rawUsernames) {
            NSString *trimmed = TrimString(item);
            if (trimmed.length == 0 || !WCRPrivateFriendValidUsername(trimmed)) {
                ++skippedInvalid;
                continue;
            }
            if (![seen containsObject:trimmed]) {
                if (usernames.count >= kMaxParsedUsernames) break;
                [seen addObject:trimmed];
                [usernames addObject:trimmed];
            }
        }
    }
    account.usernames = usernames;
    account.skippedInvalidCount = skippedInvalid;

    NSMutableDictionary<NSString *, NSString *> *displayNames = [NSMutableDictionary dictionary];
    id rawDisplayNames = dict[@"displayNames"];
    if ([rawDisplayNames isKindOfClass:[NSDictionary class]]) {
        NSDictionary *dnDict = (NSDictionary *)rawDisplayNames;
        for (id rawKey in dnDict) {
            NSString *trimmedKey = TrimString(rawKey);
            if (trimmedKey.length == 0 || ![seen containsObject:trimmedKey]) continue;
            NSString *cleaned = CleanDisplayName(dnDict[rawKey]);
            if (cleaned.length > 0) {
                displayNames[trimmedKey] = cleaned;
            }
        }
    }
    account.displayNames = displayNames;

    if (!ParsePasswordFields(dict, account, error)) {
        return nil;
    }

    // Intentionally ignore `locked`: enabled accounts are always locked on apply.
    BOOL foundEnabled = NO;
    BOOL enabledVal = ExtractBool(dict[@"enabled"], &foundEnabled);
    account.sourceEnabled = foundEnabled ? enabledVal : NO;

    BOOL foundDisguise = NO;
    BOOL disguiseVal = ExtractBool(dict[@"disguise"], &foundDisguise);
    BOOL foundFgDisguise = NO;
    BOOL fgDisguiseVal = ExtractBool(dict[@"foregroundDisguise"], &foundFgDisguise);
    account.disguiseEnabled = (foundDisguise && disguiseVal) || (foundFgDisguise && fgDisguiseVal);

    NSString *title = TrimString(dict[@"disguiseTitle"]);
    if (title.length > 0) {
        account.disguiseTitle = TruncateString(title, kMaxDisguiseTitleChars);
    }
    NSString *body = TrimString(dict[@"disguiseBody"]);
    if (body.length > 0) {
        account.disguiseBody = TruncateString(body, kMaxDisguiseBodyChars);
    }

    BOOL foundReturnHome = NO;
    BOOL returnHomeVal = ExtractBool(dict[@"returnHomeAfterSearchUnlock"], &foundReturnHome);
    if (foundReturnHome) {
        account.hasReturnHomeSetting = YES;
        account.returnHomeAfterSearchUnlock = returnHomeVal;
    }

    BOOL foundQuickRemove = NO;
    BOOL quickRemoveVal = ExtractBool(dict[@"quickRemoveByWxid"], &foundQuickRemove);
    if (foundQuickRemove) {
        account.hasQuickRemoveSetting = YES;
        account.quickRemoveByWxid = quickRemoveVal;
    }

    BOOL foundAutoHide = NO;
    BOOL autoHideVal = ExtractBool(dict[@"autoHideOnExit"], &foundAutoHide);
    if (!foundAutoHide) {
        autoHideVal = ExtractBool(dict[@"titleLongPressAutoHide"], &foundAutoHide);
    }
    if (foundAutoHide) {
        account.hasAutoHideOnExitSetting = YES;
        account.autoHideOnExit = autoHideVal;
    }

    id rawNotifyMode = dict[@"notifyMode"];
    if (IsNonBoolFiniteNumber(rawNotifyMode)) {
        NSInteger raw = [(NSNumber *)rawNotifyMode integerValue];
        account.hasNotifyMode = YES;
        account.notifyMode = (raw == WCRPrivateFriendNotifyModeDisguise)
                                 ? WCRPrivateFriendNotifyModeDisguise
                                 : WCRPrivateFriendNotifyModeSuppress;
    }
    if (!account.hasNotifyMode && (foundDisguise || foundFgDisguise)) {
        account.hasNotifyMode = YES;
        account.notifyMode = account.disguiseEnabled
                                 ? WCRPrivateFriendNotifyModeDisguise
                                 : WCRPrivateFriendNotifyModeSuppress;
    }

    BOOL foundSearchUnlock = NO;
    BOOL searchUnlockVal = ExtractBool(dict[@"searchUnlockEnabled"], &foundSearchUnlock);
    if (foundSearchUnlock) {
        account.hasSearchUnlockSetting = YES;
        account.searchUnlockEnabled = searchUnlockVal;
    }

    BOOL foundScreenLock = NO;
    BOOL screenLockVal = ExtractBool(dict[@"lockOnScreenLock"], &foundScreenLock);
    if (foundScreenLock) {
        account.hasLockOnScreenLockSetting = YES;
        account.lockOnScreenLock = screenLockVal;
    }

    BOOL foundLockOnMinimize = NO;
    BOOL lockOnMinimizeVal = ExtractBool(dict[@"lockOnMinimize"], &foundLockOnMinimize);
    if (foundLockOnMinimize) {
        account.hasLockOnMinimizeSetting = YES;
        account.lockOnMinimize = lockOnMinimizeVal;
    }

    id rawResignDelay = dict[@"lockOnResignDelaySeconds"];
    if (IsNonBoolFiniteNumber(rawResignDelay)) {
        NSInteger delay = [(NSNumber *)rawResignDelay integerValue];
        account.hasLockOnResignDelaySetting = YES;
        account.lockOnResignDelaySeconds = (delay < 0) ? -1 : std::min(delay, kMaxResignDelaySeconds);
    }

    id rawIdleMinutes = dict[@"idleLockMinutes"];
    if (IsNonBoolFiniteNumber(rawIdleMinutes)) {
        NSInteger minutes = [(NSNumber *)rawIdleMinutes integerValue];
        account.hasIdleLockMinutesSetting = YES;
        account.idleLockMinutes = (minutes <= 0) ? 0 : std::min(minutes, kMaxIdleLockMinutes);
    }

    BOOL foundHideMenu = NO;
    BOOL hideMenuVal = ExtractBool(dict[@"hideMenuWhenLocked"], &foundHideMenu);
    if (foundHideMenu) {
        account.hasHideMenuWhenLockedSetting = YES;
        account.hideMenuWhenLocked = hideMenuVal;
    }

    BOOL foundTouchID = NO;
    BOOL touchIDVal = ExtractBool(dict[@"touchIDEnabled"], &foundTouchID);
    if (foundTouchID) {
        account.hasTouchIDSetting = YES;
        account.touchIDEnabled = touchIDVal;
    }

    BOOL foundBlockVoip = NO;
    BOOL blockVoipVal = ExtractBool(dict[@"blockVoipEnabled"], &foundBlockVoip);
    if (!foundBlockVoip) {
        blockVoipVal = ExtractBool(dict[@"autoHangup"], &foundBlockVoip);
    }
    if (foundBlockVoip) {
        account.hasBlockVoipSetting = YES;
        account.blockVoipEnabled = blockVoipVal;
    }

    BOOL foundHideMoments = NO;
    BOOL hideMomentsVal = ExtractBool(dict[@"hideMomentsEnabled"], &foundHideMoments);
    if (foundHideMoments) {
        account.hasHideMomentsSetting = YES;
        account.hideMomentsEnabled = hideMomentsVal;
    }

    BOOL foundChatCmd = NO;
    BOOL chatCmdVal = ExtractBool(dict[@"chatCommandUnlockEnabled"], &foundChatCmd);
    if (foundChatCmd) {
        account.hasChatCommandUnlockSetting = YES;
        account.chatCommandUnlockEnabled = chatCmdVal;
    }

    BOOL foundUnreadDot = NO;
    BOOL unreadDotVal = ExtractBool(dict[@"unreadDotEnabled"], &foundUnreadDot);
    if (!foundUnreadDot) {
        unreadDotVal = ExtractBool(dict[@"unreadDot"], &foundUnreadDot);
    }
    if (foundUnreadDot) {
        account.hasUnreadDotSetting = YES;
        account.unreadDotEnabled = unreadDotVal;
    }

    BOOL foundDotSize = NO;
    NSInteger dotSizeVal = ExtractClampedUnreadDotSize(dict[@"unreadDotSize"], &foundDotSize);
    if (foundDotSize) {
        account.hasUnreadDotSizeSetting = YES;
        account.unreadDotSize = dotSizeVal;
    }

    NSString *dotLight = NormalizedHexColor(dict[@"unreadDotColorLight"]);
    if (dotLight) {
        account.unreadDotColorLight = dotLight;
    }

    NSString *dotDark = NormalizedHexColor(dict[@"unreadDotColorDark"]);
    if (dotDark) {
        account.unreadDotColorDark = dotDark;
    }

    BOOL foundUnreadPetColor = NO;
    BOOL unreadPetColorVal = ExtractBool(dict[@"unreadPetColorEnabled"], &foundUnreadPetColor);
    if (foundUnreadPetColor) {
        account.hasUnreadPetColorSetting = YES;
        account.unreadPetColorEnabled = unreadPetColorVal;
    }

    id rawPetAlertHue = dict[@"unreadPetAlertHue"];
    if (IsNonBoolFiniteNumber(rawPetAlertHue)) {
        NSInteger rawHue = [(NSNumber *)rawPetAlertHue integerValue];
        NSInteger clampedHue = (rawHue < 0) ? -1 : (rawHue == 360 ? 0 : std::clamp<NSInteger>(rawHue, 0, 359));
        account.hasUnreadPetAlertHueSetting = YES;
        account.unreadPetAlertHue = clampedHue;
    }

    id rawHotkeyCode = dict[@"hotkeyKeyCode"];
    id rawHotkeyMods = dict[@"hotkeyModifiers"];
    if (IsNonBoolFiniteNumber(rawHotkeyCode)) {
        NSInteger hkCode = [(NSNumber *)rawHotkeyCode integerValue];
        WCRPrivateFriendHotkeyModifiers hkMods = WCRPrivateFriendHotkeyModifierNone;
        if (hkCode != WCRPrivateFriendHotkeyDisabledKeyCode && IsNonBoolFiniteNumber(rawHotkeyMods)) {
            hkMods = static_cast<WCRPrivateFriendHotkeyModifiers>(
                [(NSNumber *)rawHotkeyMods unsignedIntegerValue] &
                (WCRPrivateFriendHotkeyModifierControl |
                 WCRPrivateFriendHotkeyModifierOption |
                 WCRPrivateFriendHotkeyModifierShift |
                 WCRPrivateFriendHotkeyModifierCommand));
        }
        if (WCRPrivateFriendIsValidHotkey(hkCode, hkMods)) {
            account.hasHotkeySetting = YES;
            account.hotkeyKeyCode = hkCode;
            account.hotkeyModifiers = hkMods;
        }
    }

    return account;
}

static NSInteger ComputeRecommendedIndex(NSArray<WCRPrivateFriendImportAccount *> *accounts,
                                         NSString * _Nullable currentOwnerWxid,
                                         NSString * _Nullable lastOwner) {
    if (accounts.count == 0) return 0;

    NSString *trimmedCurrent = TrimString(currentOwnerWxid);
    if (trimmedCurrent.length > 0) {
        for (NSUInteger i = 0; i < accounts.count; ++i) {
            if ([accounts[i].ownerKey isEqualToString:trimmedCurrent]) {
                return (NSInteger)i;
            }
        }
    }

    NSString *trimmedLast = TrimString(lastOwner);
    if (trimmedLast.length > 0) {
        for (NSUInteger i = 0; i < accounts.count; ++i) {
            if ([accounts[i].ownerKey isEqualToString:trimmedLast]) {
                return (NSInteger)i;
            }
        }
    }

    for (NSUInteger i = 0; i < accounts.count; ++i) {
        NSString *key = accounts[i].ownerKey;
        if (key.length > 0 && ![key isEqualToString:kPendingAccountKey]) {
            return (NSInteger)i;
        }
    }
    return 0;
}

static WCRPrivateFriendImportPreview *MakePreview(WCRPrivateFriendImportSourceKind kind,
                                                  NSArray<WCRPrivateFriendImportAccount *> *accounts,
                                                  NSString * _Nullable currentOwnerWxid,
                                                  NSString * _Nullable lastOwner) {
    WCRPrivateFriendImportPreview *preview = [[WCRPrivateFriendImportPreview alloc] init];
    preview.sourceKind = kind;
    preview.sourceDescription = DescriptionForSourceKind(kind);
    preview.accounts = accounts;
    preview.recommendedAccountIndex = ComputeRecommendedIndex(accounts, currentOwnerWxid, lastOwner);
    BOOL sensitive = NO;
    for (WCRPrivateFriendImportAccount *account in accounts) {
        if (account.hasAnyPassword ||
            account.disablePasswordHashHex.length > 0 ||
            account.disableVerifierDict != nil) {
            sensitive = YES;
            break;
        }
    }
    preview.containsSensitivePasswordFields = sensitive;
    return preview;
}

static BOOL IsSnapshotDict(NSDictionary *dict) {
    id usernames = dict[@"usernames"];
    id owner = dict[@"owner"];
    id version = dict[@"version"];
    if (![usernames isKindOfClass:[NSArray class]]) return NO;
    if (![owner isKindOfClass:[NSString class]]) return NO;
    if (![version isKindOfClass:[NSNumber class]]) return NO;
    return [(NSNumber *)version integerValue] == 1;
}

static NSDictionary * _Nullable ExtractMultiStoreDict(NSDictionary *root) {
    id stores = root[@"privateFriendStores"];
    if ([stores isKindOfClass:[NSDictionary class]] && ((NSDictionary *)stores).count > 0) {
        return (NSDictionary *)stores;
    }
    id mirror = root[@"WCRPrivateFriendStoresV1"];
    if ([mirror isKindOfClass:[NSDictionary class]] && ((NSDictionary *)mirror).count > 0) {
        return (NSDictionary *)mirror;
    }
    if ([stores isKindOfClass:[NSDictionary class]]) return (NSDictionary *)stores;
    if ([mirror isKindOfClass:[NSDictionary class]]) return (NSDictionary *)mirror;
    return nil;
}

static NSString * _Nullable ExtractLastOwner(NSDictionary *root) {
    NSString *last = TrimString(root[@"privateFriendLastOwner"]);
    if (last.length > 0) return last;
    last = TrimString(root[@"WCRPrivateFriendLastOwnerV1"]);
    return last.length > 0 ? last : nil;
}

static WCRPrivateFriendImportPreview * _Nullable ParseRootDictionary(
    NSDictionary *root,
    WCRPrivateFriendImportSourceKind containerKind,
    BOOL fromZip,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error) {
    NSUInteger topLevelIOSKeys = CountIOSOnlyKeysInDict(root);

    id schema = root[@"schema"];
    BOOL isMacExport = ([schema isKindOfClass:[NSString class]] &&
                        [(NSString *)schema isEqualToString:kMacExportSchema]);

    NSDictionary *stores = ExtractMultiStoreDict(root);
    NSString *lastOwner = ExtractLastOwner(root);

    if (stores) {
        if (stores.count == 0) {
            if (error) *error = ImportError(kImportErrNoData, @"备份中未找到密友账号数据");
            return nil;
        }
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        for (id rawKey in stores) {
            if ([rawKey isKindOfClass:[NSString class]]) {
                [keys addObject:(NSString *)rawKey];
            }
        }
        [keys sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            BOOL aPending = [a isEqualToString:kPendingAccountKey];
            BOOL bPending = [b isEqualToString:kPendingAccountKey];
            if (aPending != bPending) return aPending ? NSOrderedDescending : NSOrderedAscending;
            return [a compare:b];
        }];

        NSMutableArray<WCRPrivateFriendImportAccount *> *accounts = [NSMutableArray array];
        for (NSString *ownerKey in keys) {
            id entry = stores[ownerKey];
            if (![entry isKindOfClass:[NSDictionary class]]) {
                if (error) *error = ImportError(kImportErrFormatInvalid, @"账号密友记录格式无效");
                return nil;
            }
            WCRPrivateFriendImportAccount *account =
                ParseStoreDict((NSDictionary *)entry, ownerKey, topLevelIOSKeys, error);
            if (!account) return nil;
            [accounts addObject:account];
        }
        if (accounts.count == 0) {
            if (error) *error = ImportError(kImportErrNoData, @"备份中未找到有效账号记录");
            return nil;
        }

        WCRPrivateFriendImportSourceKind kind = fromZip
            ? WCRPrivateFriendImportSourceKindWCRefineSZip
            : (isMacExport ? WCRPrivateFriendImportSourceKindMacExport : containerKind);
        return MakePreview(kind, accounts, currentOwnerWxid, lastOwner);
    }

    if (isMacExport) {
        NSString *owner = TrimString(root[@"owner"])
            ?: TrimString(root[@"ownerWxid"])
            ?: TrimString(root[@"ownerKey"])
            ?: TrimString(currentOwnerWxid)
            ?: kPendingAccountKey;
        WCRPrivateFriendImportAccount *account = ParseStoreDict(root, owner, 0, error);
        if (!account) return nil;
        return MakePreview(WCRPrivateFriendImportSourceKindMacExport, @[account], currentOwnerWxid, owner);
    }

    if (!fromZip && IsSnapshotDict(root)) {
        NSString *owner = TrimString(root[@"owner"]);
        if (owner.length == 0) owner = kPendingAccountKey;
        WCRPrivateFriendImportAccount *account = ParseStoreDict(root, owner, 0, error);
        if (!account) return nil;
        return MakePreview(WCRPrivateFriendImportSourceKindWCRefineSSnapshot, @[account], currentOwnerWxid, owner);
    }

    if (!IsNullOrNil(root[@"usernames"])) {
        NSString *owner = TrimString(root[@"owner"])
            ?: TrimString(currentOwnerWxid)
            ?: kPendingAccountKey;
        WCRPrivateFriendImportAccount *account = ParseStoreDict(root, owner, 0, error);
        if (!account) return nil;
        if (account.usernames.count == 0 && !account.hasAnyPassword &&
            account.disablePasswordHashHex.length == 0 &&
            account.disableVerifierDict == nil &&
            account.skippedInvalidCount > 0) {
            if (error) *error = ImportError(kImportErrNoData, @"未找到有效的密友微信号");
            return nil;
        }
        WCRPrivateFriendImportSourceKind kind = fromZip
            ? WCRPrivateFriendImportSourceKindWCRefineSZip
            : containerKind;
        return MakePreview(kind, @[account], currentOwnerWxid, lastOwner);
    }

    if (error) *error = ImportError(kImportErrFormatInvalid, @"未能识别备份文件内容格式");
    return nil;
}

static WCRPrivateFriendImportPreview * _Nullable ParsePlistData(
    NSData *plistData,
    BOOL fromZip,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error) {
    NSError *plistError = nil;
    id root = [NSPropertyListSerialization propertyListWithData:plistData
                                                        options:NSPropertyListImmutable
                                                         format:nil
                                                          error:&plistError];
    if (!root || ![root isKindOfClass:[NSDictionary class]]) {
        if (error) {
            *error = ImportError(kImportErrFormatInvalid,
                                 fromZip ? @"ZIP 内的 plist 文件格式无效" : @"plist 文件格式无效");
        }
        return nil;
    }
    return ParseRootDictionary((NSDictionary *)root,
                               WCRPrivateFriendImportSourceKindWCRefineSPlist,
                               fromZip,
                               currentOwnerWxid,
                               error);
}

static WCRPrivateFriendImportPreview * _Nullable ParseJSONData(
    NSData *jsonData,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error) {
    NSError *jsonError = nil;
    id root = [NSJSONSerialization JSONObjectWithData:jsonData options:0 error:&jsonError];
    if (!root) {
        if (error) *error = ImportError(kImportErrFormatInvalid, @"JSON 格式无效");
        return nil;
    }
    if ([root isKindOfClass:[NSDictionary class]]) {
        return ParseRootDictionary((NSDictionary *)root,
                                   WCRPrivateFriendImportSourceKindStandaloneJSON,
                                   NO,
                                   currentOwnerWxid,
                                   error);
    }
    if ([root isKindOfClass:[NSArray class]]) {
        NSArray *items = (NSArray *)root;
        NSMutableArray<NSString *> *usernames = [NSMutableArray array];
        NSMutableSet<NSString *> *seen = [NSMutableSet set];
        NSUInteger skippedInvalid = 0;
        for (id item in items) {
            NSString *trimmed = TrimString(item);
            if (trimmed.length == 0 || !WCRPrivateFriendValidUsername(trimmed)) {
                ++skippedInvalid;
                continue;
            }
            if (![seen containsObject:trimmed]) {
                if (usernames.count >= kMaxParsedUsernames) break;
                [seen addObject:trimmed];
                [usernames addObject:trimmed];
            }
        }
        if (usernames.count == 0) {
            if (error) *error = ImportError(kImportErrNoData, @"JSON 数组中未找到有效的微信号");
            return nil;
        }
        WCRPrivateFriendImportAccount *account = [[WCRPrivateFriendImportAccount alloc] init];
        NSString *owner = TrimString(currentOwnerWxid);
        if (owner.length == 0) owner = kPendingAccountKey;
        account.ownerKey = owner;
        account.maskedOwner = MaskOwnerKey(owner);
        account.usernames = usernames;
        account.skippedInvalidCount = skippedInvalid;
        return MakePreview(WCRPrivateFriendImportSourceKindStandaloneJSON,
                           @[account],
                           currentOwnerWxid,
                           nil);
    }
    if (error) *error = ImportError(kImportErrFormatInvalid, @"不支持的 JSON 顶层结构");
    return nil;
}

static BOOL LooksLikeXMLPlist(const uint8_t *bytes, size_t len) {
    size_t i = 0;
    if (len >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        i = 3;
    }
    while (i < len && (bytes[i] == ' ' || bytes[i] == '\t' || bytes[i] == '\r' || bytes[i] == '\n')) {
        ++i;
    }
    const size_t rem = len - i;
    const char *p = (const char *)(bytes + i);
    if (rem >= 5 && std::memcmp(p, "<?xml", 5) == 0) return YES;
    if (rem >= 15 && std::memcmp(p, "<!DOCTYPE plist", 15) == 0) return YES;
    if (rem >= 6 && std::memcmp(p, "<plist", 6) == 0) return YES;
    return NO;
}

static BOOL LooksLikeJSON(const uint8_t *bytes, size_t len) {
    size_t i = 0;
    if (len >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
        i = 3;
    }
    while (i < len && (bytes[i] == ' ' || bytes[i] == '\t' || bytes[i] == '\r' || bytes[i] == '\n')) {
        ++i;
    }
    if (i >= len) return NO;
    return bytes[i] == '{' || bytes[i] == '[';
}

static BOOL LooksLikeZip(const uint8_t *bytes, size_t len) {
    if (len < 4) return NO;
    return (bytes[0] == 'P' && bytes[1] == 'K' && bytes[2] == 0x03 && bytes[3] == 0x04) ||
           (bytes[0] == 'P' && bytes[1] == 'K' && bytes[2] == 0x05 && bytes[3] == 0x06);
}

static BOOL LooksLikeBinaryPlist(const uint8_t *bytes, size_t len) {
    return len >= 8 && std::memcmp(bytes, "bplist00", 8) == 0;
}

#pragma mark - Public Parsing API

static WCRPrivateFriendImportPreview * _Nullable ParsePlainTextList(
    NSString *working,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error) {
    NSCharacterSet *tokenSeparators =
        [NSCharacterSet characterSetWithCharactersInString:@",;，； \t"];
    NSArray<NSString *> *lines =
        [working componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];

    NSMutableArray<NSString *> *usernames = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSUInteger skippedInvalid = 0;

    for (NSString *rawLine in lines) {
        if (usernames.count >= kMaxParsedUsernames) break;
        NSString *line = [rawLine stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (line.length == 0 || [line hasPrefix:@"#"] || [line hasPrefix:@"//"]) {
            continue;
        }
        NSArray<NSString *> *tokens = [line componentsSeparatedByCharactersInSet:tokenSeparators];
        for (NSString *rawToken in tokens) {
            NSString *token = [rawToken stringByTrimmingCharactersInSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet]];
            if (token.length == 0) continue;
            if (!WCRPrivateFriendValidUsername(token)) {
                ++skippedInvalid;
                continue;
            }
            if (![seen containsObject:token]) {
                if (usernames.count >= kMaxParsedUsernames) break;
                [seen addObject:token];
                [usernames addObject:token];
            }
        }
    }

    if (usernames.count == 0) {
        if (error) *error = ImportError(kImportErrNoData, @"未在文本中找到有效的微信号");
        return nil;
    }

    WCRPrivateFriendImportAccount *account = [[WCRPrivateFriendImportAccount alloc] init];
    NSString *owner = TrimString(currentOwnerWxid);
    if (owner.length == 0) owner = kPendingAccountKey;
    account.ownerKey = owner;
    account.maskedOwner = MaskOwnerKey(owner);
    account.usernames = usernames;
    account.skippedInvalidCount = skippedInvalid;

    return MakePreview(WCRPrivateFriendImportSourceKindPlainTextList,
                       @[account],
                       currentOwnerWxid,
                       nil);
}

WCRPrivateFriendImportPreview * _Nullable WCRPrivateFriendParseImportText(
    NSString *text,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error) {
    if (!text || text.length == 0) {
        if (error) *error = ImportError(kImportErrNoData, @"文本内容为空");
        return nil;
    }
    if (text.length > kMaxImportTextBytes) {
        if (error) *error = ImportError(kImportErrFileIO, @"导入文本超过 4 MB 大小上限");
        return nil;
    }

    NSString *working = text;
    if ([working hasPrefix:@"\uFEFF"]) {
        working = [working substringFromIndex:1];
    }

    NSData *utf8 = [working dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8 || utf8.length == 0) {
        if (error) *error = ImportError(kImportErrFormatInvalid, @"无法按 UTF-8 解析文本内容");
        return nil;
    }
    if (utf8.length > kMaxImportTextBytes) {
        if (error) *error = ImportError(kImportErrFileIO, @"导入文本超过 4 MB 大小上限");
        return nil;
    }

    const uint8_t *bytes = (const uint8_t *)utf8.bytes;
    const size_t len = utf8.length;
    if (LooksLikeXMLPlist(bytes, len)) {
        return ParsePlistData(utf8, NO, currentOwnerWxid, error);
    }
    if (LooksLikeJSON(bytes, len)) {
        return ParseJSONData(utf8, currentOwnerWxid, error);
    }
    return ParsePlainTextList(working, currentOwnerWxid, error);
}

WCRPrivateFriendImportPreview * _Nullable WCRPrivateFriendParseImportData(
    NSData *data,
    NSString * _Nullable fileName,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error) {
    if (!data || data.length == 0) {
        if (error) *error = ImportError(kImportErrNoData, @"导入数据为空");
        return nil;
    }
    if (data.length > kMaxImportFileBytes) {
        if (error) *error = ImportError(kImportErrFileIO, @"导入数据超过 64 MB 大小上限");
        return nil;
    }

    const uint8_t *bytes = (const uint8_t *)data.bytes;
    const size_t len = data.length;
    NSString *ext = [[fileName pathExtension] lowercaseString] ?: @"";

    if (LooksLikeZip(bytes, len) || [ext isEqualToString:@"zip"]) {
        NSData *plistData = ExtractWCRefinePlistFromZip(data, error);
        if (!plistData) return nil;
        return ParsePlistData(plistData, YES, currentOwnerWxid, error);
    }

    if (len > kMaxNonZipImportBytes) {
        if (error) *error = ImportError(kImportErrFileIO, @"导入文件超过 16 MB 大小上限");
        return nil;
    }

    if (LooksLikeBinaryPlist(bytes, len) || LooksLikeXMLPlist(bytes, len) ||
        [ext isEqualToString:@"plist"]) {
        return ParsePlistData(data, NO, currentOwnerWxid, error);
    }

    if (LooksLikeJSON(bytes, len) || [ext isEqualToString:@"json"]) {
        return ParseJSONData(data, currentOwnerWxid, error);
    }

    if (len > kMaxImportTextBytes) {
        if (error) *error = ImportError(kImportErrFileIO, @"导入文本超过 4 MB 大小上限");
        return nil;
    }

    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) {
        if (error) *error = ImportError(kImportErrFormatInvalid, @"无法识别的导入文件格式");
        return nil;
    }
    return WCRPrivateFriendParseImportText(text, currentOwnerWxid, error);
}

WCRPrivateFriendImportPreview * _Nullable WCRPrivateFriendParseImportFile(
    NSString *filePath,
    NSString * _Nullable currentOwnerWxid,
    NSError * _Nullable * _Nullable error) {
    if (filePath.length == 0) {
        if (error) *error = ImportError(kImportErrInvalidArgument, @"文件路径为空");
        return nil;
    }

    const char *cPath = filePath.fileSystemRepresentation;
    if (!cPath || cPath[0] == '\0') {
        if (error) *error = ImportError(kImportErrInvalidArgument, @"文件路径无效");
        return nil;
    }

    struct ScopedFD {
        int fd = -1;
        ~ScopedFD() {
            if (fd >= 0) close(fd);
        }
    };

    ScopedFD file{open(cPath, O_RDONLY | O_NONBLOCK | O_CLOEXEC)};
    if (file.fd < 0) {
        if (error) {
            if (errno == ENOENT) {
                *error = ImportError(kImportErrFileIO, @"导入文件不存在");
            } else if (errno == EISDIR) {
                *error = ImportError(kImportErrFileIO, @"不能导入文件夹，请选择具体文件");
            } else {
                *error = ImportError(kImportErrFileIO, @"读取导入文件失败");
            }
        }
        return nil;
    }

    struct stat st{};
    if (fstat(file.fd, &st) != 0) {
        if (error) *error = ImportError(kImportErrFileIO, @"无法读取导入文件属性");
        return nil;
    }
    if (S_ISDIR(st.st_mode)) {
        if (error) *error = ImportError(kImportErrFileIO, @"不能导入文件夹，请选择具体文件");
        return nil;
    }
    if (!S_ISREG(st.st_mode)) {
        if (error) *error = ImportError(kImportErrFileIO, @"只能导入普通文件，不支持特殊文件类型");
        return nil;
    }
    if (st.st_size < 0 || static_cast<unsigned long long>(st.st_size) > kMaxImportFileBytes) {
        if (error) *error = ImportError(kImportErrFileIO, @"导入文件超过 64 MB 大小限制");
        return nil;
    }

    const size_t initialCap = static_cast<size_t>(
        std::min<unsigned long long>(static_cast<unsigned long long>(st.st_size),
                                     4ULL * 1024ULL * 1024ULL));
    NSMutableData *data = [NSMutableData dataWithCapacity:initialCap];
    std::vector<uint8_t> buf(64U * 1024U);
    const size_t maxBytes = static_cast<size_t>(kMaxImportFileBytes);
    size_t totalRead = 0;

    for (;;) {
        const size_t remaining = (maxBytes + 1U) - totalRead;
        const size_t toRead = std::min(buf.size(), remaining);
        ssize_t n = read(file.fd, buf.data(), toRead);
        if (n < 0) {
            if (errno == EINTR) continue;
            if (error) *error = ImportError(kImportErrFileIO, @"读取导入文件失败");
            return nil;
        }
        if (n == 0) break;
        totalRead += static_cast<size_t>(n);
        if (totalRead > maxBytes) {
            if (error) *error = ImportError(kImportErrFileIO, @"导入文件超过 64 MB 大小限制");
            return nil;
        }
        [data appendBytes:buf.data() length:static_cast<size_t>(n)];
    }

    return WCRPrivateFriendParseImportData(data, filePath.lastPathComponent, currentOwnerWxid, error);
}

#pragma mark - Apply Import

BOOL WCRPrivateFriendApplyImportAccount(
    WCRPrivateFriendImportAccount *account,
    WCRPrivateFriendImportMode mode,
    WCRPrivateFriendPasswordImportPolicy passwordPolicy,
    BOOL allowAutoEnable,
    NSString * _Nullable * _Nullable summaryOut,
    NSError * _Nullable * _Nullable error) {
    if (!account) {
        if (error) *error = ImportError(kImportErrInvalidArgument, @"未选择要导入的账号数据");
        return NO;
    }

    BOOL hadPasswordBefore = WCRPrivateFriendHasPassword();
    BOOL hadDisableBefore = WCRPrivateFriendHasDisablePassword();
    BOOL allowPasswordApply = NO;
    BOOL allowDisableApply = NO;
    switch (passwordPolicy) {
        case WCRPrivateFriendPasswordImportPolicyImportIfMissing:
            allowPasswordApply = !hadPasswordBefore;
            allowDisableApply = !hadDisableBefore;
            break;
        case WCRPrivateFriendPasswordImportPolicyAlwaysOverwrite:
            allowPasswordApply = YES;
            allowDisableApply = YES;
            break;
        case WCRPrivateFriendPasswordImportPolicyKeepExisting:
            allowPasswordApply = NO;
            allowDisableApply = NO;
            break;
    }

    // Pre-validate all password inputs & incoming conflicts BEFORE mutating store state.
    NSDictionary *incomingPwdVerifier = nil;
    NSString *incomingPlainPwd = nil;
    NSString *incomingPwdHash = nil;
    BOOL willSetPwd = allowPasswordApply && account.hasAnyPassword;
    if (willSetPwd) {
        if (account.passwordVerifierDict) {
            incomingPwdVerifier =
                ValidatedVerifierDictCopy(account.passwordVerifierDict, @"密友密码", error);
            if (!incomingPwdVerifier) return NO;
        } else if (account.plaintextPassword.length > 0) {
            NSString *trimmed = TrimString(account.plaintextPassword);
            if (trimmed.length < 4 || trimmed.length > 32) {
                if (error) *error = ImportError(kImportErrInvalidHash, @"密友密码长度需为 4 到 32 个字符");
                return NO;
            }
            incomingPlainPwd = trimmed;
        } else if (account.passwordHashHex.length > 0) {
            NSString *trimmedHash = TrimString(account.passwordHashHex);
            if (!IsValidSHA256Hex(trimmedHash)) {
                if (error) *error = ImportError(kImportErrInvalidHash, @"密友密码哈希格式无效");
                return NO;
            }
            incomingPwdHash = [trimmedHash lowercaseString];
        } else {
            willSetPwd = NO;
        }
    }

    NSDictionary *incomingDisableVerifier = nil;
    NSString *incomingDisableHash = nil;
    BOOL willSetDisable =
        allowDisableApply &&
        (account.disableVerifierDict != nil || account.disablePasswordHashHex.length > 0);
    if (willSetDisable) {
        if (account.disableVerifierDict) {
            incomingDisableVerifier =
                ValidatedVerifierDictCopy(account.disableVerifierDict, @"禁用密码", error);
            if (!incomingDisableVerifier) return NO;
        } else {
            NSString *trimmedHash = TrimString(account.disablePasswordHashHex);
            if (!IsValidSHA256Hex(trimmedHash)) {
                if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码哈希格式无效");
                return NO;
            }
            incomingDisableHash = [trimmedHash lowercaseString];
        }
    }

    if (willSetPwd && willSetDisable) {
        if (incomingPwdVerifier && incomingDisableVerifier &&
            VerifierDictsIdentical(incomingPwdVerifier, incomingDisableVerifier)) {
            if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
            return NO;
        }
        if (incomingDisableHash.length > 0) {
            NSString *effectivePwdHash = incomingPwdHash;
            if (effectivePwdHash.length == 0 && incomingPlainPwd.length > 0) {
                effectivePwdHash = SHA256HexOfString(incomingPlainPwd);
            }
            if (effectivePwdHash.length > 0 &&
                [incomingDisableHash isEqualToString:effectivePwdHash]) {
                if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
                return NO;
            }
        }
        if (incomingDisableVerifier &&
            (incomingPlainPwd.length > 0 || incomingPwdHash.length > 0) &&
            VerifySecretMatchesVerifier(incomingPlainPwd,
                                        incomingPwdHash,
                                        incomingDisableVerifier)) {
            if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
            return NO;
        }
        if (incomingPwdVerifier && incomingDisableHash.length > 0 &&
            VerifySecretMatchesVerifier(nil, incomingDisableHash, incomingPwdVerifier)) {
            if (error) *error = ImportError(kImportErrInvalidHash, @"禁用密码不能与解锁密码相同");
            return NO;
        }
    }

    NSError *backupError = nil;
    BOOL backedUp = WCRPrivateFriendBackupCurrentFile(&backupError);
    if (!backedUp && backupError && !IsNoSuchFileError(backupError)) {
        if (error) *error = backupError;
        return NO;
    }

    // Apply password updates FIRST so any conflict/error leaves usernames & settings untouched.
    NSDictionary *prevExport = (willSetPwd || willSetDisable) ? WCRPrivateFriendExportDictionary(YES) : nil;
    NSDictionary *prevPwdVerifier = prevExport[@"passwordVerifier"];
    NSDictionary *prevDisableVerifier = prevExport[@"disableVerifier"];
    BOOL syncedPassword = NO;
    BOOL keptExistingPassword = NO;
    BOOL mutatedVerifiers = NO;

    auto RestorePreviousVerifiers = ^{
        (void)WCRPrivateFriendSetVerifierDictsExact(prevPwdVerifier, prevDisableVerifier, nil);
    };

    if (willSetPwd && willSetDisable && incomingPwdVerifier && incomingDisableVerifier) {
        NSError *verErr = nil;
        if (!WCRPrivateFriendImportVerifierDicts(incomingPwdVerifier,
                                                 incomingDisableVerifier,
                                                 &verErr)) {
            if (error) *error = verErr ?: ImportError(kImportErrApplyFailed, @"同步密友密码失败");
            return NO;
        }
        syncedPassword = YES;
        mutatedVerifiers = YES;
    } else {
        if (willSetPwd) {
            NSError *pwdError = nil;
            BOOL ok = NO;
            if (incomingPwdVerifier) {
                ok = WCRPrivateFriendImportVerifierDicts(incomingPwdVerifier, nil, &pwdError);
            } else if (incomingPlainPwd) {
                ok = WCRPrivateFriendSetPassword(incomingPlainPwd, &pwdError);
            } else if (incomingPwdHash) {
                ok = WCRPrivateFriendSetPasswordFromWCRefineSHash(incomingPwdHash, &pwdError);
            }
            if (!ok && willSetDisable && hadDisableBefore &&
                [pwdError.domain isEqualToString:WCRPrivateFriendErrorDomain] &&
                pwdError.code == WCRPrivateFriendErrorPasswordConflict) {
                // Both unlock and disable passwords are being overwritten; temporarily clear
                // the old disable verifier so swapping passwords does not spuriously conflict.
                if (WCRPrivateFriendSetDisablePassword(nil, nil)) {
                    pwdError = nil;
                    if (incomingPwdVerifier) {
                        ok = WCRPrivateFriendImportVerifierDicts(incomingPwdVerifier, nil, &pwdError);
                    } else if (incomingPlainPwd) {
                        ok = WCRPrivateFriendSetPassword(incomingPlainPwd, &pwdError);
                    } else if (incomingPwdHash) {
                        ok = WCRPrivateFriendSetPasswordFromWCRefineSHash(incomingPwdHash, &pwdError);
                    }
                    if (!ok) {
                        RestorePreviousVerifiers();
                    }
                }
            }
            if (!ok) {
                if (error) *error = pwdError ?: ImportError(kImportErrApplyFailed, @"同步密友密码失败");
                return NO;
            }
            syncedPassword = YES;
            mutatedVerifiers = YES;
        } else if (hadPasswordBefore) {
            keptExistingPassword = YES;
        }

        if (willSetDisable) {
            NSError *disableError = nil;
            BOOL ok = NO;
            if (incomingDisableVerifier) {
                ok = WCRPrivateFriendImportVerifierDicts(nil, incomingDisableVerifier, &disableError);
            } else {
                ok = WCRPrivateFriendSetDisablePasswordFromWCRefineSHash(incomingDisableHash,
                                                                         &disableError);
            }
            if (!ok) {
                if (mutatedVerifiers) {
                    RestorePreviousVerifiers();
                }
                if (error) {
                    *error = disableError ?: ImportError(kImportErrApplyFailed, @"同步禁用密码失败");
                }
                return NO;
            }
            mutatedVerifiers = YES;
        }
    }

    NSMutableArray<NSString *> *finalUsernames = [NSMutableArray array];
    NSMutableSet<NSString *> *finalSet = [NSMutableSet set];

    if (mode == WCRPrivateFriendImportModeMerge) {
        NSArray<NSString *> *existing = WCRPrivateFriendSelectedUsernames();
        for (NSString *raw in existing) {
            NSString *trimmed = TrimString(raw);
            if (trimmed.length == 0 || !WCRPrivateFriendValidUsername(trimmed)) continue;
            if ([finalSet containsObject:trimmed]) continue;
            if (finalUsernames.count >= kMaxSelectedUsernames) break;
            [finalSet addObject:trimmed];
            [finalUsernames addObject:trimmed];
        }
    }

    NSUInteger skippedInvalid = account.skippedInvalidCount;
    NSUInteger droppedOverLimit = 0;
    NSUInteger acceptedCount = 0;
    NSMutableSet<NSString *> *seenInput = [NSMutableSet set];

    for (id raw in account.usernames) {
        NSString *trimmed = TrimString(raw);
        if (trimmed.length == 0 || !WCRPrivateFriendValidUsername(trimmed)) {
            ++skippedInvalid;
            continue;
        }
        if ([seenInput containsObject:trimmed]) continue;
        [seenInput addObject:trimmed];

        if ([finalSet containsObject:trimmed]) {
            ++acceptedCount;
            continue;
        }
        if (finalUsernames.count >= kMaxSelectedUsernames) {
            ++droppedOverLimit;
            continue;
        }
        [finalSet addObject:trimmed];
        [finalUsernames addObject:trimmed];
        ++acceptedCount;
    }

    NSMutableDictionary<NSString *, NSString *> *finalDisplayNames = [NSMutableDictionary dictionary];
    NSDictionary<NSString *, NSString *> *existingNames = WCRPrivateFriendDisplayNames();
    [existingNames enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *val, BOOL *stop) {
        (void)stop;
        if ([finalSet containsObject:key] && val.length > 0) {
            finalDisplayNames[key] = val;
        }
    }];

    BOOL overwriteNames = (mode == WCRPrivateFriendImportModeReplace);
    if (account.displayNames.count > 0) {
        for (id rawKey in account.displayNames) {
            NSString *key = TrimString(rawKey);
            if (key.length == 0 || ![finalSet containsObject:key]) continue;
            NSString *val = CleanDisplayName(account.displayNames[rawKey]);
            if (val.length == 0) continue;
            if (overwriteNames || finalDisplayNames[key].length == 0) {
                finalDisplayNames[key] = val;
            }
        }
    }

    NSMutableDictionary<NSString *, id> *batch = [NSMutableDictionary dictionary];
    batch[WCRPrivateFriendBatchKeyUsernames] = finalUsernames;
    batch[WCRPrivateFriendBatchKeyDisplayNames] = finalDisplayNames;

    if (account.hasNotifyMode) {
        batch[WCRPrivateFriendBatchKeyNotifyMode] = @(account.notifyMode);
    } else if (account.disguiseEnabled) {
        batch[WCRPrivateFriendBatchKeyNotifyMode] = @(WCRPrivateFriendNotifyModeDisguise);
    }
    if (account.disguiseTitle.length > 0) {
        batch[WCRPrivateFriendBatchKeyDisguiseTitle] = account.disguiseTitle;
    }
    if (account.disguiseBody.length > 0) {
        batch[WCRPrivateFriendBatchKeyDisguiseBody] = account.disguiseBody;
    }
    if (account.hasSearchUnlockSetting) {
        batch[WCRPrivateFriendBatchKeySearchUnlockEnabled] = @(account.searchUnlockEnabled);
    }
    if (account.hasReturnHomeSetting) {
        batch[WCRPrivateFriendBatchKeyReturnHomeAfterSearchUnlock] = @(account.returnHomeAfterSearchUnlock);
    }
    if (account.hasQuickRemoveSetting) {
        batch[WCRPrivateFriendBatchKeyQuickRemoveByWxid] = @(account.quickRemoveByWxid);
    }
    if (account.hasLockOnScreenLockSetting) {
        batch[WCRPrivateFriendBatchKeyLockOnScreenLock] = @(account.lockOnScreenLock);
    }
    if (account.hasLockOnMinimizeSetting) {
        batch[WCRPrivateFriendBatchKeyLockOnMinimize] = @(account.lockOnMinimize);
    }
    if (account.hasLockOnResignDelaySetting) {
        batch[WCRPrivateFriendBatchKeyLockOnResignDelaySeconds] = @(account.lockOnResignDelaySeconds);
    }
    if (account.hasIdleLockMinutesSetting) {
        batch[WCRPrivateFriendBatchKeyIdleLockMinutes] = @(account.idleLockMinutes);
    }
    if (account.hasHideMenuWhenLockedSetting) {
        batch[WCRPrivateFriendBatchKeyHideMenuWhenLocked] = @(account.hideMenuWhenLocked);
    }
    if (account.hasTouchIDSetting) {
        batch[WCRPrivateFriendBatchKeyTouchIDEnabled] = @(account.touchIDEnabled);
    }
    if (account.hasBlockVoipSetting) {
        batch[WCRPrivateFriendBatchKeyBlockVoipEnabled] = @(account.blockVoipEnabled);
    }
    if (account.hasHideMomentsSetting) {
        batch[WCRPrivateFriendBatchKeyHideMomentsEnabled] = @(account.hideMomentsEnabled);
    }
    if (account.hasChatCommandUnlockSetting) {
        batch[WCRPrivateFriendBatchKeyChatCommandUnlockEnabled] = @(account.chatCommandUnlockEnabled);
    }
    if (account.hasUnreadDotSetting) {
        batch[WCRPrivateFriendBatchKeyUnreadDotEnabled] = @(account.unreadDotEnabled);
    }
    if (account.hasUnreadDotSizeSetting) {
        batch[WCRPrivateFriendBatchKeyUnreadDotSize] = @(account.unreadDotSize);
    }
    if (account.unreadDotColorLight.length > 0) {
        batch[WCRPrivateFriendBatchKeyUnreadDotColorLight] = account.unreadDotColorLight;
    }
    if (account.unreadDotColorDark.length > 0) {
        batch[WCRPrivateFriendBatchKeyUnreadDotColorDark] = account.unreadDotColorDark;
    }
    if (account.hasUnreadPetColorSetting) {
        batch[WCRPrivateFriendBatchKeyUnreadPetColorEnabled] = @(account.unreadPetColorEnabled);
    }
    if (account.hasUnreadPetAlertHueSetting) {
        batch[WCRPrivateFriendBatchKeyUnreadPetAlertHue] = @(account.unreadPetAlertHue);
    }
    if (account.hasHotkeySetting) {
        batch[WCRPrivateFriendBatchKeyHotkeyKeyCode] = @(account.hotkeyKeyCode);
        batch[WCRPrivateFriendBatchKeyHotkeyModifiers] = @(static_cast<NSUInteger>(account.hotkeyModifiers));
    }
    if (allowAutoEnable && account.sourceEnabled && WCRPrivateFriendHasPassword()) {
        batch[WCRPrivateFriendBatchKeyEnabled] = @YES;
    }

    NSError *batchError = nil;
    if (!WCRPrivateFriendApplyManagerBatch(batch, &batchError)) {
        if (mutatedVerifiers) {
            RestorePreviousVerifiers();
        }
        if (error) {
            *error = batchError ?: ImportError(kImportErrApplyFailed, @"应用密友配置失败");
        }
        return NO;
    }

    if (WCRPrivateFriendIsEnabled()) {
        WCRPrivateFriendLockNow();
    }

    if (summaryOut) {
        NSMutableString *summary = [NSMutableString string];
        if (syncedPassword) {
            [summary appendFormat:@"已导入 %lu 位密友，密码已同步。", (unsigned long)acceptedCount];
        } else if (keptExistingPassword) {
            [summary appendFormat:@"已导入 %lu 位密友，保留当前密码。", (unsigned long)acceptedCount];
        } else {
            [summary appendFormat:@"已导入 %lu 位密友，密码未设置，请先设置密码后再启用。",
                (unsigned long)acceptedCount];
        }

        BOOL isDefault = account.isDefaultPassword ||
            [account.plaintextPassword isEqualToString:kDefaultPasswordPlain] ||
            [[account.passwordHashHex lowercaseString] isEqualToString:kDefaultPasswordSHA256Hex] ||
            [account.passwordVerifierDict[@"isDefault"] boolValue];
        if (syncedPassword && isDefault) {
            [summary appendString:@"检测到使用默认密码，建议尽快修改。"];
        }
        if (droppedOverLimit > 0) {
            [summary appendFormat:@"超出 %lu 上限，已忽略 %lu 位。",
                (unsigned long)kMaxSelectedUsernames,
                (unsigned long)droppedOverLimit];
        }
        if (skippedInvalid > 0) {
            [summary appendFormat:@"已跳过 %lu 条无效记录。", (unsigned long)skippedInvalid];
        }
        if (account.ignoredIOSKeyCount > 0) {
            [summary appendFormat:@"已忽略 %lu 项仅适用于 iOS 的设置。",
                (unsigned long)account.ignoredIOSKeyCount];
        }
        *summaryOut = summary;
    }

    return YES;
}
