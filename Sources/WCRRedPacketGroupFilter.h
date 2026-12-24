#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, WCRRedPacketGroupFilterMode) {
    WCRRedPacketGroupFilterModeAll = 0,
    WCRRedPacketGroupFilterModeAllowList = 1,
    WCRRedPacketGroupFilterModeDenyList = 2,
};

FOUNDATION_EXPORT NSString *const kWCRRedPacketGroupFilterModeKey;      // @"WCRefineMacAutoRedPacketGroupFilterMode"
FOUNDATION_EXPORT NSString *const kWCRRedPacketGroupFilterSessionsKey;  // @"WCRefineMacAutoRedPacketGroupFilterSessions"
FOUNDATION_EXPORT NSString *const WCRRedPacketGroupFilterDidChangeNotification; // @"WCRefineMacRedPacketGroupFilterDidChange"

BOOL WCRRedPacketGroupFilterValidGroupID(NSString * _Nullable sessionID);
WCRRedPacketGroupFilterMode WCRRedPacketGroupFilterCurrentMode(void);
void WCRRedPacketGroupFilterSetMode(WCRRedPacketGroupFilterMode mode);

NSArray<NSString *> *WCRRedPacketGroupFilterSessions(void);
NSUInteger WCRRedPacketGroupFilterVisibleSessionCount(void);
BOOL WCRRedPacketGroupFilterContainsSession(NSString * _Nullable sessionID);
BOOL WCRRedPacketGroupFilterSetSessionSelected(NSString *sessionID, BOOL selected);
BOOL WCRRedPacketGroupFilterReplaceSessions(NSArray<NSString *> * _Nullable sessions);
void WCRRedPacketGroupFilterClearSessions(void);

BOOL WCRRedPacketGroupFilterAllowsSession(NSString * _Nullable sessionID);
NSString *WCRRedPacketGroupFilterSummaryText(void);

void WCRRedPacketGroupFilterPresentPicker(void);

NSMutableArray<NSMutableDictionary<NSString *, id> *> *WCRRedPacketGroupFilterBuildPickerRows(
    NSArray<NSDictionary<NSString *, id> *> *recentSessions,
    NSArray<NSDictionary<NSString *, id> *> *records,
    NSArray<NSString *> *selectedSessions);

NS_ASSUME_NONNULL_END
