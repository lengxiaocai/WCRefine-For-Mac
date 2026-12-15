#import "WCREmoticonSave.h"

#import <Cocoa/Cocoa.h>
#import <CommonCrypto/CommonCryptor.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

#import <arpa/inet.h>
#import <atomic>
#import <cstdio>
#import <cstring>
#import <ctime>
#import <netdb.h>
#import <string>
#import <sys/socket.h>
#import <sys/time.h>
#import <unistd.h>

@implementation WCREmoticonInfo
@end

namespace {

static NSString *const kWCREmoticonLastDirKey = @"WCRefineMacEmoticonSaveLastDirectory";
constexpr NSUInteger kMaxEmoticonBytes = 32 * 1024 * 1024;
static std::atomic_bool gSaveInFlight(false);
static FILE *gLog = nullptr;

static FILE *EmoticonLog(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = [@"~/Library/Logs/WCRefine" stringByExpandingTildeInPath];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"emoticon-save.log"];
        gLog = fopen(path.fileSystemRepresentation, "a");
        if (gLog) {
            const char *build = [[[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] UTF8String];
            fprintf(gLog, "=== emoticon save session %ld build=%s ===\n",
                    (long)time(nullptr), build ? build : "?");
            fflush(gLog);
        }
    });
    return gLog;
}

static void LogLine(NSString *line) {
    if (FILE *log = EmoticonLog()) {
        flockfile(log);
        fprintf(log, "%s\n", line.UTF8String ?: "?");
        fflush(log);
        funlockfile(log);
    }
}

static void ShowEmoticonNotice(NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp activateIgnoringOtherApps:YES];
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = title ?: @"保存表情到本地";
        alert.informativeText = message ?: @"";
        [alert addButtonWithTitle:@"好"];
        [alert runModal];
    });
}

static NSString *DecodeXMLEntities(NSString *value) {
    if (value.length == 0 || ![value containsString:@"&"]) return value ?: @"";
    NSMutableString *result = [NSMutableString stringWithCapacity:value.length];
    NSUInteger length = value.length;
    NSUInteger i = 0;
    while (i < length) {
        unichar ch = [value characterAtIndex:i];
        if (ch != '&') {
            [result appendFormat:@"%C", ch];
            i++;
            continue;
        }
        NSRange semi = [value rangeOfString:@";"
                                    options:0
                                      range:NSMakeRange(i + 1, MIN(length - i - 1, (NSUInteger)12))];
        if (semi.location == NSNotFound) {
            [result appendString:@"&"];
            i++;
            continue;
        }
        NSString *entity = [value substringWithRange:NSMakeRange(i + 1, semi.location - i - 1)];
        if ([entity isEqualToString:@"amp"]) {
            [result appendString:@"&"];
        } else if ([entity isEqualToString:@"lt"]) {
            [result appendString:@"<"];
        } else if ([entity isEqualToString:@"gt"]) {
            [result appendString:@">"];
        } else if ([entity isEqualToString:@"quot"]) {
            [result appendString:@"\""];
        } else if ([entity isEqualToString:@"apos"]) {
            [result appendString:@"'"];
        } else if ([entity hasPrefix:@"#x"] || [entity hasPrefix:@"#X"]) {
            unsigned int codePoint = 0;
            NSScanner *scanner = [NSScanner scannerWithString:[entity substringFromIndex:2]];
            if ([scanner scanHexInt:&codePoint] && scanner.isAtEnd && codePoint > 0 && codePoint <= 0x10FFFF) {
                uint32_t le = CFSwapInt32HostToLittle(codePoint);
                NSString *decoded = [[NSString alloc] initWithBytes:&le
                                                             length:sizeof(le)
                                                           encoding:NSUTF32LittleEndianStringEncoding];
                [result appendString:decoded ?: @""];
            } else {
                [result appendFormat:@"&%@;", entity];
            }
        } else if ([entity hasPrefix:@"#"]) {
            NSInteger codePoint = [[entity substringFromIndex:1] integerValue];
            if (codePoint > 0 && codePoint <= 0x10FFFF) {
                uint32_t le = CFSwapInt32HostToLittle(static_cast<uint32_t>(codePoint));
                NSString *decoded = [[NSString alloc] initWithBytes:&le
                                                             length:sizeof(le)
                                                           encoding:NSUTF32LittleEndianStringEncoding];
                [result appendString:decoded ?: @""];
            } else {
                [result appendFormat:@"&%@;", entity];
            }
        } else {
            [result appendFormat:@"&%@;", entity];
        }
        i = semi.location + 1;
    }
    return result;
}

