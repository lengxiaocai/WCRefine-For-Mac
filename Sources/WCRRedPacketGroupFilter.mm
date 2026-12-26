#import "WCRRedPacketGroupFilter.h"

#import "WCRConfigStore.h"
#import "WCRContactName.h"
#import "WCRGroupName.h"
#import "WCROriginalID.h"

#import <AppKit/AppKit.h>

NSString *const kWCRRedPacketGroupFilterModeKey = @"WCRefineMacAutoRedPacketGroupFilterMode";
NSString *const kWCRRedPacketGroupFilterSessionsKey = @"WCRefineMacAutoRedPacketGroupFilterSessions";
NSString *const WCRRedPacketGroupFilterDidChangeNotification = @"WCRefineMacRedPacketGroupFilterDidChange";

namespace {

constexpr NSUInteger kMaxGroupSessions = 256;
constexpr NSUInteger kMaxGroupIDLength = 128;

NSString *TrimmedString(id _Nullable value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

NSCharacterSet *GroupPrefixAllowedSet(void) {
    static NSCharacterSet *allowed = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        allowed = [NSCharacterSet characterSetWithCharactersInString:
            @"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-"];
    });
    return allowed;
}

BOOL IsValidGroupPrefix(NSString *prefix) {
    if (prefix.length == 0) return NO;
    return [prefix rangeOfCharacterFromSet:GroupPrefixAllowedSet().invertedSet].location == NSNotFound;
}

BOOL IsValidTrimmedGroupID(NSString *trimmed) {
    if (trimmed.length == 0 || trimmed.length > kMaxGroupIDLength) return NO;
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) {
        return NO;
    }
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location
        != NSNotFound) {
        return NO;
    }
    if ([trimmed hasSuffix:@"@im.chatroom"]) {
        NSString *prefix = [trimmed substringToIndex:trimmed.length - 12];
        return IsValidGroupPrefix(prefix);
    }
    if ([trimmed hasSuffix:@"@chatroom"]) {
        NSString *prefix = [trimmed substringToIndex:trimmed.length - 9];
        return IsValidGroupPrefix(prefix);
    }
    return NO;
}

WCRRedPacketGroupFilterMode SanitizeMode(NSInteger raw) {
    switch (raw) {
        case WCRRedPacketGroupFilterModeAll:
        case WCRRedPacketGroupFilterModeAllowList:
        case WCRRedPacketGroupFilterModeDenyList:
            return static_cast<WCRRedPacketGroupFilterMode>(raw);
        default:
            return WCRRedPacketGroupFilterModeAll;
    }
}

void PostFilterDidChangeNotification(void) {
    if ([NSThread isMainThread]) {
        [[NSNotificationCenter defaultCenter]
            postNotificationName:WCRRedPacketGroupFilterDidChangeNotification
                          object:nil];
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            [[NSNotificationCenter defaultCenter]
                postNotificationName:WCRRedPacketGroupFilterDidChangeNotification
                              object:nil];
        });
    }
}

}  // namespace

@protocol WCRRedPacketPrivateFriendBridgeLookup <NSObject>
+ (BOOL)shouldConcealUsername:(NSString *)username;
@end

static BOOL WCRConcealsPrivateFriend(NSString * _Nullable username) {
    if (username.length == 0) return NO;
    Class<WCRRedPacketPrivateFriendBridgeLookup> bridge =
        NSClassFromString(@"WCRPrivateFriendBridge");
    return bridge ? [bridge shouldConcealUsername:username] : NO;
}

static NSString *ResolveGroupTitle(NSString *groupID,
                                   NSDictionary<NSString *, id> * _Nullable record) {
    if ([record isKindOfClass:[NSDictionary class]]) {
        for (NSString *field in @[@"remark", @"nickname", @"groupNickname", @"alias"]) {
            NSString *candidate = TrimmedString(record[field]);
            if (candidate.length > 0 && ![candidate isEqualToString:groupID]) {
                return candidate;
            }
        }
    }
    NSString *liveTitle = TrimmedString(WCRGroupNameTitle(groupID));
    if (liveTitle.length > 0 && ![liveTitle isEqualToString:groupID]) {
        return liveTitle;
    }
    NSString *display = TrimmedString(WCRContactNameDisplay(groupID));
    if (display.length > 0) {
        return display;
    }
    return groupID;
}

