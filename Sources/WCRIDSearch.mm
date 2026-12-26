#import "WCRIDSearch.h"

#import "WCRCodePatch.h"
#import "WCRLibcppString.h"
#import "WCRX86Hook.h"

#import <Foundation/Foundation.h>
#import <libkern/OSCacheControl.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <os/log.h>
#import <sys/mman.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <memory>
#include <mutex>
#include <shared_mutex>
#include <string>
#include <unordered_map>
#include <unordered_set>
#include <vector>
#if __has_feature(ptrauth_calls)
#include <ptrauth.h>
#endif

namespace {

#if defined(__arm64__)
constexpr size_t kEntryBytes = 16;
constexpr size_t kTrampolineBytes = 32;
#endif
constexpr size_t kMinQueryLength = 4;
constexpr size_t kMaxQueryLength = 128;
constexpr size_t kMaxExtraResults = 20;
constexpr size_t kMaxCandidatesPerSql = 120;
constexpr size_t kMaxSqlBatches = 10;
constexpr size_t kMaxTierCandidates = 4096;
constexpr size_t kMaxTotalCandidates = kMaxCandidatesPerSql * kMaxSqlBatches;
constexpr size_t kMaxMapElements = 500000;

constexpr int kSqliteOk = 0;
constexpr int kSqliteRow = 100;

// 270690 arm64 / 270416 x86_64 contact_fts / FTSContactItem ABI 布局：
//   - std::list node 大小 0xb8 (prev +0x00, next +0x08, item +0x10)
//   - item 大小 0xa8：
//       +0x10 search_key (std::string, \x08 分隔各字段: 0=备注, 1=描述, 2=昵称/群名, 4=微信号, 6=企业名, ...)
//       +0x28 local_type (int32_t)
//       +0x30 username (std::string)
//       +0x68 fieldIndex (int32_t)
//       +0x6c subIndex (int32_t)
//       +0x70 matchExtra (int32_t)
//       +0x78 matchedSubstring (std::string)
//       +0xa4 rowid (uint32_t)
//   - engine +0x08 -> WCDB::Database* (contact_fts.db)
//   - engine +0x90 -> mapper; mapper +0x28 -> memMap:
//       memMap +0x28: unordered_map::__bucket_list_.__ptr_
//       memMap +0x30: unordered_map::__bucket_count
//       memMap +0x38: unordered_map::__p1_.__next_ (首节点)
//       memMap +0x40: unordered_map::__p2_ (元素数)
//       memMap +0x50: std::shared_mutex
//       节点: +0x00 next, +0x08 hash, +0x10 uint32_t rowid, +0x18 std::string username
//   - WCDB::InnerHandle +0x40 -> sqlite3* (arm64 0x4bfd93c / x86_64 0x3a5ec0)
#if defined(__x86_64__)
constexpr size_t kWcdbHandleBytes = 0xE0;
#else
constexpr size_t kWcdbHandleBytes = 0xA8;
#endif
constexpr size_t kListNodeSize = 0xB8;
constexpr size_t kListItemOffset = 0x10;
constexpr size_t kListSizeOffset = 0x10;
constexpr size_t kItemUsernameOffset = 0x30;
constexpr size_t kItemFieldIndexOffset = 0x68;
constexpr size_t kItemSubIndexOffset = 0x6C;
constexpr size_t kItemMatchExtraOffset = 0x70;
constexpr size_t kItemMatchedSubstrOffset = 0x78;
constexpr size_t kItemRowIdOffset = 0xA4;

constexpr size_t kEngineDbOffset = 0x08;
constexpr size_t kEngineMapperOffset = 0x90;
constexpr size_t kMapperMemMapOffset = 0x28;
constexpr size_t kMemMapBucketCountOffset = 0x30;
constexpr size_t kMemMapFirstNodeOffset = 0x38;
constexpr size_t kMemMapElementCountOffset = 0x40;
constexpr size_t kMemMapMutexOffset = 0x50;
constexpr size_t kHashNodeNextOffset = 0x00;
constexpr size_t kHashNodeRowIdOffset = 0x10;
constexpr size_t kHashNodeUsernameOffset = 0x18;
constexpr size_t kInnerHandleRawDbOffset = 0x40;

// fieldIndex=4 对应「微信号 / WeChat ID」副标题渲染（保留 field 0 备注 / field 1 描述 / field 2 昵称群名 / field 6 企业名）。
constexpr int32_t kMatchedFieldIndex = 4;

struct ListNodeHeader {
    ListNodeHeader *prev;
    ListNodeHeader *next;
};

// WCDB::Handle 在 arm64 是 0xA8、x86_64 是 0xE0（libc++ std::function 更大）。
// 用户声明析构确保按各架构 ABI 间接返回。
struct WcdbHandleStorage {
    alignas(16) uint8_t bytes[kWcdbHandleBytes];
    ~WcdbHandleStorage() {}
};
#if defined(__x86_64__)
static_assert(sizeof(WcdbHandleStorage) == 0xE0, "x86_64 WCDB Handle size mismatch");
static_assert(alignof(WcdbHandleStorage) == 16, "x86_64 WCDB Handle alignment mismatch");
#else
static_assert(sizeof(WcdbHandleStorage) >= 0xA8, "arm64 WCDB Handle storage too small");
#endif

using SearchContactFtsFn = std::shared_ptr<void> (*)(
    void *engine,
    const std::string *query,
    uint32_t isPinyin,
    void *cancelFlag,
    uint32_t flag);

using FTSContactItemCtorFn = void (*)(
    void *item,
    const std::string *searchKey,
    const int32_t *localType);

using WcdbGetHandleFn = WcdbHandleStorage (*)(void *wcdbDatabase);
using WcdbGetInnerHandleFn = void *(*)(void *wcdbHandle, uint32_t writeHint);
using WcdbHandleDtorFn = void (*)(void *wcdbHandle);

using SqlitePrepareV2Fn = int (*)(void *db, const char *zSql, int nByte, void **ppStmt, const char **pzTail);
using SqliteStepFn = int (*)(void *stmt);
using SqliteFinalizeFn = int (*)(void *stmt);
using SqliteColumnInt64Fn = int64_t (*)(void *stmt, int iCol);
using SqliteColumnTextFn = const unsigned char *(*)(void *stmt, int iCol);
using SqliteColumnBytesFn = int (*)(void *stmt, int iCol);

struct FtsDbAPI {
    WcdbGetHandleFn getHandle = nullptr;
    WcdbGetInnerHandleFn getInnerHandle = nullptr;
    WcdbHandleDtorFn handleDtor = nullptr;
    SqlitePrepareV2Fn prepareV2 = nullptr;
    SqliteStepFn step = nullptr;
    SqliteFinalizeFn finalize = nullptr;
    SqliteColumnInt64Fn columnInt64 = nullptr;
    SqliteColumnTextFn columnText = nullptr;
    SqliteColumnBytesFn columnBytes = nullptr;
};

std::atomic_bool gInstalled{false};
std::atomic<SearchContactFtsFn> gOriginal{nullptr};
std::atomic<FTSContactItemCtorFn> gItemCtor{nullptr};
std::atomic<WCRIDSearchPostFilterFn> gPostFilter{nullptr};
std::atomic<WCRIDSearchConcealPredicateFn> gConcealPredicate{nullptr};
std::atomic_bool gAppendEnabled{true};
std::atomic<uintptr_t> gCaller2Start{0};
std::atomic<uintptr_t> gCaller2End{0};
FtsDbAPI gFtsDbAPI;
#if defined(__arm64__)
uint8_t gSavedEntry[kEntryBytes];
#endif
uint8_t *gEntry = nullptr;
#if defined(__arm64__)
void *gTrampoline = nullptr;
#endif
#if defined(__x86_64__)
WCRX86Hook gX86Hook = {};
#endif
std::mutex gIDSearchMutex;
std::mutex gLogMutex;

#if defined(__x86_64__)
// push rbp; mov rbp,rsp; push r15 是 6 字节完整指令边界。
constexpr size_t kX86HookLength = 6;

struct IDSearchX86Sites {
    const char *build;
    uint64_t contactFtsSearch;
    uint64_t contactFtsItemCtor;
    uint64_t wcdbGetHandle;
    uint64_t wcdbGetInnerHandle;
    uint64_t wcdbHandleDtor;
    uint64_t sqlitePrepareV2;
    uint64_t sqliteStep;
    uint64_t sqliteFinalize;
    uint64_t sqliteColumnInt64;
    uint64_t sqliteColumnText;
    uint64_t sqliteColumnBytes;
    uint64_t caller2Start;
    uint64_t caller2End;
};

const IDSearchX86Sites kIDSearchX86Sites[] = {
    {
        "270416",
        0x2c1f070,
        0x4d3f160,
        0x58dfc40,
        0x58e2690,
        0x58e2530,
        0x5b3bd30,
        0x5b607c0,
        0x5b5fc40,
        0x5b611c0,
        0x5b61250,
        0x5b60fe0,
        0,
        0,
    },
    {
        "270627", 0x2898f90, 0x4797c50, 0x528a540, 0x528cee0, 0x528cd80,
        0x5495350, 0x54c4110, 0x54c39c0, 0x54c49e0, 0x54c4a70, 0x54c4810,
        0, 0,
    },
    {
        "270692", 0x29793f0, 0x48dd5b0, 0x53eef10, 0x53f18b0, 0x53f1750,
        0x57d9f30, 0x5808cf0, 0x58085a0, 0x58095c0, 0x5809650, 0x58093f0,
        0x29a91f0, 0x29a96f0,
    },
    {
        "270860", 0x2f15480, 0x5015d70, 0x5b4ea20, 0x5b513c0, 0x5b51260,
        0x5f5cfb0, 0x5f8bd70, 0x5f8b620, 0x5f8c640, 0x5f8c6d0, 0x5f8c470,
        0x2f44f60, 0x2f45460,
    },
    {
        "270861", 0x2f19010, 0x501ab20, 0x5b524b0, 0x5b54e50, 0x5b54cf0,
        0x5f4c560, 0x5f7b320, 0x5f7abd0, 0x5f7bbf0, 0x5f7bc80, 0x5f7ba20,
        0x2f48af0, 0x2f48ff0,
    },
};

const IDSearchX86Sites *IDSearchX86SitesFor(const char *build) {
    if (!build) return nullptr;
    for (const IDSearchX86Sites &sites : kIDSearchX86Sites) {
        if (strcmp(build, sites.build) == 0) return &sites;
    }
    return nullptr;
}

constexpr uint8_t kX86ContactFtsSearchWindow[32] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56,
    0x41, 0x55, 0x41, 0x54, 0x53, 0x48, 0x81, 0xec,
    0xc8, 0x0c, 0x00, 0x00, 0x4c, 0x89, 0xc3, 0x49,
    0x89, 0xd6, 0x48, 0x89, 0xb5, 0x30, 0xf3, 0xff,
};
constexpr uint8_t kX86ContactFtsItemCtorWindow[32] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56,
    0x41, 0x54, 0x53, 0x49, 0x89, 0xd7, 0x49, 0x89,
    0xf4, 0x48, 0x89, 0xfb, 0xbf, 0x30, 0x00, 0x00,
    0x00, 0xe8, 0x9e, 0xe2, 0x83, 0x02, 0x0f, 0x57,
};
constexpr uint8_t kX86WcdbGetHandleWindow[24] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48,
    0x83, 0xec, 0x60, 0x48, 0x89, 0xfb, 0x48, 0x8b,
    0x05, 0x1b, 0xbc, 0x5e, 0x04, 0x48, 0x8b, 0x00,
};
constexpr uint8_t kX86WcdbGetInnerHandleWindow[24] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56,
    0x53, 0x48, 0x83, 0xec, 0x78, 0x48, 0x8b, 0x05,
    0xcc, 0x91, 0x5e, 0x04, 0x48, 0x8b, 0x00, 0x48,
};
constexpr uint8_t kX86WcdbHandleDtorWindow[24] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48,
    0x83, 0xec, 0x10, 0x48, 0x89, 0xfb, 0x48, 0xc7,
    0x87, 0xd0, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
};
constexpr uint8_t kX86SqlitePrepareV2Window[32] = {
    0x55, 0x48, 0x89, 0xe5, 0x48, 0x83, 0xec, 0x10,
    0x49, 0x89, 0xc9, 0x4c, 0x89, 0x04, 0x24, 0xb9,
    0x80, 0x00, 0x00, 0x00, 0x45, 0x31, 0xc0, 0xe8,
    0x84, 0xf5, 0xff, 0xff, 0x48, 0x83, 0xc4, 0x10,
};
constexpr uint8_t kX86SqliteStepWindow[32] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x57, 0x41, 0x56,
    0x41, 0x55, 0x41, 0x54, 0x53, 0x48, 0x83, 0xec,
    0x18, 0x48, 0x85, 0xff, 0x0f, 0x84, 0xe2, 0x02,
    0x00, 0x00, 0x49, 0x89, 0xfe, 0x4c, 0x8b, 0x3f,
};
constexpr uint8_t kX86SqliteFinalizeWindow[32] = {
    0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53, 0x48,
    0x85, 0xff, 0x74, 0x4b, 0x49, 0x89, 0xfe, 0x48,
    0x8b, 0x1f, 0x48, 0x85, 0xdb, 0x74, 0x47, 0x48,
    0x8b, 0x7b, 0x18, 0xe8, 0x10, 0xf9, 0xfb, 0xff,
};
constexpr uint8_t kX86SqliteColumnInt64Window[32] = {
    0x48, 0x85, 0xff, 0x74, 0x7b, 0x55, 0x48, 0x89,
    0xe5, 0x41, 0x56, 0x53, 0x41, 0x89, 0xf6, 0x48,
    0x89, 0xfb, 0x48, 0x8b, 0x07, 0x48, 0x8b, 0x78,
    0x18, 0xe8, 0x92, 0xe3, 0xfb, 0xff, 0x48, 0x8b,
};
constexpr uint8_t kX86SqliteColumnTextWindow[32] = {
    0x48, 0x85, 0xff, 0x0f, 0x84, 0x80, 0x00, 0x00,
    0x00, 0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53,
    0x41, 0x89, 0xf6, 0x48, 0x89, 0xfb, 0x48, 0x8b,
    0x07, 0x48, 0x8b, 0x78, 0x18, 0xe8, 0xfe, 0xe2,
};
constexpr uint8_t kX86SqliteColumnBytesWindow[32] = {
    0x48, 0x85, 0xff, 0x0f, 0x84, 0x80, 0x00, 0x00,
    0x00, 0x55, 0x48, 0x89, 0xe5, 0x41, 0x56, 0x53,
    0x41, 0x89, 0xf6, 0x48, 0x89, 0xfb, 0x48, 0x8b,
    0x07, 0x48, 0x8b, 0x78, 0x18, 0xe8, 0x6e, 0xe5,
};
#endif

