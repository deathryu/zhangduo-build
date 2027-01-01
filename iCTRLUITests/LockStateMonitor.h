#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LockStateMonitor : NSObject

+ (instancetype)sharedMonitor;

@property (nonatomic, readonly) BOOL isLocked;

/// 主动向 springboard 再问一次锁屏状态，并更新缓存值。
/// 通知通道正常时用不上；用在「刚做完一次会改变锁屏状态的动作、又想立刻
/// 拿到确定答案」的地方，避免拿一个还没被回调刷新的旧值做判断。
- (BOOL)refreshLockState;

- (BOOL)lockScreenWithTimeout:(NSTimeInterval)timeout error:(NSError *__autoreleasing _Nullable * _Nullable)error;
- (BOOL)unlockScreenWithTimeout:(NSTimeInterval)timeout error:(NSError *__autoreleasing _Nullable * _Nullable)error;

/// 按一次电源键把熄掉的屏幕点亮。
/// 注意：这是同一颗键，屏幕已经亮着时调它会把它熄掉——调用方必须先判断亮度。
- (void)wakeScreen;

@end

NS_ASSUME_NONNULL_END
