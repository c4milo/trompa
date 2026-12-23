// pgx's side of the comparison with other libraries. The header of ../trompa/client.zig says what each program does.
// This one has a goroutine for each connection. A batch is a pgx.Batch, which pgx sends with one Sync at its end.
package main

import (
	"context"
	"encoding/binary"
	"fmt"
	"io"
	"log"
	"os"
	"strconv"
	"sync"
	"sync/atomic"
	"syscall"
	"time"

	"github.com/jackc/pgx/v5"
)

const (
	one  = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1"
	many = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= $1 ORDER BY id LIMIT 100"

	batchStatements = 16
	manyRows        = 100
	copyRows        = 1000
	keys            = 10_000
	keyStep         = 7919
	textBytes       = 33
	messageBytes    = 8
	inFlightMax     = 1024
)

var firstSecond = time.Date(2026, 1, 1, 0, 0, 0, 0, time.UTC).Unix()

// users holds the rows of every load, made before the work starts, as pgx takes them. The place of a row is its key.
var users [keys + copyRows + 1][]any

var copyColumns = []string{"id", "email", "name", "is_active", "created_at"}

func makeUsers() {
	for id := range users {
		users[id] = []any{int32(id), fmt.Sprintf("user%06d@example.com", id), fmt.Sprintf("Name %06d", id), id%2 == 0, time.Unix(firstSecond+int64(id), 0)}
	}
}

// run asks for the rows of the key on a connection, and gives how many came and what they add up to.
type run func(connection *pgx.Conn, key uint32) (rows uint32, sum uint64, err error)

func main() {
	log.SetFlags(0)
	if len(os.Args) != 5 {
		log.Fatal("client <closed|serve> <one|batch|many|copy> <connections> <seconds|descriptor>")
	}
	connections, last := number(os.Args[3]), number(os.Args[4])
	work, statements, rows := workOf(os.Args[2])
	opened := make([]*pgx.Conn, connections)
	for index := range opened {
		// An empty string: each parameter comes from the variables of the environment.
		connection, err := pgx.Connect(context.Background(), "")
		if err != nil {
			log.Fatal(err)
		}
		opened[index] = connection
	}
	checked := func(connection *pgx.Conn, key uint32) {
		got, sum, err := work(connection, key)
		if err != nil {
			log.Fatal(err)
		}
		if got != statements*rows || sum != expectedSum(key, got) {
			log.Fatal("wrong rows")
		}
	}
	if os.Args[1] == "closed" {
		runClosed(opened, checked, uint64(statements), time.Duration(last)*time.Second)
		return
	}
	serve(opened, checked, last)
}

func number(text string) int {
	value, err := strconv.Atoi(text)
	if err != nil {
		log.Fatal(err)
	}
	return value
}

func workOf(name string) (work run, statements, rows uint32) {
	switch name {
	case "one":
		return func(connection *pgx.Conn, key uint32) (uint32, uint64, error) { return query(connection, one, key) }, 1, 1
	case "many":
		return func(connection *pgx.Conn, key uint32) (uint32, uint64, error) { return query(connection, many, key) }, 1, manyRows
	case "batch":
		return batch, batchStatements, 1
	case "copy":
		makeUsers()
		return copyIn, 1, copyRows
	}
	log.Fatal("unknown work")
	return nil, 0, 0
}

func query(connection *pgx.Conn, sql string, key uint32) (uint32, uint64, error) {
	rows, err := connection.Query(context.Background(), sql, int32(key))
	if err != nil {
		return 0, 0, err
	}
	return read(rows)
}

// copyIn loads the rows from the key on, in the binary format.
func copyIn(connection *pgx.Conn, key uint32) (uint32, uint64, error) {
	rows := pgx.CopyFromRows(users[key : key+copyRows])
	count, err := connection.CopyFrom(context.Background(), pgx.Identifier{"bench_copied"}, copyColumns, rows)
	return uint32(count), expectedSum(key, uint32(count)), err
}

func batch(connection *pgx.Conn, key uint32) (count uint32, sum uint64, err error) {
	var statements pgx.Batch
	for index := range uint32(batchStatements) {
		statements.Queue(one, int32(key+index))
	}
	results := connection.SendBatch(context.Background(), &statements)
	for range batchStatements {
		rows, err := results.Query()
		if err != nil {
			return 0, 0, err
		}
		more, part, err := read(rows)
		if err != nil {
			return 0, 0, err
		}
		count += more
		sum += part
	}
	return count, sum, results.Close()
}