os_log_t IDSearchLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.wcrefine.mac", "id-search");
    });
    return log;
}

void AppendDiagLog(const std::string &line) {
    std::lock_guard<std::mutex> lock(gLogMutex);
    @autoreleasepool {
        NSString *dir = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs/WCRefine"];
        [[NSFileManager defaultManager] createDirectoryAtPath:dir
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:nil];
        NSString *path = [dir stringByAppendingPathComponent:@"id-search.log"];
        FILE *fp = std::fopen(path.fileSystemRepresentation, "a");
        if (!fp) return;
        std::fprintf(fp, "%s\n", line.c_str());
        std::fclose(fp);
    }
}

NSError *IDSearchError(NSString *message) {
    return [NSError errorWithDomain:@"WCRefineMac.IDSearch"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"原始 ID 搜索错误"}];
}

bool FindWeChatSlide(uintptr_t *slide) {
    for (uint32_t i = 0; i < _dyld_image_count(); ++i) {
        const char *name = _dyld_get_image_name(i);
        if (name && strstr(name, "/Contents/Resources/wechat.dylib")) {
            *slide = static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(i));
            return true;
        }
    }
    return false;
}

bool IsReadable(const void *address, size_t length) {
    if (!address || length == 0) return false;
    uintptr_t current = reinterpret_cast<uintptr_t>(address);
    uintptr_t end = current + length;
    if (end < current) return false;

    while (current < end) {
        mach_vm_address_t region = static_cast<mach_vm_address_t>(current);
        mach_vm_size_t regionSize = 0;
        vm_region_basic_info_data_64_t info = {};
        mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t objectName = MACH_PORT_NULL;
        kern_return_t kr = mach_vm_region(mach_task_self(),
                                          &region,
                                          &regionSize,
                                          VM_REGION_BASIC_INFO_COUNT_64,
                                          reinterpret_cast<vm_region_info_t>(&info),
                                          &infoCount,
                                          &objectName);
        if (objectName != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), objectName);
        if (kr != KERN_SUCCESS || regionSize == 0 ||
            region > current || (info.protection & VM_PROT_READ) == 0) {
            return false;
        }
        uintptr_t next = static_cast<uintptr_t>(region + regionSize);
        if (next <= current) return false;
        current = next;
    }
    return true;
}