BOOL WCRRedPacketGroupFilterValidGroupID(NSString * _Nullable sessionID) {
    if (![sessionID isKindOfClass:[NSString class]]) return NO;
    return IsValidTrimmedGroupID(TrimmedString(sessionID));
}

WCRRedPacketGroupFilterMode WCRRedPacketGroupFilterCurrentMode(void) {
    NSInteger raw = [[NSUserDefaults standardUserDefaults]
        integerForKey:kWCRRedPacketGroupFilterModeKey];
    return SanitizeMode(raw);
}

void WCRRedPacketGroupFilterSetMode(WCRRedPacketGroupFilterMode mode) {
    WCRRedPacketGroupFilterMode sanitized = SanitizeMode(mode);
    [[NSUserDefaults standardUserDefaults] setInteger:sanitized
                                               forKey:kWCRRedPacketGroupFilterModeKey];
    WCRConfigStoreBumpRevision();
    PostFilterDidChangeNotification();
}

NSArray<NSString *> *WCRRedPacketGroupFilterSessions(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kWCRRedPacketGroupFilterSessionsKey];
    if (![stored isKindOfClass:[NSArray class]]) return @[];

    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in (NSArray *)stored) {
        NSString *value = TrimmedString(item);
        if (!IsValidTrimmedGroupID(value) || [seen containsObject:value]) continue;
        [seen addObject:value];
        [result addObject:value];
        if (result.count >= kMaxGroupSessions) break;
    }
    return result;
}

NSUInteger WCRRedPacketGroupFilterVisibleSessionCount(void) {
    NSUInteger count = 0;
    for (NSString *session in WCRRedPacketGroupFilterSessions()) {
        if (!WCRConcealsPrivateFriend(session)) {
            count += 1;
        }
    }
    return count;
}

BOOL WCRRedPacketGroupFilterContainsSession(NSString * _Nullable sessionID) {
    NSString *value = TrimmedString(sessionID);
    if (!IsValidTrimmedGroupID(value)) return NO;
    return [WCRRedPacketGroupFilterSessions() containsObject:value];
}

BOOL WCRRedPacketGroupFilterSetSessionSelected(NSString *sessionID, BOOL selected) {
    NSString *value = TrimmedString(sessionID);
    if (!IsValidTrimmedGroupID(value)) return NO;

    NSMutableArray<NSString *> *rows = [WCRRedPacketGroupFilterSessions() mutableCopy];
    NSUInteger index = [rows indexOfObject:value];
    if (selected) {
        if (index != NSNotFound) return YES;
        if (rows.count >= kMaxGroupSessions) return NO;
        [rows addObject:value];
    } else {
        if (index == NSNotFound) return YES;
        [rows removeObjectAtIndex:index];
    }
    [[NSUserDefaults standardUserDefaults] setObject:rows
                                              forKey:kWCRRedPacketGroupFilterSessionsKey];
    WCRConfigStoreBumpRevision();
    PostFilterDidChangeNotification();
    return YES;
}

BOOL WCRRedPacketGroupFilterReplaceSessions(NSArray<NSString *> * _Nullable sessions) {
    NSMutableArray<NSString *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in sessions) {
        NSString *value = TrimmedString(item);
        if (!IsValidTrimmedGroupID(value) || [seen containsObject:value]) continue;
        if (rows.count >= kMaxGroupSessions) return NO;
        [seen addObject:value];
        [rows addObject:value];
    }
    [[NSUserDefaults standardUserDefaults] setObject:rows
                                              forKey:kWCRRedPacketGroupFilterSessionsKey];
    WCRConfigStoreBumpRevision();
    PostFilterDidChangeNotification();
    return YES;
}

