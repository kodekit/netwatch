// Feasibility proof: hold the first packet of every outgoing flow, find its process, then release or refuse it.
#include <arpa/inet.h>
#include <errno.h>
#include <libproc.h>
#include <net/if_utun.h>
#include <netinet/in.h>
#include <netinet/ip.h>
#include <netinet/tcp.h>
#include <netinet/udp.h>
#include <poll.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/kern_control.h>
#include <sys/socket.h>
#include <sys/sys_domain.h>
#include <sys/time.h>
#include <unistd.h>
#define MARK 0x0c
static double now(void) { struct timeval t; gettimeofday(&t, 0); return t.tv_sec + t.tv_usec / 1e6; }
static int open_utun(char *name, socklen_t len) {
  int fd = socket(PF_SYSTEM, SOCK_DGRAM, SYSPROTO_CONTROL);
  struct ctl_info info = {0}; strcpy(info.ctl_name, UTUN_CONTROL_NAME);
  if (fd < 0 || ioctl(fd, CTLIOCGINFO, &info)) { perror("utun"); exit(1); }
  struct sockaddr_ctl a = {.sc_len = sizeof a, .sc_family = AF_SYSTEM, .ss_sysaddr = AF_SYS_CONTROL, .sc_id = info.ctl_id, .sc_unit = 0};
  if (connect(fd, (void *)&a, sizeof a)) { perror("connect utun"); exit(1); }
  getsockopt(fd, SYSPROTO_CONTROL, UTUN_OPT_IFNAME, name, &len);
  return fd;
}
static unsigned sum(const void *p, int n, unsigned s) { const unsigned char *b = p; for (; n > 1; n -= 2, b += 2) s += b[0] << 8 | b[1]; if (n) s += b[0] << 8; return s; }
static unsigned short fold(unsigned s) { while (s >> 16) s = (s & 0xffff) + (s >> 16); return htons(~s & 0xffff); }
static unsigned short l4sum(struct ip *ip, void *l4, int n) {
  return fold(sum(l4, n, sum(&ip->ip_src, 8, ip->ip_p + n)));
}
static int owner(int proto, unsigned short port, char *name) { // port in network order
  static int pids[8192]; static struct proc_fdinfo fds[16384];
  int n = proc_listallpids(pids, sizeof pids);
  for (int i = 0; i < n; i++) {
    int m = proc_pidinfo(pids[i], PROC_PIDLISTFDS, 0, fds, sizeof fds) / (int)sizeof *fds;
    for (int j = 0; j < m; j++) {
      if (fds[j].proc_fdtype != PROX_FDTYPE_SOCKET) continue;
      struct socket_fdinfo s;
      if (proc_pidfdinfo(pids[i], fds[j].proc_fd, PROC_PIDFDSOCKETINFO, &s, sizeof s) < (int)sizeof s) continue;
      struct in_sockinfo *in = s.psi.soi_kind == SOCKINFO_TCP ? &s.psi.soi_proto.pri_tcp.tcpsi_ini : s.psi.soi_kind == SOCKINFO_IN ? &s.psi.soi_proto.pri_in : 0;
      if (in && s.psi.soi_protocol == proto && (unsigned short)in->insi_lport == port) { proc_name(pids[i], name, 64); return pids[i]; }
    }
  }
  strcpy(name, "?"); return -1;
}
struct flow { unsigned src, dst; unsigned short sp, dp; int proto, verdict; double release; int len; char pkt[2048]; }; // verdict 0 allow 1 block 2 held
static struct flow flows[512]; static int nflows, raw4;
static void inject(struct flow *f) {
  char b[2048]; memcpy(b, f->pkt, f->len);
  struct ip *ip = (void *)b; int h = ip->ip_hl * 4, n = f->len - h;
  if (f->proto == IPPROTO_TCP) { struct tcphdr *t = (void *)(b + h); t->th_sum = 0; t->th_sum = l4sum(ip, t, n); }
  else { struct udphdr *u = (void *)(b + h); u->uh_sum = 0; u->uh_sum = l4sum(ip, u, n); }
  ip->ip_tos = MARK; ip->ip_len = f->len; ip->ip_off = ntohs(ip->ip_off); ip->ip_sum = 0; // Darwin wants host order here
  struct sockaddr_in to = {.sin_len = sizeof to, .sin_family = AF_INET, .sin_addr = ip->ip_dst};
  if (sendto(raw4, b, f->len, 0, (void *)&to, sizeof to) < 0) printf("inject failed: %s\n", strerror(errno));
}
static void refuse(int fd, struct flow *f) {
  struct { unsigned af; struct ip ip; struct tcphdr t; } __attribute__((packed)) r = {0};
  struct ip *ip = (void *)f->pkt; struct tcphdr *t = (void *)(f->pkt + ip->ip_hl * 4);
  if (f->proto != IPPROTO_TCP) return;
  r.af = htonl(AF_INET); r.ip.ip_v = 4; r.ip.ip_hl = 5; r.ip.ip_len = htons(40); r.ip.ip_ttl = 64; r.ip.ip_p = IPPROTO_TCP;
  r.ip.ip_src = ip->ip_dst; r.ip.ip_dst = ip->ip_src; r.ip.ip_sum = fold(sum(&r.ip, 20, 0));
  r.t.th_sport = t->th_dport; r.t.th_dport = t->th_sport; r.t.th_ack = htonl(ntohl(t->th_seq) + 1); r.t.th_off = 5; r.t.th_flags = TH_RST | TH_ACK;
  struct ip c = r.ip; struct tcphdr ct = r.t; r.t.th_sum = l4sum(&c, &ct, 20);
  if (write(fd, &r, sizeof r) < 0) perror("refuse");
}
int main(void) {
  setvbuf(stdout, 0, _IOLBF, 0);
  char name[32] = ""; int fd = open_utun(name, sizeof name), one = 1;
  raw4 = socket(AF_INET, SOCK_RAW, IPPROTO_RAW); setsockopt(raw4, IPPROTO_IP, IP_HDRINCL, &one, sizeof one);
  char cmd[256]; snprintf(cmd, sizeof cmd, "/sbin/ifconfig %s inet 10.255.77.1 10.255.77.2 mtu 1500 up", name); system(cmd);
  FILE *o = fopen("utun.name", "w"); fputs(name, o); fclose(o);
  for (;;) {
    struct pollfd p = {fd, POLLIN, 0}; poll(&p, 1, 50); double t = now();
    for (int i = 0; i < nflows; i++) if (flows[i].verdict == 2 && t >= flows[i].release) { flows[i].verdict = 0; inject(&flows[i]); printf("released held flow to port %d\n", ntohs(flows[i].dp)); }
    if (!(p.revents & POLLIN)) continue;
    char b[4096]; int n = (int)read(fd, b, sizeof b) - 4; struct ip *ip = (void *)(b + 4);
    if (n < 28 || n > 2048 || ip->ip_v != 4) { printf("other packet %d bytes v%d\n", n, ip->ip_v); continue; }
    unsigned short *ports = (void *)(b + 4 + ip->ip_hl * 4); struct flow *f = 0;
    for (int i = 0; i < nflows; i++) if (flows[i].sp == ports[0] && flows[i].dp == ports[1] && flows[i].dst == ip->ip_dst.s_addr && flows[i].proto == ip->ip_p) f = &flows[i];
    if (f && f->verdict == 2) continue; // a retry while held
    if (!f) {
      f = &flows[nflows < 511 ? nflows++ : 511]; *f = (struct flow){ip->ip_src.s_addr, ip->ip_dst.s_addr, ports[0], ports[1], ip->ip_p};
      char who[64]; int pid = owner(ip->ip_p, ports[0], who); double cost = (now() - t) * 1000;
      f->verdict = !strncmp(who, "blockme", 7) ? 1 : !strncmp(who, "askme", 5) ? 2 : 0; f->release = t + 5;
      printf("%s %s[%d] -> %s:%d %s lookup %.1f ms\n", f->proto == 6 ? "TCP" : "UDP", who, pid, inet_ntoa(ip->ip_dst), ntohs(ports[1]), (char *[]){"allow", "BLOCK", "HOLD"}[f->verdict], cost);
    }
    f->len = n; memcpy(f->pkt, b + 4, n);
    if (f->verdict == 0) inject(f); else if (f->verdict == 1) refuse(fd, f);
  }
}