#if defined(__arm64__)
bool CheckPrologue4(uintptr_t address, const uint32_t expected[4]) {
    if (!IsReadable(reinterpret_cast<const void *>(address), 16)) return false;
    uint8_t actual[16];
    uint8_t exp[16];
    memcpy(actual, reinterpret_cast<const void *>(address), 16);
    for (int k = 0; k < 4; ++k) {
        memcpy(exp + 4 * k, &expected[k], 4);
    }
    return memcmp(actual, exp, 16) == 0;
}
#endif

#if defined(__x86_64__)
bool CheckX86Window(uintptr_t address, const uint8_t *expected, size_t length,
                    NSString *label, NSError **error) {
    const void *pointer = reinterpret_cast<const void *>(address);
    if (!expected || length == 0 || !IsReadable(pointer, length)) {
        if (error) {
            *error = IDSearchError([NSString stringWithFormat:@"无法读取%@", label]);
        }
        return false;
    }
    if (memcmp(pointer, expected, length) != 0) {
        if (error) {
            *error = IDSearchError([NSString stringWithFormat:@"%@字节不匹配", label]);
        }
        return false;
    }
    return true;
}
#endif

bool IsCanceled(void *cancelFlag) {
    if (!cancelFlag) return false;
    void *token = nullptr;
    if (!IsReadable(cancelFlag, sizeof(token))) return false;
    memcpy(&token, cancelFlag, sizeof(token));
    if (!token || !IsReadable(token, 1)) return false;
    auto *flag = reinterpret_cast<const std::atomic<uint8_t> *>(token);
    return (flag->load(std::memory_order_acquire) & 0x01u) != 0;
}

bool ReadLibcppString(const void *object, std::string &out) {
    const auto *bytes = static_cast<const uint8_t *>(object);
    if (!IsReadable(bytes, 24)) return false;
    WCRLibcppStringView view = WCRInspectLibcppString(bytes);
    if (!view.valid || !view.data || view.length == 0 || view.length > 512) return false;
    if (!IsReadable(view.data, view.length)) return false;
    out.assign(view.data, view.length);
    return true;
}

std::string TrimASCII(const std::string &input) {
    size_t begin = 0;
    while (begin < input.size() && std::isspace(static_cast<unsigned char>(input[begin]))) {
        ++begin;
    }
    size_t end = input.size();
    while (end > begin && std::isspace(static_cast<unsigned char>(input[end - 1]))) {
        --end;
    }
    return input.substr(begin, end - begin);
}

std::string LowerASCII(const std::string &input) {
    std::string out;
    out.reserve(input.size());
    for (unsigned char c : input) {
        out.push_back(static_cast<char>(std::tolower(c)));
    }
    return out;
}

bool IsIDQueryChar(unsigned char c) {
    return std::isalnum(c) || c == '_' || c == '-' || c == '@' || c == '.';
}

bool IsIDSeparatorChar(unsigned char c) {
    return c == '_' || c == '-' || c == '@' || c == '.';
}

bool IsChatroomUsername(const std::string &u) {
    return u.ends_with("@chatroom") || u.ends_with("@im.chatroom");
}

bool IsGenericIDToken(const std::string &token) {
    return token == "wxid" ||
           token == "wxid_" ||
           token == "gh_" ||
           token == "chatroom" ||
           token == "@chatroom" ||
           token == "im.chatroom" ||
           token == "@im.chatroom" ||
           token == "openim" ||
           token == "@openim";
}

bool ValidateParsedTokens(const std::vector<std::string> &tokens) {
    if (tokens.empty()) return false;

    bool hasAlnum = false;
    std::string joined;
    for (const std::string &tok : tokens) {
        joined.append(tok);
        for (unsigned char c : tok) {
            if (std::isalnum(c)) hasAlnum = true;
        }
    }
    if (!hasAlnum) return false;

    if (IsGenericIDToken(joined)) return false;
    if (tokens.size() == 2 && tokens[0] == "im" && tokens[1] == "chatroom") return false;

    if (joined.starts_with("wxid_") && joined.size() < 7) return false;
    if (tokens.size() == 2 && tokens[0] == "wxid" && tokens[1].size() < 2) return false;

    if (joined.starts_with("gh_") && joined.size() < 5) return false;
    if (tokens.size() == 2 && tokens[0] == "gh" && tokens[1].size() < 2) return false;

    return true;
}

bool ParseQueryTokens(const std::string &raw, std::vector<std::string> &outTokens) {
    outTokens.clear();
    std::string trimmed = TrimASCII(raw);
    if (trimmed.empty() || trimmed.size() > kMaxQueryLength * 2) return false;

    if (trimmed.find(" OR ") != std::string::npos ||
        trimmed.find(" AND ") != std::string::npos ||
        trimmed.find(" NOT ") != std::string::npos) {
        return false;
    }

    const bool hasFtsOps =
        trimmed.find('+') != std::string::npos ||
        trimmed.find('*') != std::string::npos ||
        trimmed.find('"') != std::string::npos ||
        trimmed.find('^') != std::string::npos ||
        trimmed.find('(') != std::string::npos ||
        trimmed.find(')') != std::string::npos;

    if (!hasFtsOps) {
        if (trimmed.size() < kMinQueryLength || trimmed.size() > kMaxQueryLength) return false;
        for (unsigned char c : trimmed) {
            if (!IsIDQueryChar(c)) return false;
        }
        outTokens.push_back(LowerASCII(trimmed));
    } else {
        size_t pos = 0;
        size_t totalChars = 0;
        while (pos <= trimmed.size()) {
            size_t plusPos = trimmed.find('+', pos);
            std::string part = (plusPos == std::string::npos)
                ? trimmed.substr(pos)
                : trimmed.substr(pos, plusPos - pos);

            size_t a = 0;
            while (a < part.size()) {
                unsigned char c = static_cast<unsigned char>(part[a]);
                if (std::isspace(c) || c == '"' || c == '*' || c == '^' || c == '(' || c == ')') {
                    ++a;
                } else {
                    break;
                }
            }
            size_t b = part.size();
            while (b > a) {
                unsigned char c = static_cast<unsigned char>(part[b - 1]);
                if (std::isspace(c) || c == '"' || c == '*' || c == '^' || c == '(' || c == ')') {
                    --b;
                } else {
                    break;
                }
            }
            std::string token = part.substr(a, b - a);
            if (!token.empty()) {
                size_t tpos = 0;
                while (tpos < token.size()) {
                    while (tpos < token.size() &&
                           (std::isspace(static_cast<unsigned char>(token[tpos])) ||
                            token[tpos] == '"' || token[tpos] == '*')) {
                        ++tpos;
                    }
                    size_t tstart = tpos;
                    while (tpos < token.size() &&
                           !std::isspace(static_cast<unsigned char>(token[tpos])) &&
                           token[tpos] != '"' && token[tpos] != '*') {
                        ++tpos;
                    }
                    if (tpos > tstart) {
                        std::string sub = token.substr(tstart, tpos - tstart);
                        for (unsigned char c : sub) {
                            if (!IsIDQueryChar(c)) {
                                outTokens.clear();
                                return false;
                            }
                        }
                        totalChars += sub.size();
                        outTokens.push_back(LowerASCII(sub));
                    }
                }
            }
            if (plusPos == std::string::npos) break;
            pos = plusPos + 1;
        }

        if (outTokens.empty() || totalChars < kMinQueryLength || totalChars > kMaxQueryLength) {
            outTokens.clear();
            return false;
        }
    }

    if (!ValidateParsedTokens(outTokens)) {
        outTokens.clear();
        return false;
    }
    return true;
}

