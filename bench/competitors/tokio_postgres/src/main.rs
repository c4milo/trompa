//! tokio-postgres's side of the comparison with other libraries. The header of ../../trompa/client.zig says what each
//! program does. This one has a task for each connection, on tokio's runtime of one thread. A batch is 16 futures that
//! run at one time, which tokio-postgres sends together, each with a Sync of its own.
use std::cell::Cell;
use std::env::{args, var};
use std::os::fd::FromRawFd;
use std::rc::Rc;
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use futures_util::future::try_join_all;
use futures_util::{TryStreamExt, pin_mut};
use openssl::ssl::{SslConnector, SslMethod};
use postgres_openssl::MakeTlsConnector;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::UnixStream;
use tokio::net::unix::{OwnedReadHalf, OwnedWriteHalf};
use tokio::sync::{Mutex, Notify};
use tokio::task::{LocalSet, spawn_local};
use tokio_postgres::config::{Host, SslMode};
use tokio_postgres::{Client, Config, Error, NoTls, Statement};

const ONE: &str = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id = $1";
const MANY: &str = "SELECT id, email, name, is_active, created_at FROM bench_users WHERE id >= $1 ORDER BY id LIMIT 100";

const BATCH_STATEMENTS: u32 = 16;
const MANY_ROWS: u32 = 100;
const KEYS: u32 = 10_000;
const KEY_STEP: u32 = 7919;
const TEXT_BYTES: u64 = 33;
/// 2026-01-01 at midnight, in Unix seconds.
const FIRST_SECOND: u64 = 1_767_225_600;
const MESSAGE_BYTES: usize = 8;
const IN_FLIGHT_MAX: usize = 1024;

type Failure = Box<dyn std::error::Error>;
type Message = [u8; MESSAGE_BYTES];

struct Session {
    client: Client,
    statement: Statement,
    /// The statements of a request, and the rows of each one.
    statements: u32,
    rows: u32,
}

impl Session {
    async fn open(work: &str) -> Result<Session, Failure> {
        let (statements, rows) = match work {
            "one" => (1, 1),
            "batch" => (BATCH_STATEMENTS, 1),
            "many" => (1, MANY_ROWS),
            _ => return Err("unknown work".into()),
        };
        let client = connect().await?;
        let statement = client.prepare(if rows == 1 { ONE } else { MANY }).await?;
        Ok(Session { client, statement, statements, rows })
    }

    /// Runs one request, and checks its rows.
    async fn run(&self, key: u32) {
        let result = if self.statements == 1 { self.query(key).await } else { self.batch(key).await };
        let (rows, sum) = result.expect("a request failed");
        assert_eq!(rows, self.statements * self.rows);
        assert_eq!(sum, expected_sum(key, rows));
    }

    async fn batch(&self, key: u32) -> Result<(u32, u64), Error> {
        let parts = try_join_all((0..BATCH_STATEMENTS).map(|index| self.query(key + index))).await?;
        Ok(parts.iter().fold((0, 0), |(rows, sum), part| (rows + part.0, sum + part.1)))
    }

    async fn query(&self, key: u32) -> Result<(u32, u64), Error> {
        let stream = self.client.query_raw(&self.statement, [key as i32]).await?;
        pin_mut!(stream);
        let (mut rows, mut sum) = (0, 0);
        while let Some(row) = stream.try_next().await? {
            let (id, is_active): (i32, bool) = (row.try_get(0)?, row.try_get(3)?);
            let (email, name): (&str, &str) = (row.try_get(1)?, row.try_get(2)?);
            let created_at: SystemTime = row.try_get(4)?;
            let seconds = created_at.duration_since(UNIX_EPOCH).unwrap().as_secs() - FIRST_SECOND;
            rows += 1;
            sum += id as u64 + (email.len() + name.len()) as u64 + is_active as u64 + seconds;
        }
        Ok((rows, sum))
    }
}

fn expected_sum(key: u32, rows: u32) -> u64 {
    (key as u64..(key + rows) as u64).map(|id| 2 * id + TEXT_BYTES + (id + 1) % 2).sum()
}

/// The library reads no variable of the environment, so this reads those of the comparison.
async fn connect() -> Result<Client, Failure> {
    let mut config = Config::new();
    config.host(var("PGHOST")?).hostaddr(var("PGHOSTADDR")?.parse()?).port(var("PGPORT")?.parse()?);
    config.user(var("PGUSER")?).password(var("PGPASSWORD")?).dbname(var("PGDATABASE")?);
    assert!(matches!(config.get_hosts(), [Host::Tcp(_)]));
    if var("PGSSLMODE")? == "disable" {
        let (client, connection) = config.connect(NoTls).await?;
        spawn_local(connection);
        return Ok(client);
    }
    let mut builder = SslConnector::builder(SslMethod::tls())?;
    builder.set_ca_file(var("PGSSLROOTCERT")?)?;
    config.ssl_mode(SslMode::Require);
    let (client, connection) = config.connect(MakeTlsConnector::new(builder.build())).await?;
    spawn_local(connection);
    Ok(client)
}

