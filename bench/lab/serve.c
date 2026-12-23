#define _GNU_SOURCE
#include <fcntl.h>
/* serve.c: answers the load generator with no library. n = with Nagle's algorithm. RAW=t has a thread for each connection, e one thread with epoll, and u
   one thread with io_uring. <binary> serve one 16 <descriptor> */
#define main raw_main
#include "raw.c"
#undef main
#include <pthread.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
struct work { unsigned sequence, key; };
static int requests, fd_of[N];
static void ask_server(int fd, unsigned number) {
    char m[64]; memcpy(m, message, length); for (int i = 0; i < 4; i++) m[21 + i] = (char)(number >> (24 - 8 * i));
    if (send(fd, m, length, MSG_NOSIGNAL) != length) { perror("send"); exit(1); }
}
static void answer(struct work w) { if (write(requests, &w, sizeof w) != sizeof w) exit(0); }
static int is_end(const char *b, long got) { if (got < 1) { fprintf(stderr, "answer of %ld\n", got); exit(1); } return got > 5 && b[got - 6] == 'Z'; }
static void *thread(void *argument) {
    int fd = fd_of[(long)argument], e = epoll_create1(0); char b[16384];
    struct epoll_event w = {.events = EPOLLIN | EPOLLEXCLUSIVE}; epoll_ctl(e, EPOLL_CTL_ADD, requests, &w);
    for (;;) {
        struct epoll_event one; struct work next; if (epoll_wait(e, &one, 1, -1) != 1) continue;
        long got = recv(requests, &next, sizeof next, MSG_DONTWAIT); if (got < 0 && errno == EAGAIN) continue; if (got != sizeof next) exit(0);
        ask_server(fd, next.key); while (!is_end(b, recv(fd, b, sizeof b, 0))) {} answer(next);
    }
}
static struct work running[N], waiting[65536]; static int idle[N], idle_count; static unsigned first, last;
static void start_next(void) { while (idle_count && first != last) { int i = idle[--idle_count]; running[i] = waiting[first++ & 65535]; ask_server(fd_of[i], running[i].key); } }
static void take(const char *b, long got) { if (got < 1) exit(0); for (long at = 0; at < got; at += 8) memcpy(&waiting[last++ & 65535], b + at, 8); start_next(); }
static void finish(int i) { answer(running[i]); idle[idle_count++] = i; start_next(); }
static void with_epoll(void) {
    int e = epoll_create1(0); char b[16384]; struct epoll_event w = {.events = EPOLLIN, .data.u32 = N}; epoll_ctl(e, EPOLL_CTL_ADD, requests, &w);
    for (int i = 0; i < N; i++) { w.data.u32 = i; epoll_ctl(e, EPOLL_CTL_ADD, fd_of[i], &w); }
    for (;;) {
        struct epoll_event events[N + 1]; int n = epoll_wait(e, events, N + 1, -1);
        for (int k = 0; k < n; k++) { int i = events[k].data.u32; if (i == N) take(b, recv(requests, b, sizeof b, 0)); else if (is_end(b, recv(fd_of[i], b, sizeof b, 0))) finish(i); }
    }
}
static void with_ring(void) {
    ring_start(); tail_local = *sq_tail;
    for (int i = 0; i <= N; i++) { struct io_uring_sqe *s = entry(); s->opcode = IORING_OP_RECV; s->fd = i == N ? requests : fd_of[i]; s->flags = IOSQE_BUFFER_SELECT; s->ioprio = IORING_RECV_MULTISHOT; s->user_data = i; }
    for (;;) {
        __atomic_store_n(sq_tail, tail_local, __ATOMIC_RELEASE);
        long done = syscall(SYS_io_uring_enter, ring, pending, 1, IORING_ENTER_GETEVENTS, 0, 0); if (done < 0) { perror("enter"); exit(1); } pending -= done;
        unsigned head = *cq_head, tail = __atomic_load_n(cq_tail, __ATOMIC_ACQUIRE);
        for (; head != tail; head++) {
            struct io_uring_cqe *c = &cqes[head & *cq_mask]; int i = c->user_data; if (c->res < 1) exit(0);
            int id = c->flags >> IORING_CQE_BUFFER_SHIFT; char *b = buffer_memory + id * BUFFER_BYTES;
            if (i == N) take(b, c->res); else if (is_end(b, c->res)) finish(i);
            provide(id);
        }
        __atomic_store_n(cq_head, head, __ATOMIC_RELEASE);
    }
}
int main(int argc, char **argv) {
    const char *raw = getenv("RAW"); requests = atoi(argv[4]); build(0); make_library();
    for (int i = 0; i < N; i++) {
        PGconn *c = PQconnectdb(""); if (PQstatus(c) != CONNECTION_OK) { fprintf(stderr, "%s", PQerrorMessage(c)); return 1; }
        PGresult *r = PQprepare(c, "work", "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1", 0, NULL); PQclear(r);
        fd_of[i] = PQsocket(c); int flags = fcntl(fd_of[i], F_GETFL); fcntl(fd_of[i], F_SETFL, flags & ~O_NONBLOCK); idle[idle_count++] = i;
        int off = 0; if (strchr(raw, 'n')) setsockopt(fd_of[i], IPPROTO_TCP, TCP_NODELAY, &off, sizeof off);
    }
    for (int turn = 0; turn < 20 * N; turn++) { ask_server(fd_of[turn % N], turn + 1); while (!is_end(input, recv(fd_of[turn % N], input, sizeof input, 0))) {} }
    if (*raw == 't') for (long i = 0; i < N; i++) { pthread_t t; pthread_create(&t, 0, thread, (void *)i); }
    answer((struct work){0, 0});
    if (*raw == 't') for (;;) pause();
    if (*raw == 'e') with_epoll(); else with_ring();
}