int MatchTokensInternal(const std::string &username,
                        const std::vector<std::string> &tokens,
                        size_t *outStart,
                        size_t *outLen) {
    if (username.empty() || tokens.empty()) return 0;
    std::string lowerUser = LowerASCII(username);

    const std::string &first = tokens[0];
    size_t searchFrom = 0;
    while (true) {
        size_t startPos = lowerUser.find(first, searchFrom);
        if (startPos == std::string::npos) return 0;

        size_t cursor = startPos + first.size();
        bool allMatched = true;
        for (size_t i = 1; i < tokens.size(); ++i) {
            size_t nextStart = cursor;
            size_t skipped = 0;
            while (nextStart < lowerUser.size() &&
                   skipped < 2 &&
                   IsIDSeparatorChar(static_cast<unsigned char>(lowerUser[nextStart]))) {
                if (lowerUser.compare(nextStart, tokens[i].size(), tokens[i]) == 0) break;
                ++nextStart;
                ++skipped;
            }
            if (lowerUser.compare(nextStart, tokens[i].size(), tokens[i]) != 0) {
                allMatched = false;
                break;
            }
            cursor = nextStart + tokens[i].size();
        }

        if (allMatched) {
            if (outStart) *outStart = startPos;
            if (outLen) *outLen = cursor - startPos;
            if (startPos == 0 && cursor == lowerUser.size()) return 3;
            if (startPos == 0) return 2;
            return 1;
        }
        searchFrom = startPos + 1;
    }
}

struct MatchedEntry {
    uint32_t rowid;
    std::string username;
    size_t matchPos;
    size_t matchLen;
    int score;
};

struct FtsRowData {
    int32_t localType = 0;
    std::string searchKey;
};

/// 直接在 contact_fts.db 的 WCDB 连接池上同步批量查询候选项的真实 local_type 与 search_key。
/// 仅查询可渲染的 local_type IN (1, 2, 5)，群内陌生人/OpenIM 陌生人（3/4/6/7）被天然过滤。
bool QueryContactFtsRows(void *engine,
                         const std::vector<MatchedEntry> &candidates,
                         size_t beginIdx,
                         size_t count,
                         std::unordered_map<uint32_t, FtsRowData> &outRows) {
    outRows.clear();
    if (!engine || beginIdx >= candidates.size() || count == 0) return false;
    if (!gFtsDbAPI.getHandle || !gFtsDbAPI.getInnerHandle || !gFtsDbAPI.handleDtor ||
        !gFtsDbAPI.prepareV2 || !gFtsDbAPI.step || !gFtsDbAPI.finalize ||
        !gFtsDbAPI.columnInt64 || !gFtsDbAPI.columnText || !gFtsDbAPI.columnBytes) {
        return false;
    }

    if (!IsReadable(static_cast<const uint8_t *>(engine) + kEngineDbOffset, sizeof(void *))) {
        return false;
    }
    void *wcdbDatabase = nullptr;
    memcpy(&wcdbDatabase, static_cast<const uint8_t *>(engine) + kEngineDbOffset, sizeof(wcdbDatabase));
    if (!wcdbDatabase) return false;

    WcdbHandleStorage handle = gFtsDbAPI.getHandle(wcdbDatabase);
    struct HandleGuard {
        WcdbHandleStorage *ptr;
        ~HandleGuard() {
            if (ptr && gFtsDbAPI.handleDtor) gFtsDbAPI.handleDtor(ptr);
        }
    } guard{&handle};

    void *innerHandle = gFtsDbAPI.getInnerHandle(&handle, 0);
    if (!innerHandle || !IsReadable(static_cast<const uint8_t *>(innerHandle) + kInnerHandleRawDbOffset, sizeof(void *))) {
        return false;
    }
    void *rawDb = nullptr;
    memcpy(&rawDb, static_cast<const uint8_t *>(innerHandle) + kInnerHandleRawDbOffset, sizeof(rawDb));
    if (!rawDb) return false;

    // 270690 的联系人 FTS 表名由 0x25cf850("contact_fts", 5) 拼出，即 contact_fts_v5。
    // 拼接纯整型 rowid 列表（uint32_t，无注入风险）。
    std::string inClause;
    const size_t available = candidates.size() - beginIdx;
    const size_t limit = std::min(std::min(count, available), kMaxCandidatesPerSql);
    if (limit == 0) return false;
    inClause.reserve(limit * 8);
    for (size_t i = 0; i < limit; ++i) {
        if (i > 0) inClause.push_back(',');
        inClause.append(std::to_string(candidates[beginIdx + i].rowid));
    }

    std::string sql =
        "SELECT rowid, local_type, search_key FROM contact_fts_v5 WHERE rowid IN (" +
        inClause + ") AND local_type IN (1, 2, 5)";

    void *stmt = nullptr;
    int rc = gFtsDbAPI.prepareV2(rawDb, sql.c_str(), static_cast<int>(sql.size()), &stmt, nullptr);
    if (rc != kSqliteOk || !stmt) {
        if (stmt) {
            gFtsDbAPI.finalize(stmt);
            stmt = nullptr;
        }
        // 兜底从 sqlite_master 动态查找 contact_fts_v* 表名（排除 shadow 表 _data/_idx/_content/_docsize/_config）。
        const char *findSql =
            "SELECT name FROM sqlite_master WHERE type='table' "
            "AND name GLOB 'contact_fts_v[0-9]*' AND name NOT LIKE '%\\_%\\_%\\_%' ESCAPE '\\' LIMIT 1";
        void *findStmt = nullptr;
        std::string tableName;
        if (gFtsDbAPI.prepareV2(rawDb, findSql, -1, &findStmt, nullptr) == kSqliteOk && findStmt) {
            if (gFtsDbAPI.step(findStmt) == kSqliteRow) {
                const unsigned char *t = gFtsDbAPI.columnText(findStmt, 0);
                int tb = gFtsDbAPI.columnBytes(findStmt, 0);
                if (t && tb > 0) tableName.assign(reinterpret_cast<const char *>(t), static_cast<size_t>(tb));
            }
            gFtsDbAPI.finalize(findStmt);
        }
        if (!tableName.empty()) {
            sql = "SELECT rowid, local_type, search_key FROM " + tableName +
                  " WHERE rowid IN (" + inClause + ") AND local_type IN (1, 2, 5)";
            rc = gFtsDbAPI.prepareV2(rawDb, sql.c_str(), static_cast<int>(sql.size()), &stmt, nullptr);
        }
        if (rc != kSqliteOk || !stmt) {
            if (stmt) gFtsDbAPI.finalize(stmt);
            char errBuf[128];
            std::snprintf(errBuf, sizeof(errBuf), "sql-prepare-fail rc=%d tbl=%s", rc, tableName.c_str());
            AppendDiagLog(errBuf);
            return false;
        }
    }

    while (gFtsDbAPI.step(stmt) == kSqliteRow) {
        uint32_t rowid = static_cast<uint32_t>(gFtsDbAPI.columnInt64(stmt, 0));
        int32_t localType = static_cast<int32_t>(gFtsDbAPI.columnInt64(stmt, 1));
        const unsigned char *text = gFtsDbAPI.columnText(stmt, 2);
        int textBytes = gFtsDbAPI.columnBytes(stmt, 2);
        FtsRowData row;
        row.localType = localType;
        if (text && textBytes > 0) {
            row.searchKey.assign(reinterpret_cast<const char *>(text), static_cast<size_t>(textBytes));
        }
        outRows[rowid] = std::move(row);
    }

    gFtsDbAPI.finalize(stmt);
    return true;
}

/// 保留微信原始 search_key 的所有字段（备注 field 0、描述 field 1、昵称/群名 field 2、OpenIM 企业名 field 6 等），
/// 仅将 field 4（kMatchedFieldIndex，「微信号 / WeChat ID」）写入原始 username，以便副标题按微信号高亮展示。
std::string BuildSearchKeyWithMatchedID(const std::string &realSearchKey,
                                        const std::string &username) {
    std::vector<std::string> fields;
    size_t pos = 0;
    while (true) {
        size_t sep = realSearchKey.find('\x08', pos);
        if (sep == std::string::npos) {
            fields.push_back(realSearchKey.substr(pos));
            break;
        }
        fields.push_back(realSearchKey.substr(pos, sep - pos));
        pos = sep + 1;
    }
    if (fields.size() < 5) {
        fields.resize(5);
    }
    // 若备注和昵称/群名都为空，用 username 兜底到 field 2，避免主标题空白。
    if (fields[0].empty() && fields[2].empty()) {
        fields[2] = username;
    }
    fields[kMatchedFieldIndex] = username;

    std::string out;
    size_t total = fields.size();
    for (const auto &f : fields) total += f.size();
    out.reserve(total);
    for (size_t i = 0; i < fields.size(); ++i) {
        if (i > 0) out.push_back('\x08');
        out.append(fields[i]);
    }
    return out;
}

