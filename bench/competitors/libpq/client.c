/* libpq's side of the comparison with other libraries. The header of ../trompa/client.zig says what each program
   does. This one runs libpq's asynchronous calls on epoll, with binary parameters and results. A batch runs in
   pipeline mode, with one Sync at its end. */
#include <endian.h>
#include <fcntl.h>
#include <inttypes.h>
#include <libpq-fe.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/epoll.h>
#include <sys/resource.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

enum {
    CONNECTIONS_MAX = 64,
    /* The requests that the load generator can have on their way. */
    WAITING_MAX = 1024,
    BATCH_STATEMENTS = 16,
    MANY_ROWS = 100,
    KEYS = 10000,
    KEY_STEP = 7919,
    TEXT_BYTES = 33,
};

#define SECOND_NS UINT64_C(1000000000)
/* 2026-01-01 at midnight, in microseconds since PostgreSQL's epoch of 2000-01-01. */
#define FIRST_INSTANT_US INT64_C(820540800000000)

static const char ONE[] = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1";
static const char MANY[] = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= $1 ORDER BY id LIMIT 100";

struct message {
    uint32_t sequence;
    uint32_t key;
};

struct connection {
    PGconn *pg;
    bool is_busy;
    struct message request;
    uint32_t rows;
    uint64_t sum;
};

static struct connection connections[CONNECTIONS_MAX];
static int connection_count;
static int poll_descriptor;
static int statements = 1;
static int rows_per_statement = 1;
static uint64_t completed;

/* `serve` alone. */
static int load_descriptor = -1;
static struct message waiting[WAITING_MAX];
static size_t waiting_first, waiting_count;
static struct message answers[WAITING_MAX];
static size_t answer_count;

static void fail(const char *what, const char *why) {
    fprintf(stderr, "%s: %s\n", what, why);
    exit(1);
}

static uint64_t now_ns(void) {
    struct timespec time;
    clock_gettime(CLOCK_MONOTONIC, &time);
    return (uint64_t)time.tv_sec * SECOND_NS + (uint64_t)time.tv_nsec;
}

