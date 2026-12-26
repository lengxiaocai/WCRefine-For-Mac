#import "WCRTransferGroupFilter.h"

#import "WCRConfigStore.h"
#import "WCRContactName.h"
#import "WCRGroupName.h"
#import "WCROriginalID.h"

#import <AppKit/AppKit.h>

NSString *const kWCRTransferGroupFilterModeKey = @"WCRefineMacAutoTransferGroupFilterMode";
NSString *const kWCRTransferGroupFilterSessionsKey = @"WCRefineMacAutoTransferGroupFilterSessions";
NSString *const WCRTransferGroupFilterDidChangeNotification =
    @"WCRefineMacTransferGroupFilterDidChange";

static const NSUInteger kMaxGroupFilterSessions = 256;
static const NSUInteger kMaxGroupIDLength = 128;

@protocol WCRTransferGroupPrivateFriendBridgeLookup <NSObject>
+ (BOOL)shouldConcealUsername:(NSString *)username;
@end

static BOOL WCRConcealsPrivateFriend(NSString *username) {
    if (!username.length) return NO;
    Class<WCRTransferGroupPrivateFriendBridgeLookup> bridge =
        NSClassFromString(@"WCRPrivateFriendBridge");
    return bridge ? [bridge shouldConcealUsername:username] : NO;
}

static NSString *TrimmedString(id _Nullable value) {
    if (![value isKindOfClass:[NSString class]]) return @"";
    return [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]] ?: @"";
}

static BOOL ValidGroupPrefix(NSString *prefix) {
    if (prefix.length == 0) return NO;
    for (NSUInteger i = 0; i < prefix.length; ++i) {
        unichar c = [prefix characterAtIndex:i];
        BOOL ok = (c >= 'A' && c <= 'Z') ||
                  (c >= 'a' && c <= 'z') ||
                  (c >= '0' && c <= '9') ||
                  c == '_' || c == '-';
        if (!ok) return NO;
    }
    return YES;
}

static WCRTransferGroupFilterMode NormalizeMode(NSInteger raw) {
    switch (raw) {
        case WCRTransferGroupFilterModeAllowList:
            return WCRTransferGroupFilterModeAllowList;
        case WCRTransferGroupFilterModeDenyList:
            return WCRTransferGroupFilterModeDenyList;
        case WCRTransferGroupFilterModeAll:
        default:
            return WCRTransferGroupFilterModeAll;
    }
}

static void NotifyFilterDidChange(void) {
    WCRConfigStoreBumpRevision();
    void (^post)(void) = ^{
        [[NSNotificationCenter defaultCenter]
            postNotificationName:WCRTransferGroupFilterDidChangeNotification
                          object:nil];
    };
    if ([NSThread isMainThread]) {
        post();
    } else {
        dispatch_async(dispatch_get_main_queue(), post);
    }
}

static NSString *TitleFromRecord(NSString *groupID,
                                 NSDictionary<NSString *, id> * _Nullable record) {
    if (![record isKindOfClass:[NSDictionary class]]) return @"";
    for (NSString *field in @[@"remark", @"nickname", @"groupNickname", @"alias"]) {
        NSString *text = TrimmedString(record[field]);
        if (text.length > 0 && ![text isEqualToString:groupID]) return text;
    }
    return @"";
}

static NSString *ResolveDisplayTitle(NSString *groupID, NSString * _Nullable existingTitle) {
    NSString *current = TrimmedString(existingTitle);
    if (current.length > 0 && ![current isEqualToString:groupID]) {
        return current;
    }
    NSString *live = TrimmedString(WCRGroupNameTitle(groupID));
    if (live.length > 0 && ![live isEqualToString:groupID]) {
        return live;
    }
    NSString *cached = TrimmedString(WCRContactNameDisplay(groupID));
    if (cached.length > 0 && ![cached isEqualToString:groupID]) {
        return cached;
    }
    return groupID;
}

BOOL WCRTransferGroupFilterValidGroupID(NSString * _Nullable sessionID) {
    if (![sessionID isKindOfClass:[NSString class]]) return NO;
    NSString *trimmed = TrimmedString(sessionID);
    if (trimmed.length == 0 || trimmed.length > kMaxGroupIDLength) return NO;
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet controlCharacterSet]].location != NSNotFound) {
        return NO;
    }
    if ([trimmed rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
        return NO;
    }
    if ([trimmed hasSuffix:@"@im.chatroom"]) {
        NSString *prefix = [trimmed substringToIndex:trimmed.length - 12];
        return ValidGroupPrefix(prefix);
    }
    if ([trimmed hasSuffix:@"@chatroom"]) {
        NSString *prefix = [trimmed substringToIndex:trimmed.length - 9];
        return ValidGroupPrefix(prefix);
    }
    return NO;
}

