#import "LockStateMonitor.h"
#import <notify.h>
#import <XCTest/XCTest.h>

@interface XCUIDevice (FBPrivate)
- (void)pressLockButton;
@end

@implementation LockStateMonitor {
    BOOL _isLocked;
    BOOL _registered;
    int _notifyToken;
}

+ (instancetype)sharedMonitor {
    static LockStateMonitor *sharedInstance = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        sharedInstance = [[self alloc] init];
    });
    return sharedInstance;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _isLocked = NO;
        int status = notify_register_dispatch("com.apple.springboard.lockstate",
                                             &_notifyToken,
                                             dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_HIGH, 0),
                                             ^(int token) {
            uint64_t state = UINT64_MAX;
            notify_get_state(token, &state);
            self->_isLocked = (state != 0);
        });
        if (status != NOTIFY_STATUS_OK) {
            NSLog(@"iCTRL: Failed to register lock state notifications");
        } else {
            _registered = YES;
            // 通知只在锁屏状态「变化」时回调。Runner 常常是在手机已经锁着的
            // 状态下起来的——那次变化早就发生过了，回调不会再补一遍，于是
            // _isLocked 一路停在初值 NO：锁着的手机被当成亮着的，读屏读不到
            // 东西、点击点不中，最后报出来的是「元素不存在」这种看不出真相的错。
            // 注册成功后先主动问一次，把初值对齐到真实状态。
            uint64_t state = UINT64_MAX;
            if (notify_get_state(_notifyToken, &state) == NOTIFY_STATUS_OK) {
                _isLocked = (state != 0);
                NSLog(@"iCTRL: lock state at startup = %@", _isLocked ? @"locked" : @"unlocked");
            }
        }
    }
    return self;
}

- (BOOL)refreshLockState {
    if (!_registered) return _isLocked;
    uint64_t state = UINT64_MAX;
    if (notify_get_state(_notifyToken, &state) == NOTIFY_STATUS_OK) {
        _isLocked = (state != 0);
    }
    return _isLocked;
}

- (BOOL)isLocked {
    return _isLocked;
}

- (BOOL)lockScreenWithTimeout:(NSTimeInterval)timeout error:(NSError **)error {
    if (_isLocked) return YES;

    [[XCUIDevice sharedDevice] pressLockButton];

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([NSDate date].timeIntervalSinceReferenceDate < deadline.timeIntervalSinceReferenceDate) {
        if (_isLocked) return YES;
        [NSThread sleepForTimeInterval:0.1];
    }

    if (error) {
        *error = [NSError errorWithDomain:@"LockStateMonitor" code:1
                    userInfo:@{NSLocalizedDescriptionKey: @"Lock timeout"}];
    }
    return NO;
}

- (BOOL)unlockScreenWithTimeout:(NSTimeInterval)timeout error:(NSError **)error {
    if (!_isLocked) return YES;

    [[XCUIDevice sharedDevice] pressButton:XCUIDeviceButtonHome];
    [NSThread sleepForTimeInterval:1.0];
    [[XCUIDevice sharedDevice] pressButton:XCUIDeviceButtonHome];
    [NSThread sleepForTimeInterval:1.0];

    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([NSDate date].timeIntervalSinceReferenceDate < deadline.timeIntervalSinceReferenceDate) {
        if (!_isLocked) return YES;
        [NSThread sleepForTimeInterval:0.1];
    }

    if (error) {
        *error = [NSError errorWithDomain:@"LockStateMonitor" code:2
                    userInfo:@{NSLocalizedDescriptionKey: @"Unlock timeout (passcode may be required)"}];
    }
    return NO;
}

- (void)wakeScreen {
    // pressLockButton 是 XCUIDevice 的私有选择器，公开 API 里没有 lock 键。
    // 屏幕亮着时它是「熄屏」，所以只有确认黑屏才调得到这里。
    [[XCUIDevice sharedDevice] pressLockButton];
}

- (void)dealloc {
    notify_cancel(_notifyToken);
}

@end
