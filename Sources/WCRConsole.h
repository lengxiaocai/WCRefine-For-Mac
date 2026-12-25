#import <Foundation/Foundation.h>

// Only the main queue may enter the client's session services.
bool WCRConsoleSessionsReady();
bool WCRConsoleMarkRead(NSString *session);
bool WCRConsoleDeleteChat(NSString *session);
bool WCRConsoleImagesReady();
enum : uint8_t { WCRImageOriginal = 8, WCRImageStandard = 16, WCRImageCached = 32 };
bool WCRConsoleLoadImage(NSString *session, uint32_t created, uint32_t localID,
                         bool (^current)(void), void (^finish)(uint8_t));
void WCRConsoleStart();