void AppendIDMatches(void *engine,
                     const std::string &queryRaw,
                     void *cancelFlag,
                     void *listHead) {
    if (!engine || !listHead) return;
    FTSContactItemCtorFn itemCtor = gItemCtor.load(std::memory_order_acquire);
    if (!itemCtor) return;

    std::vector<std::string> tokens;
    if (!ParseQueryTokens(queryRaw, tokens)) return;

    if (IsCanceled(cancelFlag)) return;

    if (!IsReadable(static_cast<const uint8_t *>(engine) + kEngineMapperOffset, sizeof(void *))) {
        return;
    }
    void *mapper = nullptr;
    memcpy(&mapper, static_cast<const uint8_t *>(engine) + kEngineMapperOffset, sizeof(mapper));
    if (!mapper || !IsReadable(static_cast<const uint8_t *>(mapper) + kMapperMemMapOffset, sizeof(void *))) {
        return;
    }
    void *memMap = nullptr;
    memcpy(&memMap, static_cast<const uint8_t *>(mapper) + kMapperMemMapOffset, sizeof(memMap));
    if (!memMap || !IsReadable(memMap, kMemMapMutexOffset + sizeof(std::shared_mutex))) {
        return;
    }

    // 收集原 FTS 结果里已经命中的 username，避免重复。
    std::unordered_set<std::string> existing;
    auto *sentinel = reinterpret_cast<ListNodeHeader *>(listHead);
    size_t existingCount = 0;
    memcpy(&existingCount, static_cast<const uint8_t *>(listHead) + kListSizeOffset, sizeof(existingCount));
    if (existingCount <= kMaxMapElements) {
        ListNodeHeader *cur = sentinel->next;
        size_t visited = 0;
        while (cur && cur != sentinel && visited < existingCount) {
            std::string existingUser;
            if (ReadLibcppString(reinterpret_cast<const uint8_t *>(cur) + kListItemOffset + kItemUsernameOffset,
                                 existingUser) &&
                !existingUser.empty()) {
                existing.insert(existingUser);
            }
            cur = cur->next;
            ++visited;
        }
    }

    // 加共享锁扫描内存中的 rowid -> username 映射表，分三层收集命中项后立即释放锁。
    WCRIDSearchConcealPredicateFn concealPred = gConcealPredicate.load(std::memory_order_acquire);
    std::vector<MatchedEntry> exactMatches;
    std::vector<MatchedEntry> prefixMatches;
    std::vector<MatchedEntry> substrMatches;
    exactMatches.reserve(8);
    prefixMatches.reserve(64);
    substrMatches.reserve(64);
    size_t diagScanned = 0;
    {
        auto *mu = reinterpret_cast<std::shared_mutex *>(
            static_cast<uint8_t *>(memMap) + kMemMapMutexOffset);
        std::shared_lock<std::shared_mutex> lock(*mu);

        size_t bucketCount = 0;
        size_t elementCount = 0;
        void *nodePtr = nullptr;
        memcpy(&bucketCount, static_cast<const uint8_t *>(memMap) + kMemMapBucketCountOffset, sizeof(bucketCount));
        memcpy(&elementCount, static_cast<const uint8_t *>(memMap) + kMemMapElementCountOffset, sizeof(elementCount));
        memcpy(&nodePtr, static_cast<const uint8_t *>(memMap) + kMemMapFirstNodeOffset, sizeof(nodePtr));

        if (bucketCount == 0 || elementCount == 0 || elementCount > kMaxMapElements) {
            return;
        }

        while (nodePtr && diagScanned < elementCount) {
            const auto *nodeBytes = static_cast<const uint8_t *>(nodePtr);
            if (!IsReadable(nodeBytes, kHashNodeUsernameOffset + 24)) break;

            uint32_t rowid = 0;
            memcpy(&rowid, nodeBytes + kHashNodeRowIdOffset, sizeof(rowid));
            std::string username;
            if (rowid != 0 &&
                ReadLibcppString(nodeBytes + kHashNodeUsernameOffset, username) &&
                !username.empty() &&
                existing.find(username) == existing.end() &&
                (!concealPred || !concealPred(username.data(), username.size()))) {
                size_t matchPos = 0;
                size_t matchLen = 0;
                int score = MatchTokensInternal(username, tokens, &matchPos, &matchLen);
                if (score == 3) {
                    exactMatches.push_back(MatchedEntry{rowid, std::move(username), matchPos, matchLen, score});
                } else if (score == 2) {
                    if (prefixMatches.size() < kMaxTierCandidates) {
                        prefixMatches.push_back(MatchedEntry{rowid, std::move(username), matchPos, matchLen, score});
                    }
                } else if (score == 1) {
                    if (substrMatches.size() < kMaxTierCandidates) {
                        substrMatches.push_back(MatchedEntry{rowid, std::move(username), matchPos, matchLen, score});
                    }
                }
            }

            void *nextPtr = nullptr;
            memcpy(&nextPtr, nodeBytes + kHashNodeNextOffset, sizeof(nextPtr));
            nodePtr = nextPtr;
            ++diagScanned;
        }
    }

    if (IsCanceled(cancelFlag)) return;
    if (exactMatches.empty() && prefixMatches.empty() && substrMatches.empty()) return;

    // 各层按匹配起始位置升序、用户名长度升序排序，再严格按 精确 > 前缀 > 子串 拼接。
    auto tierCompare = [](const MatchedEntry &a, const MatchedEntry &b) {
        if (a.matchPos != b.matchPos) return a.matchPos < b.matchPos;
        return a.username.size() < b.username.size();
    };
    std::stable_sort(exactMatches.begin(), exactMatches.end(), tierCompare);
    std::stable_sort(prefixMatches.begin(), prefixMatches.end(), tierCompare);
    std::stable_sort(substrMatches.begin(), substrMatches.end(), tierCompare);

    std::vector<MatchedEntry> candidates;
    const size_t totalFound = exactMatches.size() + prefixMatches.size() + substrMatches.size();
    candidates.reserve(std::min(totalFound, kMaxTotalCandidates));
    auto appendTier = [&](std::vector<MatchedEntry> &tier) {
        for (MatchedEntry &entry : tier) {
            if (candidates.size() >= kMaxTotalCandidates) break;
            candidates.push_back(std::move(entry));
        }
    };
    appendTier(exactMatches);
    appendTier(prefixMatches);
    appendTier(substrMatches);

    size_t appended = 0;
    size_t filteredOut = 0;

    for (size_t batch = 0;
         batch < kMaxSqlBatches &&
         appended < kMaxExtraResults &&
         batch * kMaxCandidatesPerSql < candidates.size();
         ++batch) {
        if (IsCanceled(cancelFlag)) return;

        const size_t beginIdx = batch * kMaxCandidatesPerSql;
        const size_t batchCount = std::min(kMaxCandidatesPerSql, candidates.size() - beginIdx);
        std::unordered_map<uint32_t, FtsRowData> ftsRows;
        if (!QueryContactFtsRows(engine, candidates, beginIdx, batchCount, ftsRows)) {
            break;
        }

        for (size_t i = 0; i < batchCount && appended < kMaxExtraResults; ++i) {
            const MatchedEntry &m = candidates[beginIdx + i];
            if (existing.find(m.username) != existing.end()) continue;
            // Re-check right before appending in case lock state flipped during SQLite query.
            WCRIDSearchConcealPredicateFn liveConcealPred = gConcealPredicate.load(std::memory_order_acquire);
            if (liveConcealPred && liveConcealPred(m.username.data(), m.username.size())) continue;

            auto it = ftsRows.find(m.rowid);
            if (it == ftsRows.end()) {
                // 不在 contact_fts 表中或 local_type 不在可渲染白名单内，过滤掉。
                ++filteredOut;
                continue;
            }

            int32_t localType = it->second.localType;
            const bool renderable =
                (localType == 1 || localType == 5) ||
                (localType == 2 && IsChatroomUsername(m.username));
            if (!renderable) {
                ++filteredOut;
                continue;
            }

            existing.insert(m.username);
            std::string searchKey = BuildSearchKeyWithMatchedID(it->second.searchKey, m.username);
            std::string matchedSubstr = m.username.substr(m.matchPos, m.matchLen);

            void *rawNode = ::operator new(kListNodeSize);
            auto *nodeBytes = static_cast<uint8_t *>(rawNode);
            memset(nodeBytes, 0, kListItemOffset);
            uint8_t *itemBytes = nodeBytes + kListItemOffset;

            itemCtor(itemBytes, &searchKey, &localType);

            *reinterpret_cast<std::string *>(itemBytes + kItemUsernameOffset) = m.username;
            *reinterpret_cast<int32_t *>(itemBytes + kItemFieldIndexOffset) = kMatchedFieldIndex;
            *reinterpret_cast<int32_t *>(itemBytes + kItemSubIndexOffset) = 0;
            *reinterpret_cast<int32_t *>(itemBytes + kItemMatchExtraOffset) = static_cast<int32_t>(m.matchPos);
            *reinterpret_cast<std::string *>(itemBytes + kItemMatchedSubstrOffset) = matchedSubstr;
            *reinterpret_cast<uint32_t *>(itemBytes + kItemRowIdOffset) = m.rowid;

            auto *newNode = reinterpret_cast<ListNodeHeader *>(nodeBytes);
            ListNodeHeader *oldTail = sentinel->prev;
            newNode->prev = oldTail;
            newNode->next = sentinel;
            oldTail->next = newNode;
            sentinel->prev = newNode;

            size_t listSize = 0;
            memcpy(&listSize, static_cast<const uint8_t *>(listHead) + kListSizeOffset, sizeof(listSize));
            listSize += 1;
            memcpy(static_cast<uint8_t *>(listHead) + kListSizeOffset, &listSize, sizeof(listSize));
            ++appended;
        }
    }

    if (appended > 0) {
        os_log_debug(IDSearchLog(), "appended %zu id-search matches (filtered=%zu)", appended, filteredOut);
    }
}

