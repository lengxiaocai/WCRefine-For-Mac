#import "WCRImageToEmoticon.h"

#import <Cocoa/Cocoa.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>

#import <algorithm>
#import <atomic>
#import <cmath>
#import <cstdint>
#import <cstdio>
#import <cstring>
#import <ctime>
#import <functional>
#import <memory>
#import <string>
#import <vector>

namespace {

constexpr NSUInteger kMaxSourceImageBytes = 64 * 1024 * 1024;
// 微信 InputLimitSendEmotionBufSize 默认 0x100000（1,048,576 字节），保留安全余量。
constexpr NSUInteger kMaxEmoticonGIFBytes = 1000 * 1024;
// 微信 InputLimitSendEmotionWidth 默认 0x400（1024 像素）。
constexpr uint32_t kMaxNativeEmoticonDim = 1024;
// 转换静态图或超大动图时的默认最大边长，兼顾 Retina 清晰度与上传速度。
constexpr uint32_t kTargetMaxDim = 480;
constexpr size_t kMaxAnimatedFrames = 96;
constexpr uint32_t kMessageTypeEmoticon = 47;

struct ImageToEmoticonSites {
    const char *build;
    uint64_t getMsgResourcePath;
    uint64_t getCoreMessage;
    uint64_t downloadMedia;
    uint64_t decryptDatFile;
    uint64_t exportImageFallback;
    uint64_t makeSendEmoticonMsg;
    uint64_t serviceLocatorInstance;
    uint64_t getCoroutineExecutor;
    uint64_t executorPost;
    uint64_t getAppContext;
    uint64_t getAccountService;
    uint64_t getMessageManager;
    uint64_t sendMessage;
    size_t sessionOffset;
    size_t msgTypeOffset;
    size_t filePathOffset;
    size_t sizeOffset;
#if defined(__x86_64__)
    uint8_t getMsgResourcePathPrologue[12];
    uint8_t getCoreMessagePrologue[12];
    uint8_t downloadMediaPrologue[12];
    uint8_t decryptDatFilePrologue[12];
    uint8_t exportImageFallbackPrologue[12];
    uint8_t makeSendEmoticonMsgPrologue[12];
    uint8_t serviceLocatorPrologue[12];
    uint8_t getCoroutineExecutorPrologue[12];
    uint8_t executorPostPrologue[12];
    uint8_t getAppContextPrologue[12];
    uint8_t getAccountServicePrologue[12];
    uint8_t getMessageManagerPrologue[12];
    uint8_t sendMessagePrologue[12];
#else
    uint32_t getMsgResourcePathPrologue[4];
    uint32_t getCoreMessagePrologue[4];
    uint32_t downloadMediaPrologue[4];
    uint32_t decryptDatFilePrologue[4];
    uint32_t exportImageFallbackPrologue[4];
    uint32_t makeSendEmoticonMsgPrologue[4];
    uint32_t serviceLocatorPrologue[4];
    uint32_t getCoroutineExecutorPrologue[4];
    uint32_t executorPostPrologue[4];
    uint32_t getAppContextPrologue[4];
    uint32_t getAccountServicePrologue[4];
    uint32_t getMessageManagerPrologue[4];
    uint32_t sendMessagePrologue[4];
#endif
};

static const ImageToEmoticonSites kImageToEmoticonSites[] = {
#if defined(__x86_64__)
    {
        // WeChat 4.2.1.100 (270692) x86_64
        "270692",
        0x4606cd0,
        0x49718d0,
        0x2e99d10,
        0x4804000,
        0x45c7a20,
        0x0807cc0,
        0x43e54d0,
        0x43e6670,
        0x42b9d90,
        0x43e65e0,
        0x42e2520,
        0x26b9150,
        0x2e365f0,
        0x90, 0xe4, 0xf0, 0x5c8,
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x48, 0x89, 0xf8, 0x48, 0x8b, 0x8e, 0x40, 0x02, 0x00, 0x00, 0x0f, 0x10},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x48, 0x81, 0xec},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x49, 0x89, 0xfe, 0xbf, 0xe8},
        {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x05, 0xb5, 0xd2, 0x4a, 0x04, 0x5d},
        {0x48, 0x89, 0xf8, 0x48, 0x8b, 0x8e, 0x98, 0x02, 0x00, 0x00, 0x0f, 0x10},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x55, 0x48, 0x89, 0xe5, 0x53, 0x48, 0x83, 0xec, 0x18, 0x48, 0x89, 0xfb},
        {0x48, 0x89, 0xf8, 0x48, 0x8b, 0x4e, 0x30, 0x0f, 0x10, 0x46, 0x28, 0x0f},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x50, 0x49},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x10, 0x48},
    },
    {
        // WeChat 4.2.2.13 (270861) x86_64
        "270861",
        0x4d2ef60,
        0x50b21b0,
        0x343dc00,
        0x4f39900,
        0x4cef090,
        0x0864f10,
        0x4afd550,
        0x4afe6f0,
        0x49cead0,
        0x4afe660,
        0x49f75f0,
        0x2bbd630,
        0x33d8a30,
        0x90, 0xe4, 0xf0, 0x5c8,
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x48, 0x89, 0xf8, 0x48, 0x8b, 0x8e, 0x40, 0x02, 0x00, 0x00, 0x0f, 0x10},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x53, 0x48, 0x81, 0xec},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x49, 0x89, 0xfe, 0xbf, 0xe8},
        {0x55, 0x48, 0x89, 0xe5, 0x48, 0x8b, 0x05, 0x75, 0x47, 0x63, 0x04, 0x5d},
        {0x48, 0x89, 0xf8, 0x48, 0x8b, 0x8e, 0x98, 0x02, 0x00, 0x00, 0x0f, 0x10},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56, 0x41, 0x55, 0x41, 0x54},
        {0x55, 0x48, 0x89, 0xe5, 0x53, 0x48, 0x83, 0xec, 0x18, 0x48, 0x89, 0xfb},
        {0x48, 0x89, 0xf8, 0x48, 0x8b, 0x4e, 0x30, 0x0f, 0x10, 0x46, 0x28, 0x0f},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x50, 0x49},
        {0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48, 0x83, 0xec, 0x10, 0x48},
    },
