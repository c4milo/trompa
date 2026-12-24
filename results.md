# trompa and other PostgreSQL libraries

- trompa 0.4.0, commit ed6a19b4 on io_uring. Run 51599536696.
- 1 × Neoverse-V3, 2 × Neoverse-N2. PostgreSQL 18.7.
- Linux 7.0.0-1020-azure, with the server on the same machine. 16 connections.
- Each number is the median of all runs. The range has the lowest and the highest run.

| Library | Version |
| --- | --- |
| trompa | 0.4.0, commit ed6a19b4 |
| libpq | 18.7 (Ubuntu 18.7-1.pgdg24.04+5) |
| tokio-postgres | 0.7.19 on tokio 1.55.0 |
| pg.zig | commit 59e71ce8 |
| pgx | 5.13.0 on go1.26.12 |
| Postgres.js | 4.3.0 on Node v22.24.0 |
| node-postgres | 8.23.1 on Node v22.24.0 |
| asyncpg | 0.32.0 on Python 3.12.3 |

## Changes since trompa 0.3.0

A change is in bold when every machine moved by 5% or more. A part that is not here was measured in another way, or
waited for the server.

| trompa | 0.3.0 | Now | Change |
| --- | --- | --- | --- |
| CPU time: One row | 8.52 µs | 9.09 µs | 7% more |
| CPU time: Batch of 16, for each statement | 0.71 µs | 0.74 µs | 5% more |
| CPU time: 100 rows | 11.7 µs | 11.9 µs | 2% more |
| CPU time: Load of 1,000 rows with COPY | 64.1 µs | 65.4 µs | 2% more |
| CPU time: One row, over TLS | 9.65 µs | 10.1 µs | 5% more |
| Median: One row, 5,000 a second | 62.2 µs | 65.4 µs | 5% more |
| 99th percentile: One row, 5,000 a second | 93.2 µs | 102 µs | 9% more |
| Median: 100 rows, 1,000 a second | 112 µs | 116 µs | 3% more |
| 99th percentile: 100 rows, 1,000 a second | 163 µs | 162 µs | 1% less |
| Median: One row, over TLS, 2,000 a second | 82.5 µs | 83.0 µs | 1% more |
| 99th percentile: One row, over TLS, 2,000 a second | 124 µs | 124 µs | none |

## One row

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 7.99 µs | 5.59 to 9.03 | 0.93× | 0.88 to 1.01 | ≥ 58,000 | 47% |
| trompa | 8.62 µs | 5.55 to 9.54 | 1.00× | 0.93 to 1.06 | ≥ 62,200 | 54% |
| tokio-postgres | 10.1 µs | 6.32 to 10.8 | 1.14× | 1.10 to 1.18 | ≥ 59,900 | 60% |
| pg.zig | 9.87 µs | 6.42 to 10.9 | 1.15× | 1.13 to 1.17 | ≥ 62,200 | 61% |
| pgx | 13.7 µs | 7.39 to 15.2 | 1.58× | 1.32 to 1.63 | ≥ 62,100 | 85% |
| Postgres.js | 30.4 µs | 9.92 to 38.6 | 3.5× | 1.78 to 4.14 | 32,900 | 100% |
| asyncpg | 33.5 µs | 13.2 to 35.3 | 3.7× | 2.36 to 4.03 | 29,900 | 100% |
| node-postgres | 47.1 µs | 15.5 to 59.7 | 5.5× | 2.78 to 6.40 | 21,200 | 100% |

## Batch of 16, for each statement

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 0.73 µs | 0.46 to 0.80 | 1.00× | 0.96 to 1.06 | ≥ 382,000 | 27% |
| libpq | 0.99 µs | 0.69 to 1.04 | 1.36× | 1.34 to 1.50 | ≥ 363,000 | 36% |
| pgx | 2.65 µs | 1.84 to 2.95 | 3.7× | 3.63 to 4.14 | 362,000 | 96% |
| tokio-postgres | 4.87 µs | 2.95 to 5.08 | 6.5× | 6.35 to 6.96 | 192,000 | 93% |
| Postgres.js | 5.23 µs | 1.98 to 6.32 | 7.2× | 4.30 to 8.28 | 191,000 | 100% |
| node-postgres | 25.1 µs | 10.2 to 28.5 | 34.4× | 22.19 to 37.31 | 39,800 | 100% |