void WCRRedPacketGroupFilterClearSessions(void) {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kWCRRedPacketGroupFilterSessionsKey];
    WCRConfigStoreBumpRevision();
    PostFilterDidChangeNotification();
}

BOOL WCRRedPacketGroupFilterAllowsSession(NSString * _Nullable sessionID) {
    NSString *value = TrimmedString(sessionID);
    if (!IsValidTrimmedGroupID(value)) return NO;

    switch (WCRRedPacketGroupFilterCurrentMode()) {
        case WCRRedPacketGroupFilterModeAll:
            return YES;
        case WCRRedPacketGroupFilterModeAllowList:
            return [WCRRedPacketGroupFilterSessions() containsObject:value];
        case WCRRedPacketGroupFilterModeDenyList:
            return ![WCRRedPacketGroupFilterSessions() containsObject:value];
    }
}

NSString *WCRRedPacketGroupFilterSummaryText(void) {
    NSUInteger count = WCRRedPacketGroupFilterVisibleSessionCount();
    switch (WCRRedPacketGroupFilterCurrentMode()) {
        case WCRRedPacketGroupFilterModeAll:
            return @"全部群聊";
        case WCRRedPacketGroupFilterModeAllowList:
            return [NSString stringWithFormat:@"仅指定群聊 (%lu)", (unsigned long)count];
        case WCRRedPacketGroupFilterModeDenyList:
            return [NSString stringWithFormat:@"排除指定群聊 (%lu)", (unsigned long)count];
    }
}

NSMutableArray<NSMutableDictionary<NSString *, id> *> *WCRRedPacketGroupFilterBuildPickerRows(
    NSArray<NSDictionary<NSString *, id> *> *recentSessions,
    NSArray<NSDictionary<NSString *, id> *> *records,
    NSArray<NSString *> *selectedSessions) {
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *known =
        [NSMutableDictionary dictionary];
    for (id item in records) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        NSDictionary<NSString *, id> *record = (NSDictionary<NSString *, id> *)item;
        NSString *who = TrimmedString(record[@"userName"]);
        if (!IsValidTrimmedGroupID(who) || WCRConcealsPrivateFriend(who)) continue;
        known[who] = record;
    }

    NSMutableSet<NSString *> *chosen = [NSMutableSet set];
    NSMutableArray<NSString *> *orderedSelected = [NSMutableArray array];
    for (id item in selectedSessions) {
        NSString *who = TrimmedString(item);
        if (!IsValidTrimmedGroupID(who) || WCRConcealsPrivateFriend(who)) continue;
        if ([chosen containsObject:who]) continue;
        [chosen addObject:who];
        [orderedSelected addObject:who];
    }

    NSMutableArray<NSMutableDictionary<NSString *, id> *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    void (^appendGroup)(NSString *) = ^(NSString *rawID) {
        NSString *who = TrimmedString(rawID);
        if (!IsValidTrimmedGroupID(who) || [seen containsObject:who]) return;
        if (WCRConcealsPrivateFriend(who)) return;
        NSDictionary<NSString *, id> *record = known[who];
        NSString *title = ResolveGroupTitle(who, record);
        NSMutableDictionary<NSString *, id> *row = [@{
            @"userName": who,
            @"title": title,
            @"selected": @([chosen containsObject:who]),
        } mutableCopy];
        if (record) {
            for (NSString *field in @[@"remark", @"nickname", @"groupNickname", @"alias"]) {
                NSString *fieldVal = TrimmedString(record[field]);
                if (fieldVal.length > 0) {
                    row[field] = fieldVal;
                }
            }
        }
        [rows addObject:row];
        [seen addObject:who];
    };

    for (NSString *who in orderedSelected) {
        appendGroup(who);
    }
    for (id item in recentSessions) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        appendGroup(((NSDictionary *)item)[@"value"]);
    }
    for (id item in records) {
        if (![item isKindOfClass:[NSDictionary class]]) continue;
        appendGroup(((NSDictionary *)item)[@"userName"]);
    }

    return rows;
}