std::shared_ptr<void> WCRSearchContactFtsHook(void *engine,
                                              const std::string *query,
                                              uint32_t isPinyin,
                                              void *cancelFlag,
                                              uint32_t flag) {
    void *rawRet = __builtin_return_address(0);
#if __has_feature(ptrauth_calls)
    rawRet = ptrauth_strip(rawRet, ptrauth_key_return_address);
#endif
    uintptr_t retAddr = reinterpret_cast<uintptr_t>(rawRet);
#if defined(__arm64__)
    retAddr &= 0x0000FFFFFFFFFFFFULL;
#endif

    SearchContactFtsFn original = gOriginal.load(std::memory_order_acquire);
#if defined(__x86_64__)
    if (!original) original = gX86Hook.original<SearchContactFtsFn>();
#endif
    std::shared_ptr<void> result;
    if (!original) return result;

    result = original(engine, query, isPinyin, cancelFlag, flag);

    // 无论是否来自 Caller 2，都先执行 Private Friend 过滤，防止私密好友泄漏且避免虚增 existingCount。
    if (result.get()) {
        if (auto filter = gPostFilter.load(std::memory_order_acquire)) {
            filter(result.get());
        }
    }

    const uintptr_t c2Start = gCaller2Start.load(std::memory_order_acquire);
    const uintptr_t c2End = gCaller2End.load(std::memory_order_acquire);
    const bool fromCaller2 = (c2Start != 0 && retAddr >= c2Start && retAddr < c2End);

    if (!fromCaller2 &&
        gAppendEnabled.load(std::memory_order_acquire) &&
        isPinyin == 0 &&
        gInstalled.load(std::memory_order_acquire) &&
        query &&
        result.get()) {
        std::string queryCopy;
        if (ReadLibcppString(query, queryCopy)) {
            AppendIDMatches(engine, queryCopy, cancelFlag, result.get());
        }
        if (auto filter = gPostFilter.load(std::memory_order_acquire)) {
            filter(result.get());
        }
    }
    return result;
}

}  // namespace

BOOL WCRIDSearchSupportsProfile(const WCRPatchProfile *profile) {
#if defined(__x86_64__)
    return profile &&
           profile->cpuType == CPU_TYPE_X86_64 &&
           IDSearchX86SitesFor(profile->buildVersion) != nullptr;
#else
    return profile &&
           profile->contactFtsSearchAddress != 0 &&
           profile->contactFtsItemCtorAddress != 0 &&
           profile->wcdbGetHandleAddress != 0 &&
           profile->wcdbGetInnerHandleAddress != 0 &&
           profile->wcdbHandleDtorAddress != 0 &&
           profile->sqlitePrepareV2Address != 0 &&
           profile->sqliteStepAddress != 0 &&
           profile->sqliteFinalizeAddress != 0 &&
           profile->sqliteColumnInt64Address != 0 &&
           profile->sqliteColumnTextAddress != 0 &&
           profile->sqliteColumnBytesAddress != 0;
#endif
}

