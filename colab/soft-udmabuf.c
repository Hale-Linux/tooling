/* Stand-in for /dev/udmabuf, to draw a desktop on a machine without any graphics device.
 *
 * KWin 6.8 needs a graphics card or /dev/udmabuf, which turns shared memory into a buffer
 * handle; Colab's kernel has neither. The software renderer only ever maps such a handle,
 * and shared memory can be mapped as it is, so giving the shared memory back is enough.
 * Loaded into the window manager by desktop-shot.sh. It is never part of the image.
 */
#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/udmabuf.h>
#include <stdarg.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/stat.h>

/* Any character device will do: callers only look at its device number. */
static const char *real_path(const char *path)
{
    return path && strcmp(path, "/dev/udmabuf") == 0 ? "/dev/null" : path;
}

#define OPEN_WRAPPER(name)                                                        \
    int name(const char *path, int flags, ...)                                    \
    {                                                                             \
        static int (*next)(const char *, int, ...);                               \
        mode_t mode = 0;                                                          \
        if (flags & (O_CREAT | O_TMPFILE)) {                                      \
            va_list args;                                                         \
            va_start(args, flags);                                                \
            mode = va_arg(args, mode_t);                                          \
            va_end(args);                                                         \
        }                                                                         \
        if (!next)                                                                \
            next = (int (*)(const char *, int, ...))dlsym(RTLD_NEXT, #name);      \
        return next(real_path(path), flags, mode);                                \
    }

#define OPEN2_WRAPPER(name)                                                       \
    int name(const char *path, int flags)                                         \
    {                                                                             \
        static int (*next)(const char *, int);                                    \
        if (!next)                                                                \
            next = (int (*)(const char *, int))dlsym(RTLD_NEXT, #name);           \
        return next(real_path(path), flags);                                      \
    }

OPEN_WRAPPER(open)
OPEN_WRAPPER(open64)
OPEN2_WRAPPER(__open_2)
OPEN2_WRAPPER(__open64_2)

/* The same conditions as the kernel driver, except that only a whole file can be handed back. */
static int create_buffer(const struct udmabuf_create *request)
{
    struct stat info;
    const int seals = fcntl(request->memfd, F_GET_SEALS);

    if (seals == -1 || !(seals & F_SEAL_SHRINK) || (seals & F_SEAL_WRITE) || request->offset != 0
        || fstat(request->memfd, &info) == -1 || (__u64)info.st_size < request->size) {
        errno = EINVAL;
        return -1;
    }
    return fcntl(request->memfd, F_DUPFD_CLOEXEC, 0);
}

int ioctl(int fd, unsigned long request, ...)
{
    static int (*next)(int, unsigned long, ...);
    va_list args;
    void *argument;

    va_start(args, request);
    argument = va_arg(args, void *);
    va_end(args);
    if (request == UDMABUF_CREATE)
        return create_buffer(argument);
    if (!next)
        next = (int (*)(int, unsigned long, ...))dlsym(RTLD_NEXT, "ioctl");
    return next(fd, request, argument);
}
