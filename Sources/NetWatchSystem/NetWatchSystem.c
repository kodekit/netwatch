#include "NetWatchSystem.h"

#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <net/bpf.h>
#include <net/if.h>
#include <net/if_utun.h>
#include <netinet/in.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <unistd.h>

static int fail(int fd) {
    int reason = errno;
    if (fd >= 0) close(fd);
    errno = reason;
    return -1;
}

// MARK: - Tunnel

int nw_open_tunnel(char name[32]) {
    int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
    if (fd < 0) return -1;
    struct ctl_info info = {0};
    strlcpy(info.ctl_name, UTUN_CONTROL_NAME, sizeof info.ctl_name);
    if (ioctl(fd, CTLIOCGINFO, &info)) return fail(fd);
    struct sockaddr_ctl address = {.sc_len = sizeof address, .sc_family = AF_SYSTEM, .ss_sysaddr = AF_SYS_CONTROL,
                                   .sc_id = info.ctl_id, .sc_unit = 0};
    if (connect(fd, (struct sockaddr *)&address, sizeof address)) return fail(fd);
    socklen_t length = 32;
    if (getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &length)) return fail(fd);
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    return fd;
}

// MARK: - Sending

static int raw_ipv4 = -1;

static void open_raw_ipv4(void) {
    int on = 1;
    raw_ipv4 = socket(AF_INET, SOCK_RAW, IPPROTO_RAW);
    setsockopt(raw_ipv4, IPPROTO_IP, IP_HDRINCL, &on, sizeof on);
    setsockopt(raw_ipv4, SOL_SOCKET, SO_BROADCAST, &on, sizeof on);
    fcntl(raw_ipv4, F_SETFD, FD_CLOEXEC);
}

int nw_send_ipv4(const uint8_t *packet, int length) {
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, open_raw_ipv4);
    struct sockaddr_in to = {.sin_len = sizeof to, .sin_family = AF_INET};
    memcpy(&to.sin_addr, packet + 16, 4);
    return (int)sendto(raw_ipv4, packet, (size_t)length, 0, (struct sockaddr *)&to, sizeof to);
}

int nw_send_ipv6(const uint8_t source[16], const uint8_t destination[16], int protocol,
                 const uint8_t *segment, int length) {
    int fd = socket(AF_INET6, SOCK_RAW, protocol);
    if (fd < 0) return -1;
    struct sockaddr_in6 from = {.sin6_len = sizeof from, .sin6_family = AF_INET6}, to = from;
    memcpy(&from.sin6_addr, source, 16);
    memcpy(&to.sin6_addr, destination, 16);
    if (bind(fd, (struct sockaddr *)&from, sizeof from)) return fail(fd);
    ssize_t sent = sendto(fd, segment, (size_t)length, 0, (struct sockaddr *)&to, sizeof to);
    if (sent < 0) return fail(fd);
    close(fd);
    return (int)sent;
}

// MARK: - Sockets of other processes

/// Calls `body` for each TCP and UDP socket of a process until it returns true.
static bool each_socket(pid_t pid, bool (^body)(const nw_socket *socket)) {
    int size = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, NULL, 0);
    if (size <= 0) return false;
    size += 32 * (int)sizeof(struct proc_fdinfo); // room for descriptors opened meanwhile
    struct proc_fdinfo *files = malloc((size_t)size);
    if (!files) return false;
    int count = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, files, size) / (int)sizeof *files;
    bool done = false;
    for (int i = 0; i < count && !done; i++) {
        if (files[i].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
        struct socket_fdinfo info;
        if (proc_pidfdinfo(pid, files[i].proc_fd, PROC_PIDFDSOCKETINFO, &info, sizeof info) < (int)sizeof info) continue;
        struct in_sockinfo *in;
        if (info.psi.soi_kind == SOCKINFO_TCP) in = &info.psi.soi_proto.pri_tcp.tcpsi_ini;
        else if (info.psi.soi_kind == SOCKINFO_IN && info.psi.soi_protocol == IPPROTO_UDP) in = &info.psi.soi_proto.pri_in;
        else continue;
        nw_socket found = {.pid = pid, .protocol = (uint8_t)info.psi.soi_protocol, .is_ipv6 = !(in->insi_vflag & INI_IPV4),
                           .local_port = ntohs((uint16_t)in->insi_lport), .remote_port = ntohs((uint16_t)in->insi_fport)};
        if (found.is_ipv6) {
            memcpy(found.local, &in->insi_laddr.ina_6, 16);
            memcpy(found.remote, &in->insi_faddr.ina_6, 16);
        } else {
            memcpy(found.local, &in->insi_laddr.ina_46.i46a_addr4, 4);
            memcpy(found.remote, &in->insi_faddr.ina_46.i46a_addr4, 4);
        }
        done = body(&found);
    }
    free(files);
    return done;
}

static int list_processes(pid_t **pids) {
    int capacity = proc_listallpids(NULL, 0) + 64;
    *pids = calloc((size_t)capacity, sizeof(pid_t));
    return *pids ? proc_listallpids(*pids, capacity * (int)sizeof(pid_t)) : 0;
}

