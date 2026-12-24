# trompa and other PostgreSQL libraries

- trompa 0.2.0, commit d747a47e on io_uring. Run 51466843928.
- 2 × Neoverse-V3, 1 × Neoverse-N2. PostgreSQL 18.7.
- Linux 7.0.0-1020-azure, with the server on the same machine. 16 connections.
- Each number is the median of all runs. The range has the lowest and the highest run.

| Library | Version |
| --- | --- |
| trompa | 0.2.0, commit d747a47e |
| libpq | 18.7 (Ubuntu 18.7-1.pgdg24.04+5) |
| tokio-postgres | 0.7.19 on tokio 1.55.0 |
| pg.zig | commit 59e71ce8 |
| pgx | 5.13.0 on go1.26.12 |
| Postgres.js | 4.3.0 on Node v22.24.0 |
| node-postgres | 8.23.1 on Node v22.24.0 |
| asyncpg | 0.32.0 on Python 3.12.3 |

## Changes since trompa 0.1.0

A change is in bold when every machine moved by 5% or more. A part that is not here was measured in another way, or
waited for the server.

| trompa | 0.1.0 | Now | Change |
| --- | --- | --- | --- |
| CPU time: One row | 10.7 µs | 8.94 µs | **17% less** |
| CPU time: Batch of 16, for each statement | 1.05 µs | 0.81 µs | **23% less** |
| CPU time: 100 rows | 16.6 µs | 12.3 µs | **26% less** |
| CPU time: One row, over TLS | 12.1 µs | 10.3 µs | **15% less** |

## One row

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 5.56 µs | 5.46 to 8.28 | 0.97× | 0.87 to 0.98 | ≥ 123,000 | 67% |
| trompa | 5.69 µs | 5.65 to 9.23 | 1.00× | 0.96 to 1.03 | ≥ 127,000 | 72% |
| pg.zig | 5.95 µs | 5.80 to 8.55 | 1.03× | 0.92 to 1.05 | ≥ 129,000 | 75% |
| tokio-postgres | 6.27 µs | 6.17 to 9.99 | 1.10× | 1.04 to 1.12 | ≥ 126,000 | 78% |
| pgx | 7.33 µs | 7.15 to 13.6 | 1.29× | 1.26 to 1.52 | 130,000 | 95% |
| Postgres.js | 9.31 µs | 8.90 to 25.5 | 1.64× | 1.57 to 2.85 | 107,000 | 100% |
| asyncpg | 12.6 µs | 12.6 to 23.1 | 2.2× | 2.21 to 2.58 | 79,300 | 100% |
| node-postgres | 15.6 µs | 14.4 to 41.5 | 2.7× | 2.54 to 4.64 | 63,900 | 100% |

## Batch of 16, for each statement

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 0.50 µs | 0.49 to 0.83 | 1.00× | 0.95 to 1.04 | ≥ 590,000 | 30% |
| libpq | 0.68 µs | 0.68 to 0.99 | 1.36× | 1.21 to 1.38 | ≥ 560,000 | 38% |
| pgx | 1.82 µs | 1.80 to 2.69 | 3.6× | 3.29 to 3.66 | 542,000 | 98% |
| Postgres.js | 1.90 µs | 1.73 to 4.80 | 3.8× | 3.51 to 8.93 | 523,000 | 100% |
| tokio-postgres | 2.95 µs | 2.93 to 4.47 | 5.9× | 5.49 to 5.97 | 336,000 | 99% |
| node-postgres | 9.71 µs | 9.41 to 22.7 | 19.3× | 19.04 to 28.13 | 103,000 | 100% |

## 100 rows

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 7.61 µs | 7.52 to 10.8 | 0.96× | 0.86 to 0.98 | ≥ 61,700 | 47% |
| trompa | 7.87 µs | 7.74 to 12.6 | 1.00× | 0.95 to 1.02 | ≥ 60,700 | 47% |
| libpq | 11.5 µs | 11.3 to 15.6 | 1.45× | 1.22 to 1.48 | ≥ 59,900 | 68% |
| tokio-postgres | 19.2 µs | 19.1 to 26.3 | 2.4× | 2.11 to 2.48 | 51,900 | 100% |
| pgx | 23.3 µs | 23.2 to 33.4 | 3.0× | 2.68 to 3.00 | 42,800 | 100% |
| Postgres.js | 40.2 µs | 38.9 to 82.4 | 5.1× | 4.99 to 6.68 | 24,900 | 100% |
| asyncpg | 112 µs | 112 to 182 | 14.4× | 14.17 to 14.78 | 8,900 | 100% |
| node-postgres | 143 µs | 130 to 253 | 18.1× | 16.76 to 20.46 | 7,010 | 100% |