static uint64_t cpu_us(void) {
    struct rusage usage;
    getrusage(RUSAGE_SELF, &usage);
    return (uint64_t)(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000000 + (uint64_t)(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec);
}

static uint32_t next_key(void) {
    static uint32_t count;
    count++;
    return count * KEY_STEP % KEYS + 1;
}

static uint64_t expected_sum(uint32_t key, uint32_t rows) {
    uint64_t sum = 0;
    for (uint32_t id = key; id < key + rows; id++) sum += 2 * (uint64_t)id + TEXT_BYTES + (id % 2 == 0);
    return sum;
}

static void open_connection(struct connection *connection, bool is_batch, int index) {
    /* An empty string: each parameter comes from the variables of the environment. */
    connection->pg = PQconnectdb("");
    if (PQstatus(connection->pg) != CONNECTION_OK) fail("connect", PQerrorMessage(connection->pg));
    PGresult *prepared = PQprepare(connection->pg, "work", rows_per_statement == 1 ? ONE : MANY, 1, NULL);
    if (PQresultStatus(prepared) != PGRES_COMMAND_OK) fail("prepare", PQerrorMessage(connection->pg));
    PQclear(prepared);
    PQsetnonblocking(connection->pg, 1);
    if (is_batch && !PQenterPipelineMode(connection->pg)) fail("pipeline", PQerrorMessage(connection->pg));
    struct epoll_event interest = {.events = EPOLLIN, .data.u32 = (uint32_t)index};
    epoll_ctl(poll_descriptor, EPOLL_CTL_ADD, PQsocket(connection->pg), &interest);
}

static void start(struct connection *connection, struct message request) {
    connection->is_busy = true;
    connection->request = request;
    connection->rows = 0;
    connection->sum = 0;
    for (int index = 0; index < statements; index++) {
        uint32_t id = htobe32(request.key + (uint32_t)index);
        const char *values[] = {(const char *)&id};
        const int lengths[] = {sizeof id};
        const int formats[] = {1};
        if (!PQsendQueryPrepared(connection->pg, "work", 1, values, lengths, formats, 1)) fail("send", PQerrorMessage(connection->pg));
    }
    if (statements > 1 && !PQpipelineSync(connection->pg)) fail("sync", PQerrorMessage(connection->pg));
    /* A request is far shorter than the socket's buffer, so one call sends all of it. */
    if (PQflush(connection->pg) != 0) fail("flush", PQerrorMessage(connection->pg));
}

static void read_rows(struct connection *connection, const PGresult *result) {
    for (int row = 0; row < PQntuples(result); row++) {
        uint32_t id;
        uint64_t created_at;
        memcpy(&id, PQgetvalue(result, row, 0), sizeof id);
        memcpy(&created_at, PQgetvalue(result, row, 4), sizeof created_at);
        int64_t seconds = ((int64_t)be64toh(created_at) - FIRST_INSTANT_US) / 1000000;
        connection->sum += be32toh(id) + (uint64_t)PQgetlength(result, row, 1) + (uint64_t)PQgetlength(result, row, 2);
        connection->sum += (uint64_t)PQgetvalue(result, row, 3)[0] + (uint64_t)seconds;
        connection->rows++;
    }
}

static void finish(struct connection *connection) {
    uint32_t rows = (uint32_t)(statements * rows_per_statement);
    if (connection->rows != rows || connection->sum != expected_sum(connection->request.key, rows)) fail("rows", "wrong");
    connection->is_busy = false;
    completed += (uint64_t)statements;
    if (load_descriptor < 0) {
        start(connection, (struct message){0, next_key()});
        return;
    }
    answers[answer_count++] = connection->request;
    if (waiting_count == 0) return;
    start(connection, waiting[waiting_first]);
    waiting_first = (waiting_first + 1) % WAITING_MAX;
    waiting_count--;
}

/* Reads one result, and returns whether it ended the request. In pipeline mode a null result ends each statement and
   the Sync ends the request. */
static bool read_result(struct connection *connection) {
    PGresult *result = PQgetResult(connection->pg);
    if (result == NULL) return statements == 1;
    ExecStatusType status = PQresultStatus(result);
    if (status == PGRES_TUPLES_OK) read_rows(connection, result);
    else if (status != PGRES_PIPELINE_SYNC) fail("result", PQresultErrorMessage(result));
    PQclear(result);
    return status == PGRES_PIPELINE_SYNC;
}

static void on_readable(struct connection *connection) {
    if (!PQconsumeInput(connection->pg)) fail("read", PQerrorMessage(connection->pg));
    while (connection->is_busy && !PQisBusy(connection->pg)) {
        if (!read_result(connection)) continue;
        finish(connection);
        return;
    }
}

static struct connection *idle_connection(void) {
    for (int index = 0; index < connection_count; index++) {
        if (!connections[index].is_busy) return &connections[index];
    }
    return NULL;
}

static void read_requests(void) {
    struct message requests[WAITING_MAX];
    ssize_t bytes = read(load_descriptor, requests, sizeof requests);
    if (bytes <= 0) exit(0);
    for (size_t index = 0; index < (size_t)bytes / sizeof requests[0]; index++) {
        struct connection *connection = idle_connection();
        if (connection != NULL) {
            start(connection, requests[index]);
            continue;
        }
        waiting[(waiting_first + waiting_count) % WAITING_MAX] = requests[index];
        waiting_count++;
    }
}

static void write_answers(void) {
    if (answer_count == 0) return;
    ssize_t bytes = (ssize_t)(answer_count * sizeof answers[0]);
    if (write(load_descriptor, answers, (size_t)bytes) != bytes) exit(0);
    answer_count = 0;
}

static void tick(void) {
    struct epoll_event events[CONNECTIONS_MAX + 1];
    int count = epoll_wait(poll_descriptor, events, CONNECTIONS_MAX + 1, -1);
    for (int index = 0; index < count; index++) {
        if (events[index].data.u32 == CONNECTIONS_MAX) read_requests();
        else on_readable(&connections[events[index].data.u32]);
    }
    if (load_descriptor >= 0) write_answers();
}

static void keep_busy(uint64_t duration_ns) {
    uint64_t end_ns = now_ns() + duration_ns;
    while (now_ns() < end_ns) tick();
}

static void run_closed(uint64_t seconds) {
    for (int index = 0; index < connection_count; index++) start(&connections[index], (struct message){0, next_key()});
    keep_busy(SECOND_NS);
    uint64_t first_completed = completed, first_ns = now_ns(), first_us = cpu_us();
    keep_busy(seconds * SECOND_NS);
    printf("{\"statements\": %" PRIu64 ", \"wall_ns\": %" PRIu64 ", \"cpu_us\": %" PRIu64 "}\n", completed - first_completed, now_ns() - first_ns, cpu_us() - first_us);
}

static void run_serve(void) {
    struct epoll_event interest = {.events = EPOLLIN, .data.u32 = CONNECTIONS_MAX};
    epoll_ctl(poll_descriptor, EPOLL_CTL_ADD, load_descriptor, &interest);
    answers[answer_count++] = (struct message){0, 0};
    write_answers();
    for (;;) tick();
}

int main(int argc, char **argv) {
    if (argc != 5) fail("usage", "client <closed|serve> <one|batch|many> <connections> <seconds|descriptor>");
    if (strcmp(argv[2], "batch") == 0) statements = BATCH_STATEMENTS;
    if (strcmp(argv[2], "many") == 0) rows_per_statement = MANY_ROWS;
    connection_count = atoi(argv[3]);
    if (connection_count < 1 || connection_count > CONNECTIONS_MAX) fail("connections", "out of range");
    poll_descriptor = epoll_create1(0);
    for (int index = 0; index < connection_count; index++) open_connection(&connections[index], statements > 1, index);
    if (strcmp(argv[1], "closed") == 0) {
        run_closed((uint64_t)atoi(argv[4]));
        return 0;
    }
    load_descriptor = atoi(argv[4]);
    run_serve();
}
