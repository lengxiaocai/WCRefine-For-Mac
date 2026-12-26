#import "WCRLeftover.h"

#import <AppKit/AppKit.h>
#import <pwd.h>
#import <unistd.h>

static NSString *const kWCRLeftoverErrorDomain = @"WCRefineMac.Leftover";
static NSString *const kWCROfficialBundleIdentifier = @"com.tencent.xinWeChat";
static NSString *const kWCRManagerBundleIdentifier = @"com.wcrefine.mac.manager";
static NSString *const kWCRShareHostBundleIdentifier = @"com.wcrefine.mac.sharehost";
static NSString *const kWCRPreferenceKeyPrefix = @"WCRefineMac";
static NSString *const kWCRLsregister =
    @"/System/Library/Frameworks/CoreServices.framework/Frameworks/"
    @"LaunchServices.framework/Support/lsregister";
static NSString *const kWCRPluginkit = @"/usr/bin/pluginkit";

static NSArray<NSString *> *LibraryFolders(void) {
    return @[
        @"Application Support",
        @"Caches",
        @"HTTPStorages",
        @"Logs",
        @"Preferences",
        @"Preferences/ByHost",
        @"Saved Application State",
        @"WebKit",
        @"Cookies",
        @"Application Scripts",
        @"Containers",
        @"Group Containers",
        @"LaunchAgents",
        @"LaunchDaemons",
        @"Receipts",
    ];
}

@implementation WCRLeftoverItem
@end

@implementation WCRLeftoverScanOptions
@end

NSString *WCRLeftoverRealHome(void) {
    struct passwd *entry = getpwuid(getuid());
    if (entry && entry->pw_dir) {
        return [NSString stringWithUTF8String:entry->pw_dir];
    }
    return NSHomeDirectory();
}

NSString *WCRLeftoverFormatSize(unsigned long long bytes) {
    if (bytes < 1024) return [NSString stringWithFormat:@"%llu 字节", bytes];
    if (bytes < 1024ull * 1024ull) return [NSString stringWithFormat:@"%.1f KB", bytes / 1024.0];
    if (bytes < 1024ull * 1024ull * 1024ull) {
        return [NSString stringWithFormat:@"%.1f MB", bytes / (1024.0 * 1024.0)];
    }
    return [NSString stringWithFormat:@"%.2f GB", bytes / (1024.0 * 1024.0 * 1024.0)];
}

static NSError *LeftoverError(NSString *message) {
    return [NSError errorWithDomain:kWCRLeftoverErrorDomain
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey : message ?: @"无法清理"}];
}

static BOOL IsTokenCharacter(unichar character) {
    return [[NSCharacterSet alphanumericCharacterSet] characterIsMember:character];
}

/// 文件名里要出现完整标识，前后不能再粘着字母或数字。
/// com.tencent.xinWeChat 因此不会命中 com.tencent.xinWeChat.WCRefineMulti2，
/// Multi2 也不会命中 Multi20。
static BOOL ContainsToken(NSString *filename, NSString *token) {
    if (token.length < 3 || filename.length == 0) return NO;
    NSString *haystack = filename.lowercaseString;
    NSString *needle = token.lowercaseString;
    NSRange search = NSMakeRange(0, haystack.length);
    while (search.length > 0) {
        NSRange found = [haystack rangeOfString:needle options:0 range:search];
        if (found.location == NSNotFound) return NO;
        BOOL beforeOK = found.location == 0 ||
            !IsTokenCharacter([haystack characterAtIndex:found.location - 1]);
        NSUInteger after = NSMaxRange(found);
        BOOL afterOK = after >= haystack.length || !IsTokenCharacter([haystack characterAtIndex:after]);
        if (beforeOK && afterOK) return YES;
        search.location = after;
        search.length = haystack.length - after;
    }
    return NO;
}

