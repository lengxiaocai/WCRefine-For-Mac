#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WCRTransferGroupFilterMode) {
    WCRTransferGroupFilterModeAll = 0,
    WCRTransferGroupFilterModeAllowList = 1,
    WCRTransferGroupFilterModeDenyList = 2,
};

FOUNDATION_EXPORT NSString *const kWCRTransferGroupFilterModeKey;      // @"WCRefineMacAutoTransferGroupFilterMode"
FOUNDATION_EXPORT NSString *const kWCRTransferGroupFilterSessionsKey;  // @"WCRefineMacAutoTransferGroupFilterSessions"
FOUNDATION_EXPORT NSString *const WCRTransferGroupFilterDidChangeNotification; // @"WCRefineMacTransferGroupFilterDidChange"

BOOL WCRTransferGroupFilterValidGroupID(NSString * _Nullable sessionID);
WCRTransferGroupFilterMode WCRTransferGroupFilterCurrentMode(void);
void WCRTransferGroupFilterSetMode(WCRTransferGroupFilterMode mode);

NSArray<NSString *> *WCRTransferGroupFilterSessions(void);
NSUInteger WCRTransferGroupFilterVisibleSessionCount(void);
BOOL WCRTransferGroupFilterContainsSession(NSString * _Nullable sessionID);
BOOL WCRTransferGroupFilterSetSessionSelected(NSString *sessionID, BOOL selected);
BOOL WCRTransferGroupFilterReplaceSessions(NSArray<NSString *> * _Nullable sessions);
void WCRTransferGroupFilterClearSessions(void);

BOOL WCRTransferGroupFilterAllowsSession(NSString * _Nullable sessionID);
NSString *WCRTransferGroupFilterSummaryText(void);

void WCRTransferGroupFilterPresentPicker(void);

NSMutableArray<NSMutableDictionary<NSString *, id> *> *WCRTransferGroupFilterBuildPickerRows(
    NSArray<NSDictionary<NSString *, id> *> *recentSessions,
    NSArray<NSDictionary<NSString *, id> *> *records,
    NSArray<NSString *> *selectedSessions);

NS_ASSUME_NONNULL_END