#else
    {
        // WeChat 4.2.0.54 (270390) arm64
        "270390",
        0x4242bec,
        0x3516d30,
        0x2e17424,
        0x44501cc,
        0x41f8990,
        0x0843880,
        0x4032264,
        0x403385c,
        0x3f48b2c,
        0x4033790,
        0x119499c,
        0x245effc,
        0x2db1390,
        0x90, 0xe4, 0xf0, 0x5e8,
        {0xd10683ff, 0xa91567fa, 0xa9165ff8, 0xa91757f6},
        {0xf9411c0a, 0xf9412009, 0xa900250a, 0xb4000089},
        {0xd10343ff, 0xa9095ff8, 0xa90a57f6, 0xa90b4ff4},
        {0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd},
        {0xd107c3ff, 0xa91a67fa, 0xa91b5ff8, 0xa91c57f6},
        {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0803f4},
        {0xf002e928, 0xf9437500, 0xd65f03c0, 0xd100c3ff},
        {0xf941480a, 0xf9414c09, 0xa900250a, 0xb4000089},
        {0xd106c3ff, 0xa9166ffc, 0xa9175ff8, 0xa91857f6},
        {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd},
        {0xa942a40a, 0xa900250a, 0xb4000089, 0x91002128},
        {0xd101c3ff, 0xa9054ff4, 0xa9067bfd, 0x910183fd},
        {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd},
    },
    {
        // WeChat 4.2.1.100 (270692) arm64
        "270692",
        0x3f0c3c8,
        0x4205c04,
        0x2a37efc,
        0x40bff3c,
        0x3ed4e3c,
        0x0769184,
        0x3d34e64,
        0x3d35d64,
        0x3c2a738,
        0x3d35cd8,
        0x3c4e910,
        0x236e330,
        0x29e7950,
        0x90, 0xe4, 0xf0, 0x5c8,
        {0xd10703ff, 0xa9166ffc, 0xa91767fa, 0xa9185ff8},
        {0xf9411c0a, 0xf9412009, 0xa900250a, 0xb4000089},
        {0xd10343ff, 0xa9095ff8, 0xa90a57f6, 0xa90b4ff4},
        {0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd},
        {0xd10783ff, 0xa91967fa, 0xa91a5ff8, 0xa91b57f6},
        {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0803f4},
        {0xf00282a8, 0xf9446100, 0xd65f03c0, 0xd100c3ff},
        {0xf9414c09, 0x3dc0a400, 0x3d800100, 0xb4000089},
        {0xd106c3ff, 0xa9166ffc, 0xa9175ff8, 0xa91857f6},
        {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd},
        {0xf9401809, 0x3cc28000, 0x3d800100, 0xb4000089},
        {0xd101c3ff, 0xa9054ff4, 0xa9067bfd, 0x910183fd},
        {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd},
    },
    {
        // WeChat 4.2.2.13 (270861) arm64
        "270861",
        0x45652e0,
        0x4872cf0,
        0x2f3f200,
        0x4723cbc,
        0x452d0bc,
        0x07b51e0,
        0x437f8a4,
        0x43807a4,
        0x4272878,
        0x4380718,
        0x4296db8,
        0x27e0594,
        0x2eed610,
        0x90, 0xe4, 0xf0, 0x5c8,
        {0xd10703ff, 0xa9166ffc, 0xa91767fa, 0xa9185ff8},
        {0xf9411c0a, 0xf9412009, 0xa900250a, 0xb4000089},
        {0xd10343ff, 0xa9095ff8, 0xa90a57f6, 0xa90b4ff4},
        {0xa9bc5ff8, 0xa90157f6, 0xa9024ff4, 0xa9037bfd},
        {0xd10783ff, 0xa91967fa, 0xa91a5ff8, 0xa91b57f6},
        {0xa9be4ff4, 0xa9017bfd, 0x910043fd, 0xaa0803f4},
        {0xb0029848, 0xf9439100, 0xd65f03c0, 0xd100c3ff},
        {0xf9414c09, 0x3dc0a400, 0x3d800100, 0xb4000089},
        {0xd106c3ff, 0xa9166ffc, 0xa9175ff8, 0xa91857f6},
        {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd},
        {0xf9401809, 0x3cc28000, 0x3d800100, 0xb4000089},
        {0xd101c3ff, 0xa9054ff4, 0xa9067bfd, 0x910183fd},
        {0xd100c3ff, 0xa9014ff4, 0xa9027bfd, 0x910083fd},
    },
#endif
};

struct WCRSourceLocation {
    const char *functionName;
    const char *fileName;
    uint32_t line;
    uint32_t reserved;
    uintptr_t returnAddress;
};

struct WCRSendMessageResult {
    uint32_t code = 0;
    uint32_t subcode = 0;
    std::string errorMessage;
    std::shared_ptr<void> sentMessage;
};

static_assert(sizeof(WCRSourceLocation) == 0x20, "SourceLocation ABI mismatch");
static_assert(sizeof(WCRSendMessageResult) == 0x30, "SendMessageResult ABI mismatch");

using GetMsgResourcePathFn = std::string (*)(const void *messageData, const int32_t *kind, int32_t flag);
using GetCoreMessageFn = std::shared_ptr<void> (*)(const void *messageData);
using DownloadMediaFn = WCRSendMessageResult (*)(void *messageManager,
                                                 const std::shared_ptr<void> *coreMessage,
                                                 int32_t resourceKind,
                                                 int32_t priority);
using DecryptDatFileFn = bool (*)(const std::string *srcPath, const std::string *dstPath,
                                  int32_t srcMode, int32_t dstMode);
using ExportImageFallbackFn = bool (*)(const std::string *srcPath, const std::string *dstPath,
                                       int32_t quality, int32_t dstMode);
using MakeSendEmoticonMsgFn = std::shared_ptr<uint8_t> (*)(void *dummyAlloc);
using ServiceLocatorInstanceFn = void *(*)(void);
using GetCoroutineExecutorFn = std::shared_ptr<void> (*)(void *locator);
using ExecutorPostFn = std::shared_ptr<void> (*)(void *executor,
                                                 const WCRSourceLocation *location,
                                                 std::function<void()> *task,
                                                 int32_t flag);
using GetAppContextFn = std::shared_ptr<void> (*)(void);
using GetAccountServiceFn = std::shared_ptr<void> (*)(void *appContext);
using GetMessageManagerFn = std::shared_ptr<void> (*)(void *accountService);
using SendMessageFn = WCRSendMessageResult (*)(void *messageManager,
                                               const std::shared_ptr<uint8_t> *msg);

static const ImageToEmoticonSites *gSites = nullptr;
static std::atomic<uintptr_t> gSlide(0);
static std::atomic_bool gPrepared(false);
static std::atomic_bool gInFlight(false);
static FILE *gLog = nullptr;

static NSError *ConvertError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.ImageToEmoticon"
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"图片转表情失败"}];
}

static FILE *ImageToEmoticonLog(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *dir = [@"~/Library/Logs/WCRefine" stringByExpandingTildeInPath];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"image-to-emoticon.log"];
        gLog = fopen(path.fileSystemRepresentation, "a");
        if (gLog) {
            const char *build = [[[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleVersion"] UTF8String];
            fprintf(gLog, "=== image-to-emoticon session %ld build=%s ===\n",
                    (long)time(nullptr), build ? build : "?");
            fflush(gLog);
        }
    });
    return gLog;
}

static void LogLine(NSString *line) {
    if (FILE *log = ImageToEmoticonLog()) {
        flockfile(log);
        fprintf(log, "%s\n", line.UTF8String ?: "?");
        fflush(log);
        funlockfile(log);
    }
}

static void ShowNotice(NSString *title, NSString *message) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSApp activateIgnoringOtherApps:YES];
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = title ?: @"图片转表情";
        alert.informativeText = message ?: @"";
        [alert addButtonWithTitle:@"好"];
        [alert runModal];
    });
}

static bool SafeRead(const void *address, void *out, size_t length) {
    if (!address || !out || length == 0) return false;
    vm_size_t read = 0;
    kern_return_t result = vm_read_overwrite(mach_task_self(),
                                             reinterpret_cast<vm_address_t>(address),
                                             static_cast<vm_size_t>(length),
                                             reinterpret_cast<vm_address_t>(out),
                                             &read);
    return result == KERN_SUCCESS && read == length;
}

static uintptr_t CurrentWeChatSlide(void) {
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        const char *name = _dyld_get_image_name(index);
        if (name && strstr(name, "/Contents/Resources/wechat.dylib")) {
            return static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(index));
        }
    }
    return 0;
}