int nw_list_sockets(nw_socket *sockets, int capacity) {
    pid_t *pids;
    int processes = list_processes(&pids);
    __block int count = 0;
    for (int i = 0; i < processes && count < capacity; i++) {
        each_socket(pids[i], ^bool(const nw_socket *socket) {
            sockets[count++] = *socket;
            return count == capacity;
        });
    }
    free(pids);
    return count;
}

int32_t nw_socket_owner(int protocol, uint16_t local_port, uint16_t remote_port) {
    // Whoever connected last is likely to connect next.
    static _Atomic pid_t recent[8];
    static _Atomic unsigned next;
    __block pid_t fallback = -1;
    bool (^matches)(const nw_socket *) = ^bool(const nw_socket *socket) {
        if (socket->protocol != protocol || socket->local_port != local_port) return false;
        if (socket->remote_port == remote_port) return true;
        // An unconnected UDP socket, or a listening one for incoming connections.
        if (socket->remote_port == 0 && fallback < 0) fallback = socket->pid;
        return false;
    };
    for (int i = 0; i < 8; i++) {
        pid_t pid = recent[i];
        if (pid > 0 && each_socket(pid, matches)) return pid;
    }
    if (fallback >= 0) return fallback;
    pid_t *pids, owner = -1;
    int processes = list_processes(&pids);
    for (int i = 0; i < processes && owner < 0; i++) {
        if (each_socket(pids[i], matches)) owner = pids[i];
    }
    free(pids);
    if (owner < 0) owner = fallback;
    if (owner > 0) recent[next++ % 8] = owner;
    return owner;
}

// MARK: - DNS answers

int nw_open_dns_capture(const char *interface, int *link_header, int *buffer_size) {
    int fd = -1;
    char path[16];
    for (int i = 0; i < 256 && fd < 0; i++) {
        snprintf(path, sizeof path, "/dev/bpf%d", i);
        fd = open(path, O_RDONLY | O_CLOEXEC);
        if (fd < 0 && errno != EBUSY) return -1;
    }
    if (fd < 0) return -1;
    struct ifreq request = {0};
    strlcpy(request.ifr_name, interface, sizeof request.ifr_name);
    // On loopback every packet is both sent and received. Seeing one twice does no harm.
    u_int on = 1, see_sent = !strncmp(interface, "lo", 2), type, size;
    if (ioctl(fd, BIOCSETIF, &request) || ioctl(fd, BIOCIMMEDIATE, &on) || ioctl(fd, BIOCSSEESENT, &see_sent)
        || ioctl(fd, BIOCGDLT, &type) || ioctl(fd, BIOCGBLEN, &size)) return fail(fd);
    if (type != DLT_EN10MB && type != DLT_NULL) { errno = ENOTSUP; return fail(fd); }
    u_int ip = type == DLT_EN10MB ? 14 : 4;
    // Accept UDP from port 53 over IPv4 or IPv6.
    struct bpf_insn program[] = {
        BPF_STMT(BPF_LD | BPF_B | BPF_ABS, ip),
        BPF_STMT(BPF_ALU | BPF_AND | BPF_K, 0xf0),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 0x40, 0, 5),
        BPF_STMT(BPF_LD | BPF_B | BPF_ABS, ip + 9),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, IPPROTO_UDP, 0, 8),
        BPF_STMT(BPF_LDX | BPF_B | BPF_MSH, ip),
        BPF_STMT(BPF_LD | BPF_H | BPF_IND, ip),
        BPF_JUMP(BPF_JMP | BPF_JA, 3, 0, 0),
        BPF_STMT(BPF_LD | BPF_B | BPF_ABS, ip + 6),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, IPPROTO_UDP, 0, 3),
        BPF_STMT(BPF_LD | BPF_H | BPF_ABS, ip + 40),
        BPF_JUMP(BPF_JMP | BPF_JEQ | BPF_K, 53, 0, 1),
        BPF_STMT(BPF_RET | BPF_K, (u_int)-1),
        BPF_STMT(BPF_RET | BPF_K, 0),
    };
    struct bpf_program filter = {sizeof program / sizeof *program, program};
    if (ioctl(fd, BIOCSETF, &filter)) return fail(fd);
    *link_header = (int)ip;
    *buffer_size = (int)size;
    return fd;
}

void nw_each_dns_message(const uint8_t *buffer, int length, int link_header,
                         void (^body)(const uint8_t *message, int length)) {
    for (int at = 0; at + (int)sizeof(struct bpf_hdr) <= length;) {
        struct bpf_hdr header;
        memcpy(&header, buffer + at, sizeof header);
        const uint8_t *ip = buffer + at + header.bh_hdrlen + link_header;
        int size = (int)header.bh_caplen - link_header;
        if (header.bh_caplen > (uint32_t)(length - at) || size < 1) return;
        int skip = (ip[0] >> 4 == 6 ? 40 : (ip[0] & 15) * 4) + 8;
        if (size > skip) body(ip + skip, size - skip);
        at += (int)BPF_WORDALIGN(header.bh_hdrlen + header.bh_caplen);
    }
}
