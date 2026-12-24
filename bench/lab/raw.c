#include <poll.h>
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
#include <linux/io_uring.h>
#include <sys/mman.h>
#include <sys/syscall.h>
#include <unistd.h>
#include <errno.h>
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
/* What a library adds: RAW_CODE lines of code run once a statement, each RAW_CODE_STRIDE bytes after the other, and RAW_DATA
   lines of data of a connection, each RAW_DATA_STRIDE bytes after the other. Half of them are written. */
static int code_lines, data_lines, code_stride = 64, data_stride = 64; static unsigned turn; static volatile char seen;
static char *sled, *touched;
static int code_run; /* So many lines after each other, and the next ones in the next page. */
static size_t place(int i) { return code_run ? (size_t)(i / code_run) * 4096 + (size_t)(i % code_run) * 64 + 64 * ((i / code_run * 7) % 40) : (size_t)i * code_stride; }
static int number(const char *name, int other) { return getenv(name) ? atoi(getenv(name)) : other; }
static void make_library(void) {
    code_lines = number("RAW_CODE", 0); data_lines = number("RAW_DATA", 0); code_stride = number("RAW_CODE_STRIDE", 64); data_stride = number("RAW_DATA_STRIDE", 64); code_run = number("RAW_CODE_RUN", 0);
    size_t bytes = place(code_lines + 1) + 8192;
    sled = mmap(0, bytes, PROT_READ | PROT_WRITE | PROT_EXEC, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    touched = mmap(0, (size_t)N * (data_lines + 1) * data_stride, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (sled == MAP_FAILED || touched == MAP_FAILED) { perror("mmap"); exit(1); }
    for (int i = 0; i <= code_lines; i++) {
        char *at = sled + place(i); size_t step = place(i + 1) - place(i);
#if defined(__aarch64__)
        uint32_t word = i < code_lines ? 0x14000000u | (uint32_t)(step / 4) : 0xd65f03c0u; memcpy(at, &word, 4);
#else
        int32_t far = (int32_t)step - 5; if (i < code_lines) { at[0] = (char)0xe9; memcpy(at + 1, &far, 4); } else at[0] = (char)0xc3;
#endif
    }
    __builtin___clear_cache(sled, sled + bytes);
}
static int uses_sve;
#if defined(__aarch64__)
__attribute__((target("+sve"), noinline)) static void use_sve(void) { __asm__ volatile(".arch_extension sve\n ptrue p0.b\n mov z0.b, p0/z, #1" ::: "z0", "p0"); }
#else
static void use_sve(void) {}
#endif
static void act_as_library(void) {
    if (uses_sve) use_sve();
    if (code_lines) ((void (*)(void))(sled + place(0)))();
    char *own = touched + (size_t)(turn++ % N) * data_lines * data_stride;
    for (int i = 0; i < data_lines; i++) { char *at = own + (size_t)i * data_stride; if (i & 1) *at = (char)i; else seen = *at; }
}
static void give(int fd) {
    act_as_library();
    key = (key * 1103515245 + 12345) & 0x7fffffff; int k = key % 10000 + 1;
    for (int i = 0; i < 4; i++) message[21 + i] = (char)(k >> (24 - 8 * i));
    if (send(fd, message, length, MSG_NOSIGNAL) != length) { perror("send"); exit(1); }
}
/* io_uring with no library. The letters: u = a multishot receive and a send of the ring, w = waits for the sends and one more,
   m = the send is a call of its own. */
static struct io_uring_params p; static int ring; static unsigned *sq_tail, *sq_mask, *cq_head, *cq_tail, *cq_mask;
static struct io_uring_sqe *sqes; static struct io_uring_cqe *cqes; static unsigned tail_local, pending;
static struct io_uring_buf_ring *buffers; static char *buffer_memory; static unsigned short buffer_tail;
#define BUFFERS 32
#define BUFFER_BYTES buffer_bytes
static int buffer_bytes = 2048;
static char messages[N][64]; static char own[N][16384];
static struct io_uring_sqe *entry(void) { struct io_uring_sqe *s = &sqes[tail_local & *sq_mask]; memset(s, 0, sizeof *s); tail_local++; pending++; return s; }
static void provide(int id) {
    struct io_uring_buf *b = &buffers->bufs[buffer_tail & (BUFFERS - 1)]; b->addr = (unsigned long)(buffer_memory + id * BUFFER_BYTES); b->len = BUFFER_BYTES; b->bid = id;
    __atomic_store_n(&buffers->tail, ++buffer_tail, __ATOMIC_RELEASE);
}
static void ring_start(void) {
    p.flags = IORING_SETUP_SINGLE_ISSUER | IORING_SETUP_DEFER_TASKRUN | IORING_SETUP_SUBMIT_ALL | IORING_SETUP_NO_SQARRAY;
    ring = syscall(SYS_io_uring_setup, 256, &p); if (ring < 0) { perror("io_uring_setup"); exit(1); }
    char *m = mmap(0, p.cq_off.cqes + p.cq_entries * sizeof *cqes, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_POPULATE, ring, IORING_OFF_SQ_RING);
    sqes = mmap(0, p.sq_entries * sizeof *sqes, PROT_READ | PROT_WRITE, MAP_SHARED | MAP_POPULATE, ring, IORING_OFF_SQES);
    sq_tail = (void *)(m + p.sq_off.tail); sq_mask = (void *)(m + p.sq_off.ring_mask);
    cq_head = (void *)(m + p.cq_off.head); cq_tail = (void *)(m + p.cq_off.tail); cq_mask = (void *)(m + p.cq_off.ring_mask); cqes = (void *)(m + p.cq_off.cqes);
    buffers = mmap(0, 65536 + BUFFERS * BUFFER_BYTES, PROT_READ | PROT_WRITE, MAP_ANONYMOUS | MAP_PRIVATE | MAP_POPULATE, -1, 0); buffer_memory = (char *)buffers + 65536;
    struct io_uring_buf_reg r = {.ring_addr = (unsigned long)buffers, .ring_entries = BUFFERS, .bgid = 0};
    if (syscall(SYS_io_uring_register, ring, IORING_REGISTER_PBUF_RING, &r, 1)) { perror("register"); exit(1); }
    for (int i = 0; i < BUFFERS; i++) provide(i);
}
static void ring_give(int fd, int index, int direct) {
    if (direct) { give(fd); return; }
    act_as_library();
    key = (key * 1103515245 + 12345) & 0x7fffffff; int k = key % 10000 + 1; char *m = messages[index]; memcpy(m, message, length);
    for (int i = 0; i < 4; i++) m[21 + i] = (char)(k >> (24 - 8 * i));
    struct io_uring_sqe *s = entry(); s->opcode = IORING_OP_SEND; s->fd = fd; s->addr = (unsigned long)m; s->len = length; s->msg_flags = MSG_NOSIGNAL; s->user_data = 1000;
}
static long long enters;
static int polls_first;
/* o = a receive for each answer, into the connection's own memory. p = a poll that stays, and a receive call. */
static void ask(int i, int *fds, int polls) {
    struct io_uring_sqe *s = entry(); s->fd = fds[i]; s->user_data = i;
    if (polls) { s->opcode = IORING_OP_POLL_ADD; s->poll32_events = POLLIN; s->len = IORING_POLL_ADD_MULTI; }
    else { s->opcode = IORING_OP_RECV; s->addr = (unsigned long)own[i]; s->len = sizeof own[i]; if (polls_first) s->ioprio = IORING_RECVSEND_POLL_FIRST; }
}
static void own_run(int *fds, double seconds, const char *raw) {
    int polls = !!strchr(raw, 'p'); polls_first = !!strchr(raw, 'f'); ring_start(); tail_local = *sq_tail;
    for (int i = 0; i < N; i++) { ask(i, fds, polls); give(fds[i]); }
    long long begin = 0, begin_cpu = 0, count = 0, start = wall(), now = start;
    while (now - start < (seconds + 0.2) * 1e9) {
        __atomic_store_n(sq_tail, tail_local, __ATOMIC_RELEASE);
        long done = syscall(SYS_io_uring_enter, ring, pending, 1, IORING_ENTER_GETEVENTS, 0, 0);
        if (done < 0) { perror("enter"); exit(1); }
        enters++; pending -= done;
        unsigned head = *cq_head, tail = __atomic_load_n(cq_tail, __ATOMIC_ACQUIRE);
        for (; head != tail; head++) {
            struct io_uring_cqe *c = &cqes[head & *cq_mask]; int i = c->user_data; long got = c->res;
            if (polls) { got = recv(fds[i], own[i], sizeof own[i], MSG_DONTWAIT); if (got < 0) continue; if (!(c->flags & IORING_CQE_F_MORE)) ask(i, fds, 1); }
            if (got > 5 && own[i][got - 6] == 'Z') { count++; give(fds[i]); }
            if (!polls) ask(i, fds, 0);
        }
        __atomic_store_n(cq_head, head, __ATOMIC_RELEASE);
        now = wall();
        if (!begin && now - start > 2e8) { begin = now; begin_cpu = cpu(); count = 0; enters = 0; }
    }
    fprintf(stderr, "enters a statement: %.3f\n", (double)enters / count);
    printf("{\"statements\": %lld, \"wall_ns\": %lld, \"cpu_us\": %lld}\n", count, now - begin, cpu() - begin_cpu);
}
static void ring_run(int *fds, double seconds, const char *raw) {
    int whole = !!strchr(raw, 'w'), direct = !!strchr(raw, 'm'); ring_start(); tail_local = *sq_tail;
    for (int i = 0; i < N; i++) { struct io_uring_sqe *s = entry(); s->opcode = IORING_OP_RECV; s->fd = fds[i]; s->flags = IOSQE_BUFFER_SELECT; s->ioprio = IORING_RECV_MULTISHOT; s->user_data = i; }
    for (int i = 0; i < N; i++) ring_give(fds[i], i, direct);
    long long begin = 0, begin_cpu = 0, count = 0, start = wall(), now = start; int first = 1;
    while (now - start < (seconds + 0.2) * 1e9) {
        __atomic_store_n(sq_tail, tail_local, __ATOMIC_RELEASE);
        int wait = 1 + (whole && !first ? pending : 0); first = 0;
        long done = syscall(SYS_io_uring_enter, ring, pending, wait, IORING_ENTER_GETEVENTS, 0, 0);
        if (done < 0) { perror("enter"); exit(1); }
        enters++;
        pending -= done;
        unsigned head = *cq_head, tail = __atomic_load_n(cq_tail, __ATOMIC_ACQUIRE);
        for (; head != tail; head++) {
            struct io_uring_cqe *c = &cqes[head & *cq_mask];
            if (c->user_data == 1000) { if (c->res != length) { fprintf(stderr, "sent %d\n", c->res); exit(1); } continue; }
            int id = c->flags >> IORING_CQE_BUFFER_SHIFT; char *b = buffer_memory + id * BUFFER_BYTES;
            if (c->res < 1 || !(c->flags & IORING_CQE_F_MORE)) { fprintf(stderr, "answer of %d\n", c->res); exit(1); }
            int ends = c->res > 5 && b[c->res - 6] == 'Z'; memcpy(input, b, c->res); provide(id); if (!ends) continue; count++; ring_give(fds[c->user_data], c->user_data, direct);
        }
        __atomic_store_n(cq_head, head, __ATOMIC_RELEASE);
        now = wall();
        if (!begin && now - start > 2e8) { begin = now; begin_cpu = cpu(); count = 0; enters = 0; }
    }
    fprintf(stderr, "enters a statement: %.3f\n", (double)enters / count);
    printf("{\"statements\": %lld, \"wall_ns\": %lld, \"cpu_us\": %lld}\n", count, now - begin, cpu() - begin_cpu);
}
int main(int argc, char **argv) {
    const char *raw = getenv("RAW"); if (!raw) raw = "";
    int batch = !!strchr(raw, 'b'), timed = !!strchr(raw, 't'), small = !!strchr(raw, 's'), quiet = !!strchr(raw, 'k');
    uses_sve = number("RAW_SVE", 0);
    double seconds = argc > 4 ? atof(argv[4]) : 1;
    int e = epoll_create1(0), fds[N];
    build(!!strchr(raw, 'd'));
    make_library();
    for (int i = 0; i < N; i++) {
        PGconn *c = PQconnectdb("");
        if (PQstatus(c) != CONNECTION_OK) { fprintf(stderr, "%s", PQerrorMessage(c)); return 1; }
        PGresult *r = PQprepare(c, "work", getenv("RAW_SQL"), 0, NULL);
        if (PQresultStatus(r) != PGRES_COMMAND_OK) { fprintf(stderr, "%s", PQerrorMessage(c)); return 1; }
        PQclear(r); PQsetnonblocking(c, 1);
        fds[i] = PQsocket(c); int off = 0; if (quiet) setsockopt(fds[i], SOL_SOCKET, SO_KEEPALIVE, &off, sizeof off);
        struct epoll_event w = {.events = EPOLLIN, .data.u32 = i}; epoll_ctl(e, EPOLL_CTL_ADD, fds[i], &w);
    }
    if (strchr(raw, 'o') || strchr(raw, 'p')) { own_run(fds, seconds, raw); return 0; }
    if (strchr(raw, 'B')) buffer_bytes = 16384;
    if (strchr(raw, 'u')) { ring_run(fds, seconds, raw); return 0; }
    for (int i = 0; i < N; i++) give(fds[i]);
    long long begin = 0, begin_cpu = 0, count = 0, start = wall(), now = start;
    while (now - start < (seconds + 0.2) * 1e9) {
        struct epoll_event events[N];
        int n = epoll_wait(e, events, N, timed ? 1000 : -1);
        for (int i = 0; i < n; i++) {
            int fd = fds[events[i].data.u32]; ssize_t got = recv(fd, input, small ? 2048 : sizeof input, 0);
            if (got < 1) { fprintf(stderr, "answer of %zd\n", got); return 1; }
            if (got < 6 || input[got - 6] != 'Z') continue;
            count++; if (!batch) give(fd);
        }
        if (batch) for (int i = 0; i < n; i++) give(fds[events[i].data.u32]);
        now = wall();
        if (!begin && now - start > 2e8) { begin = now; begin_cpu = cpu(); count = 0; }
    }
    printf("{\"statements\": %lld, \"wall_ns\": %lld, \"cpu_us\": %lld}\n", count, now - begin, cpu() - begin_cpu);
    return 0;
}
