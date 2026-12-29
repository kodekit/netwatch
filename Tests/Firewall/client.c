// Test client, copied under several names so that each copy is a different program to the firewall.
//   client tcp|udp <address> <port> [type of service]   one exchange
//   client stay <address> <port>                        sends a byte twice a second until the connection ends
//   client later <address> <port>                       connects after five seconds
//   client listen <port>                                accepts one connection
#include <arpa/inet.h>
#include <errno.h>
#include <netdb.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>

static int result(const char *text, int ok) { printf("%s\n", text); return !ok; }

int main(int count, char **arg) {
    signal(SIGPIPE, SIG_IGN);
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (!strcmp(arg[1], "listen")) {
        int s = socket(AF_INET6, SOCK_STREAM, 0), on = 1; // Takes IPv4 calls as well.
        struct sockaddr_in6 at = {.sin6_len = sizeof at, .sin6_family = AF_INET6, .sin6_port = htons(atoi(arg[2]))};
        struct timeval wait = {20, 0};
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &on, sizeof on);
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
        if (bind(s, (struct sockaddr *)&at, sizeof at) || listen(s, 1)) return result(strerror(errno), 0);
        return result(accept(s, NULL, NULL) >= 0 ? "accepted" : strerror(errno), 0);
    }
    if (!strcmp(arg[1], "later")) sleep(5);
    int udp = !strcmp(arg[1], "udp");
    struct addrinfo hint = {.ai_socktype = udp ? SOCK_DGRAM : SOCK_STREAM, .ai_flags = AI_NUMERICHOST}, *to;
    if (getaddrinfo(arg[2], arg[3], &hint, &to)) return result("bad address", 0);
    int s = socket(to->ai_family, to->ai_socktype, 0), service = count > 4 ? atoi(arg[4]) : 0;
    struct timeval wait = {20, 0};
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &wait, sizeof wait);
    if (service) setsockopt(s, IPPROTO_IP, IP_TOS, &service, sizeof service);
    if (connect(s, to->ai_addr, to->ai_addrlen)) return result(strerror(errno), 0);
    if (!strcmp(arg[1], "stay")) {
        for (int i = 0; i < 80; i++) {
            if (send(s, "x", 1, 0) < 0) return result(strerror(errno), 0);
            if (i == 0) printf("connected\n");
            usleep(500000);
        }
        return result("still open", 1);
    }
    // "connect" succeeding is enough for TCP. UDP needs an answer; the question asks DNS for apple.com.
    if (!udp) return result("connected", 1);
    static const char question[] = "\x12\x34\x01\0\0\1\0\0\0\0\0\0\5apple\3com\0\0\1\0\1";
    char answer[600];
    if (send(s, question, sizeof question - 1, 0) < 0 || recv(s, answer, sizeof answer, 0) <= 0) return result(strerror(errno), 0);
    return result("answered", 1);
}