func read(rows pgx.Rows) (count uint32, sum uint64, err error) {
	var (
		id          int32
		email, name string
		isActive    bool
		createdAt   time.Time
	)
	for rows.Next() {
		if err := rows.Scan(&id, &email, &name, &isActive, &createdAt); err != nil {
			return 0, 0, err
		}
		count++
		sum += uint64(id) + uint64(len(email)) + uint64(len(name)) + uint64(createdAt.Unix()-firstSecond)
		if isActive {
			sum++
		}
	}
	return count, sum, rows.Err()
}

func expectedSum(key, rows uint32) uint64 {
	var sum uint64
	for id := uint64(key); id < uint64(key+rows); id++ {
		sum += 2*id + textBytes + (id+1)%2
	}
	return sum
}

type mark struct {
	completed uint64
	wall      time.Time
	cpu       time.Duration
}

func markOf(completed *atomic.Uint64) mark {
	var usage syscall.Rusage
	if err := syscall.Getrusage(syscall.RUSAGE_SELF, &usage); err != nil {
		log.Fatal(err)
	}
	return mark{completed.Load(), time.Now(), time.Duration(usage.Utime.Nano() + usage.Stime.Nano())}
}

// runClosed runs for a second first, and then it measures.
func runClosed(connections []*pgx.Conn, work func(*pgx.Conn, uint32), statements uint64, duration time.Duration) {
	var completed atomic.Uint64
	var asked atomic.Uint32
	for _, connection := range connections {
		go func() {
			for {
				work(connection, asked.Add(1)*keyStep%keys+1)
				completed.Add(statements)
			}
		}()
	}
	time.Sleep(time.Second)
	start := markOf(&completed)
	time.Sleep(duration)
	end := markOf(&completed)
	fmt.Printf("{\"statements\": %d, \"wall_ns\": %d, \"cpu_us\": %d}\n",
		end.completed-start.completed, end.wall.Sub(start.wall).Nanoseconds(), (end.cpu - start.cpu).Microseconds())
}

// queue has the requests that wait for a connection, in order, and the connections that wait for a request. The one that
// was busy last gets the next request, because its server process is still in the caches.
type queue struct {
	mutex   sync.Mutex
	waiting [][messageBytes]byte
	idle    []int
	seats   []chan [messageBytes]byte
}

func newQueue(connections int) *queue {
	made := &queue{seats: make([]chan [messageBytes]byte, connections)}
	for index := range made.seats {
		made.seats[index] = make(chan [messageBytes]byte, 1)
	}
	return made
}

func (q *queue) next(index int) [messageBytes]byte {
	q.mutex.Lock()
	if len(q.waiting) > 0 {
		request := q.waiting[0]
		q.waiting = q.waiting[1:]
		q.mutex.Unlock()
		return request
	}
	q.idle = append(q.idle, index)
	q.mutex.Unlock()
	return <-q.seats[index]
}

func (q *queue) add(request [messageBytes]byte) {
	q.mutex.Lock()
	defer q.mutex.Unlock()
	last := len(q.idle) - 1
	if last < 0 {
		q.waiting = append(q.waiting, request)
		return
	}
	q.seats[q.idle[last]] <- request
	q.idle = q.idle[:last]
}

// serve answers the load generator. Each goroutine writes its own answers.
func serve(connections []*pgx.Conn, work func(*pgx.Conn, uint32), descriptor int) {
	// Go then waits for the socket with its poller, and not with a thread.
	if err := syscall.SetNonblock(descriptor, true); err != nil {
		log.Fatal(err)
	}
	load := os.NewFile(uintptr(descriptor), "load")
	requests := newQueue(len(connections))
	var writing sync.Mutex
	for index, connection := range connections {
		go func() {
			for {
				request := requests.next(index)
				work(connection, binary.LittleEndian.Uint32(request[4:]))
				writing.Lock()
				_, err := load.Write(request[:])
				writing.Unlock()
				if err != nil {
					os.Exit(0)
				}
			}
		}()
	}
	if _, err := load.Write(make([]byte, messageBytes)); err != nil {
		log.Fatal(err)
	}
	var input [inFlightMax * messageBytes]byte
	for {
		count, err := load.Read(input[:])
		if err == io.EOF || count == 0 {
			return
		}
		if err != nil {
			log.Fatal(err)
		}
		for start := 0; start < count; start += messageBytes {
			requests.add([messageBytes]byte(input[start : start+messageBytes]))
		}
	}
}