## Load of 1,000 rows with COPY

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 34.5 µs | 33.8 to 68.3 | 1.00× | 0.99 to 1.04 | ≥ 2,100 | 7% |
| libpq | 35.0 µs | 34.5 to 66.2 | 1.01× | 0.95 to 1.03 | ≥ 2,060 | 7% |
| tokio-postgres | 78.8 µs | 77.6 to 127 | 2.3× | 1.88 to 2.42 | ≥ 2,120 | 17% |
| pgx | 335 µs | 326 to 501 | 9.6× | 7.41 to 10.02 | ≥ 2,040 | 69% |
| node-postgres | 562 µs | 537 to 1,012 | 15.9× | 14.67 to 16.61 | 1,660 | 93% |
| Postgres.js | 578 µs | 552 to 1,053 | 16.3× | 15.62 to 17.93 | 1,680 | 97% |
| asyncpg | 754 µs | 720 to 1,104 | 21.4× | 16.45 to 22.53 | 1,330 | 100% |

## One row, over TLS

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 6.23 µs | 6.17 to 10.3 | 1.00× | 0.92 to 1.00 | ≥ 97,400 | 60% |
| pg.zig | 7.48 µs | 7.41 to 12.3 | 1.20× | 1.19 to 1.21 | ≥ 100,000 | 74% |
| libpq | 7.51 µs | 7.35 to 13.0 | 1.21× | 1.19 to 1.27 | ≥ 94,900 | 70% |
| tokio-postgres | 8.17 µs | 8.04 to 15.6 | 1.31× | 1.30 to 1.52 | ≥ 97,000 | 78% |
| pgx | 8.79 µs | 8.66 to 17.5 | 1.41× | 1.40 to 1.70 | ≥ 96,200 | 83% |
| Postgres.js | 13.2 µs | 12.7 to 52.8 | 2.1× | 2.06 to 5.15 | 75,700 | 100% |
| node-postgres | 18.0 µs | 17.5 to 67.8 | 2.9× | 2.83 to 6.61 | 55,500 | 100% |
| asyncpg | 28.8 µs | 24.1 to 77.7 | 4.6× | 3.90 to 7.57 | 34,800 | 100% |