@interface WCRRedPacketGroupFilterPickerController : NSObject
    <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSSegmentedControl *modeControl;
@property(nonatomic, strong) NSTextField *hintLabel;
@property(nonatomic, strong) NSSearchField *searchField;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) NSTextField *addField;
@property(nonatomic, strong) NSTextField *statusLabel;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary<NSString *, id> *> *rows;
@property(nonatomic, strong) NSMutableArray<NSMutableDictionary<NSString *, id> *> *visible;
@end

@implementation WCRRedPacketGroupFilterPickerController

- (WCRRedPacketGroupFilterMode)selectedMode {
    NSInteger segment = self.modeControl.selectedSegment;
    return SanitizeMode(segment);
}

- (void)present {
    if (!self.window) [self build];
    self.rows = WCRRedPacketGroupFilterBuildPickerRows(
        WCROriginalIDRecentSessions(),
        WCRContactNameRecords(),
        WCRRedPacketGroupFilterSessions());
    self.modeControl.selectedSegment = (NSInteger)WCRRedPacketGroupFilterCurrentMode();
    self.searchField.stringValue = @"";
    self.addField.stringValue = @"";
    [self updateHint];
    [self applyFilter];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)build {
    NSWindow *window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 640, 560)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.title = @"自动领取红包 · 群聊范围";
    window.releasedWhenClosed = NO;
    window.level = NSFloatingWindowLevel;
    self.window = window;

    self.modeControl = [NSSegmentedControl
        segmentedControlWithLabels:@[@"全部群聊", @"仅指定群聊", @"排除指定群聊"]
                      trackingMode:NSSegmentSwitchTrackingSelectOne
                            target:self
                            action:@selector(modeChanged:)];
    self.modeControl.frame = NSMakeRect(20, 516, 600, 28);
    self.modeControl.segmentDistribution = NSSegmentDistributionFillEqually;

    self.hintLabel = [NSTextField labelWithString:@""];
    self.hintLabel.frame = NSMakeRect(20, 468, 600, 40);
    self.hintLabel.font = [NSFont systemFontOfSize:12];
    self.hintLabel.textColor = [NSColor secondaryLabelColor];
    self.hintLabel.maximumNumberOfLines = 2;

    self.searchField = [[NSSearchField alloc] initWithFrame:NSMakeRect(20, 432, 600, 28)];
    self.searchField.placeholderString = @"搜索群名称或群 ID";
    self.searchField.delegate = self;
    self.searchField.target = self;
    self.searchField.action = @selector(searchChanged:);

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 148, 600, 276)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;

    NSTableView *table = [[NSTableView alloc] initWithFrame:scroll.bounds];
    NSTableColumn *check = [[NSTableColumn alloc] initWithIdentifier:@"selected"];
    check.title = @"勾选";
    check.width = 52;
    NSButtonCell *checkCell = [[NSButtonCell alloc] init];
    checkCell.buttonType = NSButtonTypeSwitch;
    checkCell.title = @"";
    check.dataCell = checkCell;
    [table addTableColumn:check];

    NSTableColumn *name = [[NSTableColumn alloc] initWithIdentifier:@"title"];
    name.title = @"群名称";
    name.width = 230;
    [table addTableColumn:name];

    NSTableColumn *who = [[NSTableColumn alloc] initWithIdentifier:@"userName"];
    who.title = @"群 ID";
    who.width = 296;
    [table addTableColumn:who];

    table.dataSource = self;
    table.delegate = self;
    table.headerView = [[NSTableHeaderView alloc] init];
    scroll.documentView = table;
    self.table = table;

    self.addField = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 108, 430, 24)];
    self.addField.placeholderString = @"手填群 ID，例如 12345678@chatroom 或 12345678@im.chatroom";
    NSButton *add = [NSButton buttonWithTitle:@"加入名单" target:self action:@selector(addGroup:)];
    add.frame = NSMakeRect(462, 104, 158, 30);

    self.statusLabel = [NSTextField labelWithString:@""];
    self.statusLabel.frame = NSMakeRect(20, 70, 600, 20);
    self.statusLabel.font = [NSFont systemFontOfSize:12];
    self.statusLabel.textColor = [NSColor secondaryLabelColor];

    NSButton *clear = [NSButton buttonWithTitle:@"清空勾选" target:self action:@selector(clearSelection:)];
    clear.frame = NSMakeRect(20, 20, 104, 32);

    NSButton *cancel = [NSButton buttonWithTitle:@"取消" target:self action:@selector(cancel:)];
    cancel.frame = NSMakeRect(430, 20, 88, 32);
    cancel.keyEquivalent = @"\033";

    NSButton *done = [NSButton buttonWithTitle:@"完成" target:self action:@selector(commit:)];
    done.frame = NSMakeRect(528, 20, 92, 32);
    done.keyEquivalent = @"\r";

    for (NSView *view in @[
        self.modeControl, self.hintLabel, self.searchField, scroll,
        self.addField, add, self.statusLabel, clear, cancel, done,
    ]) {
        [window.contentView addSubview:view];
    }
}