WCRTransferGroupFilterMode WCRTransferGroupFilterCurrentMode(void) {
    NSInteger raw = [[NSUserDefaults standardUserDefaults]
        integerForKey:kWCRTransferGroupFilterModeKey];
    return NormalizeMode(raw);
}

void WCRTransferGroupFilterSetMode(WCRTransferGroupFilterMode mode) {
    WCRTransferGroupFilterMode normalized = NormalizeMode((NSInteger)mode);
    [[NSUserDefaults standardUserDefaults] setInteger:(NSInteger)normalized
                                               forKey:kWCRTransferGroupFilterModeKey];
    NotifyFilterDidChange();
}

NSArray<NSString *> *WCRTransferGroupFilterSessions(void) {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kWCRTransferGroupFilterSessionsKey];
    if (![stored isKindOfClass:[NSArray class]]) return @[];

    NSMutableArray<NSString *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id item in (NSArray *)stored) {
        NSString *value = TrimmedString(item);
        if (!WCRTransferGroupFilterValidGroupID(value) || [seen containsObject:value]) continue;
        [seen addObject:value];
        [result addObject:value];
        if (result.count >= kMaxGroupFilterSessions) break;
    }
    return [result copy];
}

NSUInteger WCRTransferGroupFilterVisibleSessionCount(void) {
    NSUInteger count = 0;
    for (NSString *session in WCRTransferGroupFilterSessions()) {
        if (!WCRConcealsPrivateFriend(session)) {
            ++count;
        }
    }
    return count;
}

BOOL WCRTransferGroupFilterContainsSession(NSString * _Nullable sessionID) {
    NSString *value = TrimmedString(sessionID);
    if (!WCRTransferGroupFilterValidGroupID(value)) return NO;
    return [WCRTransferGroupFilterSessions() containsObject:value];
}

BOOL WCRTransferGroupFilterSetSessionSelected(NSString *sessionID, BOOL selected) {
    NSString *value = TrimmedString(sessionID);
    if (!WCRTransferGroupFilterValidGroupID(value)) return NO;

    NSMutableArray<NSString *> *rows = [WCRTransferGroupFilterSessions() mutableCopy];
    NSUInteger index = [rows indexOfObject:value];
    if (selected) {
        if (index != NSNotFound) return YES;
        if (rows.count >= kMaxGroupFilterSessions) return NO;
        [rows addObject:value];
    } else {
        if (index == NSNotFound) return YES;
        [rows removeObjectAtIndex:index];
    }
    [[NSUserDefaults standardUserDefaults] setObject:rows
                                              forKey:kWCRTransferGroupFilterSessionsKey];
    NotifyFilterDidChange();
    return YES;
}

BOOL WCRTransferGroupFilterReplaceSessions(NSArray<NSString *> * _Nullable sessions) {
    NSMutableArray<NSString *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    if ([sessions isKindOfClass:[NSArray class]]) {
        for (id item in sessions) {
            NSString *value = TrimmedString(item);
            if (!WCRTransferGroupFilterValidGroupID(value) || [seen containsObject:value]) continue;
            if (rows.count >= kMaxGroupFilterSessions) return NO;
            [seen addObject:value];
            [rows addObject:value];
        }
    }
    [[NSUserDefaults standardUserDefaults] setObject:rows
                                              forKey:kWCRTransferGroupFilterSessionsKey];
    NotifyFilterDidChange();
    return YES;
}

void WCRTransferGroupFilterClearSessions(void) {
    [[NSUserDefaults standardUserDefaults] removeObjectForKey:kWCRTransferGroupFilterSessionsKey];
    NotifyFilterDidChange();
}

BOOL WCRTransferGroupFilterAllowsSession(NSString * _Nullable sessionID) {
    NSString *trimmed = TrimmedString(sessionID);
    if (!WCRTransferGroupFilterValidGroupID(trimmed)) return NO;
    switch (WCRTransferGroupFilterCurrentMode()) {
        case WCRTransferGroupFilterModeAllowList:
            return [WCRTransferGroupFilterSessions() containsObject:trimmed];
        case WCRTransferGroupFilterModeDenyList:
            return ![WCRTransferGroupFilterSessions() containsObject:trimmed];
        case WCRTransferGroupFilterModeAll:
        default:
            return YES;
    }
}