static const ImageToEmoticonSites *SitesForBuild(const char *build) {
    if (!build) return nullptr;
    for (const ImageToEmoticonSites &sites : kImageToEmoticonSites) {
        if (strcmp(sites.build, build) == 0) return &sites;
    }
    return nullptr;
}

#if defined(__x86_64__)
static bool VerifyPrologue(uintptr_t slide, uint64_t offset, const uint8_t expected[12],
                           const char *name, NSError **error) {
    uint8_t actual[12] = {};
    if (!SafeRead(reinterpret_cast<const void *>(slide + offset), actual, sizeof(actual))) {
        if (error) *error = ConvertError(2, [NSString stringWithFormat:@"无法读取%s", name]);
        return false;
    }
    if (memcmp(actual, expected, sizeof(actual)) != 0) {
        NSMutableString *hex = [NSMutableString string];
        for (uint8_t b : actual) [hex appendFormat:@"%02x", b];
        if (error) {
            *error = ConvertError(3, [NSString stringWithFormat:@"%s字节不匹配（当前 %@）", name, hex]);
        }
        return false;
    }
    return true;
}
#else
static bool VerifyPrologue(uintptr_t slide, uint64_t offset, const uint32_t expected[4],
                           const char *name, NSError **error) {
    uint8_t actual[16] = {};
    if (!SafeRead(reinterpret_cast<const void *>(slide + offset), actual, sizeof(actual))) {
        if (error) *error = ConvertError(2, [NSString stringWithFormat:@"无法读取%s", name]);
        return false;
    }
    uint8_t wanted[16] = {};
    for (int i = 0; i < 4; ++i) memcpy(wanted + i * 4, &expected[i], 4);
    if (memcmp(actual, wanted, sizeof(actual)) != 0) {
        NSMutableString *hex = [NSMutableString string];
        for (uint8_t b : actual) [hex appendFormat:@"%02x", b];
        if (error) {
            *error = ConvertError(3, [NSString stringWithFormat:@"%s字节不匹配（当前 %@）", name, hex]);
        }
        return false;
    }
    return true;
}
#endif

static BOOL LooksLikeStandardImageMagic(NSData *data) {
    if (data.length < 4) return NO;
    const auto *b = static_cast<const uint8_t *>(data.bytes);
    NSUInteger len = data.length;
    if (len >= 6 && b[0] == 'G' && b[1] == 'I' && b[2] == 'F' &&
        b[3] == '8' && (b[4] == '7' || b[4] == '9') && b[5] == 'a') {
        return YES;
    }
    if (len >= 8 && b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G' &&
        b[4] == 0x0D && b[5] == 0x0A && b[6] == 0x1A && b[7] == 0x0A) {
        return YES;
    }
    if (len >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return YES;
    if (len >= 12 && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F' &&
        b[8] == 'W' && b[9] == 'E' && b[10] == 'B' && b[11] == 'P') {
        return YES;
    }
    if (len >= 2 && b[0] == 'B' && b[1] == 'M') return YES;
    if (len >= 12 && memcmp(b + 4, "ftyp", 4) == 0) return YES;
    return NO;
}

static BOOL IsGIFData(NSData *data) {
    if (data.length < 6) return NO;
    const auto *b = static_cast<const uint8_t *>(data.bytes);
    return b[0] == 'G' && b[1] == 'I' && b[2] == 'F' &&
           b[3] == '8' && (b[4] == '7' || b[4] == '9') && b[5] == 'a';
}

static BOOL IsWxgfData(NSData *data) {
    if (data.length < 4) return NO;
    const auto *b = static_cast<const uint8_t *>(data.bytes);
    return b[0] == 'w' && b[1] == 'x' && b[2] == 'g' && b[3] == 'f';
}

static double FrameDelaySeconds(CGImageSourceRef source, size_t index) {
    double delay = 0.1;
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(source, index, nullptr);
    if (!props) return delay;

    auto readDelayFromDict = [](CFDictionaryRef dict, CFStringRef unclampedKey, CFStringRef clampedKey) -> double {
        if (!dict) return -1.0;
        CFNumberRef num = static_cast<CFNumberRef>(CFDictionaryGetValue(dict, unclampedKey));
        double val = 0.0;
        if (num && CFNumberGetValue(num, kCFNumberDoubleType, &val) && val > 0.001) {
            return val;
        }
        num = static_cast<CFNumberRef>(CFDictionaryGetValue(dict, clampedKey));
        if (num && CFNumberGetValue(num, kCFNumberDoubleType, &val) && val > 0.001) {
            return val;
        }
        return -1.0;
    };

    CFDictionaryRef gifDict = static_cast<CFDictionaryRef>(
        CFDictionaryGetValue(props, kCGImagePropertyGIFDictionary));
    double candidate = readDelayFromDict(gifDict,
                                         kCGImagePropertyGIFUnclampedDelayTime,
                                         kCGImagePropertyGIFDelayTime);
    if (candidate < 0.0) {
        CFDictionaryRef pngDict = static_cast<CFDictionaryRef>(
            CFDictionaryGetValue(props, kCGImagePropertyPNGDictionary));
        candidate = readDelayFromDict(pngDict,
                                      kCGImagePropertyAPNGUnclampedDelayTime,
                                      kCGImagePropertyAPNGDelayTime);
    }
    if (@available(macOS 11.0, *)) {
        if (candidate < 0.0) {
            CFDictionaryRef webpDict = static_cast<CFDictionaryRef>(
                CFDictionaryGetValue(props, kCGImagePropertyWebPDictionary));
            candidate = readDelayFromDict(webpDict,
                                          kCGImagePropertyWebPUnclampedDelayTime,
                                          kCGImagePropertyWebPDelayTime);
        }
    }
    CFRelease(props);
    if (candidate > 0.0) {
        delay = std::max(0.02, std::min(candidate, 10.0));
    }
    return delay;
}

static int ImageOrientationAtIndex(CGImageSourceRef source, size_t index) {
    int orientation = 1;
    CFDictionaryRef props = CGImageSourceCopyPropertiesAtIndex(source, index, nullptr);
    if (!props) return orientation;
    CFNumberRef num = static_cast<CFNumberRef>(CFDictionaryGetValue(props, kCGImagePropertyOrientation));
    if (num) {
        int value = 1;
        if (CFNumberGetValue(num, kCFNumberIntType, &value) && value >= 1 && value <= 8) {
            orientation = value;
        }
    }
    CFRelease(props);
    return orientation;
}

static CGImageRef CreateNormalizedScaledCGImage(CGImageRef src,
                                                int orientation,
                                                uint32_t maxSide,
                                                uint32_t *outWidth,
                                                uint32_t *outHeight) {
    if (!src) return nullptr;
    const size_t rawW = CGImageGetWidth(src);
    const size_t rawH = CGImageGetHeight(src);
    if (rawW == 0 || rawH == 0) return nullptr;

    const bool swapsAxes = (orientation >= 5 && orientation <= 8);
    const double orientedW = static_cast<double>(swapsAxes ? rawH : rawW);
    const double orientedH = static_cast<double>(swapsAxes ? rawW : rawH);
    const double longest = std::max(orientedW, orientedH);

    double scale = 1.0;
    if (maxSide > 0 && longest > static_cast<double>(maxSide)) {
        scale = static_cast<double>(maxSide) / longest;
    }

    const uint32_t dstW = std::max<uint32_t>(1, static_cast<uint32_t>(std::lround(orientedW * scale)));
    const uint32_t dstH = std::max<uint32_t>(1, static_cast<uint32_t>(std::lround(orientedH * scale)));

    CGColorSpaceRef cs = CGColorSpaceCreateDeviceRGB();
    if (!cs) return nullptr;
    const uint32_t bitmapInfo = static_cast<uint32_t>(kCGImageAlphaPremultipliedLast) |
                                static_cast<uint32_t>(kCGBitmapByteOrder32Big);
    CGContextRef ctx = CGBitmapContextCreate(nullptr,
                                             dstW,
                                             dstH,
                                             8,
                                             0,
                                             cs,
                                             bitmapInfo);
    CGColorSpaceRelease(cs);
    if (!ctx) return nullptr;

    CGContextClearRect(ctx, CGRectMake(0, 0, dstW, dstH));
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);

    // 按 EXIF 方向将源图变换到正向目标坐标系（CGContext 原点在左下角）。
    CGAffineTransform tx = CGAffineTransformIdentity;
    switch (orientation) {
        case 2: // Flip horizontal
            tx = CGAffineTransformTranslate(tx, dstW, 0);
            tx = CGAffineTransformScale(tx, -1, 1);
            break;
        case 3: // Rotate 180
            tx = CGAffineTransformTranslate(tx, dstW, dstH);
            tx = CGAffineTransformRotate(tx, M_PI);
            break;
        case 4: // Flip vertical
            tx = CGAffineTransformTranslate(tx, 0, dstH);
            tx = CGAffineTransformScale(tx, 1, -1);
            break;
        case 5: // Transpose
            tx = CGAffineTransformTranslate(tx, 0, dstH);
            tx = CGAffineTransformRotate(tx, -M_PI_2);
            tx = CGAffineTransformScale(tx, 1, -1);
            tx = CGAffineTransformTranslate(tx, 0, -static_cast<CGFloat>(dstW));
            break;
        case 6: // Rotate 90 CW
            tx = CGAffineTransformTranslate(tx, 0, dstH);
            tx = CGAffineTransformRotate(tx, -M_PI_2);
            break;
        case 7: // Transverse
            tx = CGAffineTransformTranslate(tx, dstW, 0);
            tx = CGAffineTransformRotate(tx, M_PI_2);
            tx = CGAffineTransformScale(tx, 1, -1);
            tx = CGAffineTransformTranslate(tx, 0, -static_cast<CGFloat>(dstW));
            break;
        case 8: // Rotate 90 CCW
            tx = CGAffineTransformTranslate(tx, dstW, 0);
            tx = CGAffineTransformRotate(tx, M_PI_2);
            break;
        default:
            break;
    }

    CGContextConcatCTM(ctx, tx);
    CGRect drawRect = swapsAxes ? CGRectMake(0, 0, dstH, dstW) : CGRectMake(0, 0, dstW, dstH);
    CGContextDrawImage(ctx, drawRect, src);

    CGImageRef result = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    if (result) {
        if (outWidth) *outWidth = dstW;
        if (outHeight) *outHeight = dstH;
    }
    return result;
}

