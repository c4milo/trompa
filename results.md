# trompa and other PostgreSQL libraries

- trompa 0.5.0, commit 43cfe1d9 on io_uring. Run 51734925537.
- 3 × Neoverse-N2. PostgreSQL 18.7.
- Linux 7.0.0-1020-azure, with the server on the same machine. 16 connections.
- Each number is the median of all runs. The range has the lowest and the highest run.

| Library | Version |
| --- | --- |
| trompa | 0.5.0, commit 43cfe1d9 |
| libpq | 18.7 (Ubuntu 18.7-1.pgdg24.04+5) |
| tokio-postgres | 0.7.19 on tokio 1.55.0 |
| pg.zig | commit 59e71ce8 |
| pgx | 5.13.0 on go1.26.12 |
| Postgres.js | 4.3.0 on Node v22.24.0 |
| node-postgres | 8.23.1 on Node v22.24.0 |
| asyncpg | 0.32.0 on Python 3.12.3 |

## Changes since trompa 0.4.0

Both versions ran in turns on the same machines. Two equal versions still differ by a few percent, so a change is one
of 5% or more on every machine. “Not sure” says that only some machines moved that far. A number is missing when trompa
waited for the server, or when the older version did that work in another way.

| trompa | Change | On each machine |
| --- | --- | --- |
| CPU time: One row | none | +1%, 0%, 0% |
| CPU time: Batch of 16, for each statement | not sure | +5%, +8%, +2% |
| CPU time: 100 rows | none | -1%, +5%, 0% |
| CPU time: Load of 1,000 rows with COPY | not sure | 0%, +2%, +5% |
| CPU time: One row, over TLS | not sure | -2%, +6%, -1% |
| Median: One row, 5,000 a second | none | +2%, -2%, +2% |
| 99th percentile: One row, 5,000 a second | not sure | +5%, +2%, +70% |
| Median: 100 rows, 1,000 a second | not sure | +1%, 0%, -11% |
| 99th percentile: 100 rows, 1,000 a second | not sure | +1%, +2%, -31% |
| Median: One row, over TLS, 1,000 a second | none | +1%, +1%, -4% |
| 99th percentile: One row, over TLS, 1,000 a second | not sure | -1%, +4%, -13% |

## One row

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 8.49 µs | 8.10 to 9.42 | 0.93× | 0.87 to 1.08 | ≥ 55,500 | 47% |
| trompa | 8.98 µs | 8.25 to 9.67 | 1.00× | 0.93 to 1.11 | ≥ 58,700 | 54% |
| pg.zig | 10.1 µs | 9.50 to 10.9 | 1.13× | 1.06 to 1.21 | ≥ 58,200 | 61% |
| tokio-postgres | 10.2 µs | 9.84 to 11.0 | 1.14× | 1.10 to 1.26 | ≥ 56,700 | 60% |
| pgx | 14.3 µs | 13.4 to 15.0 | 1.56× | 1.49 to 1.72 | ≥ 59,200 | 85% |
| asyncpg | 30.6 µs | 26.6 to 35.9 | 3.5× | 2.87 to 4.00 | 32,700 | 100% |
| Postgres.js | 31.4 µs | 29.2 to 35.4 | 3.5× | 3.15 to 3.86 | 31,900 | 100% |
| node-postgres | 50.3 µs | 47.0 to 54.9 | 5.5× | 5.07 to 6.28 | 19,900 | 100% |

## Batch of 16, for each statement

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 0.76 µs | 0.70 to 1.03 | 1.00× | 0.83 to 1.19 | ≥ 372,000 | 29% |
| libpq | 1.03 µs | 1.01 to 1.29 | 1.32× | 1.16 to 1.49 | ≥ 349,000 | 37% |
| pgx | 2.77 µs | 2.64 to 2.91 | 3.5× | 3.30 to 3.69 | 346,000 | 96% |
| tokio-postgres | 4.76 µs | 4.58 to 4.93 | 6.1× | 5.28 to 6.66 | 198,000 | 95% |
| Postgres.js | 5.46 µs | 5.16 to 6.15 | 7.0× | 6.60 to 7.37 | 183,000 | 100% |
| node-postgres | 26.1 µs | 25.5 to 27.4 | 33.8× | 29.52 to 35.87 | 38,400 | 100% |

## 100 rows

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 12.1 µs | 11.3 to 14.5 | 1.00× | 0.95 to 1.22 | ≥ 33,300 | 41% |
| pg.zig | 13.2 µs | 12.6 to 15.4 | 1.11× | 0.98 to 1.29 | ≥ 33,100 | 44% |
| libpq | 16.1 µs | 15.6 to 17.5 | 1.38× | 1.23 to 1.47 | ≥ 32,100 | 53% |
| tokio-postgres | 27.0 µs | 25.8 to 27.3 | 2.3× | 2.10 to 2.29 | 34,200 | 92% |
| pgx | 34.6 µs | 33.8 to 36.7 | 3.0× | 2.64 to 3.08 | 28,900 | 100% |
| Postgres.js | 93.3 µs | 91.0 to 97.4 | 8.0× | 7.21 to 8.20 | 10,700 | 100% |
| asyncpg | 191 µs | 187 to 195 | 16.3× | 14.60 to 16.73 | 5,230 | 100% |
| node-postgres | 275 µs | 261 to 285 | 22.9× | 20.88 to 23.99 | 3,630 | 100% |

