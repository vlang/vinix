/* SPDX-License-Identifier: GPL-2.0-only */
#ifndef VINIX_LINUXKPI_NETWORK_NET_V_CONTRACT_H
#define VINIX_LINUXKPI_NETWORK_NET_V_CONTRACT_H
#include "linuxkpi_network_dma_v_contract.h"
#undef va_arg
#undef atomic_fetch_add
#undef atomic_fetch_sub
#undef atomic_fetch_and
#undef atomic_fetch_or
#undef atomic_fetch_xor
#undef atomic_exchange
#undef atomic_compare_exchange_strong
#undef atomic_compare_exchange_weak
#define u64 vkh_linux_u64
#define timezone vkh_linux_timezone
#define ffs vkh_linux_ffs
#define fls vkh_linux_fls
#include <vinix/e1000e_profile.h>
#include <linux/netdevice.h>
#include <net/netdev_rx_queue.h>
#include <linux/skbuff.h>
#include <linux/etherdevice.h>
#include <linux/ethtool.h>
#include <linux/slab.h>
#include <linux/spinlock.h>
typedef unsigned long vnn_ulong;
typedef const unsigned long vnn_const_ulong;
typedef enum skb_drop_reason vnn_drop_reason;
typedef gro_result_t vnn_gro_result;
typedef netdev_features_t vnn_features;
typedef const char *vnn_const_char_ptr;
typedef const void *vnn_const_void_ptr;
typedef const struct napi_struct *vnn_const_napi_ptr;
typedef const struct sk_buff vnn_const_skb;
#undef fls
#undef ffs
#undef timezone
#undef u64
#include "linuxkpi_network_native_abi.h"
_Static_assert(sizeof(struct net_device_stats) % sizeof(unsigned long) == 0 &&
               sizeof(struct net_device_stats) <= sizeof(struct rtnl_link_stats64),
               "original legacy network counter prefix");
_Static_assert(offsetof(struct net_device_stats, tx_compressed) ==
               offsetof(struct rtnl_link_stats64, tx_compressed),
               "original network counter ordering");
_Static_assert(NETDEV_RSS_KEY_LEN == 52, "native RSS key capacity");
_Static_assert(NETDEV_ALIGN == 32, "original net_device private tail alignment");
_Static_assert(GRO_HASH_BUCKETS == 8, "original GRO hash bucket count");
_Static_assert(sizeof(vnn_drop_reason) == 4 && sizeof(vnn_gro_result) == 4,
               "original Linux enum ABI");
_Static_assert(sizeof(((struct sk_buff *)0)->end) == 4 &&
               sizeof(((struct sk_buff *)0)->tail) == 4,
               "original 64-bit Linux skb offsets");
_Static_assert(SMP_CACHE_BYTES <= 64 && 4096 % SMP_CACHE_BYTES == 0,
               "native backing alignment covers original skb shared data");
_Static_assert(sizeof(((struct napi_struct *)0)->state) == 8 &&
               sizeof(unsigned long) == 8, "native NAPI state width");
#if IS_ENABLED(CONFIG_NET_RX_BUSY_POLL) || IS_ENABLED(CONFIG_BQL) || \
    IS_ENABLED(CONFIG_PCPU_DEV_REFCNT) || IS_ENABLED(CONFIG_NET_DEV_REFCNT_TRACKER)
#error "Initial native profile excludes busy polling, BQL, and per-CPU/tracked netdev refs"
#endif
int32_t vinix_linuxkpi_network_device_activate(void *, void *, void *);
bool vinix_linuxkpi_network_device_quiesce(void *);
bool vinix_linuxkpi_network_device_drained(void *);
bool vinix_linuxkpi_network_device_released(void *);
bool vinix_linuxkpi_network_device_open_failed(void *);
void vinix_linuxkpi_napi_synchronize(const struct napi_struct *);
#endif
