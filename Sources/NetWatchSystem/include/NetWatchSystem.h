// Thin wrappers for macOS interfaces that Swift cannot import: utun, raw sockets, libproc sockets and BPF.
// Functions returning int give -1 on failure and leave the reason in errno.
#pragma once
#include <stdbool.h>
#include <stdint.h>

/// Creates a utun interface that lives as long as the returned descriptor.
int nw_open_tunnel(char name[32]);

/// Sends a complete IPv4 packet whose length and fragment fields are in host byte order, as Darwin expects.
int nw_send_ipv4(const uint8_t *packet, int length);
/// Sends one TCP or UDP segment from `source` with the given traffic class. macOS writes the IPv6 header.
int nw_send_ipv6(const uint8_t source[16], const uint8_t destination[16], int protocol, int traffic_class,
                 const uint8_t *segment, int length);

typedef struct {
    int32_t pid;
    uint8_t protocol;
    bool is_ipv6;
    uint16_t local_port, remote_port;
    /// IPv4 addresses use the first four bytes.
    uint8_t local[16], remote[16];
} nw_socket;

/// Fills `sockets` with TCP and UDP sockets of every process, up to `capacity`. Returns the count.
int nw_list_sockets(nw_socket *sockets, int capacity);
/// The process that owns a socket, preferring one connected to `remote_port`. Returns -1 when there is none.
int32_t nw_socket_owner(int protocol, uint16_t local_port, uint16_t remote_port);

/// Opens a capture of incoming DNS answers on one interface. `link_header` receives the size of its link header.
int nw_open_dns_capture(const char *interface, int *link_header, int *buffer_size);
/// Calls `body` with the DNS message of each captured packet in one read from the descriptor above.
void nw_each_dns_message(const uint8_t *buffer, int length, int link_header,
                         void (^body)(const uint8_t *message, int length));
