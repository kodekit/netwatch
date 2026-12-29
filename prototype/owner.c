// Temporary: does macOS report the owner of an IPv6 socket that is still connecting?
#include "../Sources/NetWatchSystem/include/NetWatchSystem.h"
#include <arpa/inet.h>
#include <fcntl.h>
#include <libproc.h>
#include <stdio.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>
int main(void) {
    const char *to[] = {"203.0.113.9", "fd88::2"};
    for (int v6 = 0; v6 < 2; v6++) for (int udp = 0; udp < 2; udp++) {
        int ends[2]; pipe(ends);
        pid_t child = fork();
        if (!child) {
            int s = socket(v6 ? AF_INET6 : AF_INET, udp ? SOCK_DGRAM : SOCK_STREAM, 0); fcntl(s, F_SETFL, O_NONBLOCK);
            struct sockaddr_storage at = {0}; socklen_t n;
            if (v6) { struct sockaddr_in6 *a = (void *)&at; a->sin6_len = n = sizeof *a; a->sin6_family = AF_INET6; a->sin6_port = htons(80); inet_pton(AF_INET6, to[1], &a->sin6_addr); }
            else { struct sockaddr_in *a = (void *)&at; a->sin_len = n = sizeof *a; a->sin_family = AF_INET; a->sin_port = htons(80); inet_pton(AF_INET, to[0], &a->sin_addr); }
            int r = connect(s, (void *)&at, n); if (udp) send(s, "x", 1, 0);
            n = sizeof at; getsockname(s, (void *)&at, &n);
            unsigned short port = ntohs(((struct sockaddr_in *)&at)->sin_port);
            (void)r; write(ends[1], &port, 2); sleep(4); _exit(0);
        }
        unsigned short port; read(ends[0], &port, 2);
        printf("%s %s child %d port %d: owner %d\n", v6 ? "IPv6" : "IPv4", udp ? "udp" : "tcp", child, port, nw_socket_owner(udp ? 17 : 6, port, 80));
        struct proc_fdinfo f[64]; int c = proc_pidinfo(child, PROC_PIDLISTFDS, 0, f, sizeof f) / (int)sizeof *f;
        for (int i = 0; i < c; i++) if (f[i].proc_fdtype == PROX_FDTYPE_SOCKET) {
            struct socket_fdinfo s; int z = proc_pidfdinfo(child, f[i].proc_fd, PROC_PIDFDSOCKETINFO, &s, sizeof s);
            struct in_sockinfo *in = &s.psi.soi_proto.pri_in;
            printf("   size %d/%lu kind %d protocol %d family %d vflag %d lport %d fport %d\n", z, sizeof s, s.psi.soi_kind, s.psi.soi_protocol, s.psi.soi_family, in->insi_vflag, ntohs(in->insi_lport), ntohs(in->insi_fport));
        }
        kill(child, SIGKILL);
    }
}
// v2
