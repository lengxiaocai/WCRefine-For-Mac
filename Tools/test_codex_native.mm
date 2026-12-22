// Standalone offline test. Compile without the WeChat plugin or any native hooks.
#import "../Sources/WCRCodexReply.mm"
#include <cassert>

NSString *WCRCurrentReplyAccount() { return @"owner"; }
const WCRPatchProfile *WCRCurrentProcessProfile(NSError **) { return nullptr; }
BOOL WCRRecallNotifyPrepare(NSError **) { return YES; }
static int submissions;
BOOL WCRRecallNotifySendTextToSession(NSString *target, NSString *text) {
    assert([target isEqual:@"12345@chatroom"] && [text isEqual:@"[AI] ok"]);
    ++submissions;
    return YES;
}

int main() {
    @autoreleasepool {
        int listener = socket(AF_INET, SOCK_STREAM, 0);
        sockaddr_in address{};
        address.sin_family = AF_INET;
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        assert(bind(listener, (sockaddr *)&address, sizeof(address)) == 0);
        socklen_t size = sizeof(address);
        getsockname(listener, (sockaddr *)&address, &size);
        assert(listen(listener, 2) == 0);
        NSString *key = @"12345678901234567890123456789012";
        pairing = @[@(ntohs(address.sin_port)).stringValue, key, key];
        account = @"owner";
        targetID = @"12345@chatroom";
        seen = [NSMutableSet set];
        active.store(1);
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT,0), ^{
            for (int i = 0; i < 2; ++i) {
                int fd = accept(listener, nullptr, nullptr);
                assert(fd >= 0);
                FILE *stream = fdopen(fd, "r+");
                fprintf(stream, "%s\n",key.UTF8String);
                fflush(stream);
                char line[2048];
                assert(fgets(line,sizeof(line),stream) && !strncmp(line,key.UTF8String,32));
                assert(fgets(line,sizeof(line),stream));
                NSDictionary *event = [NSJSONSerialization JSONObjectWithData:
                    [NSData dataWithBytes:line length:strlen(line)] options:0 error:nil];
                assert([event[@"message"] isEqual:@"hello"]);
                if (i) dispatch_sync(dispatch_get_main_queue(), ^{ active.store(0); });
                send(fd, "ok", 2, 0);
                fclose(stream);
            }
            close(listener);
        });
        auto emit = [](int n, const char *sender, const char *msg) {
            WCRCodexObserve(1,1,n,time(nullptr),"12345@chatroom","owner",sender,msg);
        };
        emit(1,"owner","ignore");
        emit(2,"member","[AI] ignore");
        WCRCodexObserve(1,1,6,time(nullptr),"99999@chatroom","owner","member","ignore");
        WCRCodexObserve(1,1,7,time(nullptr),"12345@chatroom","another","member","ignore");
        emit(3,"member","member:\nhello");
        emit(3,"member","hello");
        NSDate *end = [NSDate dateWithTimeIntervalSinceNow:3];
        while (!submissions && end.timeIntervalSinceNow > 0)
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        assert(submissions == 1 && seen.count == 1);
        emit(4,"member","hello");
        while (active.load() && end.timeIntervalSinceNow > 0)
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        dispatch_sync(Worker(), ^{});
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
        assert(active.load() == 0 && submissions == 1);
        if ([QueryRoom() isEqual:@"12345@chatroom"]) {
            WCRQueryObserve(1,100,"99999@chatroom","owner","u","wrong room");
            WCRQueryObserve(2,101,"12345@chatroom","other","u","wrong owner");
            WCRQueryObserve(3,102,"12345@chatroom","owner","u","u:\n测试");
            WCRQueryObserve(3,102,"12345@chatroom","owner","u","duplicate");
            WCRQueryObserve(4,103,"owner","12345@chatroom","","reply");
            [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.5]];
            NSString *file = [NSHomeDirectory() stringByAppendingPathComponent:
                [NSString stringWithFormat:@"Library/Caches/WCRGroupQuery/%d.json", getpid()]];
            NSData *data = [NSData dataWithContentsOfFile:file];
            assert(data);
            NSDictionary *snapshot = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
            NSArray *messages = snapshot[@"messages"];
            assert(messages.count == 2 && submissions == 1);
            assert([[messages valueForKey:@"text"] containsObject:@"测试"]);
            assert([[messages valueForKey:@"text"] containsObject:@"reply"]);
            puts("query routing and deduplication passed");
        }
        if ([ProbeRoom() isEqual:@"12345@chatroom"]) {
            uint32_t t = probeStart + 1;
            WCRProbeIncoming("99999@chatroom", "member", "other", t);
            WCRProbeIncoming("12345@chatroom", "member", "old", t-1);
            WCRProbeIncoming("12345@chatroom", "member", "member:\n", t);
            assert(WCRProbeActive());
            WCRProbeIncoming("12345@chatroom", "member", "member:\n测试", t);
            assert(!WCRProbeActive() && submissions == 1);
            puts("one-shot probe routing passed");
        }
        puts("native routing and cancellation passed");
    }
}