static NSString *TrimmedString(NSString * _Nullable value) {
    if (value.length == 0) return nil;
    NSString *trimmed = [value stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

static NSDictionary<NSString *, NSString *> *ParseEmojiAttributes(NSString *body) {
    if (body.length == 0) return @{};
    NSRange start = [body rangeOfString:@"<emoji" options:NSCaseInsensitiveSearch];
    if (start.location == NSNotFound) return @{};

    NSUInteger cursor = NSMaxRange(start);
    NSUInteger length = body.length;
    NSMutableDictionary<NSString *, NSString *> *attrs = [NSMutableDictionary dictionary];
    NSCharacterSet *ws = [NSCharacterSet whitespaceAndNewlineCharacterSet];

    while (cursor < length) {
        while (cursor < length && [ws characterIsMember:[body characterAtIndex:cursor]]) {
            cursor++;
        }
        if (cursor >= length) break;
        unichar ch = [body characterAtIndex:cursor];
        if (ch == '>' || (ch == '/' && cursor + 1 < length && [body characterAtIndex:cursor + 1] == '>')) {
            break;
        }

        NSUInteger nameStart = cursor;
        while (cursor < length) {
            unichar c = [body characterAtIndex:cursor];
            if (c == '=' || c == '>' || c == '/' || [ws characterIsMember:c]) break;
            cursor++;
        }
        NSString *name = [[body substringWithRange:NSMakeRange(nameStart, cursor - nameStart)] lowercaseString];

        while (cursor < length && [ws characterIsMember:[body characterAtIndex:cursor]]) {
            cursor++;
        }
        if (cursor >= length || [body characterAtIndex:cursor] != '=') {
            if (cursor < length && [body characterAtIndex:cursor] != '>') cursor++;
            continue;
        }
        cursor++;  // skip '='

        while (cursor < length && [ws characterIsMember:[body characterAtIndex:cursor]]) {
            cursor++;
        }
        if (cursor >= length) break;

        unichar quote = [body characterAtIndex:cursor];
        NSString *rawValue = @"";
        if (quote == '"' || quote == '\'') {
            cursor++;
            NSUInteger valStart = cursor;
            while (cursor < length && [body characterAtIndex:cursor] != quote) {
                cursor++;
            }
            rawValue = [body substringWithRange:NSMakeRange(valStart, cursor - valStart)];
            if (cursor < length) cursor++;
        } else {
            NSUInteger valStart = cursor;
            while (cursor < length) {
                unichar c = [body characterAtIndex:cursor];
                if (c == '>' || [ws characterIsMember:c]) break;
                cursor++;
            }
            rawValue = [body substringWithRange:NSMakeRange(valStart, cursor - valStart)];
        }

        if (name.length > 0 && attrs[name] == nil) {
            attrs[name] = DecodeXMLEntities(rawValue);
        }
    }
    return attrs;
}

static BOOL HexToBytes(NSString *hex, uint8_t *outBytes, size_t expectedBytes) {
    NSString *clean = TrimmedString(hex);
    if (clean.length != expectedBytes * 2) return NO;
    const char *utf8 = clean.UTF8String;
    if (!utf8 || strlen(utf8) != expectedBytes * 2) return NO;
    auto nibble = [](char c) -> int {
        if (c >= '0' && c <= '9') return c - '0';
        if (c >= 'a' && c <= 'f') return c - 'a' + 10;
        if (c >= 'A' && c <= 'F') return c - 'A' + 10;
        return -1;
    };
    for (size_t i = 0; i < expectedBytes; ++i) {
        int hi = nibble(utf8[i * 2]);
        int lo = nibble(utf8[i * 2 + 1]);
        if (hi < 0 || lo < 0) return NO;
        outBytes[i] = static_cast<uint8_t>((hi << 4) | lo);
    }
    return YES;
}

static BOOL IsWxgfData(NSData *data) {
    if (data.length < 4) return NO;
    const auto *b = static_cast<const uint8_t *>(data.bytes);
    return b[0] == 'w' && b[1] == 'x' && b[2] == 'g' && b[3] == 'f';
}

static NSData *DecodeChunkedBody(NSData *rawBody) {
    const auto *bytes = static_cast<const uint8_t *>(rawBody.bytes);
    NSUInteger len = rawBody.length;
    NSUInteger pos = 0;
    NSMutableData *out = [NSMutableData dataWithCapacity:len];
    while (pos < len) {
        NSUInteger lineEnd = pos;
        while (lineEnd + 1 < len && !(bytes[lineEnd] == '\r' && bytes[lineEnd + 1] == '\n')) {
            lineEnd++;
        }
        if (lineEnd + 1 >= len) break;
        std::string sizeHex(reinterpret_cast<const char *>(bytes + pos), lineEnd - pos);
        size_t semi = sizeHex.find(';');
        if (semi != std::string::npos) sizeHex.resize(semi);
        unsigned long chunkSize = strtoul(sizeHex.c_str(), nullptr, 16);
        pos = lineEnd + 2;
        if (chunkSize == 0) break;
        if (pos + chunkSize > len) chunkSize = len - pos;
        [out appendBytes:bytes + pos length:chunkSize];
        pos += chunkSize;
        if (pos + 1 < len && bytes[pos] == '\r' && bytes[pos + 1] == '\n') {
            pos += 2;
        }
    }
    return out;
}

static NSData *DownloadWithNSURLSession(NSURL *url, NSError **errorOut) {
    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = 15.0;
    config.timeoutIntervalForResource = 25.0;
    config.HTTPAdditionalHeaders = @{
        @"User-Agent": @"MicroMessenger Client",
        @"Accept": @"*/*",
    };
    NSURLSession *session = [NSURLSession sessionWithConfiguration:config];

    dispatch_semaphore_t sem = dispatch_semaphore_create(0);
    __block NSData *fetched = nil;
    __block NSError *fetchError = nil;
    __block NSInteger statusCode = 0;

    NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:url];
    req.HTTPMethod = @"GET";
    req.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;

    NSURLSessionDataTask *task = [session dataTaskWithRequest:req
                                            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if ([response isKindOfClass:[NSHTTPURLResponse class]]) {
            statusCode = static_cast<NSHTTPURLResponse *>(response).statusCode;
        }
        fetched = data;
        fetchError = error;
        dispatch_semaphore_signal(sem);
    }];
    [task resume];
    dispatch_semaphore_wait(sem, DISPATCH_TIME_FOREVER);
    [session finishTasksAndInvalidate];

    if (!fetchError && statusCode >= 200 && statusCode < 300 &&
        fetched.length > 0 && fetched.length <= kMaxEmoticonBytes) {
        return fetched;
    }
    if (errorOut) {
        *errorOut = fetchError ?: [NSError errorWithDomain:@"WCRefineMac.EmoticonSave"
                                                      code:statusCode ?: -1
                                                  userInfo:@{
            NSLocalizedDescriptionKey: [NSString stringWithFormat:@"HTTP %ld", (long)statusCode]
        }];
    }
    return nil;
}

