/* SPDX-License-Identifier: GPL-2.0-or-later */
/* The OpenGL ES entry points gfx reaches through function pointers or whose
 * handle types V cannot spell. */
#ifndef VINIX_GFX_GL_H
#define VINIX_GFX_GL_H
#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES3/gl31.h>
#include <GLES2/gl2ext.h>

/* EXT_buffer_storage. */
#define GFX_GL_MAP_FLAGS (GL_MAP_READ_BIT | GL_MAP_WRITE_BIT | 0x0040 | 0x0080)
#define GFX_GL_CLIENT_BARRIER (GL_SHADER_STORAGE_BARRIER_BIT | 0x4000)

static inline void *gfx_gl_platform_display(void *entry) {
	/* EGL_PLATFORM_SURFACELESS_MESA: no window system. */
	return ((EGLDisplay (*)(EGLenum, void *, const EGLint *))entry)(0x31DD, EGL_DEFAULT_DISPLAY, 0);
}

static inline int gfx_gl_buffer_storage(void *entry, int64_t size) {
	while (glGetError() != GL_NO_ERROR) {}
	((void (*)(GLenum, GLsizeiptr, const void *, GLbitfield))entry)(
		GL_SHADER_STORAGE_BUFFER, (GLsizeiptr)size, 0, GFX_GL_MAP_FLAGS);
	return glGetError() == GL_NO_ERROR;
}

static inline void *gfx_gl_fence(void) {
	return (void *)glFenceSync(GL_SYNC_GPU_COMMANDS_COMPLETE, 0);
}

/* Whether the fence was reached within `timeout` nanoseconds. */
static inline int gfx_gl_wait(void *fence, uint64_t timeout) {
	GLenum result = glClientWaitSync((GLsync)fence, GL_SYNC_FLUSH_COMMANDS_BIT, timeout);
	glDeleteSync((GLsync)fence);
	return result == GL_ALREADY_SIGNALED || result == GL_CONDITION_SATISFIED;
}
#endif
