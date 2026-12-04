#ifdef VINIX_LINUXKPI
#include "varargs.inc"
.text
VINIX_VARIADIC ABI_SYMBOL(snprintf), ABI_SYMBOL(vinix_linuxkpi_snprintf_entry), 3
VINIX_VARIADIC ABI_SYMBOL(scnprintf), ABI_SYMBOL(vinix_linuxkpi_scnprintf_entry), 3
VINIX_VARIADIC ABI_SYMBOL(sprintf), ABI_SYMBOL(vinix_linuxkpi_sprintf_entry), 2
VINIX_VARIADIC ABI_SYMBOL(kasprintf), ABI_SYMBOL(vinix_linuxkpi_kasprintf_entry), 2
VINIX_VARIADIC ABI_SYMBOL(_printk), ABI_SYMBOL(vinix_linuxkpi_printk_entry), 1
VINIX_VARIADIC ABI_SYMBOL(_printk_deferred), ABI_SYMBOL(vinix_linuxkpi_printk_deferred_entry), 1
VINIX_VARIADIC ABI_SYMBOL(vinix_linuxkpi_warn_format), ABI_SYMBOL(vinix_linuxkpi_warn_entry), 3
#ifdef VINIX_LINUXKPI_E1000E
/* Declarative instances of the existing, tested C varargs ABI capture. */
VINIX_VARIADIC ABI_SYMBOL(_dev_printk), ABI_SYMBOL(vinix_linuxkpi_dev_printk_entry), 3
VINIX_VARIADIC ABI_SYMBOL(dev_printk_emit), ABI_SYMBOL(vinix_linuxkpi_dev_printk_emit_entry), 3
VINIX_VARIADIC ABI_SYMBOL(netdev_printk), ABI_SYMBOL(vinix_linuxkpi_netdev_printk_entry), 3
VINIX_VARIADIC ABI_SYMBOL(_dev_emerg), ABI_SYMBOL(vinix_linuxkpi_dev_emerg_entry), 2
VINIX_VARIADIC ABI_SYMBOL(netdev_emerg), ABI_SYMBOL(vinix_linuxkpi_netdev_emerg_entry), 2
VINIX_VARIADIC ABI_SYMBOL(_dev_alert), ABI_SYMBOL(vinix_linuxkpi_dev_alert_entry), 2
VINIX_VARIADIC ABI_SYMBOL(netdev_alert), ABI_SYMBOL(vinix_linuxkpi_netdev_alert_entry), 2
VINIX_VARIADIC ABI_SYMBOL(_dev_crit), ABI_SYMBOL(vinix_linuxkpi_dev_crit_entry), 2
VINIX_VARIADIC ABI_SYMBOL(netdev_crit), ABI_SYMBOL(vinix_linuxkpi_netdev_crit_entry), 2
VINIX_VARIADIC ABI_SYMBOL(_dev_err), ABI_SYMBOL(vinix_linuxkpi_dev_err_entry), 2
VINIX_VARIADIC ABI_SYMBOL(netdev_err), ABI_SYMBOL(vinix_linuxkpi_netdev_err_entry), 2
VINIX_VARIADIC ABI_SYMBOL(_dev_warn), ABI_SYMBOL(vinix_linuxkpi_dev_warn_entry), 2
VINIX_VARIADIC ABI_SYMBOL(netdev_warn), ABI_SYMBOL(vinix_linuxkpi_netdev_warn_entry), 2
VINIX_VARIADIC ABI_SYMBOL(_dev_notice), ABI_SYMBOL(vinix_linuxkpi_dev_notice_entry), 2
VINIX_VARIADIC ABI_SYMBOL(netdev_notice), ABI_SYMBOL(vinix_linuxkpi_netdev_notice_entry), 2
VINIX_VARIADIC ABI_SYMBOL(_dev_info), ABI_SYMBOL(vinix_linuxkpi_dev_info_entry), 2
VINIX_VARIADIC ABI_SYMBOL(netdev_info), ABI_SYMBOL(vinix_linuxkpi_netdev_info_entry), 2
#endif
#ifndef __APPLE__
.section .note.GNU-stack,"",@progbits
#endif
#endif
