#import "PhotoBridge.h"
#import <objc/runtime.h>
#import <string.h>

// Xcode 15–26 没有声明。仅补齐 Apple 公布的 ObjC 签名，不向系统类添加实现。
#if __IPHONE_OS_VERSION_MAX_ALLOWED < 270000
@protocol CleanerPublicSize <NSObject>
@property (nonatomic, copy, readonly, nullable) NSNumber *dataSize API_AVAILABLE(ios(27.0));
@end
#endif

// PH-04 唯一的大小读取入口。Swift 的 Int? 对应 Objective-C 的 nullable NSNumber *。
NSNumber *CleanerResourceSize(PHAssetResource *resource) {
    @try {
        id value;
        if (@available(iOS 27.0, *)) {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 270000
            value = resource.dataSize;
#else
            if (![resource respondsToSelector:@selector(dataSize)]) return nil;
            value = ((id<CleanerPublicSize>)resource).dataSize;
#endif
        } else {
            // 不探测 ivar。必须存在无参数、返回整数或对象的实际 getter。
            SEL getter = NSSelectorFromString(@"fileSize");
            Method method = class_getInstanceMethod(object_getClass(resource), getter);
            if (!method || ![resource respondsToSelector:getter] ||
                method_getNumberOfArguments(method) != 2) return nil;
            char type[16] = {0};
            method_getReturnType(method, type, sizeof(type));
            if (!type[0] || !strchr("sSiIlLqQ@", type[0])) return nil;
            value = [resource valueForKey:@"fileSize"];
        }
        if (![value isKindOfClass:NSNumber.class] ||
            CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID()) return nil;
        return value;
    } @catch (NSException *exception) {
        return nil;
    }
}