static NSData *DownloadPlainHTTPSync(NSURL *url, int redirectsLeft, NSError **errorOut) {
    NSString *host = url.host;
    if (host.length == 0) return nil;
    NSInteger port = url.port ? url.port.integerValue : 80;
    NSString *portStr = [NSString stringWithFormat:@"%ld", (long)port];

    // 保留原始百分比编码路径与 query
    NSURLComponents *comps = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:YES];
    NSString *target = comps.percentEncodedPath.length > 0 ? comps.percentEncodedPath : @"/";
    if (comps.percentEncodedQuery.length > 0) {
        target = [NSString stringWithFormat:@"%@?%@", target, comps.percentEncodedQuery];
    }

    struct addrinfo hints = {};
    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    struct addrinfo *res = nullptr;
    int gai = getaddrinfo(host.UTF8String, portStr.UTF8String, &hints, &res);
    if (gai != 0 || !res) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"WCRefineMac.EmoticonSave"
                                            code:gai
                                        userInfo:@{NSLocalizedDescriptionKey: @(gai_strerror(gai))}];
        }
        return nil;
    }

    int fd = -1;
    for (struct addrinfo *p = res; p != nullptr; p = p->ai_next) {
        fd = socket(p->ai_family, p->ai_socktype, p->ai_protocol);
        if (fd < 0) continue;
        struct timeval tv = {.tv_sec = 15, .tv_usec = 0};
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, sizeof(tv));
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, sizeof(tv));
        if (connect(fd, p->ai_addr, p->ai_addrlen) == 0) break;
        close(fd);
        fd = -1;
    }
    freeaddrinfo(res);

    if (fd < 0) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"WCRefineMac.EmoticonSave"
                                            code:-2
                                        userInfo:@{NSLocalizedDescriptionKey: @"HTTP 连接失败"}];
        }
        return nil;
    }

    NSString *hostHeader = (port == 80) ? host : [NSString stringWithFormat:@"%@:%ld", host, (long)port];
    NSString *requestStr = [NSString stringWithFormat:
        @"GET %@ HTTP/1.1\r\n"
         "Host: %@\r\n"
         "User-Agent: MicroMessenger Client\r\n"
         "Accept: */*\r\n"
         "Connection: close\r\n\r\n", target, hostHeader];
    NSData *reqData = [requestStr dataUsingEncoding:NSUTF8StringEncoding];
    const auto *sendPtr = static_cast<const uint8_t *>(reqData.bytes);
    size_t sentTotal = 0;
    while (sentTotal < reqData.length) {
        ssize_t n = send(fd, sendPtr + sentTotal, reqData.length - sentTotal, 0);
        if (n <= 0) {
            close(fd);
            if (errorOut) {
                *errorOut = [NSError errorWithDomain:@"WCRefineMac.EmoticonSave"
                                                code:-3
                                            userInfo:@{NSLocalizedDescriptionKey: @"HTTP 发送请求失败"}];
            }
            return nil;
        }
        sentTotal += static_cast<size_t>(n);
    }

    NSMutableData *rawResponse = [NSMutableData dataWithCapacity:65536];
    uint8_t buf[32768];
    const NSUInteger maxResp = kMaxEmoticonBytes + 65536;
    NSData *sep = [@"\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    NSData *chunkEnd = [@"\r\n0\r\n\r\n" dataUsingEncoding:NSASCIIStringEncoding];
    BOOL headersParsed = NO;
    NSUInteger headerEndPos = 0;
    long long expectedContentLength = -1;
    BOOL headerSaysChunked = NO;

    while (rawResponse.length < maxResp) {
        ssize_t n = recv(fd, buf, sizeof(buf), 0);
        if (n <= 0) break;
        [rawResponse appendBytes:buf length:static_cast<NSUInteger>(n)];

        if (!headersParsed) {
            NSRange sepRange = [rawResponse rangeOfData:sep options:0 range:NSMakeRange(0, rawResponse.length)];
            if (sepRange.location != NSNotFound) {
                headersParsed = YES;
                headerEndPos = NSMaxRange(sepRange);
                NSString *hdr = [[NSString alloc] initWithBytes:rawResponse.bytes
                                                         length:sepRange.location
                                                       encoding:NSISOLatin1StringEncoding] ?: @"";
                for (NSString *line in [hdr componentsSeparatedByString:@"\r\n"]) {
                    NSRange colon = [line rangeOfString:@":"];
                    if (colon.location == NSNotFound) continue;
                    NSString *k = [[line substringToIndex:colon.location] lowercaseString];
                    NSString *v = TrimmedString([line substringFromIndex:colon.location + 1]);
                    if ([k isEqualToString:@"content-length"] && v.length > 0) {
                        expectedContentLength = [v longLongValue];
                    } else if ([k isEqualToString:@"transfer-encoding"] && v &&
                               [v.lowercaseString containsString:@"chunked"]) {
                        headerSaysChunked = YES;
                    }
                }
            }
        }

        if (headersParsed) {
            NSUInteger bodyReceived = rawResponse.length - headerEndPos;
            if (expectedContentLength >= 0 &&
                static_cast<long long>(bodyReceived) >= expectedContentLength) {
                // 收到完整 Content-Length 后立刻结束，不等待服务端关闭 keep-alive 连接。
                break;
            }
            if (headerSaysChunked && bodyReceived >= 5) {
                NSUInteger scanStart = (rawResponse.length > 16) ? (rawResponse.length - 16) : headerEndPos;
                if ([rawResponse rangeOfData:chunkEnd
                                     options:0
                                       range:NSMakeRange(scanStart, rawResponse.length - scanStart)].location != NSNotFound) {
                    break;
                }
            }
        }
    }
    close(fd);

    if (!headersParsed) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"WCRefineMac.EmoticonSave"
                                            code:-4
                                        userInfo:@{NSLocalizedDescriptionKey: @"HTTP 响应无效"}];
        }
        return nil;
    }
    NSRange sepRange = NSMakeRange(headerEndPos - sep.length, sep.length);

    NSString *headerStr = [[NSString alloc] initWithBytes:rawResponse.bytes
                                                   length:sepRange.location
                                                 encoding:NSISOLatin1StringEncoding] ?: @"";
    NSArray<NSString *> *lines = [headerStr componentsSeparatedByString:@"\r\n"];
    NSInteger statusCode = 0;
    if (lines.count > 0) {
        NSArray<NSString *> *parts = [lines[0] componentsSeparatedByString:@" "];
        if (parts.count >= 2) statusCode = [parts[1] integerValue];
    }

    BOOL isChunked = NO;
    NSString *location = nil;
    for (NSUInteger i = 1; i < lines.count; ++i) {
        NSRange colon = [lines[i] rangeOfString:@":"];
        if (colon.location == NSNotFound) continue;
        NSString *k = [[lines[i] substringToIndex:colon.location] lowercaseString];
        NSString *v = TrimmedString([lines[i] substringFromIndex:colon.location + 1]);
        if ([k isEqualToString:@"transfer-encoding"] && v &&
            [v.lowercaseString containsString:@"chunked"]) {
            isChunked = YES;
        } else if ([k isEqualToString:@"location"] && v.length > 0) {
            location = v;
        }
    }

    if ((statusCode == 301 || statusCode == 302 || statusCode == 303 ||
         statusCode == 307 || statusCode == 308) &&
        location.length > 0 && redirectsLeft > 0) {
        NSURL *nextURL = [NSURL URLWithString:location relativeToURL:url].absoluteURL;
        if ([nextURL.scheme.lowercaseString isEqualToString:@"https"]) {
            return DownloadWithNSURLSession(nextURL, errorOut);
        }
        if ([nextURL.scheme.lowercaseString isEqualToString:@"http"]) {
            return DownloadPlainHTTPSync(nextURL, redirectsLeft - 1, errorOut);
        }
    }

    if (statusCode < 200 || statusCode >= 300) {
        if (errorOut) {
            *errorOut = [NSError errorWithDomain:@"WCRefineMac.EmoticonSave"
                                            code:statusCode ?: -5
                                        userInfo:@{
                NSLocalizedDescriptionKey: [NSString stringWithFormat:@"HTTP %ld", (long)statusCode]
            }];
        }
        return nil;
    }

    NSUInteger bodyStart = NSMaxRange(sepRange);
    NSData *body = [rawResponse subdataWithRange:NSMakeRange(bodyStart, rawResponse.length - bodyStart)];
    if (isChunked) {
        body = DecodeChunkedBody(body);
    }
    return (body.length > 0 && body.length <= kMaxEmoticonBytes) ? body : nil;
}