NSString *WCRTransferGroupFilterSummaryText(void) {
    NSUInteger count = WCRTransferGroupFilterVisibleSessionCount();
    switch (WCRTransferGroupFilterCurrentMode()) {
        case WCRTransferGroupFilterModeAllowList:
            return [NSString stringWithFormat:@"仅指定群聊 (%lu)", (unsigned long)count];
        case WCRTransferGroupFilterModeDenyList:
            return [NSString stringWithFormat:@"排除指定群聊 (%lu)", (unsigned long)count];
        case WCRTransferGroupFilterModeAll:
        default:
            return @"全部群聊";
    }
}

NSMutableArray<NSMutableDictionary<NSString *, id> *> *WCRTransferGroupFilterBuildPickerRows(
    NSArray<NSDictionary<NSString *, id> *> *recentSessions,
    NSArray<NSDictionary<NSString *, id> *> *records,
    NSArray<NSString *> *selectedSessions) {
    NSMutableDictionary<NSString *, NSDictionary<NSString *, id> *> *known =
        [NSMutableDictionary dictionary];
    if ([records isKindOfClass:[NSArray class]]) {
        for (id item in records) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary<NSString *, id> *record = (NSDictionary<NSString *, id> *)item;
            NSString *who = TrimmedString(record[@"userName"]);
            if (!WCRTransferGroupFilterValidGroupID(who)) continue;
            if (WCRConcealsPrivateFriend(who)) continue;
            if (!known[who]) {
                known[who] = record;
            }
        }
    }

    NSMutableSet<NSString *> *chosen = [NSMutableSet set];
    NSMutableArray<NSString *> *orderedSelected = [NSMutableArray array];
    if ([selectedSessions isKindOfClass:[NSArray class]]) {
        for (id item in selectedSessions) {
            NSString *who = TrimmedString(item);
            if (!WCRTransferGroupFilterValidGroupID(who)) continue;
            if (WCRConcealsPrivateFriend(who)) continue;
            if (![chosen containsObject:who]) {
                [chosen addObject:who];
                [orderedSelected addObject:who];
            }
        }
    }

    NSMutableArray<NSMutableDictionary<NSString *, id> *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    void (^addRow)(NSString *) = ^(NSString *rawUserName) {
        NSString *who = TrimmedString(rawUserName);
        if (!WCRTransferGroupFilterValidGroupID(who) || [seen containsObject:who]) return;
        if (WCRConcealsPrivateFriend(who)) return;
        NSDictionary<NSString *, id> *record = known[who];
        NSMutableDictionary<NSString *, id> *row = [NSMutableDictionary dictionary];
        row[@"userName"] = who;
        for (NSString *field in @[@"remark", @"nickname", @"groupNickname", @"alias"]) {
            NSString *text = TrimmedString(record[field]);
            if (text.length > 0) row[field] = text;
        }
        NSString *title = TitleFromRecord(who, record);
        row[@"title"] = title.length > 0 ? title : who;
        row[@"selected"] = @([chosen containsObject:who]);
        [rows addObject:row];
        [seen addObject:who];
    };

    for (NSString *who in orderedSelected) {
        addRow(who);
    }

    if ([recentSessions isKindOfClass:[NSArray class]]) {
        for (id item in recentSessions) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary<NSString *, id> *session = (NSDictionary<NSString *, id> *)item;
            addRow(session[@"value"]);
        }
    }

    if ([records isKindOfClass:[NSArray class]]) {
        for (id item in records) {
            if (![item isKindOfClass:[NSDictionary class]]) continue;
            NSDictionary<NSString *, id> *record = (NSDictionary<NSString *, id> *)item;
            addRow(record[@"userName"]);
        }
    }

    return rows;
}

@interface WCRTransferGroupFilterPickerController
    : NSObject <NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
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

@implementation WCRTransferGroupFilterPickerController

