#import "WCRPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const kWCRRedPacketPrivateKey;
FOUNDATION_EXPORT NSString *const kWCRRedPacketGroupKey;
FOUNDATION_EXPORT NSString *const kWCRTransferAccountKey;
FOUNDATION_EXPORT NSString *const kWCRTransferPrivateAccountKey;
FOUNDATION_EXPORT NSString *const kWCRTransferGroupAccountKey;

BOOL WCRAutoReceiveSupportsProfile(const WCRPatchProfile * _Nullable profile);
BOOL WCRTransferReceiveSupportsProfile(const WCRPatchProfile * _Nullable profile);
NSData * _Nullable WCRTransferAccountToken(void);
BOOL WCRAutoReceiveConfigure(const WCRPatchProfile * _Nullable profile, BOOL privatePackets,
                             BOOL groupPackets, NSData * _Nullable privateTransferAccount,
                             NSData * _Nullable groupTransferAccount,
                             NSError * _Nullable * _Nullable error);
void WCRAutoReceiveObserveFinalizedObject(const void *object, uint32_t mode);
NSString *WCRAutoReceiveStatus(BOOL transfer);

NS_ASSUME_NONNULL_END
