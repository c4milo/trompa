// The sides of node-postgres and Postgres.js in the comparison with other libraries. The header of
// ../trompa/client.zig says what each program does. The first argument is the library, `pg` or `postgres`.
//
// node-postgres runs a batch in its pipeline mode, with a Sync for each statement. Postgres.js has `sql.batch`, with
// one Sync at its end. Both take the data of a COPY as text that the program makes. node-postgres needs a second
// package of its author for it, pg-copy-streams.
import { Socket } from 'node:net'
import { readFileSync } from 'node:fs'
import { finished } from 'node:stream/promises'
import pg from 'pg'
import { from as copyFrom } from 'pg-copy-streams'
import postgres from 'postgres'

const ONE = 'SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1'
const MANY = 'SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= $1 ORDER BY id LIMIT 100'

const COPY = 'COPY bench_copied (id, email, name, is_active, created_at) FROM STDIN'

const BATCH_STATEMENTS = 16
const MANY_ROWS = 100
const COPY_ROWS = 1000
const KEYS = 10_000
const KEY_STEP = 7919
const TEXT_BYTES = 33
// 2026-01-01 at midnight, in Unix seconds.
const FIRST_SECOND = 1_767_225_600
const MESSAGE_BYTES = 8

const environment = process.env
const ssl = environment.PGSSLMODE === 'disable' ? false : { ca: readFileSync(environment.PGSSLROOTCERT), servername: environment.PGHOST }
const batchKeys = (key) => Array.from({ length: BATCH_STATEMENTS }, (_, index) => key + index)

// The rows that the loads take, made before the work starts. The place of a row is its key.
let users = []
const makeUser = (_, id) => {
  const digits = String(id).padStart(6, '0')
  return { id, email: `user${digits}@example.com`, name: `Name ${digits}`, isActive: id % 2 === 0, createdAt: new Date((FIRST_SECOND + id) * 1000) }
}

// A text of COPY has a backslash before each byte that has a meaning of its own.
const ESCAPES = { '\\': '\\\\', '\t': '\\t', '\n': '\\n', '\r': '\\r' }
const escaped = (text) => (/[\\\t\n\r]/.test(text) ? text.replace(/[\\\t\n\r]/g, (byte) => ESCAPES[byte]) : text)

// Gives the rows from the key on to a stream that a COPY reads.
async function load(stream, key) {
  let text = ''
  for (let id = key; id < key + COPY_ROWS; id++) {
    const user = users[id]
    text += `${user.id}\t${escaped(user.email)}\t${escaped(user.name)}\t${user.isActive}\t${user.createdAt.toISOString()}\n`
  }
  stream.end(text)
  await finished(stream)
}

// Each library gives a list of sessions. A session runs one request at a time, and gives its rows.
const libraries = {
  async pg(work, connections) {
    const text = work === 'many' ? MANY : ONE
    const open = async () => {
      const client = new pg.Client({ ssl, pipeline: work === 'batch' })
      await client.connect()
      const query = async (key) => (await client.query({ name: work, text, values: [key] })).rows
      if (work === 'copy') {
        return async (key) => {
          const stream = client.query(copyFrom(COPY))
          await load(stream, key)
          return stream.rowCount
        }
      }
      if (work !== 'batch') return query
      return async (key) => (await Promise.all(batchKeys(key).map(query))).flat()
    }
    return Promise.all(Array.from({ length: connections }, open))
  },

  async postgres(work, connections) {
    const sql = postgres({ ssl, max: connections, host: environment.PGHOST })
    const one = (key) => sql`SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = ${key}`
    const many = (key) => sql`SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= ${key} ORDER BY id LIMIT 100`
    const batch = async (key) => (await sql.batch(batchKeys(key).map(one))).flat()
    // The pool sends queries to a connection that runs a COPY, and they fail. So each load has a connection of its own.
    const openCopy = async () => {
      const reserved = await sql.reserve()
      return async (key) => {
        const stream = await reserved.unsafe(COPY).writable()
        await load(stream, key)
        return stream.count
      }
    }
    if (work === 'copy') return Promise.all(Array.from({ length: connections }, openCopy))
    const session = { one, many, batch }[work]
    // The pool opens a connection for each query that finds none idle.
    await Promise.all(Array.from({ length: connections }, () => session(1)))
    return Array.from({ length: connections }, () => session)
  },
}

function check(rows, key, count) {
  // A load gives the count of its rows.
  if (rows === COPY_ROWS && count === COPY_ROWS) return
  let sum = 0
  for (const row of rows) {
    sum += row.id + row.email.length + row.name.length + Number(row.is_active) + row.created_at.getTime() / 1000 - FIRST_SECOND
  }
  let expected = 0
  for (let id = key; id < key + count; id++) expected += 2 * id + TEXT_BYTES + ((id + 1) % 2)
  if (rows.length !== count || sum !== expected) throw new Error('wrong rows')
}

const sleep = (seconds) => new Promise((resolve) => setTimeout(resolve, seconds * 1000))

// Runs for a second first, and then it measures.
async function runClosed(sessions, rows, statements, seconds) {
  let completed = 0
  let asked = 0
  for (const session of sessions) {
    const keepBusy = async () => {
      for (;;) {
        const key = (++asked * KEY_STEP) % KEYS + 1
        check(await session(key), key, rows)
        completed += statements
      }
    }
    keepBusy()
  }
  const mark = () => {
    const usage = process.cpuUsage()
    return { completed, wall: process.hrtime.bigint(), cpu: usage.user + usage.system }
  }
  await sleep(1)
  const start = mark()
  await sleep(seconds)
  const end = mark()
  console.log(JSON.stringify({ statements: end.completed - start.completed, wall_ns: Number(end.wall - start.wall), cpu_us: end.cpu - start.cpu }))
  process.exit(0)
}

// Answers the load generator, which ends the program when it closes its end.
function serve(sessions, rows, descriptor) {
  const load = new Socket({ fd: descriptor, readable: true, writable: true })
  const idle = [...sessions]
  const waiting = []
  const answer = async (session) => {
    while (waiting.length > 0) {
      const request = waiting.shift()
      const key = request.readUInt32LE(4)
      check(await session(key), key, rows)
      load.write(request)
    }
    idle.push(session)
  }
  load.on('data', (bytes) => {
    for (let start = 0; start < bytes.length; start += MESSAGE_BYTES) waiting.push(bytes.subarray(start, start + MESSAGE_BYTES))
    while (idle.length > 0 && waiting.length > 0) answer(idle.pop())
  })
  load.on('close', () => process.exit(0))
  load.on('error', () => process.exit(0))
  load.write(Buffer.alloc(MESSAGE_BYTES))
}

const [library, mode, work, connections, last] = process.argv.slice(2)
if (work === 'copy') users = Array.from({ length: KEYS + COPY_ROWS + 1 }, makeUser)
const sessions = await libraries[library](work, Number(connections))
const statements = work === 'batch' ? BATCH_STATEMENTS : 1
const rows = { many: MANY_ROWS, copy: COPY_ROWS }[work] ?? statements
if (mode === 'closed') await runClosed(sessions, rows, statements, Number(last))
else serve(sessions, rows, Number(last))