static NSData * _Nullable EncodeSourceToGIF(CGImageSourceRef source,
                                            size_t frameCount,
                                            uint32_t maxSide,
                                            size_t maxFrames,
                                            uint32_t *outWidth,
                                            uint32_t *outHeight) {
    if (!source || frameCount == 0 || maxFrames == 0) return nil;

    // 帧数过多时按比例均匀抽帧并等比放大帧间隔，保证播放时长基本不变且体积可控。
    std::vector<size_t> indices;
    std::vector<double> delays;
    if (frameCount <= maxFrames) {
        indices.reserve(frameCount);
        delays.reserve(frameCount);
        for (size_t i = 0; i < frameCount; ++i) {
            indices.push_back(i);
            delays.push_back(frameCount > 1 ? FrameDelaySeconds(source, i) : 0.1);
        }
    } else {
        const double step = static_cast<double>(frameCount) / static_cast<double>(maxFrames);
        indices.reserve(maxFrames);
        delays.reserve(maxFrames);
        for (size_t k = 0; k < maxFrames; ++k) {
            size_t startIdx = static_cast<size_t>(std::floor(k * step));
            size_t endIdx = std::min(frameCount, static_cast<size_t>(std::floor((k + 1) * step)));
            if (endIdx <= startIdx) endIdx = std::min(frameCount, startIdx + 1);
            double accDelay = 0.0;
            for (size_t j = startIdx; j < endIdx; ++j) {
                accDelay += FrameDelaySeconds(source, j);
            }
            indices.push_back(startIdx);
            delays.push_back(std::max(0.02, std::min(accDelay, 10.0)));
        }
    }

    NSMutableData *outData = [NSMutableData data];
    CFStringRef gifUTI = nullptr;
    if (@available(macOS 11.0, *)) {
        gifUTI = (__bridge CFStringRef)UTTypeGIF.identifier;
    } else {
        gifUTI = CFSTR("com.compuserve.gif");
    }

    CGImageDestinationRef dest = CGImageDestinationCreateWithData(
        (__bridge CFMutableDataRef)outData, gifUTI, indices.size(), nullptr);
    if (!dest) return nil;

    if (indices.size() > 1) {
        NSDictionary *fileProps = @{
            (__bridge NSString *)kCGImagePropertyGIFDictionary: @{
                (__bridge NSString *)kCGImagePropertyGIFLoopCount: @0,
            },
        };
        CGImageDestinationSetProperties(dest, (__bridge CFDictionaryRef)fileProps);
    }

    uint32_t finalW = 0;
    uint32_t finalH = 0;
    size_t addedFrames = 0;

    for (size_t i = 0; i < indices.size(); ++i) {
        @autoreleasepool {
            size_t srcIndex = indices[i];
            CGImageRef frame = CGImageSourceCreateImageAtIndex(source, srcIndex, nullptr);
            if (!frame) continue;
            int orientation = ImageOrientationAtIndex(source, srcIndex);
            uint32_t frameW = 0;
            uint32_t frameH = 0;
            CGImageRef scaled = CreateNormalizedScaledCGImage(frame, orientation, maxSide, &frameW, &frameH);
            CGImageRelease(frame);
            if (!scaled) continue;

            if (addedFrames == 0) {
                finalW = frameW;
                finalH = frameH;
            }
            if (indices.size() > 1) {
                NSDictionary *frameProps = @{
                    (__bridge NSString *)kCGImagePropertyGIFDictionary: @{
                        (__bridge NSString *)kCGImagePropertyGIFDelayTime: @(delays[i]),
                        (__bridge NSString *)kCGImagePropertyGIFUnclampedDelayTime: @(delays[i]),
                    },
                };
                CGImageDestinationAddImage(dest, scaled, (__bridge CFDictionaryRef)frameProps);
            } else {
                CGImageDestinationAddImage(dest, scaled, nullptr);
            }
            CGImageRelease(scaled);
            addedFrames++;
        }
    }

    bool finalized = (addedFrames > 0) && CGImageDestinationFinalize(dest);
    CFRelease(dest);
    if (!finalized || outData.length == 0 || !IsGIFData(outData)) {
        return nil;
    }
    if (outWidth) *outWidth = finalW;
    if (outHeight) *outHeight = finalH;
    return outData;
}

