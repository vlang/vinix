// SPDX-License-Identifier: GPL-2.0-or-later
// Quick Look draws a font file's sample with stb_truetype. The functions are
// static so they cannot clash with a fontstash copy linked into the binary.
// Fonts are untrusted input: Files only calls these in its limited preview
// worker process.
#ifndef VINIX_QUICKLOOK_TRUETYPE_H
#define VINIX_QUICKLOOK_TRUETYPE_H
#define STBTT_STATIC
#define STB_TRUETYPE_IMPLEMENTATION
#include "stb_truetype.h"
#endif