- (void)present {
    if (!self.window) [self build];

    NSMutableArray<NSMutableDictionary<NSString *, id> *> *rows =
        WCRTransferGroupFilterBuildPickerRows(WCROriginalIDRecentSessions(),
                                              WCRContactNameRecords(),
                                              WCRTransferGroupFilterSessions());
    for (NSMutableDictionary<NSString *, id> *row in rows) {
        NSString *who = row[@"userName"];
        row[@"title"] = ResolveDisplayTitle(who, row[@"title"]);
    }
    self.rows = rows;
    self.modeControl.selectedSegment = (NSInteger)WCRTransferGroupFilterCurrentMode();
    self.searchField.stringValue = @"";
    self.addField.stringValue = @"";
    [self updateHintForMode:[self selectedMode]];
    [self applyFilter];
    [self updateStatus];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)build {
    NSWindow *window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 640, 560)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                    backing:NSBackingStoreBuffered
                      defer:NO];
    window.title = @"自动接收转账 · 群聊范围";
    window.releasedWhenClosed = NO;
    window.level = NSFloatingWindowLevel;
    self.window = window;

    NSSegmentedControl *modeControl = [NSSegmentedControl
        segmentedControlWithLabels:@[@"全部群聊", @"仅指定群聊", @"排除指定群聊"]
                      trackingMode:NSSegmentSwitchTrackingSelectOne
                            target:self
                            action:@selector(modeChanged:)];
    modeControl.frame = NSMakeRect(20, 512, 600, 28);
    modeControl.segmentDistribution = NSSegmentDistributionFillEqually;
    self.modeControl = modeControl;

    NSTextField *hint = [NSTextField labelWithString:@""];
    hint.frame = NSMakeRect(20, 464, 600, 40);
    hint.font = [NSFont systemFontOfSize:12];
    hint.textColor = [NSColor secondaryLabelColor];
    hint.maximumNumberOfLines = 2;
    hint.lineBreakMode = NSLineBreakByWordWrapping;
    self.hintLabel = hint;

    self.searchField = [[NSSearchField alloc] initWithFrame:NSMakeRect(20, 428, 600, 28)];
    self.searchField.placeholderString = @"搜索群名称或群 ID";
    self.searchField.delegate = self;
    self.searchField.target = self;
    self.searchField.action = @selector(searchChanged:);

    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(20, 148, 600, 270)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    NSTableView *table = [[NSTableView alloc] initWithFrame:scroll.bounds];

    NSTableColumn *check = [[NSTableColumn alloc] initWithIdentifier:@"selected"];
    check.title = @"选择";
    check.width = 48;
    NSButtonCell *checkCell = [[NSButtonCell alloc] init];
    checkCell.buttonType = NSButtonTypeSwitch;
    checkCell.title = @"";
    check.dataCell = checkCell;
    [table addTableColumn:check];

    NSTableColumn *name = [[NSTableColumn alloc] initWithIdentifier:@"title"];
    name.title = @"群名称";
    name.width = 240;
    [table addTableColumn:name];

    NSTableColumn *who = [[NSTableColumn alloc] initWithIdentifier:@"userName"];
    who.title = @"群 ID";
    who.width = 290;
    [table addTableColumn:who];

    table.dataSource = self;
    table.delegate = self;
    table.headerView = [[NSTableHeaderView alloc] init];
    scroll.documentView = table;
    self.table = table;

    self.addField = [[NSTextField alloc] initWithFrame:NSMakeRect(20, 106, 440, 24)];
    self.addField.placeholderString = @"手填群 ID，例如 123456@chatroom 或 123456@im.chatroom";
    NSButton *add = [NSButton buttonWithTitle:@"加入名单" target:self action:@selector(addGroup:)];
    add.frame = NSMakeRect(472, 102, 148, 30);

    NSTextField *status = [NSTextField labelWithString:@""];
    status.frame = NSMakeRect(20, 68, 600, 20);
    status.font = [NSFont systemFontOfSize:12];
    status.textColor = [NSColor secondaryLabelColor];
    self.statusLabel = status;

    NSButton *clear = [NSButton buttonWithTitle:@"清空勾选" target:self action:@selector(clearAll:)];
    clear.frame = NSMakeRect(20, 20, 100, 32);

    NSButton *cancel = [NSButton buttonWithTitle:@"取消" target:self action:@selector(cancel:)];
    cancel.frame = NSMakeRect(430, 20, 88, 32);
    cancel.keyEquivalent = @"\033";

    NSButton *done = [NSButton buttonWithTitle:@"完成" target:self action:@selector(commit:)];
    done.frame = NSMakeRect(528, 20, 92, 32);
    done.keyEquivalent = @"\r";

    for (NSView *view in @[modeControl, hint, self.searchField, scroll, self.addField, add,
                           status, clear, cancel, done]) {
        [window.contentView addSubview:view];
    }
}