static NSString *CacheDirectoryPath(void) {
    NSString *dir = [@"~/Library/Caches/WCRefine/image-to-emoticon" stringByExpandingTildeInPath];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return dir;
}

static void PruneStaleCacheFiles(NSString *dir) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSArray<NSString *> *entries = [fm contentsOfDirectoryAtPath:dir error:nil];
    if (entries.count == 0) return;
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-24 * 60 * 60];
    for (NSString *name in entries) {
        NSString *fullPath = [dir stringByAppendingPathComponent:name];
        NSDictionary *attrs = [fm attributesOfItemAtPath:fullPath error:nil];
        NSDate *mod = attrs[NSFileModificationDate];
        if (mod && [mod compare:cutoff] == NSOrderedAscending) {
            [fm removeItemAtPath:fullPath error:nil];
        }
    }
}

struct ResolvedImagePaths {
    NSString *hdPath;     // kind = 3 (_h.dat 原图)
    NSString *midPath;    // kind = 2 (.dat 大图)
    NSString *thumbPath;  // kind = 1 (_t.dat 缩略图)
};

static bool IsUsableLocalImageFile(NSString * _Nullable path, unsigned long long *sizeOut = nullptr) {
    if (path.length == 0) return false;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:path isDirectory:&isDir] || isDir) return false;
    NSDictionary *attrs = [fm attributesOfItemAtPath:path error:nil];
    unsigned long long fileSize = [attrs fileSize];
    if (fileSize == 0 || fileSize > kMaxSourceImageBytes) return false;
    if (sizeOut) *sizeOut = fileSize;
    return true;
}

static NSString * _Nullable QueryResourcePathForKind(const void *messageData, int32_t kind) {
    if (!messageData || !gSites || !gPrepared.load(std::memory_order_acquire)) return nil;
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    if (!slide) return nil;

    auto getMsgResourcePath = reinterpret_cast<GetMsgResourcePathFn>(
        slide + gSites->getMsgResourcePath);
    try {
        std::string path = getMsgResourcePath(messageData, &kind, 1);
        if (path.empty() || path[0] != '/') return nil;
        return [[NSString alloc] initWithBytes:path.data()
                                        length:path.size()
                                      encoding:NSUTF8StringEncoding];
    } catch (...) {
        LogLine([NSString stringWithFormat:@"resolve: getMsgResourcePath threw for kind=%d", kind]);
        return nil;
    }
}

static ResolvedImagePaths ResolveImagePathsOnMainThread(const void *messageData) {
    ResolvedImagePaths paths{};
    paths.hdPath = QueryResourcePathForKind(messageData, 3);
    paths.midPath = QueryResourcePathForKind(messageData, 2);
    paths.thumbPath = QueryResourcePathForKind(messageData, 1);
    return paths;
}

static NSString * _Nullable PickBestLocalImagePath(const ResolvedImagePaths &paths, int32_t *kindOut = nullptr) {
    unsigned long long size = 0;
    if (IsUsableLocalImageFile(paths.hdPath, &size)) {
        if (kindOut) *kindOut = 3;
        LogLine([NSString stringWithFormat:@"resolve: hit kind=3 size=%llu", size]);
        return paths.hdPath;
    }
    if (IsUsableLocalImageFile(paths.midPath, &size)) {
        if (kindOut) *kindOut = 2;
        LogLine([NSString stringWithFormat:@"resolve: hit kind=2 size=%llu", size]);
        return paths.midPath;
    }
    if (IsUsableLocalImageFile(paths.thumbPath, &size)) {
        if (kindOut) *kindOut = 1;
        LogLine([NSString stringWithFormat:@"resolve: hit kind=1 size=%llu", size]);
        return paths.thumbPath;
    }
    return nil;
}

static NSData * _Nullable LoadDecryptedImageBytes(NSString *sourcePath, NSString *cacheDir, NSError **error) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSData *direct = [NSData dataWithContentsOfFile:sourcePath options:NSDataReadingMappedIfSafe error:nil];
    if (direct.length > 0 && direct.length <= kMaxSourceImageBytes && LooksLikeStandardImageMagic(direct)) {
        CGImageSourceRef testSrc = CGImageSourceCreateWithData((__bridge CFDataRef)direct, nullptr);
        BOOL readable = (testSrc != nullptr && CGImageSourceGetCount(testSrc) > 0);
        if (testSrc) CFRelease(testSrc);
        if (readable) {
            LogLine([NSString stringWithFormat:@"decode: source already plain image bytes=%lu",
                     (unsigned long)direct.length]);
            return direct;
        }
    }

    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    if (!slide || !gSites) {
        if (error) *error = ConvertError(10, @"图片转表情服务未就绪。");
        return nil;
    }

    NSString *token = [NSString stringWithFormat:@"%ld_%u", (long)time(nullptr), arc4random_uniform(1000000)];
    NSString *rawTmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"dec_%@.bin", token]];
    NSString *fallbackTmp = [cacheDir stringByAppendingPathComponent:[NSString stringWithFormat:@"exp_%@.jpg", token]];

    std::string srcStd(sourcePath.fileSystemRepresentation);
    std::string rawStd(rawTmp.fileSystemRepresentation);

    // 微信路径校验模式：srcMode=7（任意只读源路径），dstMode=6（外部导出路径，允许写插件缓存目录；
    // dstMode=1 仅允许微信内部数据目录，会导致解密/导出被微信路径校验直接拒绝）。
    constexpr int32_t kSrcPathMode = 7;
    constexpr int32_t kExternalDstPathMode = 6;

    NSData *decodedData = nil;
    auto decryptDatFile = reinterpret_cast<DecryptDatFileFn>(slide + gSites->decryptDatFile);
    bool decryptedOK = false;
    try {
        decryptedOK = decryptDatFile(&srcStd, &rawStd, kSrcPathMode, kExternalDstPathMode);
    } catch (...) {
        LogLine(@"decode: decryptDatFile threw");
    }

    if (decryptedOK && [fm fileExistsAtPath:rawTmp]) {
        NSData *rawBytes = [NSData dataWithContentsOfFile:rawTmp options:0 error:nil];
        if (rawBytes.length > 0 && rawBytes.length <= kMaxSourceImageBytes && !IsWxgfData(rawBytes)) {
            CGImageSourceRef testSrc = CGImageSourceCreateWithData((__bridge CFDataRef)rawBytes, nullptr);
            BOOL readable = (testSrc != nullptr && CGImageSourceGetCount(testSrc) > 0);
            if (testSrc) CFRelease(testSrc);
            if (readable) {
                decodedData = rawBytes;
                LogLine([NSString stringWithFormat:@"decode: decryptDatFile ok bytes=%lu",
                         (unsigned long)rawBytes.length]);
            }
        } else {
            LogLine([NSString stringWithFormat:@"decode: decryptDatFile needs fallback bytes=%lu wxgf=%d",
                     (unsigned long)rawBytes.length, IsWxgfData(rawBytes) ? 1 : 0]);
        }
    } else {
        LogLine([NSString stringWithFormat:@"decode: decryptDatFile failed ok=%d", decryptedOK ? 1 : 0]);
    }
    [fm removeItemAtPath:rawTmp error:nil];

    // 若原文件为微信私有 wxgf 等 ImageIO 不可直接解码的格式，退回微信内置导出转码接口。
    if (!decodedData) {
        std::string fallbackStd(fallbackTmp.fileSystemRepresentation);
        auto exportFallback = reinterpret_cast<ExportImageFallbackFn>(slide + gSites->exportImageFallback);
        bool exportedOK = false;
        try {
            exportedOK = exportFallback(&srcStd, &fallbackStd, 95, kExternalDstPathMode);
        } catch (...) {
            LogLine(@"decode: exportImageFallback threw");
        }
        if (exportedOK && [fm fileExistsAtPath:fallbackTmp]) {
            NSData *expBytes = [NSData dataWithContentsOfFile:fallbackTmp options:0 error:nil];
            if (expBytes.length > 0 && expBytes.length <= kMaxSourceImageBytes) {
                decodedData = expBytes;
                LogLine([NSString stringWithFormat:@"decode: exportImageFallback ok bytes=%lu",
                         (unsigned long)expBytes.length]);
            }
        } else {
            LogLine([NSString stringWithFormat:@"decode: exportImageFallback failed ok=%d", exportedOK ? 1 : 0]);
        }
        [fm removeItemAtPath:fallbackTmp error:nil];
    }

    if (!decodedData) {
        if (error) *error = ConvertError(11, @"无法解密该图片文件，请稍后重试。");
    }
    return decodedData;
}

