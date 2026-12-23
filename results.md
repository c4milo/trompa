# trompa and other PostgreSQL libraries

- trompa 0.1.0, commit 5714bc7e on io_uring. Run 51359218074.
- 3 × Neoverse-N2. PostgreSQL 18.7.
- Linux 7.0.0-1020-azure, with the server on the same machine. 16 connections.
- Each number is the median of all runs. The range has the lowest and the highest run.

| Library | Version |
| --- | --- |
| trompa | 0.1.0, commit 5714bc7e |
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
| CPU time: One row | 10.7 µs | 10.9 µs | 2% more |
| CPU time: Batch of 16, for each statement | 1.05 µs | 1.10 µs | 5% more |
| CPU time: 100 rows | 16.6 µs | 16.6 µs | none |
| CPU time: One row, over TLS | 12.1 µs | 12.1 µs | 1% more |

## One row

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 8.59 µs | 8.32 to 9.00 | 0.77× | 0.76 to 0.86 | ≥ 57,900 | 49% |
| pg.zig | 8.96 µs | 8.60 to 9.45 | 0.83× | 0.79 to 0.86 | ≥ 65,000 | 59% |
| tokio-postgres | 10.3 µs | 9.81 to 10.8 | 0.95× | 0.88 to 1.02 | ≥ 59,400 | 61% |
| trompa | 10.9 µs | 10.1 to 11.6 | 1.00× | 0.94 to 1.04 | ≥ 62,300 | 67% |
| pgx | 14.0 µs | 13.7 to 14.4 | 1.27× | 1.25 to 1.36 | ≥ 62,600 | 87% |
| asyncpg | 27.4 µs | 22.1 to 30.9 | 2.5× | 2.12 to 2.82 | 36,500 | 100% |
| Postgres.js | 28.9 µs | 24.8 to 32.3 | 2.7× | 2.38 to 2.95 | 34,600 | 100% |
| node-postgres | 44.8 µs | 43.5 to 47.0 | 4.2× | 3.91 to 4.33 | 22,300 | 100% |

## Batch of 16, for each statement

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 1.02 µs | 1.00 to 1.04 | 0.94× | 0.88 to 0.96 | ≥ 356,000 | 36% |
| trompa | 1.10 µs | 1.06 to 1.16 | 1.00× | 0.95 to 1.04 | ≥ 381,000 | 42% |
| pgx | 2.73 µs | 2.69 to 2.82 | 2.5× | 2.36 to 2.56 | 353,000 | 96% |
| tokio-postgres | 5.09 µs | 4.95 to 5.21 | 4.7× | 4.39 to 4.73 | 180,000 | 92% |
| Postgres.js | 5.15 µs | 5.00 to 5.33 | 4.7× | 4.34 to 4.84 | 194,000 | 100% |
| node-postgres | 24.2 µs | 21.8 to 25.8 | 21.9× | 19.80 to 23.71 | 41,400 | 100% |

## 100 rows

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 11.4 µs | 11.0 to 12.2 | 0.69× | 0.67 to 0.74 | ≥ 35,800 | 41% |
| libpq | 16.1 µs | 15.7 to 16.5 | 0.97× | 0.94 to 1.02 | ≥ 33,200 | 53% |
| trompa | 16.6 µs | 15.7 to 17.5 | 1.00× | 0.99 to 1.06 | ≥ 34,500 | 57% |
| tokio-postgres | 26.7 µs | 26.2 to 27.1 | 1.61× | 1.57 to 1.70 | 35,400 | 94% |
| pgx | 34.3 µs | 33.7 to 34.9 | 2.1× | 2.02 to 2.19 | 29,000 | 100% |
| Postgres.js | 87.5 µs | 83.5 to 88.1 | 5.3× | 5.01 to 5.47 | 11,400 | 100% |
| asyncpg | 186 µs | 183 to 188 | 11.2× | 10.99 to 11.73 | 5,390 | 100% |
| node-postgres | 259 µs | 255 to 264 | 15.7× | 15.26 to 16.60 | 3,870 | 100% |

