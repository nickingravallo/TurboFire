#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN
@interface Engine : NSObject
+ (uint64_t)memoryBytes;
+ (double)cpuSeconds;
- (double)completedIterations;
- (void)run:(NSDictionary<NSString *, id> *)body completionHandler:(void (^)(id _Nullable, NSError * _Nullable))reply;
@end
NS_ASSUME_NONNULL_END
