#ifndef VINIX_NET_H
#define VINIX_NET_H

#include <stddef.h>
#include <stdint.h>
#ifdef VINIX_V_RUNTIME
#define vinix_socket netcore__Vinix_socket
#define VINIX_NET_CONST
#else
#define VINIX_NET_CONST const
#endif

struct vinix_socket;

#include "vinix_inet6.h"

enum {
    VINIX_NET_STREAM = 1,
    VINIX_NET_DGRAM = 2,
};

enum {
    VINIX_NET_READABLE = 1,
    VINIX_NET_WRITABLE = 2,
    VINIX_NET_ERROR = 4,
    VINIX_NET_HANGUP = 8,
};

void vinix_net_init(void);
void vinix_net_poll(uint32_t now_ms);
int vinix_net_attach(VINIX_NET_CONST uint8_t mac[6], int driver);
void vinix_net_set_link(int driver, int up);
int vinix_net_carrier(void);
void vinix_net_detach(void);
int vinix_net_owner(void);
int vinix_net_input(VINIX_NET_CONST void *frame, size_t length);
int vinix_net_config(uint32_t *address, uint32_t *netmask, uint32_t *gateway,
                     uint32_t dns[3]);
int vinix_net_link(uint8_t mac[6], uint32_t *mtu);
/* Linux /proc/net/dev field order; index 1 is lo, 2 is the attached eth0.
 * Caller holds inet's network lock, as for config and link snapshots. */
int vinix_net_counters(int index, uint64_t fields[16]);

struct vinix_socket *vinix_socket_new(int type, int protocol);
void vinix_socket_free(struct vinix_socket *socket);
int vinix_socket_pending(struct vinix_socket *socket);
void vinix_socket_abort_close(struct vinix_socket *socket);
int vinix_socket_bind(struct vinix_socket *socket, uint32_t address, uint16_t port);
int vinix_socket_connect(struct vinix_socket *socket, uint32_t address, uint16_t port);
int vinix_socket_listen(struct vinix_socket *socket, int backlog);
struct vinix_socket *vinix_socket_accept(struct vinix_socket *socket);
int vinix_socket_send(struct vinix_socket *socket, VINIX_NET_CONST void *data, size_t length,
                      uint32_t address, uint16_t port, int has_address);
int vinix_socket_recv(struct vinix_socket *socket, void *data, size_t length,
                      uint32_t *address, uint16_t *port);
int vinix_socket_shutdown(struct vinix_socket *socket, int how);
int vinix_socket_local(struct vinix_socket *socket, uint32_t *address, uint16_t *port);
int vinix_socket_peer(struct vinix_socket *socket, uint32_t *address, uint16_t *port);
int vinix_socket_ready(struct vinix_socket *socket);
int vinix_socket_error(struct vinix_socket *socket, int clear);
int vinix_socket_available(struct vinix_socket *socket);
int vinix_socket_receive_hoplimit(struct vinix_socket *socket);
void vinix_socket_icmp6_filter(struct vinix_socket *socket, void *filter, int set);
int vinix_socket_set_option(struct vinix_socket *socket, int level, int option,
                            int value);
int vinix_socket_get_option(struct vinix_socket *socket, int level, int option,
                            int *value);

uint32_t vinix_htonl(uint32_t value);
uint16_t vinix_htons(uint16_t value);

#endif
