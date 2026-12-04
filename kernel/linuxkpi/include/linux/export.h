/* SPDX-License-Identifier: GPL-2.0-or-later */
#ifndef VINIX_LINUX_EXPORT_H
#define VINIX_LINUX_EXPORT_H
/* Preserve the original built-in/module owner expression for metadata and
 * driver registration. No loadable module service is advertised here. */
#ifndef __ASSEMBLY__
#ifdef MODULE
extern struct module __this_module;
#define THIS_MODULE (&__this_module)
#else
#define THIS_MODULE ((struct module *)0)
#endif
#endif
/* Static linking: exported functions remain ordinary global symbols. */
#define EXPORT_SYMBOL(symbol)
#define EXPORT_SYMBOL_GPL(symbol)
#endif
