#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

@interface LockStateMonitor : NSObject

+ (instancetype)sharedMonitor;

@property (nonatomic, readonly) BOOL isLocked;

- (BOOL)lockScreenWithTimeout:(NSTimeInterval)timeout error:(NSError *__autoreleasing _Nullable * _Nullable)error;
- (BOOL)unlockScreenWithTimeout:(NSTimeInterval)timeout error:(NSError *__autoreleasing _Nullable * _Nullable)error;

/// 按一次电源键把熄掉的屏幕点亮。
/// 注意：这是同一颗键，屏幕已经亮着时调它会把它熄掉——调用方必须先判断亮度。
- (void)wakeScreen;

@end

NS_ASSUME_NONNULL_END