- (void)updateHint {
    switch ([self selectedMode]) {
        case WCRRedPacketGroupFilterModeAll:
            self.hintLabel.stringValue =
                @"当前模式为「全部群聊」：所有群聊的红包都会自动领取；下方勾选名单会保留，切换到白名单或黑名单时生效。";
            break;
        case WCRRedPacketGroupFilterModeAllowList:
            self.hintLabel.stringValue =
                @"当前模式为「仅指定群聊」：只自动领取下方已勾选群聊的红包；未勾选任何群聊时不会自动领取。";
            break;
        case WCRRedPacketGroupFilterModeDenyList:
            self.hintLabel.stringValue =
                @"当前模式为「排除指定群聊」：除下方已勾选群聊外，其余群聊的红包都会自动领取。";
            break;
    }
}

- (void)updateStatus {
    NSUInteger checkedCount = 0;
    for (NSDictionary *row in self.rows) {
        if ([row[@"selected"] boolValue]) checkedCount += 1;
    }
    self.statusLabel.stringValue = [NSString stringWithFormat:
        @"已勾选 %lu / %lu 个群聊（列表共 %lu 个，当前显示 %lu 个）",
        (unsigned long)checkedCount,
        (unsigned long)kMaxGroupSessions,
        (unsigned long)self.rows.count,
        (unsigned long)self.visible.count];
}

- (void)applyFilter {
    NSString *query = TrimmedString(self.searchField.stringValue).lowercaseString;
    self.visible = [NSMutableArray array];
    for (NSMutableDictionary<NSString *, id> *row in self.rows) {
        if (query.length == 0) {
            [self.visible addObject:row];
            continue;
        }
        NSString *title = [row[@"title"] lowercaseString] ?: @"";
        NSString *who = [row[@"userName"] lowercaseString] ?: @"";
        if ([title containsString:query] || [who containsString:query]) {
            [self.visible addObject:row];
        }
    }
    [self.table reloadData];
    [self updateStatus];
}

- (void)modeChanged:(id)sender {
    (void)sender;
    [self updateHint];
}

- (void)searchChanged:(id)sender {
    (void)sender;
    [self applyFilter];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == self.searchField) {
        [self applyFilter];
    }
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return (NSInteger)self.visible.count;
}

- (id)tableView:(NSTableView *)tableView
objectValueForTableColumn:(NSTableColumn *)column
            row:(NSInteger)row {
    (void)tableView;
    if (row < 0 || row >= (NSInteger)self.visible.count) return nil;
    return self.visible[(NSUInteger)row][column.identifier];
}