static bool PostSendEmoticonTask(const std::string &session,
                                 const std::string &gifPath,
                                 uint32_t width,
                                 uint32_t height,
                                 NSError **error) {
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    const ImageToEmoticonSites *sites = gSites;
    if (!slide || !sites || !gPrepared.load(std::memory_order_acquire)) {
        if (error) *error = ConvertError(20, @"图片转表情发送接口未初始化。");
        return false;
    }

    try {
        auto makeMsg = reinterpret_cast<MakeSendEmoticonMsgFn>(slide + sites->makeSendEmoticonMsg);
        uint8_t dummyAlloc[16] = {};
        std::shared_ptr<uint8_t> msg = makeMsg(dummyAlloc);
        if (!msg) {
            if (error) *error = ConvertError(21, @"无法创建微信表情消息对象。");
            return false;
        }

        uint8_t *raw = msg.get();
        *reinterpret_cast<uint32_t *>(raw + sites->msgTypeOffset) = kMessageTypeEmoticon;
        *reinterpret_cast<uint32_t *>(raw + sites->sizeOffset) = width;
        *reinterpret_cast<uint32_t *>(raw + sites->sizeOffset + 4) = height;
        reinterpret_cast<std::string *>(raw + sites->filePathOffset)->assign(gifPath);
        reinterpret_cast<std::string *>(raw + sites->sessionOffset)->assign(session);

        auto locatorFn = reinterpret_cast<ServiceLocatorInstanceFn>(slide + sites->serviceLocatorInstance);
        void *locator = locatorFn();
        if (!locator) {
            if (error) *error = ConvertError(22, @"微信服务定位器不可用。");
            return false;
        }

        auto getExecFn = reinterpret_cast<GetCoroutineExecutorFn>(slide + sites->getCoroutineExecutor);
        std::shared_ptr<void> executor = getExecFn(locator);
        if (!executor) {
            if (error) *error = ConvertError(23, @"微信协程执行器尚未就绪。");
            return false;
        }

        WCRSourceLocation loc = {
            "WCRImageToEmoticonSend",
            "WCRImageToEmoticon.mm",
            1,
            0,
            0,
        };
        std::function<void()> task = [msg, sites, slide]() {
            try {
                auto getAppCtx = reinterpret_cast<GetAppContextFn>(slide + sites->getAppContext);
                std::shared_ptr<void> appCtx = getAppCtx();
                if (!appCtx) {
                    LogLine(@"send: appContext unavailable");
                    gInFlight.store(false);
                    ShowNotice(@"图片转表情失败", @"当前登录状态不可用，请重试。");
                    return;
                }
                auto getAcctSvc = reinterpret_cast<GetAccountServiceFn>(slide + sites->getAccountService);
                std::shared_ptr<void> acctSvc = getAcctSvc(appCtx.get());
                if (!acctSvc) {
                    LogLine(@"send: accountService unavailable");
                    gInFlight.store(false);
                    ShowNotice(@"图片转表情失败", @"未能获取账号服务，请重试。");
                    return;
                }
                auto getMsgMgr = reinterpret_cast<GetMessageManagerFn>(slide + sites->getMessageManager);
                std::shared_ptr<void> msgMgr = getMsgMgr(acctSvc.get());
                if (!msgMgr) {
                    LogLine(@"send: messageManager unavailable");
                    gInFlight.store(false);
                    ShowNotice(@"图片转表情失败", @"微信消息管理器尚未就绪，请重试。");
                    return;
                }

                auto sendFn = reinterpret_cast<SendMessageFn>(slide + sites->sendMessage);
                WCRSendMessageResult res = sendFn(msgMgr.get(), &msg);
                const bool ok = (res.code == 0 && res.subcode == 0);
                LogLine([NSString stringWithFormat:@"send: done ok=%d code=%u subcode=%u",
                         ok ? 1 : 0, res.code, res.subcode]);
                gInFlight.store(false);
                if (!ok) {
                    NSString *errText = res.errorMessage.empty()
                        ? [NSString stringWithFormat:@"发送失败（错误码 %u/%u）。", res.code, res.subcode]
                        : [NSString stringWithUTF8String:res.errorMessage.c_str()];
                    ShowNotice(@"图片转表情失败", errText ?: @"微信返回发送失败。");
                }
            } catch (...) {
                LogLine(@"send: coroutine threw");
                gInFlight.store(false);
                ShowNotice(@"图片转表情失败", @"发送表情时发生异常。");
            }
        };

        auto postFn = reinterpret_cast<ExecutorPostFn>(slide + sites->executorPost);
        std::shared_ptr<void> handle = postFn(executor.get(), &loc, &task, 1);
        (void)handle;
        LogLine([NSString stringWithFormat:@"send: posted task w=%u h=%u",
                 width, height]);
        return true;
    } catch (...) {
        LogLine(@"send: post threw");
        if (error) *error = ConvertError(24, @"提交微信表情发送任务时发生异常。");
        return false;
    }
}

}  // namespace

BOOL WCRImageToEmoticonSupportsProfile(const WCRPatchProfile * _Nullable profile) {
    if (!profile || !profile->buildVersion || profile->repeatMenuBuilderAddress == 0) return NO;
    return SitesForBuild(profile->buildVersion) != nullptr;
}