static BOOL IsDomainPrefix(NSString *part) {
    static NSSet<NSString *> *generic;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        generic = [NSSet setWithArray:@[
            @"app", @"biz", @"cloud", @"com", @"design", @"dev", @"edu", @"info",
            @"net", @"one", @"org", @"pro", @"studio", @"tech", @"xyz",
        ]];
    });
    NSString *lowered = part.lowercaseString;
    if (lowered.length == 2) {
        NSCharacterSet *letters = [NSCharacterSet letterCharacterSet];
        return [lowered rangeOfCharacterFromSet:letters.invertedSet].location == NSNotFound;
    }
    return [generic containsObject:lowered];
}

static NSString *BundleIdentifierFromName(NSString *name) {
    NSString *candidate = name;
    for (NSString *suffix in @[@".savedState", @".binarycookies", @".plist"]) {
        if ([candidate hasSuffix:suffix]) {
            candidate = [candidate substringToIndex:candidate.length - suffix.length];
        }
    }
    NSArray<NSString *> *parts = [candidate componentsSeparatedByString:@"."];
    NSString *last = parts.lastObject;
    if (last.length >= 32 && [last containsString:@"-"]) {
        candidate = [candidate substringToIndex:candidate.length - last.length - 1];
        parts = [candidate componentsSeparatedByString:@"."];
    }
    if (parts.count < 3 || [candidate containsString:@" "]) return nil;
    for (NSString *part in parts) {
        if (part.length == 0) return nil;
    }
    if (!IsDomainPrefix(parts.firstObject)) return nil;
    return candidate;
}

BOOL WCRLeftoverPathIsSafeToTrash(NSString *path) {
    if (path.length == 0 || [path isEqualToString:@"/"] || [path isEqualToString:NSHomeDirectory()]) {
        return NO;
    }
    if ([path containsString:kWCRManagerBundleIdentifier]) return NO;
    if ([path hasSuffix:@"/Containers/com.tencent.xinWeChat"] ||
        [path hasSuffix:@"/Group Containers/group.com.tencent.xinWeChat"] ||
        [path hasSuffix:@"/Preferences/com.tencent.xinWeChat.plist"]) {
        return NO;
    }
    if ([path containsString:@"/Containers/com.tencent.xinWeChat/"]) {
        return [path containsString:@"/WCRefine"] || [path containsString:kWCRPreferenceKeyPrefix];
    }
    return [path containsString:@"WCRefineMulti"] ||
        [path containsString:@"com.wcrefine.mac."] ||
        [path containsString:@"/WCRefine"] ||
        [path containsString:@".app.old-"] ||
        [path containsString:@".app.previous-"];
}

static unsigned long long AllocatedSize(NSURL *url) {
    NSNumber *total = nil;
    if ([url getResourceValue:&total forKey:NSURLTotalFileAllocatedSizeKey error:nil] && total) {
        return total.unsignedLongLongValue;
    }
    NSNumber *file = nil;
    if ([url getResourceValue:&file forKey:NSURLFileAllocatedSizeKey error:nil] && file) {
        return file.unsignedLongLongValue;
    }
    return 0;
}

static NSString *DisplayPath(NSString *path, NSString *home) {
    if (home.length > 0 && [path hasPrefix:home]) {
        return [@"~" stringByAppendingString:[path substringFromIndex:home.length]];
    }
    return path;
}

static BOOL FileExists(NSURL *url) {
    return url && [[NSFileManager defaultManager] fileExistsAtPath:url.path];
}