## Load of 1,000 rows with COPY

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 68.3 µs | 64.1 to 115 | 1.00× | 0.95 to 1.15 | ≥ 1,540 | 11% |
| trompa | 67.8 µs | 62.6 to 111 | 1.00× | 0.95 to 1.11 | ≥ 1,550 | 11% |
| tokio-postgres | 132 µs | 123 to 176 | 1.89× | 1.47 to 1.96 | ≥ 1,590 | 21% |
| pgx | 503 µs | 487 to 524 | 7.4× | 5.16 to 7.64 | ≥ 1,540 | 79% |
| node-postgres | 1,037 µs | 999 to 1,079 | 15.2× | 10.59 to 15.50 | 954 | 99% |
| Postgres.js | 1,098 µs | 1,034 to 1,150 | 15.8× | 11.09 to 16.52 | 910 | 100% |
| asyncpg | 1,122 µs | 1,102 to 1,171 | 16.4× | 11.26 to 17.21 | 891 | 100% |

## One row, over TLS

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 10.1 µs | 9.21 to 10.7 | 1.00× | 0.92 to 1.03 | ≥ 42,700 | 43% |
| libpq | 13.3 µs | 12.8 to 14.6 | 1.29× | 1.26 to 1.44 | ≥ 40,800 | 55% |
| pg.zig | 15.3 µs | 14.1 to 16.3 | 1.47× | 1.41 to 1.61 | ≥ 43,100 | 66% |
| tokio-postgres | 16.3 µs | 15.1 to 17.2 | 1.59× | 1.51 to 1.68 | ≥ 41,700 | 70% |
| pgx | 18.3 µs | 16.9 to 19.2 | 1.74× | 1.69 to 1.89 | ≥ 42,200 | 78% |
| Postgres.js | 61.5 µs | 58.1 to 65.8 | 6.1× | 5.51 to 6.48 | 16,200 | 100% |
| node-postgres | 78.5 µs | 76.6 to 84.5 | 7.7× | 7.30 to 8.33 | 12,700 | 100% |
| asyncpg | 83.1 µs | 79.1 to 90.5 | 8.2× | 7.51 to 8.92 | 12,000 | 100% |

## One row: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 1,000 | 72 µs | 124 µs | 117 to 1,480 µs | too few answers | 4% |
| tokio-postgres | 1,000 | 75 µs | 126 µs | 115 to 1,039 µs | too few answers | 3% |
| trompa | 1,000 | 71 µs | 130 µs | 113 to 1,806 µs | too few answers | 2% |
| pg.zig | 1,000 | 69 µs | 136 µs | 108 to 586 µs | too few answers | 2% |
| pgx | 1,000 | 83 µs | 153 µs | 135 to 4,189 µs | too few answers | 5% |
| asyncpg | 1,000 | 163 µs | 212 µs | 203 to 1,169 µs | too few answers | 16% |
| node-postgres | 1,000 | 201 µs | 3,114 µs | 2,667 to 4,459 µs | too few answers | 26% |
| Postgres.js | 1,000 | 195 µs | 3,251 µs | 3,008 to 5,048 µs | too few answers | 25% |
| pg.zig | 2,000 | 64 µs | 106 µs | 98 to 652 µs | too few answers | 4% |
| libpq | 2,000 | 66 µs | 110 µs | 94 to 908 µs | too few answers | 6% |
| trompa | 2,000 | 67 µs | 111 µs | 100 to 1,667 µs | too few answers | 4% |
| pgx | 2,000 | 77 µs | 127 µs | 117 to 1,999 µs | too few answers | 8% |
| tokio-postgres | 2,000 | 71 µs | 128 µs | 112 to 1,098 µs | too few answers | 5% |
| asyncpg | 2,000 | 154 µs | 212 µs | 194 to 944 µs | too few answers | 29% |
| node-postgres | 2,000 | 163 µs | 2,487 µs | 2,204 to 3,934 µs | too few answers | 37% |
| Postgres.js | 2,000 | 155 µs | 3,802 µs | 2,942 to 6,426 µs | too few answers | 36% |
| pg.zig | 5,000 | 61 µs | 96 µs | 89 to 954 µs | 953 µs | 9% |
| libpq | 5,000 | 64 µs | 98 µs | 84 to 1,809 µs | 1,148 µs | 11% |
| tokio-postgres | 5,000 | 67 µs | 100 µs | 87 to 801 µs | 975 µs | 12% |
| trompa | 5,000 | 63 µs | 103 µs | 85 to 1,585 µs | 1,753 µs | 10% |
| pgx | 5,000 | 75 µs | 117 µs | 108 to 1,388 µs | 600 µs | 20% |
| asyncpg | 5,000 | 149 µs | 197 µs | 168 to 535 µs | 950 µs | 66% |
| node-postgres | 5,000 | 149 µs | 238 µs | 196 to 929 µs | 1,020 µs | 67% |
| Postgres.js | 5,000 | 131 µs | 3,913 µs | 2,218 to 4,947 µs | 8,526 µs | 61% |
| pg.zig | 10,000 | 58 µs | 87 µs | 72 to 1,208 µs | 337 µs | 16% |
| libpq | 10,000 | 61 µs | 92 µs | 74 to 1,096 µs | 739 µs | 19% |
| trompa | 10,000 | 61 µs | 95 µs | 77 to 923 µs | 1,096 µs | 20% |
| tokio-postgres | 10,000 | 65 µs | 100 µs | 88 to 1,237 µs | 947 µs | 22% |
| pgx | 10,000 | 71 µs | 124 µs | 109 to 225 µs | 690 µs | 37% |
| asyncpg | 10,000 | 205 µs | 321 µs | 228 to 399 µs | 517 µs | 98% |
| Postgres.js | 10,000 | 177 µs | 2,286 µs | 2,181 to 40,203 µs | 5,103 µs | 88% |
| node-postgres | 10,000 | 169 µs | 101,654 µs | 74,795 to 173,466 µs | 112,099 µs | 93% |

