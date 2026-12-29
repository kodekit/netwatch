// client tcp|udp address port : one HTTP request or one DNS question; prints the result and time taken.
#include <arpa/inet.h>
#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/time.h>
#include <unistd.h>
int main(int c, char **v) {
  int udp = v[1][0] == 'u', s = socket(AF_INET, udp ? SOCK_DGRAM : SOCK_STREAM, 0); struct timeval a, b, w = {12, 0};
  struct sockaddr_in to = {.sin_len = sizeof to, .sin_family = AF_INET, .sin_port = htons(atoi(v[3]))}; inet_pton(AF_INET, v[2], &to.sin_addr);
  setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, &w, sizeof w); gettimeofday(&a, 0); char r[600]; int n = -1; const char *step = "connect";
  if (!connect(s, (void *)&to, sizeof to)) {
    const char q[] = "\x12\x34\x01\0\0\1\0\0\0\0\0\0\5apple\3com\0\0\1\0\1", h[] = "GET / HTTP/1.0\r\nHost: 1.1.1.1\r\n\r\n";
    step = "send"; if (send(s, udp ? q : h, udp ? sizeof q - 1 : sizeof h - 1, 0) > 0) { step = "receive"; n = (int)recv(s, r, sizeof r, 0); }
  }
  int e = errno; gettimeofday(&b, 0);
  printf("%s %s: %s in %.0f ms\n", strrchr(v[0], '/') + 1, v[1], n > 0 ? "answered" : strerror(e), (b.tv_sec - a.tv_sec) * 1e3 + (b.tv_usec - a.tv_usec) / 1e3);
  if (n <= 0) printf("  failed at %s\n", step);
  return n <= 0;
}