static BOOL WCRFolderContainsPrivateFriendFiles(NSString *directory, NSFileManager *files) {
    if (directory.length == 0) return NO;
    BOOL isDir = NO;
    if (![files fileExistsAtPath:directory isDirectory:&isDir] || !isDir) return NO;
    NSString *mainPlist = [directory stringByAppendingPathComponent:@"private-friends.plist"];
    if ([files fileExistsAtPath:mainPlist]) return YES;
    NSString *backupsDir = [directory stringByAppendingPathComponent:@"backups"];
    BOOL backupsIsDir = NO;
    if ([files fileExistsAtPath:backupsDir isDirectory:&backupsIsDir] && backupsIsDir) {
        NSArray<NSString *> *entries = [files contentsOfDirectoryAtPath:backupsDir error:nil];
        for (NSString *name in entries) {
            if ([name hasPrefix:@"private-friends-"] && [name hasSuffix:@".plist"]) {
                return YES;
            }
        }
    }
    return NO;
}

static BOOL WCRDirectoryContainsPrivateFriendConfig(NSString *path) {
    if (path.length == 0) return NO;
    NSFileManager *files = [NSFileManager defaultManager];
    NSArray<NSString *> *candidates = @[
        path,
        [path stringByAppendingPathComponent:@"WCRefine"],
        [path stringByAppendingPathComponent:@"Library/Application Support/WCRefine"],
        [path stringByAppendingPathComponent:@"Data/Library/Application Support/WCRefine"],
    ];
    for (NSString *candidate in candidates) {
        if (WCRFolderContainsPrivateFriendFiles(candidate, files)) return YES;
    }
    return NO;
}

static WCRLeftoverItem *MakeItem(NSString *identifier,
                                 NSString *title,
                                 NSURL *url,
                                 NSString *home,
                                 BOOL selected,
                                 BOOL preferenceKeysOnly,
                                 NSString *runningBundleIdentifier,
                                 BOOL quitsShareHelpers,
                                 NSString *detailPrefix) {
    if (!FileExists(url)) return nil;
    NSString *resolved = url.URLByResolvingSymlinksInPath.path ?: url.path;
    if (!preferenceKeysOnly && !WCRLeftoverPathIsSafeToTrash(resolved)) return nil;
    BOOL hasPrivateFriendConfig = !preferenceKeysOnly &&
        (WCRDirectoryContainsPrivateFriendConfig(url.path) ||
         WCRDirectoryContainsPrivateFriendConfig(resolved));
    WCRLeftoverItem *item = [[WCRLeftoverItem alloc] init];
    item.identifier = identifier;
    item.title = title;
    item.url = url;
    item.byteSize = preferenceKeysOnly ? 0 : AllocatedSize(url);
    item.containsPrivateFriendConfig = hasPrivateFriendConfig;
    item.selectedByDefault = hasPrivateFriendConfig ? NO : selected;
    item.preferenceKeysOnly = preferenceKeysOnly;
    item.runningBundleIdentifier = runningBundleIdentifier;
    item.quitsShareHelpers = quitsShareHelpers;
    NSString *path = DisplayPath(url.path, home);
    NSString *baseDetail = detailPrefix.length
        ? [NSString stringWithFormat:@"%@ · %@", detailPrefix, path]
        : [NSString stringWithFormat:@"%@ · %@", WCRLeftoverFormatSize(item.byteSize), path];
    item.detail = hasPrivateFriendConfig
        ? [NSString stringWithFormat:@"%@ · 含私密好友配置，默认不勾选以免误删", baseDetail]
        : baseDetail;
    return item;
}

static void AddItem(NSMutableDictionary<NSString *, WCRLeftoverItem *> *found, WCRLeftoverItem *item) {
    if (!item || found[item.identifier]) return;
    found[item.identifier] = item;
}

static NSString *MultiLabel(NSString *bundleIdentifier) {
    NSString *prefix = @"com.tencent.xinWeChat.WCRefineMulti";
    if ([bundleIdentifier hasPrefix:prefix]) {
        NSString *number = [bundleIdentifier substringFromIndex:prefix.length];
        if (number.length > 0 &&
            [number rangeOfCharacterFromSet:[NSCharacterSet decimalDigitCharacterSet].invertedSet].location == NSNotFound) {
            return [NSString stringWithFormat:@"多开 %@", number];
        }
    }
    return bundleIdentifier;
}