## One row: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 37 µs | 45 µs | 41 to 113 µs | too few answers | 1% |
| trompa | 1,000 | 40 µs | 47 µs | 44 to 127 µs | too few answers | 1% |
| libpq | 1,000 | 40 µs | 47 µs | 44 to 122 µs | too few answers | 3% |
| tokio-postgres | 1,000 | 42 µs | 50 µs | 49 to 137 µs | too few answers | 2% |
| pgx | 1,000 | 44 µs | 58 µs | 50 to 164 µs | too few answers | 2% |
| asyncpg | 1,000 | 58 µs | 69 µs | 64 to 208 µs | too few answers | 6% |
| node-postgres | 1,000 | 56 µs | 2,199 µs | 1,756 to 2,946 µs | too few answers | 9% |
| Postgres.js | 1,000 | 54 µs | 2,736 µs | 2,404 to 3,774 µs | too few answers | 10% |
| pg.zig | 2,000 | 38 µs | 48 µs | 40 to 95 µs | too few answers | 2% |
| trompa | 2,000 | 39 µs | 50 µs | 43 to 110 µs | too few answers | 3% |
| libpq | 2,000 | 41 µs | 51 µs | 44 to 116 µs | too few answers | 4% |
| tokio-postgres | 2,000 | 42 µs | 54 µs | 46 to 118 µs | too few answers | 3% |
| pgx | 2,000 | 45 µs | 59 µs | 51 to 121 µs | too few answers | 5% |
| asyncpg | 2,000 | 59 µs | 70 µs | 65 to 200 µs | too few answers | 10% |
| node-postgres | 2,000 | 52 µs | 1,387 µs | 876 to 2,118 µs | too few answers | 12% |
| Postgres.js | 2,000 | 47 µs | 2,745 µs | 2,003 to 3,475 µs | too few answers | 13% |
| pg.zig | 5,000 | 37 µs | 46 µs | 41 to 80 µs | 481 µs | 5% |
| libpq | 5,000 | 39 µs | 48 µs | 43 to 114 µs | 250 µs | 7% |
| trompa | 5,000 | 39 µs | 48 µs | 43 to 91 µs | 182 µs | 6% |
| tokio-postgres | 5,000 | 42 µs | 51 µs | 45 to 100 µs | 321 µs | 7% |
| pgx | 5,000 | 43 µs | 57 µs | 49 to 103 µs | 249 µs | 11% |
| node-postgres | 5,000 | 50 µs | 63 µs | 59 to 205 µs | 615 µs | 20% |
| asyncpg | 5,000 | 58 µs | 68 µs | 62 to 165 µs | 298 µs | 22% |
| Postgres.js | 5,000 | 45 µs | 1,907 µs | 517 to 2,858 µs | 3,535 µs | 19% |
| pg.zig | 10,000 | 36 µs | 43 µs | 40 to 76 µs | 194 µs | 10% |
| trompa | 10,000 | 37 µs | 46 µs | 41 to 93 µs | 197 µs | 12% |
| libpq | 10,000 | 37 µs | 49 µs | 42 to 82 µs | 549 µs | 13% |
| tokio-postgres | 10,000 | 41 µs | 49 µs | 45 to 709 µs | 574 µs | 14% |
| pgx | 10,000 | 42 µs | 53 µs | 47 to 102 µs | 266 µs | 21% |
| asyncpg | 10,000 | 57 µs | 64 µs | 61 to 224 µs | 196 µs | 42% |
| node-postgres | 10,000 | 49 µs | 89 µs | 62 to 833 µs | 540 µs | 33% |
| Postgres.js | 10,000 | 44 µs | 2,017 µs | 1,840 to 2,211 µs | 3,288 µs | 31% |
| pg.zig | 15,000 | 36 µs | 41 µs | 40 to 92 µs | 190 µs | 15% |
| libpq | 15,000 | 37 µs | 44 µs | 42 to 105 µs | 419 µs | 18% |
| trompa | 15,000 | 37 µs | 44 µs | 41 to 98 µs | 169 µs | 18% |
| tokio-postgres | 15,000 | 41 µs | 47 µs | 44 to 101 µs | 360 µs | 21% |
| pgx | 15,000 | 41 µs | 52 µs | 47 to 180 µs | 319 µs | 31% |
| asyncpg | 15,000 | 56 µs | 64 µs | 60 to 394 µs | 243 µs | 62% |
| node-postgres | 15,000 | 48 µs | 275 µs | 62 to 219,131 µs | 962 µs | 43% |
| Postgres.js | 15,000 | 43 µs | 2,168 µs | 1,958 to 101,808 µs | 3,161 µs | 42% |

## 100 rows: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 1,000 | 65 µs | 77 µs | 73 to 171 µs | too few answers | 2% |
| pg.zig | 1,000 | 63 µs | 78 µs | 71 to 151 µs | too few answers | 1% |
| libpq | 1,000 | 68 µs | 81 µs | 74 to 168 µs | too few answers | 3% |
| tokio-postgres | 1,000 | 79 µs | 91 µs | 86 to 189 µs | too few answers | 3% |
| pgx | 1,000 | 79 µs | 102 µs | 97 to 229 µs | too few answers | 4% |
| asyncpg | 1,000 | 175 µs | 188 µs | 184 to 378 µs | too few answers | 16% |
| Postgres.js | 1,000 | 113 µs | 2,765 µs | 2,577 to 4,041 µs | too few answers | 13% |
| node-postgres | 1,000 | 168 µs | 4,261 µs | 2,957 to 7,823 µs | too few answers | 23% |
| pg.zig | 2,000 | 62 µs | 71 µs | 67 to 136 µs | too few answers | 3% |
| trompa | 2,000 | 63 µs | 74 µs | 69 to 150 µs | too few answers | 3% |
| libpq | 2,000 | 68 µs | 78 µs | 73 to 157 µs | too few answers | 5% |
| tokio-postgres | 2,000 | 78 µs | 87 µs | 84 to 176 µs | too few answers | 6% |
| pgx | 2,000 | 79 µs | 142 µs | 93 to 233 µs | too few answers | 8% |
| asyncpg | 2,000 | 175 µs | 188 µs | 181 to 358 µs | too few answers | 29% |
| Postgres.js | 2,000 | 104 µs | 2,929 µs | 2,676 to 5,167 µs | too few answers | 20% |
| node-postgres | 2,000 | 165 µs | 6,237 µs | 4,040 to 10,826 µs | too few answers | 39% |