## Load of 1,000 rows with COPY

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 66.2 µs | 62.5 to 68.9 | 0.80× | 0.74 to 0.82 | ≥ 1,570 | 10% |
| trompa | 81.8 µs | 76.2 to 89.2 | 1.00× | 0.93 to 1.03 | ≥ 1,590 | 13% |
| tokio-postgres | 125 µs | 124 to 132 | 1.54× | 1.42 to 1.58 | ≥ 1,620 | 20% |
| pgx | 503 µs | 490 to 519 | 6.1× | 5.73 to 6.32 | ≥ 1,570 | 79% |
| node-postgres | 1,005 µs | 981 to 1,020 | 12.2× | 11.38 to 12.80 | 984 | 99% |
| Postgres.js | 1,062 µs | 1,029 to 1,077 | 12.9× | 11.78 to 13.49 | 941 | 100% |
| asyncpg | 1,107 µs | 1,093 to 1,165 | 13.4× | 12.57 to 14.09 | 903 | 100% |

## One row, over TLS

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 12.1 µs | 11.1 to 13.0 | 1.00× | 0.93 to 1.03 | ≥ 45,700 | 55% |
| pg.zig | 13.2 µs | 12.6 to 13.8 | 1.08× | 1.01 to 1.14 | ≥ 48,200 | 63% |
| libpq | 13.1 µs | 12.6 to 14.9 | 1.08× | 0.98 to 1.16 | ≥ 42,800 | 56% |
| tokio-postgres | 16.5 µs | 15.2 to 17.4 | 1.33× | 1.28 to 1.44 | ≥ 44,800 | 72% |
| pgx | 17.5 µs | 17.2 to 18.3 | 1.44× | 1.39 to 1.47 | ≥ 45,200 | 79% |
| Postgres.js | 56.2 µs | 53.4 to 59.3 | 4.6× | 4.16 to 4.87 | 17,800 | 100% |
| node-postgres | 71.1 µs | 68.4 to 74.5 | 5.9× | 5.34 to 6.27 | 14,100 | 100% |
| asyncpg | 77.5 µs | 74.5 to 82.9 | 6.3× | 5.81 to 6.97 | 12,900 | 100% |

