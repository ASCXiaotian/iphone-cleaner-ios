#include <fcntl.h>

// 将可变参数 openat 限定为只读、单组件、不跟随链接。
static inline int CleanerOpenChild(int parent, const char * _Nonnull name, int flags) {
    return openat(parent, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC | flags);
}

// 只用于用户主动选择的备份目录，不能覆盖已有文件。
static inline int CleanerCreateBackup(int parent, const char * _Nonnull name) {
    return openat(parent, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
}