static NSString *KindTitle(NSString *prefix, NSString *folder) {
    if ([folder isEqualToString:@"Containers"] || [folder isEqualToString:@"Group Containers"]) {
        return [prefix stringByAppendingString:@"的容器"];
    }
    if ([folder hasPrefix:@"Preferences"]) return [prefix stringByAppendingString:@"的偏好"];
    if ([folder isEqualToString:@"Caches"]) return [prefix stringByAppendingString:@"的缓存"];
    if ([folder isEqualToString:@"Logs"]) return [prefix stringByAppendingString:@"的日志"];
    if ([folder isEqualToString:@"Saved Application State"]) return [prefix stringByAppendingString:@"的窗口状态"];
    if ([folder isEqualToString:@"LaunchAgents"] || [folder isEqualToString:@"LaunchDaemons"]) {
        return [prefix stringByAppendingString:@"的登录项"];
    }
    return [prefix stringByAppendingString:@"的残留"];
}

static void AddBundleMatches(NSMutableDictionary<NSString *, WCRLeftoverItem *> *found,
                             NSURL *home,
                             NSString *bundleIdentifier,
                             NSString *titlePrefix,
                             NSString *runningBundleIdentifier,
                             BOOL quitsShareHelpers) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *homePath = home.path;
    for (NSString *folder in LibraryFolders()) {
        NSURL *directory = [home URLByAppendingPathComponent:
            [@"Library" stringByAppendingPathComponent:folder]];
        NSArray<NSURL *> *children = [files contentsOfDirectoryAtURL:directory
                                          includingPropertiesForKeys:nil
                                                             options:0
                                                               error:nil];
        for (NSURL *child in children) {
            if (!ContainsToken(child.lastPathComponent, bundleIdentifier)) continue;
            NSString *identifier = [NSString stringWithFormat:@"bundle:%@:%@",
                bundleIdentifier, child.path];
            AddItem(found, MakeItem(identifier,
                                    KindTitle(titlePrefix, folder),
                                    child,
                                    homePath,
                                    YES,
                                    NO,
                                    runningBundleIdentifier,
                                    quitsShareHelpers,
                                    nil));
        }
    }
}

static BOOL PlistHasPreferenceKeys(NSURL *url) {
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfURL:url];
    if (![stored isKindOfClass:[NSDictionary class]]) return NO;
    for (id key in stored) {
        if ([key isKindOfClass:[NSString class]] &&
            [(NSString *)key hasPrefix:kWCRPreferenceKeyPrefix]) {
            return YES;
        }
    }
    return NO;
}

static void AddPreferenceKeyItem(NSMutableDictionary<NSString *, WCRLeftoverItem *> *found,
                                 NSURL *url,
                                 NSString *homePath) {
    if (!PlistHasPreferenceKeys(url)) return;
    NSString *identifier = [@"prefs:" stringByAppendingString:url.path];
    AddItem(found, MakeItem(identifier,
                            @"微信偏好里的 WCRefine 开关",
                            url,
                            homePath,
                            NO,
                            YES,
                            kWCROfficialBundleIdentifier,
                            NO,
                            @"只去掉 WCRefineMac 开头的键，文件留在原地"));
}

