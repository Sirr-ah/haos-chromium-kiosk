/*
 * Minimal LD_PRELOAD shim for Xorg running inside Home Assistant OS containers
 * with Protection Mode and AppArmor enabled.
 *
 * Home Assistant OS cgroups block container access to host virtual consoles
 * (/dev/tty0..tty7), and Docker's default AppArmor profile blocks mount().
 * Xorg 21.1's xf86HasTTYs() checks stat("/dev/tty0") to decide whether to call
 * xf86OpenConsole(). Returning ENOENT solely for "/dev/tty0" causes Xorg to
 * cleanly skip VT console initialization and drive DRM/KMS (/dev/dri/card0)
 * directly, without weakening AppArmor, disabling Protection Mode, or mutating
 * /dev/tty0 on the host.
 */

#define _GNU_SOURCE
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <string.h>
#include <sys/stat.h>

static int is_tty0(const char *pathname) {
    return pathname != NULL && strcmp(pathname, "/dev/tty0") == 0;
}

int stat(const char *pathname, struct stat *statbuf) {
    if (is_tty0(pathname)) {
        errno = ENOENT;
        return -1;
    }
    int (*real_stat)(const char *, struct stat *) = dlsym(RTLD_NEXT, "stat");
    return real_stat(pathname, statbuf);
}

int stat64(const char *pathname, struct stat64 *statbuf) {
    if (is_tty0(pathname)) {
        errno = ENOENT;
        return -1;
    }
    int (*real_stat64)(const char *, struct stat64 *) = dlsym(RTLD_NEXT, "stat64");
    return real_stat64(pathname, statbuf);
}

int fstatat(int dirfd, const char *pathname, struct stat *statbuf, int flags) {
    if (dirfd == AT_FDCWD && is_tty0(pathname)) {
        errno = ENOENT;
        return -1;
    }
    int (*real_fstatat)(int, const char *, struct stat *, int) = dlsym(RTLD_NEXT, "fstatat");
    return real_fstatat(dirfd, pathname, statbuf, flags);
}

int fstatat64(int dirfd, const char *pathname, struct stat64 *statbuf, int flags) {
    if (dirfd == AT_FDCWD && is_tty0(pathname)) {
        errno = ENOENT;
        return -1;
    }
    int (*real_fstatat64)(int, const char *, struct stat64 *, int) = dlsym(RTLD_NEXT, "fstatat64");
    return real_fstatat64(dirfd, pathname, statbuf, flags);
}

int statx(int dirfd, const char *restrict pathname, int flags, unsigned int mask, struct statx *restrict statxbuf) {
    if (dirfd == AT_FDCWD && is_tty0(pathname)) {
        errno = ENOENT;
        return -1;
    }
    int (*real_statx)(int, const char *restrict, int, unsigned int, struct statx *restrict) = dlsym(RTLD_NEXT, "statx");
    return real_statx(dirfd, pathname, flags, mask, statxbuf);
}
