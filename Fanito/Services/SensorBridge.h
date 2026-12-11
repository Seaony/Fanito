#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 只读名字以 namePrefixes 里任一前缀开头的温度传感器：每读一个就是一次系统请求
FOUNDATION_EXPORT NSDictionary<NSString *, NSNumber *> * _Nullable FanitoAppleSiliconTemperatureSensors(NSArray<NSString *> *namePrefixes);
FOUNDATION_EXPORT NSDictionary<NSString *, NSNumber *> * _Nullable FanitoAppleSiliconEnergyCounters(void);
FOUNDATION_EXPORT NSDictionary<NSString *, id> * _Nullable FanitoNVMeSMARTData(void);

NS_ASSUME_NONNULL_END
