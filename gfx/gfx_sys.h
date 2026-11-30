/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The few system calls gfx makes, under names no program declares, so a
 * program's own V declarations of open, ioctl or mmap never conflict with
 * gfx's (V requires one signature per C function across all modules). */
#ifndef VINIX_GFX_SYS_H
#define VINIX_GFX_SYS_H
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

static inline int gfx_sys_open(const char *path) {
	return open(path, O_RDWR | O_CLOEXEC);
}

static inline int gfx_sys_close(int fd) {
	return close(fd);
}

/* As libdrm's drmIoctl: retried when interrupted; -errno on failure. */
static inline int gfx_sys_ioctl(int fd, uint64_t request, void *argument) {
	int result;
	do {
		result = ioctl(fd, (unsigned long)request, argument);
	} while (result == -1 && (errno == EINTR || errno == EAGAIN));
	return result == -1 ? -errno : result;
}

/* CLOCK_MONOTONIC in nanoseconds, what DRM wait deadlines are given in. */
static inline int64_t gfx_sys_now(void) {
	struct timespec now;
	clock_gettime(CLOCK_MONOTONIC, &now);
	return (int64_t)now.tv_sec * 1000000000 + now.tv_nsec;
}

static inline void *gfx_sys_map(int fd, uint64_t size, uint64_t offset) {
	void *mapping = mmap(0, (size_t)size, PROT_READ | PROT_WRITE, MAP_SHARED, fd, (off_t)offset);
	return mapping == MAP_FAILED ? 0 : mapping;
}

static inline int gfx_sys_unmap(void *mapping, uint64_t size) {
	return munmap(mapping, (size_t)size);
}
#endif