## 100 rows

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 11.8 µs | 7.73 to 12.3 | 1.00× | 0.96 to 1.03 | ≥ 34,200 | 41% |
| pg.zig | 13.1 µs | 8.09 to 14.3 | 1.10× | 1.04 to 1.20 | ≥ 34,000 | 45% |
| libpq | 15.7 µs | 11.5 to 16.9 | 1.36× | 1.29 to 1.50 | ≥ 33,300 | 52% |
| tokio-postgres | 26.4 µs | 19.2 to 27.6 | 2.3× | 2.19 to 2.50 | 35,200 | 93% |
| pgx | 33.3 µs | 23.6 to 36.0 | 3.0× | 2.79 to 3.15 | 29,900 | 100% |
| Postgres.js | 91.6 µs | 40.9 to 99.6 | 7.7× | 5.27 to 8.34 | 10,900 | 100% |
| asyncpg | 188 µs | 113 to 196 | 15.8× | 14.53 to 16.44 | 5,310 | 100% |
| node-postgres | 260 µs | 142 to 290 | 21.8× | 18.35 to 24.24 | 3,850 | 100% |

## Load of 1,000 rows with COPY

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 60.7 µs | 34.4 to 73.7 | 1.00× | 0.97 to 1.07 | ≥ 1,610 | 10% |
| libpq | 62.9 µs | 35.5 to 70.4 | 1.03× | 0.98 to 1.08 | ≥ 1,590 | 10% |
| tokio-postgres | 121 µs | 79.1 to 133 | 2.0× | 1.87 to 2.34 | ≥ 1,640 | 20% |
| pgx | 488 µs | 341 to 517 | 8.0× | 7.30 to 10.22 | ≥ 1,610 | 78% |
| node-postgres | 987 µs | 567 to 1,064 | 16.3× | 15.26 to 16.72 | 996 | 99% |
| Postgres.js | 1,033 µs | 588 to 1,129 | 17.0× | 16.11 to 17.85 | 967 | 100% |
| asyncpg | 1,104 µs | 734 to 1,151 | 18.2× | 16.44 to 22.46 | 906 | 100% |

## One row, over TLS

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 9.55 µs | 6.08 to 10.7 | 1.00× | 0.96 to 1.06 | ≥ 45,300 | 43% |
| libpq | 12.5 µs | 7.53 to 13.9 | 1.27× | 1.23 to 1.33 | ≥ 42,600 | 54% |
| pg.zig | 14.3 µs | 7.99 to 15.7 | 1.48× | 1.31 to 1.52 | ≥ 44,200 | 63% |
| tokio-postgres | 15.3 µs | 8.16 to 17.8 | 1.59× | 1.34 to 1.69 | ≥ 43,700 | 70% |
| pgx | 16.9 µs | 8.91 to 19.5 | 1.78× | 1.46 to 1.84 | ≥ 44,300 | 76% |
| Postgres.js | 59.0 µs | 13.7 to 68.2 | 6.2× | 2.24 to 6.45 | 16,900 | 100% |
| node-postgres | 75.4 µs | 18.7 to 85.9 | 7.9× | 3.06 to 8.12 | 13,300 | 100% |
| asyncpg | 81.8 µs | 26.4 to 88.6 | 8.2× | 4.32 to 8.73 | 12,200 | 100% |

