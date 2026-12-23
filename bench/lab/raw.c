/* A client with no library: the cost of the kernel alone, for each order of the calls. RAW=<letters>: b = receives first and
   then sends, t = a timeout, d = asks for the columns, s = 2 KiB for a receive, k = no keepalive. */
#include <libpq-fe.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <time.h>
#include <stdint.h>
#define N 16
static long long wall(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec * 1000000000LL + t.tv_nsec; }
static long long cpu(void) { struct rusage u; getrusage(RUSAGE_SELF, &u); return (u.ru_utime.tv_sec + u.ru_stime.tv_sec) * 1000000LL + u.ru_utime.tv_usec + u.ru_stime.tv_usec; }
static char message[64], input[16384];
static int length, key;
static void put(const void *b, int n) { memcpy(message + length, b, n); length += n; }
static void build(int describe) {
    put("B\0\0\0\034\0work\0\0\1\0\1\0\1\0\0\0\4\0\0\0\1\0\1\0\1", 29);
    if (describe) put("D\0\0\0\6P\0", 7);
    put("E\0\0\0\11\0\0\0\0\0", 10); put("S\0\0\0\4", 5);
}
static void give(int fd) {
    key = (key * 1103515245 + 12345) & 0x7fffffff; int k = key % 10000 + 1;
    for (int i = 0; i < 4; i++) message[21 + i] = (char)(k >> (24 - 8 * i));
    if (send(fd, message, length, MSG_NOSIGNAL) != length) { perror("send"); exit(1); }
}
int main(int argc, char **argv) {
    const char *raw = getenv("RAW"); if (!raw) raw = "";
    int batch = !!strchr(raw, 'b'), timed = !!strchr(raw, 't'), small = !!strchr(raw, 's'), quiet = !!strchr(raw, 'k');
    double seconds = argc > 4 ? atof(argv[4]) : 1;
    int e = epoll_create1(0), fds[N];
    build(!!strchr(raw, 'd'));
    for (int i = 0; i < N; i++) {
        PGconn *c = PQconnectdb("");
        if (PQstatus(c) != CONNECTION_OK) { fprintf(stderr, "%s", PQerrorMessage(c)); return 1; }
        PGresult *r = PQprepare(c, "work", getenv("RAW_SQL"), 0, NULL);
        if (PQresultStatus(r) != PGRES_COMMAND_OK) { fprintf(stderr, "%s", PQerrorMessage(c)); return 1; }
        PQclear(r); PQsetnonblocking(c, 1);
        fds[i] = PQsocket(c); int off = 0; if (quiet) setsockopt(fds[i], SOL_SOCKET, SO_KEEPALIVE, &off, sizeof off);
        struct epoll_event w = {.events = EPOLLIN, .data.u32 = i}; epoll_ctl(e, EPOLL_CTL_ADD, fds[i], &w);
    }
    for (int i = 0; i < N; i++) give(fds[i]);
    long long begin = 0, begin_cpu = 0, count = 0, start = wall(), now = start;
    while (now - start < (seconds + 0.2) * 1e9) {
        struct epoll_event events[N];
        int n = epoll_wait(e, events, N, timed ? 1000 : -1);
        for (int i = 0; i < n; i++) {
            int fd = fds[events[i].data.u32]; ssize_t got = recv(fd, input, small ? 2048 : sizeof input, 0);
            if (got < 6 || input[got - 6] != 'Z') { fprintf(stderr, "answer of %zd\n", got); return 1; }
            count++; if (!batch) give(fd);
        }
        if (batch) for (int i = 0; i < n; i++) give(fds[events[i].data.u32]);
        now = wall();
        if (!begin && now - start > 2e8) { begin = now; begin_cpu = cpu(); count = 0; }
    }
    printf("{\"statements\": %lld, \"wall_ns\": %lld, \"cpu_us\": %lld}\n", count, now - begin, cpu() - begin_cpu);
    return 0;
}