static NSData *DownloadURLSync(NSString *urlString, NSError **errorOut) {
    NSString *trimmed = TrimmedString(urlString);
    if (trimmed.length == 0) return nil;

    NSError *lastError = nil;
    if ([trimmed hasPrefix:@"https://"]) {
        NSURL *url = [NSURL URLWithString:trimmed];
        if (!url) return nil;
        NSData *data = DownloadWithNSURLSession(url, &lastError);
        if (data) return data;
        LogLine([NSString stringWithFormat:@"download: https failed url=%@ err=%@",
                 trimmed, lastError.localizedDescription ?: @""]);
    } else if ([trimmed hasPrefix:@"http://"]) {
        // 微信表情 CDN（如 vweixinf.tc.qq.com）仅支持明文 HTTP，而微信未放开 ATS，
        // 直接使用 POSIX HTTP/1.1 GET 可在沙盒内稳定下载；失败后再尝试升级 HTTPS。
        NSURL *httpURL = [NSURL URLWithString:trimmed];
        if (httpURL) {
            NSData *data = DownloadPlainHTTPSync(httpURL, 3, &lastError);
            if (data) return data;
            LogLine([NSString stringWithFormat:@"download: http failed url=%@ err=%@",
                     trimmed, lastError.localizedDescription ?: @""]);
        }
        NSURL *httpsURL = [NSURL URLWithString:[@"https://" stringByAppendingString:[trimmed substringFromIndex:7]]];
        if (httpsURL) {
            NSError *httpsErr = nil;
            NSData *data = DownloadWithNSURLSession(httpsURL, &httpsErr);
            if (data) return data;
            if (!lastError) lastError = httpsErr;
            LogLine([NSString stringWithFormat:@"download: https fallback failed url=%@ err=%@",
                     httpsURL.absoluteString, httpsErr.localizedDescription ?: @""]);
        }
    }
    if (errorOut) *errorOut = lastError;
    return nil;
}