struct Mark {
    completed: u64,
    wall: Instant,
    cpu: Duration,
}

impl Mark {
    fn of(completed: &Cell<u64>) -> Mark {
        let mut usage: libc::rusage = unsafe { std::mem::zeroed() };
        assert_eq!(unsafe { libc::getrusage(libc::RUSAGE_SELF, &mut usage) }, 0);
        let time = |part: libc::timeval| Duration::new(part.tv_sec as u64, part.tv_usec as u32 * 1000);
        Mark { completed: completed.get(), wall: Instant::now(), cpu: time(usage.ru_utime) + time(usage.ru_stime) }
    }
}

/// Runs for a second first, and then it measures.
async fn run_closed(sessions: Vec<Session>, seconds: u64) {
    let completed = Rc::new(Cell::new(0));
    let asked = Rc::new(Cell::new(0u32));
    for session in sessions {
        let (completed, asked) = (completed.clone(), asked.clone());
        spawn_local(async move {
            loop {
                asked.set(asked.get().wrapping_add(1));
                session.run(asked.get().wrapping_mul(KEY_STEP) % KEYS + 1).await;
                completed.set(completed.get() + session.statements as u64);
            }
        });
    }
    tokio::time::sleep(Duration::from_secs(1)).await;
    let start = Mark::of(&completed);
    tokio::time::sleep(Duration::from_secs(seconds)).await;
    let end = Mark::of(&completed);
    println!(
        "{{\"statements\": {}, \"wall_ns\": {}, \"cpu_us\": {}}}",
        end.completed - start.completed,
        (end.wall - start.wall).as_nanos(),
        (end.cpu - start.cpu).as_micros()
    );
}

/// The requests that wait for a connection, in order.
#[derive(Default)]
struct Queue {
    requests: std::cell::RefCell<std::collections::VecDeque<Message>>,
    ready: Notify,
}

impl Queue {
    async fn next(&self) -> Message {
        loop {
            if let Some(request) = self.requests.borrow_mut().pop_front() {
                return request;
            }
            self.ready.notified().await;
        }
    }

    fn add(&self, bytes: &[u8]) {
        for request in bytes.as_chunks::<MESSAGE_BYTES>().0 {
            self.requests.borrow_mut().push_back(*request);
            self.ready.notify_one();
        }
    }
}

async fn answer(session: Session, queue: Rc<Queue>, output: Rc<Mutex<OwnedWriteHalf>>) {
    loop {
        let request = queue.next().await;
        session.run(u32::from_le_bytes(request[4..].try_into().unwrap())).await;
        if output.lock().await.write_all(&request).await.is_err() {
            return;
        }
    }
}

/// Answers the load generator, which ends the program when it closes its end.
async fn serve(sessions: Vec<Session>, mut input: OwnedReadHalf, mut output: OwnedWriteHalf) -> Result<(), Failure> {
    output.write_all(&[0; MESSAGE_BYTES]).await?;
    let (queue, output) = (Rc::new(Queue::default()), Rc::new(Mutex::new(output)));
    for session in sessions {
        spawn_local(answer(session, queue.clone(), output.clone()));
    }
    let mut buffer = [0; IN_FLIGHT_MAX * MESSAGE_BYTES];
    loop {
        match input.read(&mut buffer).await? {
            0 => return Ok(()),
            count => queue.add(&buffer[..count]),
        }
    }
}

async fn run() -> Result<(), Failure> {
    let words: Vec<String> = args().collect();
    let [_, mode, work, connections, last] = &words[..] else {
        return Err("client <closed|serve> <one|batch|many> <connections> <seconds|descriptor>".into());
    };
    let mut sessions = Vec::new();
    for _ in 0..connections.parse::<usize>()? {
        sessions.push(Session::open(work).await?);
    }
    if mode == "closed" {
        run_closed(sessions, last.parse()?).await;
        return Ok(());
    }
    // The descriptor is this program's own from its start.
    let load = unsafe { std::os::unix::net::UnixStream::from_raw_fd(last.parse()?) };
    load.set_nonblocking(true)?;
    let (input, output) = UnixStream::from_std(load)?.into_split();
    serve(sessions, input, output).await
}

#[tokio::main(flavor = "current_thread")]
async fn main() -> Result<(), Failure> {
    LocalSet::new().run_until(run()).await
}