static void AddSharedWeChatPreferences(NSMutableDictionary<NSString *, WCRLeftoverItem *> *found,
                                       NSURL *home) {
    NSString *homePath = home.path;
    NSFileManager *files = [NSFileManager defaultManager];
    NSArray<NSString *> *directories = @[
        @"Library/Preferences",
        @"Library/Preferences/ByHost",
        @"Library/Containers/com.tencent.xinWeChat/Data/Library/Preferences",
        @"Library/Containers/com.tencent.xinWeChat/Data/Library/Preferences/ByHost",
    ];
    for (NSString *relative in directories) {
        NSURL *directory = [home URLByAppendingPathComponent:relative];
        if ([relative hasSuffix:@"/Preferences"]) {
            AddPreferenceKeyItem(found,
                [directory URLByAppendingPathComponent:@"com.tencent.xinWeChat.plist"],
                homePath);
            continue;
        }
        NSArray<NSURL *> *children = [files contentsOfDirectoryAtURL:directory
                                          includingPropertiesForKeys:nil
                                                             options:0
                                                               error:nil];
        for (NSURL *child in children) {
            NSString *bundleIdentifier = BundleIdentifierFromName(child.lastPathComponent);
            if (![bundleIdentifier isEqualToString:kWCROfficialBundleIdentifier]) continue;
            AddPreferenceKeyItem(found, child, homePath);
        }
    }
}

static BOOL IsManagerBundle(NSString *bundleIdentifier) {
    return [bundleIdentifier isEqualToString:kWCRManagerBundleIdentifier] ||
        [bundleIdentifier hasPrefix:[kWCRManagerBundleIdentifier stringByAppendingString:@"."]];
}

static BOOL IsOurShareBundle(NSString *bundleIdentifier) {
    if (IsManagerBundle(bundleIdentifier)) return NO;
    return [bundleIdentifier isEqualToString:kWCRShareHostBundleIdentifier] ||
        [bundleIdentifier hasPrefix:@"com.wcrefine.mac."];
}

static void AddShareNamespace(NSMutableDictionary<NSString *, WCRLeftoverItem *> *found, NSURL *home) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *homePath = home.path;
    for (NSString *folder in LibraryFolders()) {
        NSURL *directory = [home URLByAppendingPathComponent:
            [@"Library" stringByAppendingPathComponent:folder]];
        NSArray<NSURL *> *children = [files contentsOfDirectoryAtURL:directory
                                          includingPropertiesForKeys:nil
                                                             options:0
                                                               error:nil];
        for (NSURL *child in children) {
            NSString *bundleIdentifier = BundleIdentifierFromName(child.lastPathComponent);
            if (!IsOurShareBundle(bundleIdentifier)) continue;
            NSString *title = @"其他应用扩展的残留";
            if ([folder isEqualToString:@"Containers"] || [folder isEqualToString:@"Group Containers"]) {
                title = @"其他应用扩展的容器";
            } else if ([folder hasPrefix:@"Preferences"]) {
                title = @"其他应用扩展的偏好";
            } else if ([folder isEqualToString:@"Caches"]) {
                title = @"其他应用扩展的缓存";
            } else if ([folder isEqualToString:@"Logs"]) {
                title = @"其他应用扩展的日志";
            }
            AddItem(found, MakeItem([NSString stringWithFormat:@"share:%@", child.path],
                                    title,
                                    child,
                                    homePath,
                                    YES,
                                    NO,
                                    bundleIdentifier,
                                    YES,
                                    nil));
        }
    }
}

static void AddLegacyBackups(NSMutableDictionary<NSString *, WCRLeftoverItem *> *found,
                             NSURL *applications,
                             NSString *homePath) {
    NSArray<NSURL *> *children = [[NSFileManager defaultManager]
        contentsOfDirectoryAtURL:applications
      includingPropertiesForKeys:nil
                         options:0
                           error:nil];
    for (NSURL *child in children) {
        NSString *name = child.lastPathComponent;
        if (![name containsString:@"WCRefine-WeChat"]) continue;
        if (![name containsString:@".app.old-"] && ![name containsString:@".app.previous-"]) continue;
        AddItem(found, MakeItem([@"backup:" stringByAppendingString:name],
                                @"旧版本备份",
                                child,
                                homePath,
                                YES,
                                NO,
                                nil,
                                NO,
                                nil));
    }
}