BOOL WCRIDSearchInstall(const WCRPatchProfile *profile, NSError **error) {
    std::lock_guard<std::mutex> lock(gIDSearchMutex);
    if (gInstalled.load(std::memory_order_acquire)) return YES;
    if (!WCRIDSearchSupportsProfile(profile)) {
        if (error) *error = IDSearchError(@"当前微信构建尚未登记原始 ID 搜索入口");
        return NO;
    }

    uintptr_t slide = 0;
    if (!FindWeChatSlide(&slide)) {
        if (error) *error = IDSearchError(@"wechat.dylib 尚未加载");
        return NO;
    }

#if defined(__x86_64__)
    const IDSearchX86Sites *sites = IDSearchX86SitesFor(profile->buildVersion);
    if (!sites) {
        if (error) *error = IDSearchError(@"当前微信构建尚未登记 x86_64 原始 ID 搜索入口");
        return NO;
    }

    uintptr_t entryAddr = slide + sites->contactFtsSearch;
    uintptr_t ctorAddr = slide + sites->contactFtsItemCtor;
    uintptr_t getHandleAddr = slide + sites->wcdbGetHandle;
    uintptr_t getInnerAddr = slide + sites->wcdbGetInnerHandle;
    uintptr_t handleDtorAddr = slide + sites->wcdbHandleDtor;
    uintptr_t prepareAddr = slide + sites->sqlitePrepareV2;
    uintptr_t stepAddr = slide + sites->sqliteStep;
    uintptr_t finalizeAddr = slide + sites->sqliteFinalize;
    uintptr_t colInt64Addr = slide + sites->sqliteColumnInt64;
    uintptr_t colTextAddr = slide + sites->sqliteColumnText;
    uintptr_t colBytesAddr = slide + sites->sqliteColumnBytes;

    const uint8_t *entryWindow = kX86ContactFtsSearchWindow;
    static constexpr uint32_t search421[] = {
        0xE5894855, 0x56415741, 0x54415541, 0xEC814853, 0x00000CC8, 0xB885894C, 0x48FFFFF3, 0x8948D389};
    static_assert(sizeof(search421) == sizeof(kX86ContactFtsSearchWindow));
    const bool is270627 = strcmp(sites->build, "270627") == 0;
    const bool is270692 = strcmp(sites->build, "270692") == 0;
    const bool is270860 = strcmp(sites->build, "270860") == 0;
    const bool is270861 = strcmp(sites->build, "270861") == 0;
    if (is270627 || is270692 || is270860 || is270861) {
        entryWindow = reinterpret_cast<const uint8_t *>(search421);
        struct Probe {
            uintptr_t address;
            uint32_t words[8];
            NSString *label;
        };
        const uint32_t ctorW6 = is270861 ? 0xC176E800u : (is270860 ? 0x2086E800u : (is270627 ? 0x7126E800u : 0x5196E800u));
        const uint32_t ctorW7 = is270861 ? 0x570F028Cu : (is270860 ? 0x570F028Eu : (is270627 ? 0x570F026Du : 0x570F028Au));
        const uint32_t getHandleW4 = is270861 ? 0xDC7B3B05u : (is270860 ? 0xDDD5CB05u : (is270627 ? 0xAEBAAB05u : 0xCF10DB05u));
        const uint32_t getInnerW4 = is270861 ? 0x02DC519Cu : (is270860 ? 0x02DDAC2Cu : (is270627 ? 0x02AE910Cu : 0x02CEE73Cu));
        const Probe probes[] = {
            {ctorAddr, {0xE5894855, 0x56415741, 0x49535441, 0x8949D789, 0xFB8948F4, 0x000030BF,
                        ctorW6, ctorW7}, @"搜索结果构造"},
            {getHandleAddr, {0xE5894855, 0x48535641, 0x4860EC83, 0x8B48FB89,
                             getHandleW4, 0x008B4802, 0xE8458948, 0x10C68348}, @"WCDB Handle"},
            {getInnerAddr, {0xE5894855, 0x56415741, 0xEC834853, 0x058B4878,
                            getInnerW4, 0x48008B48, 0x48E04589, 0x00D0878B}, @"WCDB InnerHandle"},
            {handleDtorAddr, {0xE5894855, 0x48535641, 0x4810EC83, 0xC748FB89, 0x0000D087, 0, 0x45C74800, 0xE8}, @"WCDB Handle 析构"},
            {prepareAddr, {0xE5894855, 0x10EC8348, 0x4CC98949, 0xB9240489, 0x80, 0xE8C03145, 0xFFFFF8B4, 0x10C48348}, @"SQLite prepare"},
            {stepAddr, {0xE5894855, 0x56415741, 0x54415541, 0xEC834853, 0xFF854818, 0x02BA840F, 0x89490000, 0x3F8B4CFE}, @"SQLite step"},
            {finalizeAddr, {0xE5894855, 0x48535641, 0x4B74FF85, 0x48FE8949, 0x85481F8B, 0x484774DB, 0xE8187B8B, 0xFFFDBC90}, @"SQLite finalize"},
            {colInt64Addr, {0x74FF8548, 0x8948557B, 0x535641E5, 0x48F68941, 0x8B48FB89, 0x788B4807, 0xAC72E818, 0x8B48FFFD}, @"SQLite column_int64"},
            {colTextAddr, {0x0FFF8548, 0x00008084, 0x89485500, 0x535641E5, 0x48F68941, 0x8B48FB89, 0x788B4807, 0xABDEE818}, @"SQLite column_text"},
            {colBytesAddr, {0x0FFF8548, 0x00008084, 0x89485500, 0x535641E5, 0x48F68941, 0x8B48FB89, 0x788B4807, 0xAE3EE818}, @"SQLite column_bytes"},
        };
        if (!CheckX86Window(entryAddr, entryWindow, sizeof(search421), @"原始 ID 搜索入口", error)) return NO;
        for (const auto &probe : probes) {
            if (!CheckX86Window(probe.address, reinterpret_cast<const uint8_t *>(probe.words),
                                sizeof(probe.words), probe.label, error)) return NO;
        }
    } else if (!CheckX86Window(entryAddr, kX86ContactFtsSearchWindow,
                        sizeof(kX86ContactFtsSearchWindow), @"原始 ID 搜索入口", error) ||
        !CheckX86Window(ctorAddr, kX86ContactFtsItemCtorWindow,
                        sizeof(kX86ContactFtsItemCtorWindow), @"原始 ID 搜索结果构造入口", error) ||
        !CheckX86Window(getHandleAddr, kX86WcdbGetHandleWindow,
                        sizeof(kX86WcdbGetHandleWindow), @"原始 ID 搜索 WCDB Handle 入口", error) ||
        !CheckX86Window(getInnerAddr, kX86WcdbGetInnerHandleWindow,
                        sizeof(kX86WcdbGetInnerHandleWindow), @"原始 ID 搜索 WCDB InnerHandle 入口", error) ||
        !CheckX86Window(handleDtorAddr, kX86WcdbHandleDtorWindow,
                        sizeof(kX86WcdbHandleDtorWindow), @"原始 ID 搜索 WCDB Handle 析构入口", error) ||
        !CheckX86Window(prepareAddr, kX86SqlitePrepareV2Window,
                        sizeof(kX86SqlitePrepareV2Window), @"原始 ID 搜索 SQLite prepare 入口", error) ||
        !CheckX86Window(stepAddr, kX86SqliteStepWindow,
                        sizeof(kX86SqliteStepWindow), @"原始 ID 搜索 SQLite step 入口", error) ||
        !CheckX86Window(finalizeAddr, kX86SqliteFinalizeWindow,
                        sizeof(kX86SqliteFinalizeWindow), @"原始 ID 搜索 SQLite finalize 入口", error) ||
        !CheckX86Window(colInt64Addr, kX86SqliteColumnInt64Window,
                        sizeof(kX86SqliteColumnInt64Window), @"原始 ID 搜索 SQLite column_int64 入口", error) ||
        !CheckX86Window(colTextAddr, kX86SqliteColumnTextWindow,
                        sizeof(kX86SqliteColumnTextWindow), @"原始 ID 搜索 SQLite column_text 入口", error) ||
        !CheckX86Window(colBytesAddr, kX86SqliteColumnBytesWindow,
                        sizeof(kX86SqliteColumnBytesWindow), @"原始 ID 搜索 SQLite column_bytes 入口", error)) {
        return NO;
    }

    gFtsDbAPI.getHandle = reinterpret_cast<WcdbGetHandleFn>(getHandleAddr);
    gFtsDbAPI.getInnerHandle = reinterpret_cast<WcdbGetInnerHandleFn>(getInnerAddr);
    gFtsDbAPI.handleDtor = reinterpret_cast<WcdbHandleDtorFn>(handleDtorAddr);
    gFtsDbAPI.prepareV2 = reinterpret_cast<SqlitePrepareV2Fn>(prepareAddr);
    gFtsDbAPI.step = reinterpret_cast<SqliteStepFn>(stepAddr);
    gFtsDbAPI.finalize = reinterpret_cast<SqliteFinalizeFn>(finalizeAddr);
    gFtsDbAPI.columnInt64 = reinterpret_cast<SqliteColumnInt64Fn>(colInt64Addr);
    gFtsDbAPI.columnText = reinterpret_cast<SqliteColumnTextFn>(colTextAddr);
    gFtsDbAPI.columnBytes = reinterpret_cast<SqliteColumnBytesFn>(colBytesAddr);
    gItemCtor.store(reinterpret_cast<FTSContactItemCtorFn>(ctorAddr), std::memory_order_release);
    if (sites->caller2Start != 0 && sites->caller2End > sites->caller2Start) {
        gCaller2Start.store(slide + sites->caller2Start, std::memory_order_release);
        gCaller2End.store(slide + sites->caller2End, std::memory_order_release);
    } else {
        gCaller2Start.store(0, std::memory_order_release);
        gCaller2End.store(0, std::memory_order_release);
    }

    auto *entry = reinterpret_cast<uint8_t *>(entryAddr);
    if (!WCRX86HookInstall(&gX86Hook, entry,
                           entryWindow, sizeof(kX86ContactFtsSearchWindow),
                           kX86HookLength,
                           reinterpret_cast<void *>(&WCRSearchContactFtsHook), error)) {
        gCaller2Start.store(0, std::memory_order_release);
        gCaller2End.store(0, std::memory_order_release);
        gItemCtor.store(nullptr, std::memory_order_release);
        return NO;
    }

    gEntry = entry;
    gOriginal.store(gX86Hook.original<SearchContactFtsFn>(), std::memory_order_release);
    gInstalled.store(true, std::memory_order_release);
    AppendDiagLog("installed x86_64 hook on contact_fts (sync sqlite3)");
    return YES;
#else
    uint8_t *entry = reinterpret_cast<uint8_t *>(slide + profile->contactFtsSearchAddress);
    if (!CheckPrologue4(reinterpret_cast<uintptr_t>(entry), profile->contactFtsSearchPrologue)) {
        if (error) *error = IDSearchError(@"原始 ID 搜索入口字节不匹配");
        return NO;
    }

    uintptr_t ctorAddr = slide + profile->contactFtsItemCtorAddress;
    if (!CheckPrologue4(ctorAddr, profile->contactFtsItemCtorPrologue)) {
        if (error) *error = IDSearchError(@"原始 ID 搜索结果构造入口字节不匹配");
        return NO;
    }

    uintptr_t getHandleAddr = slide + profile->wcdbGetHandleAddress;
    uintptr_t getInnerAddr = slide + profile->wcdbGetInnerHandleAddress;
    uintptr_t handleDtorAddr = slide + profile->wcdbHandleDtorAddress;
    uintptr_t prepareAddr = slide + profile->sqlitePrepareV2Address;
    uintptr_t stepAddr = slide + profile->sqliteStepAddress;
    uintptr_t finalizeAddr = slide + profile->sqliteFinalizeAddress;
    uintptr_t colInt64Addr = slide + profile->sqliteColumnInt64Address;
    uintptr_t colTextAddr = slide + profile->sqliteColumnTextAddress;
    uintptr_t colBytesAddr = slide + profile->sqliteColumnBytesAddress;

    if (!CheckPrologue4(getHandleAddr, profile->wcdbGetHandlePrologue) ||
        !CheckPrologue4(getInnerAddr, profile->wcdbGetInnerHandlePrologue) ||
        !CheckPrologue4(handleDtorAddr, profile->wcdbHandleDtorPrologue) ||
        !CheckPrologue4(prepareAddr, profile->sqlitePrepareV2Prologue) ||
        !CheckPrologue4(stepAddr, profile->sqliteStepPrologue) ||
        !CheckPrologue4(finalizeAddr, profile->sqliteFinalizePrologue) ||
        !CheckPrologue4(colInt64Addr, profile->sqliteColumnInt64Prologue) ||
        !CheckPrologue4(colTextAddr, profile->sqliteColumnTextPrologue) ||
        !CheckPrologue4(colBytesAddr, profile->sqliteColumnBytesPrologue)) {
        if (error) *error = IDSearchError(@"原始 ID 搜索数据库查询入口字节不匹配");
        return NO;
    }

    void *trampoline = gTrampoline;
    if (!trampoline) {
        trampoline = mmap(nullptr, kTrampolineBytes, PROT_READ | PROT_WRITE,
                          MAP_ANON | MAP_PRIVATE, -1, 0);
        if (trampoline == MAP_FAILED) {
            if (error) *error = IDSearchError(@"无法分配原始 ID 搜索跳板");
            return NO;
        }
        uint8_t *trampolineBytes = static_cast<uint8_t *>(trampoline);
        memcpy(trampolineBytes, entry, kEntryBytes);
        uint32_t tail[2] = {0x58000050u, 0xD61F0200u};  // ldr x16, #8; br x16
        memcpy(trampolineBytes + kEntryBytes, tail, sizeof(tail));
        uint64_t continueAddress = reinterpret_cast<uint64_t>(entry) + kEntryBytes;
        memcpy(trampolineBytes + 24, &continueAddress, sizeof(continueAddress));
        sys_icache_invalidate(trampolineBytes, kTrampolineBytes);
        if (mprotect(trampoline, kTrampolineBytes, PROT_READ | PROT_EXEC) != 0) {
            munmap(trampoline, kTrampolineBytes);
            if (error) *error = IDSearchError(@"无法将原始 ID 搜索跳板设为可执行");
            return NO;
        }
    }

    uint8_t patch[kEntryBytes];
    uint32_t head[2] = {0x58000050u, 0xD61F0200u};  // ldr x16, #8; br x16
    memcpy(patch, head, sizeof(head));
    uint64_t hookAddress = reinterpret_cast<uint64_t>(&WCRSearchContactFtsHook);
    memcpy(patch + 8, &hookAddress, sizeof(hookAddress));

    memcpy(gSavedEntry, entry, kEntryBytes);
    gEntry = entry;
    gTrampoline = trampoline;
    gFtsDbAPI.getHandle = reinterpret_cast<WcdbGetHandleFn>(getHandleAddr);
    gFtsDbAPI.getInnerHandle = reinterpret_cast<WcdbGetInnerHandleFn>(getInnerAddr);
    gFtsDbAPI.handleDtor = reinterpret_cast<WcdbHandleDtorFn>(handleDtorAddr);
    gFtsDbAPI.prepareV2 = reinterpret_cast<SqlitePrepareV2Fn>(prepareAddr);
    gFtsDbAPI.step = reinterpret_cast<SqliteStepFn>(stepAddr);
    gFtsDbAPI.finalize = reinterpret_cast<SqliteFinalizeFn>(finalizeAddr);
    gFtsDbAPI.columnInt64 = reinterpret_cast<SqliteColumnInt64Fn>(colInt64Addr);
    gFtsDbAPI.columnText = reinterpret_cast<SqliteColumnTextFn>(colTextAddr);
    gFtsDbAPI.columnBytes = reinterpret_cast<SqliteColumnBytesFn>(colBytesAddr);
    gItemCtor.store(reinterpret_cast<FTSContactItemCtorFn>(ctorAddr), std::memory_order_release);
    gOriginal.store(reinterpret_cast<SearchContactFtsFn>(trampoline), std::memory_order_release);

    uintptr_t c2Start = 0;
    uintptr_t c2End = 0;
    if (profile->buildVersion) {
        if (strcmp(profile->buildVersion, "270692") == 0) {
            c2Start = slide + 0x25f7d14;
            c2End = slide + 0x25f81a8;
        } else if (strcmp(profile->buildVersion, "270860") == 0) {
            c2Start = slide + 0x2af7eb4;
            c2End = slide + 0x2af8348;
        } else if (strcmp(profile->buildVersion, "270861") == 0) {
            c2Start = slide + 0x2afaf34;
            c2End = slide + 0x2afb3c8;
        }
    }
    gCaller2Start.store(c2Start, std::memory_order_release);
    gCaller2End.store(c2End, std::memory_order_release);

    if (!WCRPatchCodeBytes(entry, patch, sizeof(patch), error)) {
        gCaller2Start.store(0, std::memory_order_release);
        gCaller2End.store(0, std::memory_order_release);
        gOriginal.store(nullptr, std::memory_order_release);
        gItemCtor.store(nullptr, std::memory_order_release);
        gEntry = nullptr;
        return NO;
    }

    gInstalled.store(true, std::memory_order_release);
    AppendDiagLog("installed hook on contact_fts (sync sqlite3)");
    return YES;
#endif
}

