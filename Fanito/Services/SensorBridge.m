#import "SensorBridge.h"

#import <CoreFoundation/CoreFoundation.h>
#import <IOKit/hidsystem/IOHIDEventSystemClient.h>
#import <IOKit/IOCFPlugIn.h>
#import <IOKit/IOKitLib.h>
#import <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#import <math.h>
#import <os/lock.h>

typedef struct __IOHIDEvent *IOHIDEventRef;
typedef struct __IOHIDServiceClient *IOHIDServiceClientRef;

#ifdef __LP64__
typedef double IOHIDFloat;
#else
typedef float IOHIDFloat;
#endif

#define FanitoIOHIDEventFieldBase(type) (type << 16)
#define FanitoIOHIDEventTypeTemperature 15

IOHIDEventSystemClientRef IOHIDEventSystemClientCreate(CFAllocatorRef allocator);
int IOHIDEventSystemClientSetMatching(IOHIDEventSystemClientRef client, CFDictionaryRef match);
IOHIDEventRef IOHIDServiceClientCopyEvent(IOHIDServiceClientRef service, int64_t type, int32_t options, int64_t timestamp);
CFTypeRef IOHIDServiceClientCopyProperty(IOHIDServiceClientRef service, CFStringRef property);
IOHIDFloat IOHIDEventGetFloatValue(IOHIDEventRef event, int32_t field);

typedef struct {
    IOHIDEventSystemClientRef client;
    CFArrayRef services;
    IOHIDServiceClientRef *cpuServices;
    CFIndex cpuCount;
    IOHIDServiceClientRef *gpuServices;
    CFIndex gpuCount;
} FanitoHIDTemperatureCache;

static const FanitoHIDTemperatureCache *FanitoGetHIDTemperatureCache(void) {
    static FanitoHIDTemperatureCache cache;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSDictionary *matching = @{
            @"PrimaryUsagePage": @(0xff00),
            @"PrimaryUsage": @(0x0005),
        };
        cache.client = IOHIDEventSystemClientCreate(kCFAllocatorDefault);
        if (cache.client == NULL) {
            return;
        }
        IOHIDEventSystemClientSetMatching(cache.client, (__bridge CFDictionaryRef)matching);
        cache.services = IOHIDEventSystemClientCopyServices(cache.client);
        if (cache.services == NULL) {
            CFRelease(cache.client);
            cache.client = NULL;
            return;
        }

        CFIndex total = CFArrayGetCount(cache.services);
        IOHIDServiceClientRef *cpuList = total > 0 ? calloc((size_t)total, sizeof(IOHIDServiceClientRef)) : NULL;
        IOHIDServiceClientRef *gpuList = total > 0 ? calloc((size_t)total, sizeof(IOHIDServiceClientRef)) : NULL;
        CFIndex cpuCount = 0;
        CFIndex gpuCount = 0;

        for (CFIndex index = 0; index < total; index++) {
            IOHIDServiceClientRef service = (IOHIDServiceClientRef)CFArrayGetValueAtIndex(cache.services, index);
            CFTypeRef property = IOHIDServiceClientCopyProperty(service, CFSTR("Product"));
            NSString *name = property == NULL ? nil : CFBridgingRelease(property);
            if ([name isKindOfClass:NSString.class]) {
                if (([name hasPrefix:@"pACC MTR Temp"] || [name hasPrefix:@"eACC MTR Temp"]) && cpuList != NULL) {
                    cpuList[cpuCount++] = service;
                } else if ([name hasPrefix:@"GPU MTR Temp"] && gpuList != NULL) {
                    gpuList[gpuCount++] = service;
                }
            }
        }
        cache.cpuServices = cpuList;
        cache.cpuCount = cpuCount;
        cache.gpuServices = gpuList;
        cache.gpuCount = gpuCount;
    });
    return &cache;
}