NSArray<WCRLeftoverItem *> *WCRLeftoverScan(WCRLeftoverScanOptions *options) {
    NSURL *home = options.homeDirectory;
    NSURL *applications = options.applicationsDirectory;
    if (!home || !applications) return @[];
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *homePath = home.path;

    BOOL mainInstalled = [files fileExistsAtPath:
        [applications URLByAppendingPathComponent:@"WCRefine-WeChat.app"].path];
    NSMutableSet<NSString *> *installedMulti = [NSMutableSet set];
    for (NSUInteger number = 2; number <= 99; ++number) {
        NSString *name = [NSString stringWithFormat:@"WCRefine-WeChat-%lu.app", (unsigned long)number];
        if (![files fileExistsAtPath:[applications URLByAppendingPathComponent:name].path]) continue;
        [installedMulti addObject:[NSString stringWithFormat:@"com.tencent.xinWeChat.WCRefineMulti%lu",
                                   (unsigned long)number]];
    }
    BOOL anyEnhanced = mainInstalled || installedMulti.count > 0;
    BOOL fullScan = options.onlyBundleIdentifier.length == 0;

    NSMutableDictionary<NSString *, WCRLeftoverItem *> *found = [NSMutableDictionary dictionary];
    if (fullScan) AddLegacyBackups(found, applications, homePath);

    // 增强副本还在时，这些目录仍会被写。参照「还在使用的文件不要列出来」。
    if (!anyEnhanced) {
        AddItem(found, MakeItem(@"support",
                                @"其他应用扩展和中转文件",
                                [home URLByAppendingPathComponent:@"Library/Application Support/WCRefine"],
                                homePath,
                                YES,
                                NO,
                                nil,
                                YES,
                                nil));
        AddItem(found, MakeItem(@"logs",
                                @"诊断日志",
                                [home URLByAppendingPathComponent:@"Library/Logs/WCRefine"],
                                homePath,
                                YES,
                                NO,
                                nil,
                                NO,
                                nil));
        if (!mainInstalled) {
            NSURL *library = [home URLByAppendingPathComponent:
                @"Library/Containers/com.tencent.xinWeChat/Data/Library"];
            // 和原版微信共用容器。目录本身是我们的，但原版还在时默认不勾。
            BOOL selectShared = !options.officialWeChatInstalled;
            AddItem(found, MakeItem(@"wechat-support",
                                    @"增强副本留在微信容器里的数据",
                                    [library URLByAppendingPathComponent:@"Application Support/WCRefine"],
                                    homePath,
                                    selectShared,
                                    NO,
                                    kWCROfficialBundleIdentifier,
                                    NO,
                                    nil));
            AddItem(found, MakeItem(@"wechat-logs",
                                    @"增强副本留在微信容器里的日志",
                                    [library URLByAppendingPathComponent:@"Logs/WCRefine"],
                                    homePath,
                                    selectShared,
                                    NO,
                                    kWCROfficialBundleIdentifier,
                                    NO,
                                    nil));
            AddSharedWeChatPreferences(found, home);
        }
        AddShareNamespace(found, home);
    }

    for (NSUInteger number = 2; number <= 99; ++number) {
        NSString *bundleIdentifier = [NSString stringWithFormat:
            @"com.tencent.xinWeChat.WCRefineMulti%lu", (unsigned long)number];
        if (!fullScan && ![bundleIdentifier isEqualToString:options.onlyBundleIdentifier]) continue;
        if ([installedMulti containsObject:bundleIdentifier]) continue;
        AddBundleMatches(found,
                         home,
                         bundleIdentifier,
                         MultiLabel(bundleIdentifier),
                         bundleIdentifier,
                         NO);
    }

    return [found.allValues sortedArrayUsingComparator:^NSComparisonResult(WCRLeftoverItem *lhs,
                                                                           WCRLeftoverItem *rhs) {
        if (lhs.selectedByDefault != rhs.selectedByDefault) {
            return lhs.selectedByDefault ? NSOrderedAscending : NSOrderedDescending;
        }
        if (lhs.byteSize != rhs.byteSize) {
            return lhs.byteSize > rhs.byteSize ? NSOrderedAscending : NSOrderedDescending;
        }
        return [lhs.title compare:rhs.title];
    }];
}