## One row: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 60 µs | 107 µs | 104 to 120 µs | too few answers | 2% |
| libpq | 1,000 | 68 µs | 119 µs | 113 to 183 µs | too few answers | 4% |
| tokio-postgres | 1,000 | 72 µs | 128 µs | 119 to 160 µs | too few answers | 3% |
| trompa | 1,000 | 73 µs | 131 µs | 121 to 154 µs | too few answers | 3% |
| pgx | 1,000 | 80 µs | 148 µs | 145 to 164 µs | too few answers | 4% |
| asyncpg | 1,000 | 148 µs | 206 µs | 193 to 233 µs | too few answers | 15% |
| node-postgres | 1,000 | 184 µs | 2,964 µs | 2,591 to 3,194 µs | too few answers | 25% |
| Postgres.js | 1,000 | 180 µs | 3,122 µs | 2,754 to 3,704 µs | too few answers | 24% |
| pg.zig | 2,000 | 56 µs | 94 µs | 79 to 99 µs | too few answers | 3% |
| libpq | 2,000 | 65 µs | 102 µs | 94 to 107 µs | too few answers | 5% |
| tokio-postgres | 2,000 | 70 µs | 111 µs | 105 to 123 µs | too few answers | 5% |
| trompa | 2,000 | 69 µs | 111 µs | 101 to 122 µs | too few answers | 5% |
| pgx | 2,000 | 75 µs | 128 µs | 121 to 362 µs | too few answers | 8% |
| asyncpg | 2,000 | 140 µs | 180 µs | 177 to 341 µs | too few answers | 27% |
| node-postgres | 2,000 | 143 µs | 2,243 µs | 1,906 to 2,761 µs | too few answers | 36% |
| Postgres.js | 2,000 | 133 µs | 3,270 µs | 2,850 to 3,663 µs | too few answers | 34% |
| pg.zig | 5,000 | 55 µs | 76 µs | 72 to 79 µs | 305 µs | 7% |
| libpq | 5,000 | 62 µs | 88 µs | 81 to 98 µs | 699 µs | 11% |
| tokio-postgres | 5,000 | 66 µs | 95 µs | 84 to 105 µs | 458 µs | 12% |
| trompa | 5,000 | 65 µs | 96 µs | 82 to 138 µs | 666 µs | 13% |
| pgx | 5,000 | 72 µs | 102 µs | 95 to 115 µs | 266 µs | 18% |
| asyncpg | 5,000 | 136 µs | 160 µs | 155 to 175 µs | 343 µs | 61% |
| node-postgres | 5,000 | 139 µs | 198 µs | 183 to 222 µs | 852 µs | 64% |
| Postgres.js | 5,000 | 118 µs | 2,931 µs | 2,345 to 3,569 µs | 7,119 µs | 57% |
| pg.zig | 10,000 | 54 µs | 69 µs | 63 to 78 µs | 260 µs | 14% |
| libpq | 10,000 | 61 µs | 80 µs | 75 to 100 µs | 882 µs | 19% |
| tokio-postgres | 10,000 | 65 µs | 82 µs | 78 to 95 µs | 312 µs | 22% |
| trompa | 10,000 | 65 µs | 93 µs | 83 to 113 µs | 915 µs | 25% |
| pgx | 10,000 | 70 µs | 106 µs | 97 to 142 µs | 849 µs | 36% |
| asyncpg | 10,000 | 194 µs | 226 µs | 218 to 348 µs | 305 µs | 95% |
| Postgres.js | 10,000 | 138 µs | 2,193 µs | 2,077 to 2,426 µs | 4,143 µs | 84% |
| node-postgres | 10,000 | 146 µs | 52,329 µs | 20,191 to 84,542 µs | 64,788 µs | 92% |

## 100 rows: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 101 µs | 146 µs | 142 to 152 µs | too few answers | 2% |
| libpq | 1,000 | 116 µs | 165 µs | 158 to 172 µs | too few answers | 4% |
| trompa | 1,000 | 118 µs | 172 µs | 164 to 182 µs | too few answers | 3% |
| tokio-postgres | 1,000 | 133 µs | 186 µs | 177 to 203 µs | too few answers | 5% |
| pgx | 1,000 | 144 µs | 222 µs | 207 to 237 µs | too few answers | 8% |
| asyncpg | 1,000 | 327 µs | 384 µs | 364 to 393 µs | too few answers | 30% |
| Postgres.js | 1,000 | 279 µs | 3,797 µs | 3,086 to 4,641 µs | too few answers | 31% |
| node-postgres | 1,000 | 367 µs | 7,117 µs | 6,422 to 8,662 µs | too few answers | 45% |
| pg.zig | 2,000 | 97 µs | 131 µs | 129 to 139 µs | too few answers | 4% |
| libpq | 2,000 | 110 µs | 148 µs | 144 to 163 µs | too few answers | 7% |
| trompa | 2,000 | 114 µs | 155 µs | 148 to 160 µs | too few answers | 7% |
| tokio-postgres | 2,000 | 125 µs | 167 µs | 159 to 175 µs | too few answers | 9% |
| pgx | 2,000 | 138 µs | 230 µs | 217 to 251 µs | too few answers | 14% |
| asyncpg | 2,000 | 324 µs | 362 µs | 346 to 385 µs | too few answers | 57% |
| Postgres.js | 2,000 | 242 µs | 4,921 µs | 3,924 to 6,925 µs | too few answers | 48% |
| node-postgres | 2,000 | 351 µs | 11,437 µs | 9,881 to 11,913 µs | too few answers | 74% |

