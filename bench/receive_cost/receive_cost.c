// receive_cost <variant> <seconds> <work us> <request bytes> <response bytes>: 16 connections in a closed loop with an
// echo server of 16 processes. It prints the CPU of the client for each exchange: all, user, kernel, then the rate, the
// share of its core and the waits for each exchange. Variants are words joined with "-".
#define _GNU_SOURCE
#include <errno.h>
#include <linux/io_uring.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/mman.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <sys/syscall.h>
#include <time.h>
#include <unistd.h>
#define N 16
#define IN 32768
static int REQ, RESP; static double spin = 14e-6;
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec * 1e-9; }
static double cpu(int k) { struct rusage u; getrusage(RUSAGE_SELF, &u); double a = u.ru_utime.tv_sec + u.ru_utime.tv_usec * 1e-6, b = u.ru_stime.tv_sec + u.ru_stime.tv_usec * 1e-6; return k == 0 ? a + b : k == 1 ? a : b; }
static int fds[N]; static pid_t kids[N]; static int servers;
static void serve(int fd) {
  static char b[IN]; cpu_set_t s; CPU_ZERO(&s); for (int i = 1; i < servers + 1; i++) CPU_SET(i, &s); sched_setaffinity(0, sizeof s, &s);
  for (;;) { ssize_t n = recv(fd, b, sizeof b, 0); if (n <= 0) _exit(0); double e = now() + spin; while (now() < e); if (send(fd, b, RESP, MSG_NOSIGNAL) != RESP) _exit(0); }
}
static void connect_all(void) {
  int l = socket(AF_INET, SOCK_STREAM, 0); struct sockaddr_in a = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)}; bind(l, (void *)&a, sizeof a); listen(l, N); socklen_t z = sizeof a; getsockname(l, (void *)&a, &z); int one = 1;
  for (int i = 0; i < N; i++) { fds[i] = socket(AF_INET, SOCK_STREAM, 0); connect(fds[i], (void *)&a, sizeof a); int s = accept(l, 0, 0); setsockopt(fds[i], IPPROTO_TCP, TCP_NODELAY, &one, sizeof one); setsockopt(s, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    if (!(kids[i] = fork())) { for (int k = 0; k <= i; k++) close(fds[k]); close(l); serve(s); } close(s); }
  close(l);
}
static int ring; static unsigned *sqt, *sqm, *cqh, *cqt, *cqm; static struct io_uring_sqe *sqes; static struct io_uring_cqe *cqes; static unsigned pend;
static void die(const char *w) { perror(w); exit(1); }
static void ring_up(unsigned flags) {
  struct io_uring_params p = {0}; p.flags = IORING_SETUP_SINGLE_ISSUER | IORING_SETUP_SUBMIT_ALL | IORING_SETUP_CQSIZE | IORING_SETUP_NO_SQARRAY | flags; p.cq_entries = 256; ring = syscall(SYS_io_uring_setup, 64, &p); if (ring < 0) die("setup");
  size_t sz = p.cq_off.cqes + p.cq_entries * 16; char *m = mmap(0, sz, 3, MAP_SHARED | MAP_POPULATE, ring, 0); sqes = mmap(0, p.sq_entries * 64, 3, MAP_SHARED | MAP_POPULATE, ring, IORING_OFF_SQES);
  sqt = (void *)(m + p.sq_off.tail); sqm = (void *)(m + p.sq_off.ring_mask); cqh = (void *)(m + p.cq_off.head); cqt = (void *)(m + p.cq_off.tail); cqm = (void *)(m + p.cq_off.ring_mask); cqes = (void *)(m + p.cq_off.cqes);
}
static struct io_uring_sqe *sqe(int op, int fd, void *a, unsigned len, uint64_t ud) { struct io_uring_sqe *s = &sqes[(*sqt + pend) & *sqm]; memset(s, 0, 64); s->opcode = op; s->fd = fd; s->addr = (uintptr_t)a; s->len = len; s->user_data = ud; pend++; return s; }
static struct __kernel_timespec ts = {.tv_sec = 5}; static struct io_uring_getevents_arg arg; static int tmo, rfd; static int entry_fd;
static void enter(unsigned min) {
  unsigned n = pend, f = IORING_ENTER_GETEVENTS | (rfd ? IORING_ENTER_REGISTERED_RING : 0); __atomic_store_n(sqt, *sqt + n, __ATOMIC_RELEASE); pend = 0; int r;
  do r = tmo ? syscall(SYS_io_uring_enter, entry_fd, n, min, f | IORING_ENTER_EXT_ARG, &arg, sizeof arg) : syscall(SYS_io_uring_enter, entry_fd, n, min, f, 0, 0); while (r < 0 && errno == EINTR); if (r < 0) die("enter");
}
#define NB 64
static struct io_uring_buf_ring *br; static char *bufs; static unsigned short brt;
static void give(int id) { struct io_uring_buf *b = &br->bufs[brt & (NB - 1)]; b->addr = (uintptr_t)(bufs + id * IN); b->len = IN; b->bid = id; brt++; __atomic_store_n(&br->tail, brt, __ATOMIC_RELEASE); }
static void bufs_up(void) { br = mmap(0, NB * 16, 3, MAP_ANONYMOUS | MAP_PRIVATE, -1, 0); bufs = mmap(0, NB * IN, 3, MAP_ANONYMOUS | MAP_PRIVATE | MAP_POPULATE, -1, 0); struct io_uring_buf_reg r = {.ring_addr = (uintptr_t)br, .ring_entries = NB, .bgid = 0}; if (syscall(SYS_io_uring_register, ring, IORING_REGISTER_PBUF_RING, &r, 1)) die("pbuf"); for (int i = 0; i < NB; i++) give(i); }
static char in[N][IN], out[N][4096]; static uint64_t done, enters, e0; static double work, t0, c0, u0, s0, secs; static int got[N];
// 512 lines of straight code. `burn` runs the last `code` of them until 512 have run, so the count of instructions is one and
// the count of different lines is not.
extern char code_lines[];
#ifdef __aarch64__
__asm__(".p2align 6\n.globl code_lines\ncode_lines:\n.rept 512\n.p2align 6\n.rept 16\nadd x9, x9, #1\n.endr\n.endr\nret\n");
#define RUN_LINES(at) __asm__ volatile("blr %0" :: "r"(at) : "x9", "x30", "cc", "memory")
#else
__asm__(".p2align 6\n.globl code_lines\ncode_lines:\n.rept 512\n.p2align 6\n.rept 14\nadd $1, %rcx\n.endr\n.endr\nret\n");
#define RUN_LINES(at) __asm__ volatile("call *%0" :: "r"(at) : "rcx", "cc", "memory")
#endif
static int code;
static void burn(void) { if (code) { for (int i = 0; i < 512 / code; i++) RUN_LINES(code_lines + 64 * (512 - code)); return; } if (work > 0) { double e = now() + work; while (now() < e); } }
static int over(void) { static int warm = 0; double t = now(); if (!warm && t - t0 > 0.2) { warm = 1; t0 = t; c0 = cpu(0); u0 = cpu(1); s0 = cpu(2); done = 0; e0 = enters; } return warm && t - t0 > secs; }
#define HAS(w) (!!strstr(k, w))
int main(int c, char **v) {
  const char *k = v[1]; secs = atof(v[2]); work = atof(v[3]) * 1e-6; REQ = atoi(v[4]); RESP = atoi(v[5]); servers = 3; if (c > 6) spin = atof(v[6]) * 1e-6; connect_all(); cpu_set_t s; CPU_ZERO(&s); CPU_SET(0, &s); sched_setaffinity(0, sizeof s, &s); t0 = now(); tmo = HAS("tmo"); if (HAS("code")) code = atoi(strstr(k, "code") + 4); arg.ts = (uintptr_t)&ts;
  if (HAS("epoll")) {
    int e = epoll_create1(0), attempt = HAS("attempt"), shot = HAS("shot"); for (int i = 0; i < N; i++) { struct epoll_event x = {.events = EPOLLIN | (shot ? EPOLLONESHOT : 0), .data.u32 = i}; epoll_ctl(e, EPOLL_CTL_ADD, fds[i], &x); send(fds[i], out[i], REQ, MSG_NOSIGNAL); }
    struct epoll_event x[N];
    while (!over()) { int n = epoll_wait(e, x, N, tmo ? 5000 : -1); enters++;
      for (int j = 0; j < n; j++) { int i = x[j].data.u32; int r = recv(fds[i], in[i], IN, MSG_DONTWAIT); if (r <= 0 && !attempt) exit(2);
        while (r > 0) { if ((got[i] += r) >= RESP) { got[i] = 0; done++; burn(); send(fds[i], out[i], REQ, MSG_NOSIGNAL); if (!attempt) break; } else if (!attempt) break; r = recv(fds[i], in[i], IN, MSG_DONTWAIT); }
        if (shot) { struct epoll_event y = {.events = EPOLLIN | EPOLLONESHOT, .data.u32 = i}; epoll_ctl(e, EPOLL_CTL_MOD, fds[i], &y); } } }
  } else {
    int multi = HAS("multi"), first = HAS("first"), fixed = HAS("fixed"), direct = HAS("direct"), skip = HAS("skip"), bundle = 0; (void)bundle;
    ring_up(HAS("coop") ? IORING_SETUP_COOP_TASKRUN : IORING_SETUP_DEFER_TASKRUN | (HAS("flag") ? IORING_SETUP_TASKRUN_FLAG : 0)); if (multi) bufs_up(); entry_fd = ring;
    if (HAS("rfd")) { struct io_uring_rsrc_update u = {.offset = -1U, .data = ring}; if (syscall(SYS_io_uring_register, ring, IORING_REGISTER_RING_FDS, &u, 1) != 1) die("rfd"); entry_fd = u.offset; rfd = 1; }
    if (fixed && syscall(SYS_io_uring_register, ring, IORING_REGISTER_FILES, fds, N)) die("files");
#define SEND(i) do { if (direct) { send(fds[i], out[i], REQ, MSG_NOSIGNAL); } else { struct io_uring_sqe *q = sqe(IORING_OP_SEND, fixed ? (i) : fds[i], out[i], REQ, i); q->msg_flags = MSG_NOSIGNAL; if (fixed) q->flags |= IOSQE_FIXED_FILE; if (skip) q->flags |= IOSQE_CQE_SKIP_SUCCESS; } } while (0)
#define RECV(i) do { struct io_uring_sqe *q = sqe(IORING_OP_RECV, fixed ? (i) : fds[i], multi ? 0 : in[i] + got[i], multi ? 0 : IN - got[i], 100 + (i)); if (fixed) q->flags |= IOSQE_FIXED_FILE; if (multi) { q->ioprio = IORING_RECV_MULTISHOT | (first ? IORING_RECVSEND_POLL_FIRST : 0); q->flags |= IOSQE_BUFFER_SELECT; } else if (first) q->ioprio = IORING_RECVSEND_POLL_FIRST; } while (0)
    for (int i = 0; i < N; i++) { SEND(i); RECV(i); }
    while (!over()) { enter(1); enters++; unsigned h = *cqh, t = __atomic_load_n(cqt, __ATOMIC_ACQUIRE);
      for (; h != t; h++) { struct io_uring_cqe *q = &cqes[h & *cqm]; int i = q->user_data; if (i < 100) { if (q->res != REQ) exit(3); continue; } i -= 100; if (q->res <= 0) { fprintf(stderr, "recv %d\n", q->res); exit(4); }
        if (multi) { int id = q->flags >> 16; memcpy(in[i] + got[i], bufs + id * IN, q->res); give(id); }
        got[i] += q->res; int whole = got[i] >= RESP; if (whole) { got[i] = 0; done++; burn(); SEND(i); } if (!multi || !(q->flags & IORING_CQE_F_MORE)) RECV(i); }
      __atomic_store_n(cqh, h, __ATOMIC_RELEASE); }
  }
  double n = done; printf("%.3f %.3f %.3f %.0f %.3f %.3f\n", (cpu(0) - c0) / n * 1e6, (cpu(1) - u0) / n * 1e6, (cpu(2) - s0) / n * 1e6, n / (now() - t0), (cpu(0) - c0) / (now() - t0), (enters - e0) / n); for (int i = 0; i < N; i++) kill(kids[i], 9);
}