static NSData *TryExtractValidImageData(NSData *rawData, NSString * _Nullable aesKey, NSString **extOut) {
    if (rawData.length == 0) return nil;
    NSString *ext = WCREmoticonSaveDetectImageExtension(rawData);
    if (ext.length > 0) {
        if (extOut) *extOut = ext;
        return rawData;
    }
    if (aesKey.length >= 32) {
        NSData *decrypted = WCREmoticonSaveDecryptAES128CBC(rawData, aesKey);
        if (decrypted.length > 0) {
            NSString *decExt = WCREmoticonSaveDetectImageExtension(decrypted);
            if (decExt.length > 0) {
                if (extOut) *extOut = decExt;
                return decrypted;
            }
            if (IsWxgfData(decrypted)) {
                LogLine(@"extract: decrypted payload is wxgf, skipping for standard image fallback");
            }
        }
    }
    return nil;
}

static NSData *ResolveEmoticonData(WCREmoticonInfo *info,
                                   NSArray<NSString *> * _Nullable candidatePaths,
                                   NSString **extOut,
                                   NSString **errorSummaryOut) {
    NSFileManager *fm = [NSFileManager defaultManager];

    // 1. 优先检查 MessageData 中可能直接携带的本地明文路径（离线瞬间命中）。
    for (NSString *path in candidatePaths) {
        if (path.length == 0 || ![path hasPrefix:@"/"]) continue;
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:path isDirectory:&isDir] || isDir) continue;
        NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
        unsigned long long fileSize = [attrs fileSize];
        if (fileSize == 0 || fileSize > kMaxEmoticonBytes) continue;
        NSData *localData = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:nil];
        NSString *ext = nil;
        NSData *valid = TryExtractValidImageData(localData, info.aesKey, &ext);
        if (valid && ext) {
            LogLine([NSString stringWithFormat:@"resolve: hit local path=%@ ext=%@ bytes=%lu",
                     path, ext, (unsigned long)valid.length]);
            if (extOut) *extOut = ext;
            return valid;
        }
    }

    // 2. 按微信表情 CDN 优先级下载并解密：cdnurl -> encrypturl -> externurl -> thumburl。
    struct SourceCandidate {
        const char *label;
        NSString *url;
        BOOL tryDecrypt;
    };
    SourceCandidate sources[] = {
        {"cdnurl", info.cdnURL, YES},
        {"encrypturl", info.encryptURL, YES},
        {"externurl", info.externURL, YES},
        {"thumburl", info.thumbURL, YES},
    };

    NSMutableArray<NSString *> *errors = [NSMutableArray array];
    BOOL triedAnyURL = NO;
    for (const SourceCandidate &src : sources) {
        if (src.url.length == 0) continue;
        triedAnyURL = YES;
        NSError *dlError = nil;
        NSData *raw = DownloadURLSync(src.url, &dlError);
        if (!raw) {
            [errors addObject:[NSString stringWithFormat:@"%s(%@)",
                               src.label, dlError.localizedDescription ?: @"下载失败"]];
            continue;
        }
        NSString *ext = nil;
        NSData *valid = TryExtractValidImageData(raw, src.tryDecrypt ? info.aesKey : nil, &ext);
        if (valid && ext) {
            LogLine([NSString stringWithFormat:@"resolve: hit %s ext=%@ bytes=%lu",
                     src.label, ext, (unsigned long)valid.length]);
            if (extOut) *extOut = ext;
            return valid;
        }
        [errors addObject:[NSString stringWithFormat:@"%s(格式不支持)", src.label]];
    }

    if (errorSummaryOut) {
        if (!triedAnyURL) {
            *errorSummaryOut = @"该表情消息不包含可下载的图片链接（可能是微信内置默认表情或未同步完成的表情）。";
        } else {
            *errorSummaryOut = [NSString stringWithFormat:@"无法获取该表情的原图数据（%@）。",
                                [errors componentsJoinedByString:@" / "]];
        }
    }
    return nil;
}