BOOL WCRIDSearchUninstall(NSError **error) {
    std::lock_guard<std::mutex> lock(gIDSearchMutex);
    if (!gInstalled.load(std::memory_order_acquire)) return YES;
    gInstalled.store(false, std::memory_order_release);
#if defined(__x86_64__)
    if (!WCRX86HookUninstall(&gX86Hook, error)) {
        gInstalled.store(true, std::memory_order_release);
        return NO;
    }
    gCaller2Start.store(0, std::memory_order_release);
    gCaller2End.store(0, std::memory_order_release);
    gEntry = nullptr;
    AppendDiagLog("uninstalled x86_64 hook on contact_fts");
    return YES;
#else
    if (gEntry && !WCRPatchCodeBytes(gEntry, gSavedEntry, kEntryBytes, error)) {
        gInstalled.store(true, std::memory_order_release);
        return NO;
    }
    gCaller2Start.store(0, std::memory_order_release);
    gCaller2End.store(0, std::memory_order_release);
    AppendDiagLog("uninstalled hook on contact_fts");
    return YES;
#endif
}

BOOL WCRIDSearchIsInstalled(void) {
    return gInstalled.load(std::memory_order_acquire) ? YES : NO;
}

void WCRIDSearchSetPostFilter(WCRIDSearchPostFilterFn filter) {
    gPostFilter.store(filter, std::memory_order_release);
}

void WCRIDSearchSetConcealPredicate(WCRIDSearchConcealPredicateFn predicate) {
    gConcealPredicate.store(predicate, std::memory_order_release);
}

void WCRIDSearchSetAppendIDMatchesEnabled(BOOL enabled) {
    gAppendEnabled.store(enabled ? true : false, std::memory_order_release);
}

BOOL WCRIDSearchQueryEligible(NSString *query) {
    if (!query.length) return NO;
    std::vector<std::string> tokens;
    return ParseQueryTokens(std::string(query.UTF8String ?: ""), tokens) ? YES : NO;
}

NSInteger WCRIDSearchMatchScore(NSString *username, NSString *query) {
    if (!username.length || !query.length) return 0;
    std::vector<std::string> tokens;
    if (!ParseQueryTokens(std::string(query.UTF8String ?: ""), tokens)) return 0;
    return MatchTokensInternal(std::string(username.UTF8String ?: ""), tokens, nullptr, nullptr);
}