- (void)tableView:(NSTableView *)tableView
   setObjectValue:(id)object
   forTableColumn:(NSTableColumn *)column
              row:(NSInteger)row {
    (void)tableView;
    if (row < 0 || row >= (NSInteger)self.visible.count) return;
    if (![column.identifier isEqualToString:@"selected"]) return;
    self.visible[(NSUInteger)row][@"selected"] = @([object boolValue]);
    [self updateStatus];
}

- (BOOL)tableView:(NSTableView *)tableView
shouldEditTableColumn:(NSTableColumn *)column
              row:(NSInteger)row {
    (void)tableView;
    (void)row;
    return [column.identifier isEqualToString:@"selected"];
}

- (void)addGroup:(id)sender {
    (void)sender;
    NSString *who = TrimmedString(self.addField.stringValue);
    if (!WCRRedPacketGroupFilterValidGroupID(who)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"群 ID 无效";
        alert.informativeText =
            @"请输入以 @chatroom 或 @im.chatroom 结尾的有效群 ID，不含空格，最长 128 个字符。";
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }
    if (WCRConcealsPrivateFriend(who)) {
        self.addField.stringValue = @"";
        return;
    }
    for (NSMutableDictionary<NSString *, id> *row in self.rows) {
        if ([row[@"userName"] isEqualToString:who]) {
            row[@"selected"] = @YES;
            self.addField.stringValue = @"";
            [self applyFilter];
            return;
        }
    }
    NSString *title = ResolveGroupTitle(who, nil);
    [self.rows insertObject:[@{
        @"userName": who,
        @"title": title,
        @"selected": @YES,
    } mutableCopy] atIndex:0];
    self.addField.stringValue = @"";
    [self applyFilter];
}

- (void)clearSelection:(id)sender {
    (void)sender;
    for (NSMutableDictionary<NSString *, id> *row in self.rows) {
        row[@"selected"] = @NO;
    }
    [self.table reloadData];
    [self updateStatus];
}

- (void)cancel:(id)sender {
    (void)sender;
    [self.window orderOut:nil];
}

- (void)commit:(id)sender {
    (void)sender;
    NSMutableArray<NSString *> *chosen = [NSMutableArray array];
    for (NSDictionary *row in self.rows) {
        if (![row[@"selected"] boolValue]) continue;
        NSString *who = row[@"userName"];
        if (!WCRRedPacketGroupFilterValidGroupID(who) || [chosen containsObject:who]) continue;
        [chosen addObject:who];
    }
    if (chosen.count > kMaxGroupSessions) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"最多选择 256 个群聊";
        alert.informativeText = @"请先去掉多出来的勾选，再点完成。";
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }

    NSMutableArray<NSString *> *sessions = [NSMutableArray array];
    for (NSString *saved in WCRRedPacketGroupFilterSessions()) {
        if (!WCRRedPacketGroupFilterValidGroupID(saved) || !WCRConcealsPrivateFriend(saved)) {
            continue;
        }
        if ([sessions containsObject:saved]) continue;
        [sessions addObject:saved];
        if (sessions.count >= kMaxGroupSessions) break;
    }
    for (NSString *who in chosen) {
        if (sessions.count >= kMaxGroupSessions) break;
        if ([sessions containsObject:who]) continue;
        [sessions addObject:who];
    }

    if (!WCRRedPacketGroupFilterReplaceSessions(sessions)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"无法保存群聊名单";
        alert.informativeText = @"名单没有写入。请减少勾选后再试。";
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }
    WCRRedPacketGroupFilterSetMode([self selectedMode]);
    [self.window orderOut:nil];
}

@end

static WCRRedPacketGroupFilterPickerController *gRedPacketGroupFilterPicker;

void WCRRedPacketGroupFilterPresentPicker(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gRedPacketGroupFilterPicker) {
            gRedPacketGroupFilterPicker = [[WCRRedPacketGroupFilterPickerController alloc] init];
        }
        [gRedPacketGroupFilterPicker present];
    });
}