static NSURL *InitialSaveDirectoryURL(void) {
    NSString *saved = [[NSUserDefaults standardUserDefaults] stringForKey:kWCREmoticonLastDirKey];
    if (saved.length > 0) {
        BOOL isDir = NO;
        if ([[NSFileManager defaultManager] fileExistsAtPath:saved isDirectory:&isDir] && isDir) {
            return [NSURL fileURLWithPath:saved isDirectory:YES];
        }
    }
    NSArray<NSURL *> *downloads = [[NSFileManager defaultManager] URLsForDirectory:NSDownloadsDirectory
                                                                         inDomains:NSUserDomainMask];
    if (downloads.firstObject) return downloads.firstObject;
    return [NSURL fileURLWithPath:NSHomeDirectory() isDirectory:YES];
}

static void PresentSavePanelForEmoticon(NSData *imageData, NSString *extension, WCREmoticonInfo *info) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp activateIgnoringOtherApps:YES];
        NSSavePanel *panel = [NSSavePanel savePanel];
        panel.title = @"保存表情到本地";
        panel.prompt = @"保存";
        panel.canCreateDirectories = YES;
        panel.directoryURL = InitialSaveDirectoryURL();
        panel.nameFieldStringValue = WCREmoticonSaveSuggestedFileName(info, extension);

        if (@available(macOS 11.0, *)) {
            UTType *utType = [UTType typeWithFilenameExtension:extension];
            if (utType) {
                panel.allowedContentTypes = @[utType];
            }
        }

        if ([panel runModal] != NSModalResponseOK || !panel.URL) {
            LogLine(@"save: user cancelled");
            return;
        }

        NSURL *destURL = panel.URL;
        NSURL *dirURL = [destURL URLByDeletingLastPathComponent];
        if (dirURL.path.length > 0) {
            [[NSUserDefaults standardUserDefaults] setObject:dirURL.path forKey:kWCREmoticonLastDirKey];
        }

        NSError *writeError = nil;
        if (![imageData writeToURL:destURL options:NSDataWritingAtomic error:&writeError]) {
            LogLine([NSString stringWithFormat:@"save: write failed path=%@ err=%@",
                     destURL.path, writeError.localizedDescription ?: @""]);
            ShowEmoticonNotice(@"保存表情失败",
                               writeError.localizedDescription ?: @"写入目标文件失败，请检查目录权限。");
            return;
        }
        LogLine([NSString stringWithFormat:@"save: ok path=%@ bytes=%lu",
                 destURL.path, (unsigned long)imageData.length]);
    });
}

}  // namespace

