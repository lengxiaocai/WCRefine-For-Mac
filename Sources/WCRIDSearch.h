#import "WCRPatchProfiles.h"

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL WCRIDSearchSupportsProfile(const WCRPatchProfile * _Nullable profile);
BOOL WCRIDSearchInstall(const WCRPatchProfile *profile, NSError **error);
BOOL WCRIDSearchUninstall(NSError **error);
BOOL WCRIDSearchIsInstalled(void);

/// Exposed for unit tests: returns YES if a query is eligible for raw wxid / group ID matching.
BOOL WCRIDSearchQueryEligible(NSString *query);

/// Exposed for unit tests: case-insensitive match score (0 = no match, 1 = substring, 2 = prefix, 3 = exact).
NSInteger WCRIDSearchMatchScore(NSString *username, NSString *query);

NS_ASSUME_NONNULL_END
