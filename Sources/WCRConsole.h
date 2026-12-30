#import <Foundation/Foundation.h>

// Only the main queue may enter the client's session services.
bool WCRConsoleSessionsReady();
bool WCRConsoleMarkRead(NSString *session);
bool WCRConsoleDeleteChat(NSString *session);
bool WCRConsoleImagesReady();
enum : uint8_t { WCRImageOriginal = 8, WCRImageStandard = 16, WCRImageCached = 32 };
bool WCRConsoleLoadImage(NSString *session, uint64_t serverID,
                         bool (^current)(void), void (^finish)(uint8_t));
// Only a synced attachment can be forwarded. Never accept local paths over IPC.
enum : uint8_t { WCRMediaSubmitted = 16 };
bool WCRConsoleForwardMedia(NSString *source, uint64_t serverID, uint32_t type, NSString *recipient,
                            bool (^current)(void), void (^finish)(uint8_t));
void WCRConsoleStart();
