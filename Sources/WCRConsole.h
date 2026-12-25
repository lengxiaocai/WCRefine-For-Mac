#import <Foundation/Foundation.h>

// Only the main queue may enter the client's session services.
bool WCRConsoleSessionsReady();
bool WCRConsoleMarkRead(NSString *session);
bool WCRConsoleDeleteChat(NSString *session);
void WCRConsoleStart();