BOOL WCRLeftoverRemovePreferenceKeys(NSURL *plistURL, NSError **error) {
    if (![plistURL.pathExtension isEqualToString:@"plist"] ||
        ![[NSFileManager defaultManager] fileExistsAtPath:plistURL.path]) {
        if (error) *error = LeftoverError(@"找不到要修改的偏好文件");
        return NO;
    }
    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfURL:plistURL options:0 error:&readError];
    NSPropertyListFormat format = NSPropertyListXMLFormat_v1_0;
    id stored = data.length == 0 ? nil : [NSPropertyListSerialization propertyListWithData:data
                                                                                  options:NSPropertyListMutableContainers
                                                                                   format:&format
                                                                                    error:&readError];
    if (![stored isKindOfClass:[NSMutableDictionary class]]) {
        if (error) *error = LeftoverError(@"打不开这份偏好");
        return NO;
    }
    NSMutableArray<NSString *> *removed = [NSMutableArray array];
    for (id key in [stored copy]) {
        if ([key isKindOfClass:[NSString class]] &&
            [(NSString *)key hasPrefix:kWCRPreferenceKeyPrefix]) {
            [removed addObject:key];
        }
    }
    if (removed.count == 0) return YES;
    [stored removeObjectsForKeys:removed];
    NSData *updated = [NSPropertyListSerialization dataWithPropertyList:stored
                                                                 format:format
                                                                options:0
                                                                  error:&readError];
    if (!updated || ![updated writeToURL:plistURL options:NSDataWritingAtomic error:&readError]) {
        if (error) *error = LeftoverError(readError.localizedDescription ?: @"没能写回偏好文件");
        return NO;
    }
    return YES;
}

static void RunTool(NSString *launchPath, NSArray<NSString *> *arguments) {
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:launchPath]) return;
    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:launchPath];
    task.arguments = arguments ?: @[];
    task.standardOutput = [NSPipe pipe];
    task.standardError = [NSPipe pipe];
    @try {
        [task launch];
        [task waitUntilExit];
    } @catch (NSException *exception) {
        (void)exception;
    }
}