## One row, over TLS: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 82 µs | 131 µs | 125 to 147 µs | too few answers | 3% |
| trompa | 1,000 | 88 µs | 150 µs | 132 to 162 µs | too few answers | 3% |
| libpq | 1,000 | 96 µs | 152 µs | 145 to 164 µs | too few answers | 5% |
| tokio-postgres | 1,000 | 102 µs | 161 µs | 156 to 1,180 µs | too few answers | 12% |
| pgx | 1,000 | 99 µs | 163 µs | 155 to 174 µs | too few answers | 5% |
| asyncpg | 1,000 | 250 µs | 298 µs | 288 to 426 µs | too few answers | 25% |
| node-postgres | 1,000 | 220 µs | 2,950 µs | 2,629 to 3,346 µs | too few answers | 29% |
| Postgres.js | 1,000 | 217 µs | 3,122 µs | 2,848 to 3,626 µs | too few answers | 29% |
| pg.zig | 2,000 | 77 µs | 119 µs | 106 to 140 µs | too few answers | 6% |
| libpq | 2,000 | 90 µs | 129 µs | 121 to 144 µs | too few answers | 8% |
| trompa | 2,000 | 86 µs | 130 µs | 117 to 145 µs | too few answers | 6% |
| tokio-postgres | 2,000 | 100 µs | 142 µs | 132 to 150 µs | too few answers | 15% |
| pgx | 2,000 | 94 µs | 146 µs | 140 to 161 µs | too few answers | 9% |
| asyncpg | 2,000 | 247 µs | 288 µs | 276 to 292 µs | too few answers | 47% |
| node-postgres | 2,000 | 185 µs | 2,786 µs | 2,595 to 3,749 µs | too few answers | 43% |
| Postgres.js | 2,000 | 176 µs | 3,067 µs | 2,673 to 4,347 µs | too few answers | 42% |
| pg.zig | 5,000 | 75 µs | 97 µs | 94 to 106 µs | 369 µs | 12% |
| trompa | 5,000 | 84 µs | 110 µs | 101 to 143 µs | 782 µs | 13% |
| libpq | 5,000 | 89 µs | 118 µs | 108 to 137 µs | 967 µs | 16% |
| tokio-postgres | 5,000 | 94 µs | 119 µs | 116 to 147 µs | 763 µs | 25% |
| pgx | 5,000 | 89 µs | 130 µs | 117 to 145 µs | 576 µs | 21% |
| node-postgres | 5,000 | 178 µs | 325 µs | 270 to 385 µs | 1,056 µs | 79% |
| asyncpg | 5,000 | 311 µs | 424 µs | 418 to 437 µs | 860 µs | 96% |
| Postgres.js | 5,000 | 160 µs | 1,946 µs | 1,531 to 3,111 µs | 3,809 µs | 73% |
| pg.zig | 10,000 | 75 µs | 98 µs | 88 to 135 µs | 409 µs | 23% |
| libpq | 10,000 | 88 µs | 110 µs | 106 to 143 µs | 656 µs | 28% |
| trompa | 10,000 | 80 µs | 112 µs | 97 to 138 µs | 499 µs | 26% |
| tokio-postgres | 10,000 | 95 µs | 129 µs | 123 to 151 µs | 906 µs | 42% |
| pgx | 10,000 | 89 µs | 163 µs | 149 to 173 µs | 843 µs | 39% |
| asyncpg | 10,000 | 1,113 µs | 1,753 µs | 1,613 to 2,817 µs | 2,685 µs | 103% |
| Postgres.js | 10,000 | 2,663 µs | 342,218 µs | 280,375 to 357,497 µs | 346,710 µs | 101% |
| node-postgres | 10,000 | 161,210 µs | 364,449 µs | 305,438 to 388,141 µs | 366,716 µs | 103% |