BOOL WCRImageToEmoticonPrepare(const WCRPatchProfile * _Nullable profile, NSError **error) {
    if (gPrepared.load(std::memory_order_acquire)) return YES;
    if (!WCRImageToEmoticonSupportsProfile(profile)) {
        if (error) *error = ConvertError(1, @"当前微信版本暂未登记图片转表情入口。");
        return NO;
    }
    const ImageToEmoticonSites *sites = SitesForBuild(profile->buildVersion);
    if (!sites) {
        if (error) *error = ConvertError(1, @"当前微信版本暂未登记图片转表情入口。");
        return NO;
    }
    uintptr_t slide = CurrentWeChatSlide();
    if (!slide) {
        if (error) *error = ConvertError(2, @"wechat.dylib 尚未加载");
        return NO;
    }

    if (!VerifyPrologue(slide, sites->getMsgResourcePath, sites->getMsgResourcePathPrologue,
                        "图片路径解析", error) ||
        !VerifyPrologue(slide, sites->getCoreMessage, sites->getCoreMessagePrologue,
                        "消息对象读取", error) ||
        !VerifyPrologue(slide, sites->downloadMedia, sites->downloadMediaPrologue,
                        "原图自动下载", error) ||
        !VerifyPrologue(slide, sites->decryptDatFile, sites->decryptDatFilePrologue,
                        "图片解密", error) ||
        !VerifyPrologue(slide, sites->exportImageFallback, sites->exportImageFallbackPrologue,
                        "图片转码导出", error) ||
        !VerifyPrologue(slide, sites->makeSendEmoticonMsg, sites->makeSendEmoticonMsgPrologue,
                        "表情消息构造", error) ||
        !VerifyPrologue(slide, sites->serviceLocatorInstance, sites->serviceLocatorPrologue,
                        "服务定位器", error) ||
        !VerifyPrologue(slide, sites->getCoroutineExecutor, sites->getCoroutineExecutorPrologue,
                        "协程执行器", error) ||
        !VerifyPrologue(slide, sites->executorPost, sites->executorPostPrologue,
                        "协程投递", error) ||
        !VerifyPrologue(slide, sites->getAppContext, sites->getAppContextPrologue,
                        "应用上下文", error) ||
        !VerifyPrologue(slide, sites->getAccountService, sites->getAccountServicePrologue,
                        "账号服务", error) ||
        !VerifyPrologue(slide, sites->getMessageManager, sites->getMessageManagerPrologue,
                        "消息管理器", error) ||
        !VerifyPrologue(slide, sites->sendMessage, sites->sendMessagePrologue,
                        "原生消息发送", error)) {
        return NO;
    }

    gSites = sites;
    gSlide.store(slide, std::memory_order_release);
    gPrepared.store(true, std::memory_order_release);
    LogLine([NSString stringWithFormat:@"prepare: ok build=%s slide=0x%llx",
             sites->build, (unsigned long long)slide]);
    return YES;
}

NSData * _Nullable WCRImageToEmoticonConvertImageDataToGIF(NSData * _Nullable imageData,
                                                           uint32_t * _Nullable widthOut,
                                                           uint32_t * _Nullable heightOut,
                                                           NSError **error) {
    if (imageData.length == 0) {
        if (error) *error = ConvertError(30, @"图片数据为空。");
        return nil;
    }

    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)imageData, nullptr);
    if (!source) {
        if (error) *error = ConvertError(31, @"无法解析该图片格式。");
        return nil;
    }

    const size_t frameCount = CGImageSourceGetCount(source);
    if (frameCount == 0) {
        CFRelease(source);
        if (error) *error = ConvertError(32, @"图片不包含有效图像帧。");
        return nil;
    }

    // 读取首帧正向宽高，判断原 GIF 是否已经满足微信原生发送限制。
    uint32_t firstW = 0;
    uint32_t firstH = 0;
    CFDictionaryRef firstProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nullptr);
    if (firstProps) {
        CFNumberRef wNum = static_cast<CFNumberRef>(CFDictionaryGetValue(firstProps, kCGImagePropertyPixelWidth));
        CFNumberRef hNum = static_cast<CFNumberRef>(CFDictionaryGetValue(firstProps, kCGImagePropertyPixelHeight));
        int wVal = 0, hVal = 0;
        if (wNum) CFNumberGetValue(wNum, kCFNumberIntType, &wVal);
        if (hNum) CFNumberGetValue(hNum, kCFNumberIntType, &hVal);
        int orient = ImageOrientationAtIndex(source, 0);
        if (orient >= 5 && orient <= 8) {
            std::swap(wVal, hVal);
        }
        if (wVal > 0 && hVal > 0) {
            firstW = static_cast<uint32_t>(wVal);
            firstH = static_cast<uint32_t>(hVal);
        }
        CFRelease(firstProps);
    }

    if (IsGIFData(imageData) &&
        firstW > 0 && firstH > 0 &&
        firstW <= kMaxNativeEmoticonDim && firstH <= kMaxNativeEmoticonDim &&
        imageData.length <= kMaxEmoticonGIFBytes) {
        CFRelease(source);
        if (widthOut) *widthOut = firstW;
        if (heightOut) *heightOut = firstH;
        return [imageData copy];
    }

    struct EncodeStep {
        uint32_t maxDim;
        size_t maxFrames;
    };
    static const EncodeStep kEncodeSteps[] = {
        {kTargetMaxDim, kMaxAnimatedFrames},
        {360, 72},
        {280, 56},
        {220, 44},
        {160, 32},
        {120, 24},
    };
    NSData *bestData = nil;
    uint32_t bestW = 0;
    uint32_t bestH = 0;

    for (const EncodeStep &step : kEncodeSteps) {
        uint32_t w = 0, h = 0;
        NSData *encoded = EncodeSourceToGIF(source, frameCount, step.maxDim, step.maxFrames, &w, &h);
        if (!encoded) continue;
        if (encoded.length <= kMaxEmoticonGIFBytes &&
            w > 0 && h > 0 && w <= kMaxNativeEmoticonDim && h <= kMaxNativeEmoticonDim) {
            bestData = encoded;
            bestW = w;
            bestH = h;
            break;
        }
    }

    CFRelease(source);

    if (!bestData) {
        if (error) *error = ConvertError(33, @"图片转换为 GIF 后超过微信表情大小限制（1MB）。");
        return nil;
    }
    if (widthOut) *widthOut = bestW;
    if (heightOut) *heightOut = bestH;
    return bestData;
}

static void DispatchConvertAndSend(NSString *sourcePathCopy, NSString *sessionCopy) {
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        bool handedOff = false;
        @try {
            NSString *cacheDir = CacheDirectoryPath();
            PruneStaleCacheFiles(cacheDir);

            NSError *decodeError = nil;
            NSData *rawImage = LoadDecryptedImageBytes(sourcePathCopy, cacheDir, &decodeError);
            if (!rawImage) {
                ShowNotice(@"图片转表情失败", decodeError.localizedDescription ?: @"无法读取该图片内容。");
                return;
            }

            uint32_t outW = 0;
            uint32_t outH = 0;
            NSError *convertError = nil;
            NSData *gifData = WCRImageToEmoticonConvertImageDataToGIF(rawImage, &outW, &outH, &convertError);
            if (!gifData || outW == 0 || outH == 0) {
                ShowNotice(@"图片转表情失败", convertError.localizedDescription ?: @"无法将图片转换为表情格式。");
                return;
            }

            NSString *fileName = [NSString stringWithFormat:@"wcr_emoji_%ld_%u.gif",
                                  (long)time(nullptr), arc4random_uniform(1000000)];
            NSString *gifPath = [cacheDir stringByAppendingPathComponent:fileName];
            NSError *writeError = nil;
            if (![gifData writeToFile:gifPath options:NSDataWritingAtomic error:&writeError]) {
                LogLine([NSString stringWithFormat:@"handle: write gif failed err=%@",
                         writeError.localizedDescription ?: @""]);
                ShowNotice(@"图片转表情失败", writeError.localizedDescription ?: @"写入临时表情文件失败。");
                return;
            }

            LogLine([NSString stringWithFormat:@"handle: converted w=%u h=%u bytes=%lu",
                     outW, outH, (unsigned long)gifData.length]);

            NSError *sendError = nil;
            std::string sessionStd(sessionCopy.UTF8String ?: "");
            std::string gifPathStd(gifPath.fileSystemRepresentation);
            if (!PostSendEmoticonTask(sessionStd, gifPathStd, outW, outH, &sendError)) {
                ShowNotice(@"图片转表情失败", sendError.localizedDescription ?: @"未能发送表情到当前会话。");
                return;
            }
            handedOff = true;
        } @catch (NSException *exception) {
            LogLine([NSString stringWithFormat:@"handle: exception %@", exception.reason ?: @"unknown"]);
            ShowNotice(@"图片转表情失败", exception.reason ?: @"发生未知异常。");
        } @finally {
            if (!handedOff) {
                gInFlight.store(false);
            }
        }
    });
}