## 100 rows: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 111 µs | 161 µs | 151 to 1,231 µs | too few answers | 2% |
| trompa | 1,000 | 115 µs | 168 µs | 155 to 1,614 µs | too few answers | 3% |
| libpq | 1,000 | 120 µs | 172 µs | 160 to 1,076 µs | too few answers | 5% |
| tokio-postgres | 1,000 | 135 µs | 189 µs | 183 to 1,167 µs | too few answers | 5% |
| pgx | 1,000 | 148 µs | 227 µs | 208 to 2,320 µs | too few answers | 8% |
| asyncpg | 1,000 | 347 µs | 393 µs | 376 to 1,655 µs | too few answers | 32% |
| Postgres.js | 1,000 | 307 µs | 3,837 µs | 3,277 to 4,303 µs | too few answers | 33% |
| node-postgres | 1,000 | 401 µs | 7,961 µs | 7,279 to 9,130 µs | too few answers | 48% |
| pg.zig | 2,000 | 104 µs | 145 µs | 138 to 611 µs | too few answers | 4% |
| trompa | 2,000 | 108 µs | 154 µs | 142 to 569 µs | too few answers | 5% |
| libpq | 2,000 | 113 µs | 155 µs | 147 to 815 µs | too few answers | 7% |
| tokio-postgres | 2,000 | 127 µs | 165 µs | 158 to 835 µs | too few answers | 9% |
| pgx | 2,000 | 143 µs | 239 µs | 221 to 1,093 µs | too few answers | 15% |
| asyncpg | 2,000 | 338 µs | 385 µs | 372 to 1,110 µs | too few answers | 60% |
| Postgres.js | 2,000 | 267 µs | 5,435 µs | 4,277 to 9,470 µs | too few answers | 51% |
| node-postgres | 2,000 | 369 µs | 11,886 µs | 11,692 to 17,119 µs | too few answers | 76% |

## One row, over TLS: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 1,000 | 88 µs | 149 µs | 137 to 1,343 µs | too few answers | 3% |
| pg.zig | 1,000 | 91 µs | 152 µs | 136 to 821 µs | too few answers | 4% |
| libpq | 1,000 | 95 µs | 158 µs | 141 to 1,172 µs | too few answers | 5% |
| tokio-postgres | 1,000 | 104 µs | 167 µs | 156 to 1,600 µs | too few answers | 12% |
| pgx | 1,000 | 99 µs | 177 µs | 159 to 1,602 µs | too few answers | 5% |
| asyncpg | 1,000 | 262 µs | 324 µs | 301 to 1,086 µs | too few answers | 26% |
| node-postgres | 1,000 | 235 µs | 2,739 µs | 2,545 to 3,691 µs | too few answers | 30% |
| Postgres.js | 1,000 | 235 µs | 3,396 µs | 3,040 to 3,782 µs | too few answers | 30% |
| pg.zig | 2,000 | 86 µs | 129 µs | 122 to 1,772 µs | too few answers | 6% |
| trompa | 2,000 | 83 µs | 132 µs | 117 to 907 µs | too few answers | 5% |
| libpq | 2,000 | 91 µs | 140 µs | 134 to 1,001 µs | too few answers | 8% |
| tokio-postgres | 2,000 | 98 µs | 153 µs | 142 to 1,846 µs | too few answers | 15% |
| pgx | 2,000 | 94 µs | 163 µs | 147 to 1,522 µs | too few answers | 10% |
| asyncpg | 2,000 | 262 µs | 313 µs | 287 to 1,990 µs | too few answers | 49% |
| node-postgres | 2,000 | 200 µs | 3,735 µs | 2,673 to 11,276 µs | too few answers | 45% |
| Postgres.js | 2,000 | 198 µs | 3,824 µs | 2,799 to 4,823 µs | too few answers | 44% |