## One row: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 68 µs | 112 µs | 44 to 125 µs | too few answers | 2% |
| trompa | 1,000 | 69 µs | 114 µs | 45 to 130 µs | too few answers | 2% |
| libpq | 1,000 | 71 µs | 115 µs | 45 to 135 µs | too few answers | 4% |
| tokio-postgres | 1,000 | 76 µs | 125 µs | 47 to 154 µs | too few answers | 3% |
| pgx | 1,000 | 82 µs | 148 µs | 51 to 1,115 µs | too few answers | 4% |
| asyncpg | 1,000 | 153 µs | 204 µs | 68 to 233 µs | too few answers | 15% |
| node-postgres | 1,000 | 195 µs | 2,900 µs | 2,101 to 3,483 µs | too few answers | 25% |
| Postgres.js | 1,000 | 185 µs | 3,114 µs | 2,179 to 3,502 µs | too few answers | 23% |
| pg.zig | 2,000 | 64 µs | 98 µs | 41 to 121 µs | too few answers | 4% |
| libpq | 2,000 | 66 µs | 102 µs | 43 to 114 µs | too few answers | 5% |
| trompa | 2,000 | 67 µs | 105 µs | 43 to 121 µs | too few answers | 4% |
| tokio-postgres | 2,000 | 71 µs | 114 µs | 47 to 127 µs | too few answers | 5% |
| pgx | 2,000 | 77 µs | 129 µs | 51 to 143 µs | too few answers | 8% |
| asyncpg | 2,000 | 153 µs | 185 µs | 65 to 230 µs | too few answers | 28% |
| node-postgres | 2,000 | 157 µs | 2,037 µs | 1,237 to 2,330 µs | too few answers | 36% |
| Postgres.js | 2,000 | 146 µs | 3,217 µs | 2,194 to 4,028 µs | too few answers | 34% |
| pg.zig | 5,000 | 61 µs | 84 µs | 42 to 103 µs | 244 µs | 8% |
| libpq | 5,000 | 63 µs | 86 µs | 44 to 114 µs | 281 µs | 10% |
| tokio-postgres | 5,000 | 67 µs | 92 µs | 46 to 123 µs | 502 µs | 11% |
| trompa | 5,000 | 63 µs | 92 µs | 43 to 110 µs | 825 µs | 9% |
| pgx | 5,000 | 73 µs | 106 µs | 48 to 129 µs | 373 µs | 17% |
| asyncpg | 5,000 | 147 µs | 166 µs | 65 to 216 µs | 336 µs | 64% |
| node-postgres | 5,000 | 148 µs | 203 µs | 60 to 242 µs | 821 µs | 64% |
| Postgres.js | 5,000 | 128 µs | 2,681 µs | 859 to 3,313 µs | 6,219 µs | 58% |
| pg.zig | 10,000 | 59 µs | 75 µs | 41 to 108 µs | 295 µs | 16% |
| trompa | 10,000 | 62 µs | 80 µs | 41 to 110 µs | 456 µs | 18% |
| libpq | 10,000 | 62 µs | 83 µs | 42 to 111 µs | 628 µs | 18% |
| tokio-postgres | 10,000 | 66 µs | 93 µs | 46 to 128 µs | 956 µs | 21% |
| pgx | 10,000 | 71 µs | 105 µs | 47 to 163 µs | 278 µs | 33% |
| asyncpg | 10,000 | 200 µs | 295 µs | 62 to 386 µs | 329 µs | 97% |
| Postgres.js | 10,000 | 180 µs | 2,367 µs | 2,018 to 48,926 µs | 4,635 µs | 87% |
| node-postgres | 10,000 | 154 µs | 71,407 µs | 75 to 206,484 µs | 82,402 µs | 92% |

