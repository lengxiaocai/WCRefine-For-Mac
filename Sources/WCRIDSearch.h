#import "WCRPatchProfiles.h"

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

BOOL WCRIDSearchSupportsProfile(const WCRPatchProfile * _Nullable profile);
BOOL WCRIDSearchInstall(const WCRPatchProfile *profile, NSError **error);
BOOL WCRIDSearchUninstall(NSError **error);
BOOL WCRIDSearchIsInstalled(void);

typedef void (*WCRIDSearchPostFilterFn)(void *ftsContactListPtr);
typedef BOOL (*WCRIDSearchConcealPredicateFn)(const char *data, size_t length);

/// Registers an optional post-filter invoked on the returned std::list<FTSContactItem>
/// for BOTH isPinyin==0 and isPinyin==1, AFTER raw ID match appending.
void WCRIDSearchSetPostFilter(WCRIDSearchPostFilterFn _Nullable filter);

/// Registers an optional predicate invoked on candidate raw usernames in AppendIDMatches
/// BEFORE querying SQLite or logging diagnostic output. Returning YES skips the candidate.
void WCRIDSearchSetConcealPredicate(WCRIDSearchConcealPredicateFn _Nullable predicate);

/// Controls whether AppendIDMatches runs when WCRIDSearch is installed
/// (allows Private Friend filtering to share the single search_contact_fts hook
/// even when the user's ID Search switch is OFF). Default YES.
void WCRIDSearchSetAppendIDMatchesEnabled(BOOL enabled);

/// Exposed for unit tests: returns YES if a query is eligible for raw wxid / group ID matching.
BOOL WCRIDSearchQueryEligible(NSString *query);

/// Exposed for unit tests: case-insensitive match score (0 = no match, 1 = substring, 2 = prefix, 3 = exact).
NSInteger WCRIDSearchMatchScore(NSString *username, NSString *query);

NS_ASSUME_NONNULL_END