static BOOL IsOurBundle(NSURL *url) {
    if ([url.lastPathComponent containsString:@"WCRefine"]) return YES;
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:
        [url URLByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *bundleIdentifier = info[@"CFBundleIdentifier"];
    return [bundleIdentifier isKindOfClass:[NSString class]] &&
        [bundleIdentifier hasPrefix:@"com.wcrefine."];
}

static void UnregisterOne(NSURL *url) {
    if (!IsOurBundle(url)) return;
    NSString *extension = url.pathExtension.lowercaseString;
    if ([extension isEqualToString:@"appex"]) {
        RunTool(kWCRPluginkit, @[@"-r", url.path]);
        return;
    }
    if ([extension isEqualToString:@"app"]) {
        RunTool(kWCRLsregister, @[@"-u", url.path]);
        NSURL *appex = [url URLByAppendingPathComponent:@"Contents/PlugIns/WCRefineShare.appex"];
        if ([[NSFileManager defaultManager] fileExistsAtPath:appex.path]) {
            RunTool(kWCRPluginkit, @[@"-r", appex.path]);
        }
    }
}

void WCRLeftoverUnregister(NSURL *url) {
    if (!FileExists(url)) return;
    NSString *extension = url.pathExtension.lowercaseString;
    if ([extension isEqualToString:@"app"] || [extension isEqualToString:@"appex"]) {
        UnregisterOne(url);
        return;
    }
    NSString *path = url.path;
    if (![path containsString:@"com.wcrefine.mac."] && ![path containsString:@"/WCRefine"]) return;
    NSDirectoryEnumerator *enumerator = [[NSFileManager defaultManager]
        enumeratorAtURL:url
        includingPropertiesForKeys:nil
                           options:NSDirectoryEnumerationSkipsPackageDescendants
                      errorHandler:nil];
    for (NSURL *child in enumerator) {
        NSString *childExtension = child.pathExtension.lowercaseString;
        if ([childExtension isEqualToString:@"app"] || [childExtension isEqualToString:@"appex"]) {
            UnregisterOne(child);
        }
    }
}

NSArray<WCRLeftoverItem *> *WCRLeftoverConfirm(NSArray<WCRLeftoverItem *> *items,
                                               NSString *message,
                                               NSString *informative) {
    if (items.count == 0) return @[];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = message ?: @"清理本地残留？";
    alert.informativeText = informative ?: @"";
    [alert addButtonWithTitle:@"清理"];
    [alert addButtonWithTitle:@"取消"];

    CGFloat width = 460;
    CGFloat rowHeight = 48;
    CGFloat height = MIN(items.count * rowHeight, 320);
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, width, height)];
    scroll.hasVerticalScroller = YES;
    scroll.autohidesScrollers = YES;
    scroll.drawsBackground = NO;
    NSView *document = [[NSView alloc] initWithFrame:
        NSMakeRect(0, 0, width - 24, items.count * rowHeight)];
    NSMutableArray<NSButton *> *boxes = [NSMutableArray array];
    [items enumerateObjectsUsingBlock:^(WCRLeftoverItem *item, NSUInteger index, BOOL *stop) {
        (void)stop;
        CGFloat y = document.frame.size.height - rowHeight * (index + 1);
        NSButton *box = [NSButton checkboxWithTitle:item.title target:nil action:nil];
        box.translatesAutoresizingMaskIntoConstraints = YES;
        box.frame = NSMakeRect(0, y + 18, width - 32, 22);
        box.state = item.selectedByDefault ? NSControlStateValueOn : NSControlStateValueOff;
        box.toolTip = item.detail;
        [document addSubview:box];
        [boxes addObject:box];
        NSTextField *detail = [NSTextField labelWithString:item.detail ?: @""];
        detail.translatesAutoresizingMaskIntoConstraints = YES;
        detail.frame = NSMakeRect(20, y + 2, width - 52, 16);
        detail.font = [NSFont systemFontOfSize:11];
        detail.textColor = [NSColor secondaryLabelColor];
        detail.lineBreakMode = NSLineBreakByTruncatingMiddle;
        [document addSubview:detail];
    }];
    scroll.documentView = document;
    alert.accessoryView = scroll;
    if ([alert runModal] != NSAlertFirstButtonReturn) return nil;

    NSMutableArray<WCRLeftoverItem *> *chosen = [NSMutableArray array];
    [boxes enumerateObjectsUsingBlock:^(NSButton *box, NSUInteger index, BOOL *stop) {
        (void)stop;
        if (box.state == NSControlStateValueOn) [chosen addObject:items[index]];
    }];
    return chosen;
}

BOOL WCRLeftoverTrash(WCRLeftoverItem *item, NSError **error) {
    if (item.preferenceKeysOnly) return WCRLeftoverRemovePreferenceKeys(item.url, error);
    if (!item.url) {
        if (error) *error = LeftoverError(@"没有要清理的路径");
        return NO;
    }
    NSString *resolved = item.url.URLByResolvingSymlinksInPath.path ?: item.url.path;
    if (!WCRLeftoverPathIsSafeToTrash(resolved)) {
        if (error) *error = LeftoverError(@"这个路径可能属于微信本身，已留下");
        return NO;
    }
    WCRLeftoverUnregister(item.url);
    return [[NSFileManager defaultManager] trashItemAtURL:item.url
                                         resultingItemURL:nil
                                                    error:error];
}