## 100 rows: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 110 µs | 149 µs | 70 to 172 µs | too few answers | 2% |
| trompa | 1,000 | 113 µs | 158 µs | 72 to 171 µs | too few answers | 2% |
| libpq | 1,000 | 120 µs | 167 µs | 76 to 181 µs | too few answers | 4% |
| tokio-postgres | 1,000 | 134 µs | 183 µs | 88 to 197 µs | too few answers | 4% |
| pgx | 1,000 | 143 µs | 203 µs | 93 to 234 µs | too few answers | 7% |
| asyncpg | 1,000 | 341 µs | 390 µs | 184 to 444 µs | too few answers | 31% |
| Postgres.js | 1,000 | 290 µs | 3,479 µs | 3,175 to 4,071 µs | too few answers | 31% |
| node-postgres | 1,000 | 372 µs | 6,805 µs | 3,876 to 7,667 µs | too few answers | 45% |
| pg.zig | 2,000 | 103 µs | 132 µs | 70 to 161 µs | too few answers | 4% |
| trompa | 2,000 | 108 µs | 144 µs | 73 to 173 µs | too few answers | 4% |
| libpq | 2,000 | 112 µs | 151 µs | 74 to 168 µs | too few answers | 7% |
| tokio-postgres | 2,000 | 128 µs | 163 µs | 86 to 186 µs | too few answers | 9% |
| pgx | 2,000 | 139 µs | 220 µs | 145 to 242 µs | too few answers | 13% |
| asyncpg | 2,000 | 333 µs | 369 µs | 186 to 395 µs | too few answers | 57% |
| Postgres.js | 2,000 | 250 µs | 4,547 µs | 2,829 to 6,884 µs | too few answers | 49% |
| node-postgres | 2,000 | 346 µs | 10,094 µs | 6,253 to 13,261 µs | too few answers | 72% |

## One row, over TLS: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 1,000 | 83 µs | 131 µs | 47 to 158 µs | too few answers | 3% |
| pg.zig | 1,000 | 88 µs | 137 µs | 49 to 159 µs | too few answers | 3% |
| libpq | 1,000 | 95 µs | 148 µs | 51 to 161 µs | too few answers | 5% |
| tokio-postgres | 1,000 | 99 µs | 155 µs | 55 to 176 µs | too few answers | 11% |
| pgx | 1,000 | 95 µs | 157 µs | 57 to 185 µs | too few answers | 5% |
| asyncpg | 1,000 | 242 µs | 282 µs | 87 to 334 µs | too few answers | 24% |
| node-postgres | 1,000 | 229 µs | 2,640 µs | 2,193 to 3,526 µs | too few answers | 29% |
| Postgres.js | 1,000 | 215 µs | 3,586 µs | 2,572 to 4,040 µs | too few answers | 28% |
| trompa | 2,000 | 79 µs | 113 µs | 47 to 134 µs | too few answers | 4% |
| libpq | 2,000 | 90 µs | 125 µs | 50 to 151 µs | too few answers | 7% |
| pg.zig | 2,000 | 85 µs | 128 µs | 48 to 170 µs | too few answers | 6% |
| tokio-postgres | 2,000 | 97 µs | 131 µs | 54 to 171 µs | too few answers | 15% |
| pgx | 2,000 | 92 µs | 144 µs | 57 to 162 µs | too few answers | 8% |
| asyncpg | 2,000 | 246 µs | 282 µs | 84 to 324 µs | too few answers | 46% |
| Postgres.js | 2,000 | 185 µs | 2,820 µs | 2,641 to 3,396 µs | too few answers | 41% |
| node-postgres | 2,000 | 195 µs | 2,931 µs | 1,266 to 3,814 µs | too few answers | 43% |
| pg.zig | 5,000 | 81 µs | 103 µs | 47 to 141 µs | 495 µs | 12% |
| trompa | 5,000 | 77 µs | 112 µs | 46 to 131 µs | 430 µs | 10% |
| tokio-postgres | 5,000 | 93 µs | 116 µs | 51 to 163 µs | 487 µs | 24% |
| libpq | 5,000 | 91 µs | 116 µs | 47 to 145 µs | 844 µs | 16% |
| pgx | 5,000 | 89 µs | 123 µs | 54 to 154 µs | 858 µs | 19% |
| node-postgres | 5,000 | 186 µs | 351 µs | 65 to 19,969 µs | 1,088 µs | 79% |
| asyncpg | 5,000 | 313 µs | 422 µs | 81 to 853 µs | 787 µs | 96% |
| Postgres.js | 5,000 | 171 µs | 2,024 µs | 1,706 to 2,558 µs | 4,756 µs | 73% |