BOOL WCREmoticonSaveLooksLikeEmoticonXML(NSString * _Nullable body) {
    if (body.length < 8) return NO;
    return [body rangeOfString:@"<emoji" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

WCREmoticonInfo * _Nullable WCREmoticonSaveParseXML(NSString * _Nullable body) {
    if (!WCREmoticonSaveLooksLikeEmoticonXML(body)) return nil;
    NSDictionary<NSString *, NSString *> *attrs = ParseEmojiAttributes(body);
    if (attrs.count == 0) return nil;

    WCREmoticonInfo *info = [[WCREmoticonInfo alloc] init];
    info.md5 = TrimmedString(attrs[@"md5"]);
    info.cdnURL = TrimmedString(attrs[@"cdnurl"]);
    info.encryptURL = TrimmedString(attrs[@"encrypturl"]);
    info.aesKey = TrimmedString(attrs[@"aeskey"]);
    info.externURL = TrimmedString(attrs[@"externurl"]);
    info.thumbURL = TrimmedString(attrs[@"thumburl"]);
    info.desc = TrimmedString(attrs[@"desc"]);
    info.productID = TrimmedString(attrs[@"productid"]);
    info.emojiType = [attrs[@"type"] integerValue];
    return info;
}

NSString * _Nullable WCREmoticonSaveDetectImageExtension(NSData * _Nullable data) {
    if (data.length < 4) return nil;
    const auto *b = static_cast<const uint8_t *>(data.bytes);
    NSUInteger len = data.length;

    // GIF: GIF87a / GIF89a
    if (len >= 6 && b[0] == 'G' && b[1] == 'I' && b[2] == 'F' &&
        b[3] == '8' && (b[4] == '7' || b[4] == '9') && b[5] == 'a') {
        return @"gif";
    }
    // PNG: 89 50 4E 47 0D 0A 1A 0A
    if (len >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47 &&
        b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A) {
        return @"png";
    }
    // JPEG: FF D8 FF
    if (len >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) {
        return @"jpg";
    }
    // WebP: RIFF....WEBP
    if (len >= 12 && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' &&
        b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') {
        return @"webp";
    }
    // BMP: BM
    if (len >= 2 && b[0] == 'B' && b[1] == 'M') {
        return @"bmp";
    }
    return nil;
}

NSData * _Nullable WCREmoticonSaveDecryptAES128CBC(NSData * _Nullable cipherData,
                                                   NSString * _Nullable hexAESKey) {
    if (cipherData.length < kCCBlockSizeAES128 || (cipherData.length % kCCBlockSizeAES128) != 0) {
        return nil;
    }
    uint8_t key[kCCKeySizeAES128] = {};
    if (!HexToBytes(hexAESKey, key, sizeof(key))) return nil;

    auto decryptWithOptions = [&](CCOptions options) -> NSData * {
        NSMutableData *out = [NSMutableData dataWithLength:cipherData.length + kCCBlockSizeAES128];
        size_t outMoved = 0;
        CCCryptorStatus status = CCCrypt(kCCDecrypt,
                                         kCCAlgorithmAES,
                                         options,
                                         key, sizeof(key),
                                         key,  // 微信表情 AES-128-CBC 的 IV 与 Key 相同
                                         cipherData.bytes, cipherData.length,
                                         out.mutableBytes, out.length,
                                         &outMoved);
        if (status != kCCSuccess || outMoved == 0) return nil;
        out.length = outMoved;
        return out;
    };

    NSData *plain = decryptWithOptions(kCCOptionPKCS7Padding);
    if (plain.length > 0) return plain;
    return decryptWithOptions(0);
}

NSString *WCREmoticonSaveSuggestedFileName(WCREmoticonInfo * _Nullable info,
                                           NSString *extension) {
    NSString *ext = (extension.length > 0) ? extension : @"gif";
    NSString *stem = nil;

    if (info.desc.length > 0) {
        NSCharacterSet *illegal = [NSCharacterSet characterSetWithCharactersInString:@"/\\:*?\"<>|\r\n\t"];
        NSArray<NSString *> *parts = [info.desc componentsSeparatedByCharactersInSet:illegal];
        NSString *cleaned = [[parts componentsJoinedByString:@"_"]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (cleaned.length > 48) {
            cleaned = [cleaned substringToIndex:48];
        }
        if (cleaned.length > 0) stem = cleaned;
    }

    if (stem.length == 0 && info.md5.length > 0) {
        NSString *shortMD5 = (info.md5.length > 12) ? [info.md5 substringToIndex:12] : info.md5;
        stem = [NSString stringWithFormat:@"emoji_%@", shortMD5];
    }

    if (stem.length == 0) {
        stem = [NSString stringWithFormat:@"emoji_%ld", (long)time(nullptr)];
    }

    return [NSString stringWithFormat:@"%@.%@", stem, ext];
}

static BOOL IsHex32(NSString *value) {
    if (value.length != 32) return NO;
    for (NSUInteger i = 0; i < 32; ++i) {
        unichar c = [value characterAtIndex:i];
        BOOL ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!ok) return NO;
    }
    return YES;
}

static WCREmoticonInfo * _Nullable BuildEmoticonInfoFromFallback(NSString *body,
                                                                 NSArray<NSString *> *extras) {
    // 先在 extras 里找可能含 <emoji> 的 XML
    for (NSString *item in extras) {
        if (WCREmoticonSaveLooksLikeEmoticonXML(item)) {
            WCREmoticonInfo *parsed = WCREmoticonSaveParseXML(item);
            if (parsed) return parsed;
        }
    }
    // 若消息中确实没有 XML，尝试直接从所有字符串字段收集 URL / md5 / aeskey / 本地路径
    NSMutableArray<NSString *> *all = [NSMutableArray array];
    if (body.length > 0) [all addObject:body];
    if (extras.count > 0) [all addObjectsFromArray:extras];

    WCREmoticonInfo *info = [[WCREmoticonInfo alloc] init];
    BOOL foundUseful = NO;
    for (NSString *raw in all) {
        NSString *s = TrimmedString(raw);
        if (s.length == 0) continue;
        // 优先识别带显式键名前缀的字段（如 cdnurl=..., encrypturl=..., aeskey=..., md5=...）
        if ([s hasPrefix:@"cdnurl="]) {
            NSString *val = TrimmedString([s substringFromIndex:7]);
            if (val.length > 0 && info.cdnURL.length == 0) { info.cdnURL = val; foundUseful = YES; }
            continue;
        }
        if ([s hasPrefix:@"encrypturl="]) {
            NSString *val = TrimmedString([s substringFromIndex:11]);
            if (val.length > 0 && info.encryptURL.length == 0) { info.encryptURL = val; foundUseful = YES; }
            continue;
        }
        if ([s hasPrefix:@"externurl="]) {
            NSString *val = TrimmedString([s substringFromIndex:10]);
            if (val.length > 0 && info.externURL.length == 0) { info.externURL = val; foundUseful = YES; }
            continue;
        }
        if ([s hasPrefix:@"thumburl="]) {
            NSString *val = TrimmedString([s substringFromIndex:9]);
            if (val.length > 0 && info.thumbURL.length == 0) { info.thumbURL = val; foundUseful = YES; }
            continue;
        }
        if ([s hasPrefix:@"aeskey="]) {
            NSString *val = TrimmedString([s substringFromIndex:7]);
            if (IsHex32(val) && info.aesKey.length == 0) { info.aesKey = val; foundUseful = YES; }
            continue;
        }
        if ([s hasPrefix:@"md5="]) {
            NSString *val = TrimmedString([s substringFromIndex:4]);
            if (IsHex32(val) && info.md5.length == 0) { info.md5 = val; foundUseful = YES; }
            continue;
        }
        if ([s hasPrefix:@"http://"] || [s hasPrefix:@"https://"]) {
            if (info.cdnURL.length == 0) {
                info.cdnURL = s;
            } else if (info.encryptURL.length == 0 && ![s isEqualToString:info.cdnURL]) {
                info.encryptURL = s;
            } else if (info.thumbURL.length == 0 && ![s isEqualToString:info.cdnURL] && ![s isEqualToString:info.encryptURL]) {
                info.thumbURL = s;
            }
            foundUseful = YES;
        } else if (IsHex32(s)) {
            if (info.md5.length == 0) {
                info.md5 = s;
            } else if (info.aesKey.length == 0 && ![s isEqualToString:info.md5]) {
                info.aesKey = s;
            }
            foundUseful = YES;
        } else if ([s hasPrefix:@"/"]) {
            foundUseful = YES;
        }
    }
    return foundUseful ? info : nil;
}

void WCREmoticonSaveHandleChatMessage(NSString * _Nullable body,
                                      NSArray<NSString *> * _Nullable candidatePaths) {
    if (gSaveInFlight.exchange(true)) {
        LogLine(@"handle: ignored concurrent save request");
        return;
    }

    NSString *bodyCopy = [body copy] ?: @"";
    NSArray<NSString *> *pathsCopy = [candidatePaths copy] ?: @[];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            WCREmoticonInfo *info = WCREmoticonSaveParseXML(bodyCopy);
            if (!info) {
                info = BuildEmoticonInfoFromFallback(bodyCopy, pathsCopy);
            }
            if (!info) {
                LogLine([NSString stringWithFormat:@"handle: parse failed bodyLen=%lu extras=%lu",
                         (unsigned long)bodyCopy.length, (unsigned long)pathsCopy.count]);
                ShowEmoticonNotice(@"无法保存该表情", @"未能从消息中解析出表情数据。");
                return;
            }
            LogLine([NSString stringWithFormat:@"handle: md5=%@ hasCdn=%d hasEnc=%d hasExt=%d hasThumb=%d extras=%lu",
                     info.md5 ?: @"",
                     info.cdnURL.length > 0 ? 1 : 0,
                     info.encryptURL.length > 0 ? 1 : 0,
                     info.externURL.length > 0 ? 1 : 0,
                     info.thumbURL.length > 0 ? 1 : 0,
                     (unsigned long)pathsCopy.count]);

            NSString *ext = nil;
            NSString *errSummary = nil;
            NSData *imageData = ResolveEmoticonData(info, pathsCopy, &ext, &errSummary);
            if (!imageData || ext.length == 0) {
                ShowEmoticonNotice(@"保存表情失败", errSummary ?: @"未能获取表情原图数据。");
                return;
            }
            PresentSavePanelForEmoticon(imageData, ext, info);
        } @catch (NSException *exception) {
            LogLine([NSString stringWithFormat:@"handle: exception %@", exception.reason ?: @"unknown"]);
            ShowEmoticonNotice(@"保存表情失败", exception.reason ?: @"发生未知异常。");
        } @finally {
            gSaveInFlight.store(false);
        }
    });
}
