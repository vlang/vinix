/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_NETWORK_NETDEVICE_WRAPPER_H
#define VINIX_NETWORK_NETDEVICE_WRAPPER_H
/* Keep the complete original records and inline definitions. Only route the
 * inline SCHED-only wait to a native wait that also pins callback return. */
#define napi_synchronize vinix_upstream_napi_synchronize
#define netdev_xmit_more vinix_upstream_netdev_xmit_more
#include_next <linux/netdevice.h>
#undef napi_synchronize
#undef netdev_xmit_more
void vinix_linuxkpi_napi_synchronize(const struct napi_struct *);
#define napi_synchronize vinix_linuxkpi_napi_synchronize
bool vinix_linuxkpi_netdev_xmit_more(void);
#define netdev_xmit_more vinix_linuxkpi_netdev_xmit_more
#endif