## One row, over TLS: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 43 µs | 54 µs | 46 to 146 µs | too few answers | 2% |
| trompa | 1,000 | 43 µs | 55 µs | 48 to 174 µs | too few answers | 1% |
| libpq | 1,000 | 45 µs | 57 µs | 49 to 156 µs | too few answers | 3% |
| pgx | 1,000 | 48 µs | 62 µs | 57 to 170 µs | too few answers | 3% |
| tokio-postgres | 1,000 | 47 µs | 62 µs | 53 to 169 µs | too few answers | 8% |
| asyncpg | 1,000 | 74 µs | 98 µs | 87 to 315 µs | too few answers | 8% |
| node-postgres | 1,000 | 62 µs | 2,256 µs | 1,808 to 2,941 µs | too few answers | 11% |
| Postgres.js | 1,000 | 60 µs | 2,982 µs | 2,215 to 4,029 µs | too few answers | 10% |
| pg.zig | 2,000 | 42 µs | 52 µs | 45 to 118 µs | too few answers | 3% |
| trompa | 2,000 | 42 µs | 52 µs | 47 to 134 µs | too few answers | 3% |
| libpq | 2,000 | 44 µs | 54 µs | 49 to 139 µs | too few answers | 4% |
| pgx | 2,000 | 47 µs | 60 µs | 53 to 165 µs | too few answers | 5% |
| tokio-postgres | 2,000 | 47 µs | 62 µs | 51 to 165 µs | too few answers | 9% |
| asyncpg | 2,000 | 72 µs | 95 µs | 84 to 282 µs | too few answers | 13% |
| node-postgres | 2,000 | 56 µs | 1,464 µs | 886 to 3,249 µs | too few answers | 14% |
| Postgres.js | 2,000 | 54 µs | 2,618 µs | 2,091 to 2,783 µs | too few answers | 14% |
| trompa | 5,000 | 41 µs | 49 µs | 45 to 111 µs | 495 µs | 7% |
| pg.zig | 5,000 | 41 µs | 50 µs | 44 to 115 µs | 278 µs | 7% |
| libpq | 5,000 | 43 µs | 52 µs | 47 to 124 µs | 233 µs | 8% |
| tokio-postgres | 5,000 | 45 µs | 55 µs | 50 to 130 µs | 526 µs | 14% |
| pgx | 5,000 | 45 µs | 58 µs | 51 to 152 µs | 256 µs | 12% |
| node-postgres | 5,000 | 54 µs | 79 µs | 64 to 379 µs | 777 µs | 22% |
| asyncpg | 5,000 | 73 µs | 166 µs | 83 to 424 µs | 505 µs | 30% |
| Postgres.js | 5,000 | 51 µs | 1,821 µs | 605 to 4,729 µs | 4,410 µs | 22% |
| pg.zig | 10,000 | 40 µs | 48 µs | 45 to 110 µs | 228 µs | 13% |
| trompa | 10,000 | 40 µs | 49 µs | 44 to 125 µs | 224 µs | 13% |
| libpq | 10,000 | 43 µs | 51 µs | 47 to 112 µs | 213 µs | 15% |
| tokio-postgres | 10,000 | 45 µs | 53 µs | 50 to 146 µs | 503 µs | 22% |
| pgx | 10,000 | 44 µs | 56 µs | 49 to 171 µs | 252 µs | 23% |
| asyncpg | 10,000 | 71 µs | 93 µs | 81 to 1,622 µs | 470 µs | 57% |
| node-postgres | 10,000 | 53 µs | 186 µs | 67 to 321,508 µs | 585 µs | 36% |
| Postgres.js | 10,000 | 49 µs | 2,173 µs | 1,788 to 256,030 µs | 3,394 µs | 36% |