static bool PostAutoDownloadThenConvertTask(const std::shared_ptr<void> &coreMsg,
                                            const ResolvedImagePaths &paths,
                                            NSString *sessionCopy) {
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    const ImageToEmoticonSites *sites = gSites;
    if (!slide || !sites || !coreMsg) return false;

    NSString *hdPath = [paths.hdPath copy];
    NSString *midPath = [paths.midPath copy];
    NSString *thumbPath = [paths.thumbPath copy];

    try {
        auto locatorFn = reinterpret_cast<ServiceLocatorInstanceFn>(slide + sites->serviceLocatorInstance);
        void *locator = locatorFn();
        if (!locator) return false;

        auto getExecFn = reinterpret_cast<GetCoroutineExecutorFn>(slide + sites->getCoroutineExecutor);
        std::shared_ptr<void> executor = getExecFn(locator);
        if (!executor) return false;

        WCRSourceLocation loc = {
            "WCRImageToEmoticonDownload",
            "WCRImageToEmoticon.mm",
            1,
            0,
            0,
        };
        std::function<void()> task = [coreMsg, sites, slide, hdPath, midPath, thumbPath, sessionCopy]() {
            bool handedOff = false;
            try {
                auto getAppCtx = reinterpret_cast<GetAppContextFn>(slide + sites->getAppContext);
                std::shared_ptr<void> appCtx = getAppCtx();
                std::shared_ptr<void> acctSvc = appCtx
                    ? reinterpret_cast<GetAccountServiceFn>(slide + sites->getAccountService)(appCtx.get())
                    : nullptr;
                std::shared_ptr<void> msgMgr = acctSvc
                    ? reinterpret_cast<GetMessageManagerFn>(slide + sites->getMessageManager)(acctSvc.get())
                    : nullptr;

                if (msgMgr) {
                    auto downloadFn = reinterpret_cast<DownloadMediaFn>(slide + sites->downloadMedia);
                    // 默认优先自动下载原图 (kind=3, priority=0 < 300 同步协程等待完成)。
                    if (hdPath.length > 0 && !IsUsableLocalImageFile(hdPath)) {
                        WCRSendMessageResult dlHd = downloadFn(msgMgr.get(), &coreMsg, 3, 0);
                        LogLine([NSString stringWithFormat:@"download: kind=3 code=%u subcode=%u",
                                 dlHd.code, dlHd.subcode]);
                    }
                    // 若消息无原图或原图下载失败，且本地尚无大图 (kind=2)，再自动下载大图。
                    if (!IsUsableLocalImageFile(hdPath) &&
                        midPath.length > 0 && !IsUsableLocalImageFile(midPath)) {
                        WCRSendMessageResult dlMid = downloadFn(msgMgr.get(), &coreMsg, 2, 0);
                        LogLine([NSString stringWithFormat:@"download: kind=2 code=%u subcode=%u",
                                 dlMid.code, dlMid.subcode]);
                    }
                } else {
                    LogLine(@"download: messageManager unavailable; falling back to local files");
                }

                ResolvedImagePaths resolved{hdPath, midPath, thumbPath};
                NSString *chosen = PickBestLocalImagePath(resolved);
                if (chosen.length > 0) {
                    DispatchConvertAndSend(chosen, sessionCopy);
                    handedOff = true;
                } else {
                    ShowNotice(@"无法转为表情", @"自动下载原图失败，请确认网络正常或图片未过期。");
                }
            } catch (...) {
                LogLine(@"download: coroutine threw");
                ResolvedImagePaths resolved{hdPath, midPath, thumbPath};
                NSString *chosen = PickBestLocalImagePath(resolved);
                if (chosen.length > 0) {
                    DispatchConvertAndSend(chosen, sessionCopy);
                    handedOff = true;
                } else {
                    ShowNotice(@"无法转为表情", @"自动下载原图时发生异常。");
                }
            }
            if (!handedOff) {
                gInFlight.store(false);
            }
        };

        auto postFn = reinterpret_cast<ExecutorPostFn>(slide + sites->executorPost);
        std::shared_ptr<void> handle = postFn(executor.get(), &loc, &task, 1);
        (void)handle;
        LogLine(@"download: posted auto-download task");
        return true;
    } catch (...) {
        LogLine(@"download: post threw");
        return false;
    }
}

void WCRImageToEmoticonHandleChatMessage(const void * _Nullable messageData,
                                         NSString * _Nullable session) {
    if (!messageData || session.length == 0) {
        LogLine(@"handle: invalid messageData or empty session");
        return;
    }
    if (!gPrepared.load(std::memory_order_acquire)) {
        ShowNotice(@"无法使用图片转表情", @"当前微信版本尚未完成图片转表情初始化。");
        return;
    }
    if (gInFlight.exchange(true)) {
        LogLine(@"handle: ignored concurrent image-to-emoticon request");
        return;
    }

    NSString *sessionCopy = [session copy];
    ResolvedImagePaths paths = ResolveImagePathsOnMainThread(messageData);

    // 若原图 (kind=3) 已在本地，无需下载，直接转换发送。
    unsigned long long hdSize = 0;
    if (IsUsableLocalImageFile(paths.hdPath, &hdSize)) {
        LogLine([NSString stringWithFormat:@"resolve: hd already local size=%llu", hdSize]);
        DispatchConvertAndSend([paths.hdPath copy], sessionCopy);
        return;
    }

    // 否则在主线程抓取 CoreMessage 引用，交由微信协程默认自动下载原图（失败则自动下载大图并回退本地）。
    std::shared_ptr<void> coreMsg;
    const uintptr_t slide = gSlide.load(std::memory_order_acquire);
    if (slide && gSites) {
        try {
            auto getCoreMsg = reinterpret_cast<GetCoreMessageFn>(slide + gSites->getCoreMessage);
            coreMsg = getCoreMsg(messageData);
        } catch (...) {
            LogLine(@"handle: getCoreMessage threw");
        }
    }

    if (coreMsg && PostAutoDownloadThenConvertTask(coreMsg, paths, sessionCopy)) {
        return;
    }

    // 若协程提交不可用，回退使用本地已有的大图或缩略图。
    NSString *localFallback = PickBestLocalImagePath(paths);
    if (localFallback.length > 0) {
        DispatchConvertAndSend([localFallback copy], sessionCopy);
        return;
    }

    gInFlight.store(false);
    ShowNotice(@"无法转为表情", @"无法获取该图片，请确认网络正常后再试。");
}
