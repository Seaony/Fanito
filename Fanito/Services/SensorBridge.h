#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 直接计算 Apple Silicon 的 CPU 与 GPU 平均温度（无字典分配，没读到写入 NAN）
FOUNDATION_EXPORT void FanitoAppleSiliconChipTemperatures(double *outCPUCelsius, double *outGPUCelsius);
/// 读取 NVMe SMART 温度与 CRITICAL_WARNING；成功返回 YES，失败返回 NO
FOUNDATION_EXPORT BOOL FanitoNVMeSMARTRead(double *outTemperatureCelsius, uint8_t *outCriticalWarning);

NS_ASSUME_NONNULL_END
