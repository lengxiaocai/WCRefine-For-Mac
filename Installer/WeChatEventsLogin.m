// The login item owns its macOS privacy consent. Never change system permissions.
#import <AppKit/AppKit.h>
#include <sys/file.h>
#include <sys/stat.h>

@interface WatchApp : NSObject <NSApplicationDelegate>
@property(nonatomic, copy) NSString *support;
@property(nonatomic, strong) NSTask *worker;
@property(nonatomic, strong) NSDictionary *config;
@end

@implementation WatchApp
- (void)status:(NSString *)state {
    NSDictionary *info = @{@"state":state, @"pid":@(getpid()),
                           @"time":@((long long)NSDate.date.timeIntervalSince1970)};
    NSString *file = [self.support stringByAppendingPathComponent:@"events-login.plist"];
    [info writeToFile:file atomically:YES];
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    self.support = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/WCRSupport"];
    self.config = [NSDictionary dictionaryWithContentsOfFile:
                   [self.support stringByAppendingPathComponent:@"events-config.plist"]];
    [self start];
}

- (void)start {
    NSString *db = self.config[@"Database"];
    NSString *script = self.config[@"Script"];
    NSString *keys = self.config[@"Keys"];
    if (!db || !script || !keys) {
        [self status:@"configuration-missing"];
        return;
    }
    [self status:@"checking-access"];
    NSError *error = nil;
    NSString *dir = [db stringByAppendingPathComponent:@"message"];
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:dir error:&error];
    if (!files) {
        BOOL denied = [error.domain isEqual:NSCocoaErrorDomain] && error.code == NSFileReadNoPermissionError;
        [self status:denied ? @"permission-required" : @"waiting-for-database"];
        [self performSelector:@selector(start) withObject:nil afterDelay:denied ? 60 : 15];
        return;
    }
    // Do not replace an already authorized foreground listener. Its lock is also
    // checked by the Python worker, so simultaneous starts cannot double-deliver.
    NSString *lock = [self.support stringByAppendingPathComponent:@"events.sqlite.pid"];
    int fd = open(lock.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW);
    if (fd >= 0) {
        BOOL busy = flock(fd, LOCK_SH | LOCK_NB) < 0 && errno == EWOULDBLOCK;
        close(fd);
        if (busy) {
            [self status:@"waiting-for-current-listener"];
            [self performSelector:@selector(start) withObject:nil afterDelay:5];
            return;
        }
    }
    NSTask *task = [NSTask new];
    task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/python3"];
    task.arguments = @[@"-B", script, @"watch", @"--wechat-account", db, @"--keys-file", keys];
    task.standardInput = task.standardOutput = task.standardError = NSFileHandle.fileHandleWithNullDevice;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(exited:)
                                              name:NSTaskDidTerminateNotification object:task];
    if (![task launchAndReturnError:&error]) {
        [NSNotificationCenter.defaultCenter removeObserver:self name:NSTaskDidTerminateNotification object:task];
        [self status:@"launch-failed"];
        [self performSelector:@selector(start) withObject:nil afterDelay:30];
        return;
    }
    self.worker = task;
    [self status:@"worker-launched"];
}

- (void)exited:(NSNotification *)note {
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSTaskDidTerminateNotification object:note.object];
    self.worker = nil;
    [self status:@"worker-exited"];
    [self performSelector:@selector(start) withObject:nil afterDelay:15];
}

- (void)applicationWillTerminate:(NSNotification *)notification {
    [NSObject cancelPreviousPerformRequestsWithTarget:self];
    if (self.worker.running) [self.worker terminate];
}
@end

int main(void) {
    @autoreleasepool {
        umask(0077);
        NSApplication *app = NSApplication.sharedApplication;
        WatchApp *delegate = [WatchApp new];
        app.delegate = delegate;
        [app run];
        (void)delegate;
    }
    return 0;
}