- (WCRTransferGroupFilterMode)selectedMode {
    return NormalizeMode(self.modeControl.selectedSegment);
}

- (void)updateHintForMode:(WCRTransferGroupFilterMode)mode {
    switch (mode) {
        case WCRTransferGroupFilterModeAllowList:
            self.hintLabel.stringValue =
                @"仅对下方勾选的群聊自动接收转账；名单为空时，所有群聊均不自动接收。名单来自最近会话与已记录群聊，不读取微信数据库。";
            break;
        case WCRTransferGroupFilterModeDenyList:
            self.hintLabel.stringValue =
                @"排除下方勾选的群聊，其余群聊均自动接收转账。名单来自最近会话与已记录群聊，不读取微信数据库。";
            break;
        case WCRTransferGroupFilterModeAll:
        default:
            self.hintLabel.stringValue =
                @"对全部群聊自动接收转账。下方勾选名单会保留，切换到「仅指定群聊」或「排除指定群聊」后生效。";
            break;
    }
}

- (void)updateStatus {
    NSUInteger count = 0;
    for (NSDictionary<NSString *, id> *row in self.rows) {
        if ([row[@"selected"] boolValue]) ++count;
    }
    self.statusLabel.stringValue = [NSString stringWithFormat:
        @"已勾选 %lu / %lu 个群聊（列表共 %lu 个，当前显示 %lu 个）",
        (unsigned long)count,
        (unsigned long)kMaxGroupFilterSessions,
        (unsigned long)self.rows.count,
        (unsigned long)self.visible.count];
}

- (void)modeChanged:(id)sender {
    (void)sender;
    [self updateHintForMode:[self selectedMode]];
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

- (void)searchChanged:(id)sender {
    (void)sender;
    [self applyFilter];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    if (notification.object == self.searchField) [self applyFilter];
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
    if (!WCRTransferGroupFilterValidGroupID(who)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"群 ID 无效";
        alert.informativeText =
            @"需要以 @chatroom 或 @im.chatroom 结尾的群聊 ID，前缀仅含字母、数字、下划线或连字符，最长 128 个字符。";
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
            [self updateStatus];
            return;
        }
    }
    NSString *title = ResolveDisplayTitle(who, nil);
    [self.rows insertObject:[@{
        @"userName": who,
        @"title": title,
        @"selected": @YES,
    } mutableCopy] atIndex:0];
    self.addField.stringValue = @"";
    [self applyFilter];
    [self updateStatus];
}

- (void)clearAll:(id)sender {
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
    for (NSDictionary<NSString *, id> *row in self.rows) {
        if (![row[@"selected"] boolValue]) continue;
        NSString *who = row[@"userName"];
        if (!WCRTransferGroupFilterValidGroupID(who) || [chosen containsObject:who]) continue;
        [chosen addObject:who];
    }
    if (chosen.count > kMaxGroupFilterSessions) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"最多选择 256 个群聊";
        alert.informativeText = @"先取消多出来的勾选，再点完成。";
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }

    NSMutableArray<NSString *> *sessions = [NSMutableArray array];
    for (NSString *saved in WCRTransferGroupFilterSessions()) {
        if (!WCRTransferGroupFilterValidGroupID(saved) || !WCRConcealsPrivateFriend(saved)) {
            continue;
        }
        if ([sessions containsObject:saved]) continue;
        [sessions addObject:saved];
        if (sessions.count >= kMaxGroupFilterSessions) break;
    }
    for (NSString *who in chosen) {
        if (sessions.count >= kMaxGroupFilterSessions) break;
        if ([sessions containsObject:who]) continue;
        [sessions addObject:who];
    }

    if (!WCRTransferGroupFilterReplaceSessions(sessions)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.messageText = @"无法保存群聊名单";
        alert.informativeText = @"名单没有写入。请减少勾选后再试。";
        [alert beginSheetModalForWindow:self.window completionHandler:nil];
        return;
    }
    WCRTransferGroupFilterSetMode([self selectedMode]);
    [self.window orderOut:nil];
}

@end

static WCRTransferGroupFilterPickerController *gTransferGroupFilterPicker;

void WCRTransferGroupFilterPresentPicker(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!gTransferGroupFilterPicker) {
            gTransferGroupFilterPicker = [[WCRTransferGroupFilterPickerController alloc] init];
        }
        [gTransferGroupFilterPicker present];
    });
}
