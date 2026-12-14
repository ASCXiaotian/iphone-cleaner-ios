#include <fcntl.h>

// 将可变参数 openat 限定为只读、单组件、不跟随链接。
static inline int CleanerOpenChild(int parent, const char * _Nonnull name, int flags) {
    return openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | flags);
}
