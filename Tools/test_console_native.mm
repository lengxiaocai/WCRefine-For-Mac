// Offline integration fixture. This executable never loads WeChat.
#import "../Sources/WCRConsole.mm"
#include <cassert>

const WCRPatchProfile *WCRCurrentProcessProfile(NSError **) { return nullptr; }
bool WCRConsoleSessionsReady() { return true; }
bool WCRConsoleImagesReady() { return true; }
bool WCRConsoleLoadImage(NSString *session, uint64_t serverID,
                         bool (^current)(void), void (^finish)(uint8_t)) {
    if (![session isEqual:@"123@chatroom"] || serverID < 7199254740993123457ULL || serverID > 7199254740993123459ULL) return false;
    dispatch_async(dispatch_get_main_queue(), ^{
        assert(current());
        finish(serverID == 7199254740993123457ULL ? WCRImageOriginal : serverID == 7199254740993123458ULL ? WCRImageStandard : WCRImageCached);
    });
    return true;
}
bool WCRConsoleForwardMedia(NSString *source, uint64_t serverID, uint32_t type, NSString *recipient,
                            bool (^current)(void), void (^finish)(uint8_t)) {
    if (![source isEqual:@"inbox@weclaw"] || ![recipient isEqual:@"wxid_peer"] ||
        serverID != 7199254740993123457ULL) return false;
    dispatch_async(dispatch_get_main_queue(), ^{
        assert(current());
        finish(type == 49 ? (uint8_t)WCRTextUnconfirmed : (uint8_t)WCRMediaSubmitted);
    });
    return true;
}
BOOL WCRConsoleTextReady() { return YES; }
bool WCRConsoleMarkRead(NSString *session) { return [session isEqual:@"123@chatroom"]; }
bool WCRConsoleDeleteChat(NSString *session) { return [session isEqual:@"wxid_peer"]; }
WCRTextResult WCRConsoleSubmitText(NSString *session, NSString *text) {
    if ([session isEqual:@"inbox@weclaw"] && [text hasPrefix:@"WCR-"]) return WCRTextSubmitted;
    if ([text isEqual:@"未确认"]) return WCRTextUnconfirmed;
    if ([text isEqual:@"未就绪"]) return WCRTextUnavailable;
    return [session isEqual:@"wxid_peer"] && [text isEqual:@"「小叶：消息」\n好的"] ? WCRTextSubmitted : WCRTextTarget;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        assert(argc == 3);
        int fd = open(argv[1], O_RDONLY);
        assert(fd >= 0 && [OpenAccount() isEqual:@"wxid_self"]);
        auto source = Start(@(argv[2]));
        assert(source);
        puts("ready");
        fflush(stdout);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
            getchar();
            dispatch_async(dispatch_get_main_queue(), ^{ CFRunLoopStop(CFRunLoopGetMain()); });
        });
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 15, false);
        dispatch_source_cancel(source);
        close(fd);
    }
}