static double FanitoAverageHIDTemperature(IOHIDServiceClientRef *services, CFIndex count) {
    if (services == NULL || count <= 0) {
        return NAN;
    }
    double sum = 0;
    CFIndex valid = 0;
    const int32_t field = FanitoIOHIDEventFieldBase(FanitoIOHIDEventTypeTemperature);
    for (CFIndex index = 0; index < count; index++) {
        IOHIDEventRef event = IOHIDServiceClientCopyEvent(services[index], FanitoIOHIDEventTypeTemperature, 0, 0);
        if (event == NULL) {
            continue;
        }
        double value = IOHIDEventGetFloatValue(event, field);
        CFRelease(event);
        if (value >= 10 && value <= 110) {
            sum += value;
            valid++;
        }
    }
    return valid > 0 ? sum / (double)valid : NAN;
}

void FanitoAppleSiliconChipTemperatures(double *outCPUCelsius, double *outGPUCelsius) {
    const FanitoHIDTemperatureCache *cache = FanitoGetHIDTemperatureCache();
    if (outCPUCelsius != NULL) {
        *outCPUCelsius = FanitoAverageHIDTemperature(cache->cpuServices, cache->cpuCount);
    }
    if (outGPUCelsius != NULL) {
        *outGPUCelsius = FanitoAverageHIDTemperature(cache->gpuServices, cache->gpuCount);
    }
}

static IONVMeSMARTInterface **FanitoCreateNVMeSMARTInterface(io_service_t service) {
    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn pluginResult = IOCreatePlugInInterfaceForService(
        service,
        kIONVMeSMARTUserClientTypeID,
        kIOCFPlugInInterfaceID,
        &plugin,
        &score
    );
    if (pluginResult != kIOReturnSuccess || plugin == NULL) {
        return NULL;
    }
    IONVMeSMARTInterface **smart = NULL;
    HRESULT queryResult = (*plugin)->QueryInterface(
        plugin,
        CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID),
        (LPVOID *)&smart
    );
    (*plugin)->Release(plugin);
    if (queryResult != S_OK || smart == NULL) {
        return NULL;
    }
    return smart;
}

BOOL FanitoNVMeSMARTRead(double *outTemperatureCelsius, uint8_t *outCriticalWarning) {
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    static IONVMeSMARTInterface **cachedSmart = NULL;

    NVMeSMARTData data = {0};

    os_unfair_lock_lock(&lock);
    if (cachedSmart != NULL) {
        if ((*cachedSmart)->SMARTReadData(cachedSmart, &data) == kIOReturnSuccess) {
            os_unfair_lock_unlock(&lock);
            if (outTemperatureCelsius != NULL) {
                *outTemperatureCelsius = data.TEMPERATURE >= 273 ? (double)data.TEMPERATURE - 273.15 : 0;
            }
            if (outCriticalWarning != NULL) {
                *outCriticalWarning = data.CRITICAL_WARNING;
            }
            return YES;
        }
        (*cachedSmart)->Release(cachedSmart);
        cachedSmart = NULL;
    }
    os_unfair_lock_unlock(&lock);

    io_iterator_t iterator = IO_OBJECT_NULL;
    if (IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IONVMeBlockStorageDevice"), &iterator) != KERN_SUCCESS) {
        return NO;
    }
    BOOL found = NO;
    io_service_t candidate = IOIteratorNext(iterator);
    while (candidate != IO_OBJECT_NULL) {
        IONVMeSMARTInterface **smart = FanitoCreateNVMeSMARTInterface(candidate);
        if (smart != NULL) {
            if ((*smart)->SMARTReadData(smart, &data) == kIOReturnSuccess) {
                if (outTemperatureCelsius != NULL) {
                    *outTemperatureCelsius = data.TEMPERATURE >= 273 ? (double)data.TEMPERATURE - 273.15 : 0;
                }
                if (outCriticalWarning != NULL) {
                    *outCriticalWarning = data.CRITICAL_WARNING;
                }
                os_unfair_lock_lock(&lock);
                if (cachedSmart != NULL) {
                    (*cachedSmart)->Release(cachedSmart);
                }
                cachedSmart = smart;
                os_unfair_lock_unlock(&lock);
                found = YES;
                IOObjectRelease(candidate);
                break;
            }
            (*smart)->Release(smart);
        }
        IOObjectRelease(candidate);
        candidate = IOIteratorNext(iterator);
    }
    IOObjectRelease(iterator);
    return found;
}
