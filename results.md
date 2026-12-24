# trompa and other PostgreSQL libraries

- trompa 0.3.0, commit 1ce97779 on io_uring. Run 51523985370.
- 3 × Neoverse-N2. PostgreSQL 18.7.
- Linux 7.0.0-1020-azure, with the server on the same machine. 16 connections.
- Each number is the median of all runs. The range has the lowest and the highest run.

| Library | Version |
| --- | --- |
| trompa | 0.3.0, commit 1ce97779 |
| libpq | 18.7 (Ubuntu 18.7-1.pgdg24.04+5) |
| tokio-postgres | 0.7.19 on tokio 1.55.0 |
| pg.zig | commit 59e71ce8 |
| pgx | 5.13.0 on go1.26.12 |
| Postgres.js | 4.3.0 on Node v22.24.0 |
| node-postgres | 8.23.1 on Node v22.24.0 |
| asyncpg | 0.32.0 on Python 3.12.3 |

## Changes since trompa 0.2.0

trompa 0.2.0 was measured in another way or on another processor, so nothing compares.

## One row

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 8.12 µs | 7.39 to 8.85 | 0.93× | 0.89 to 0.99 | ≥ 55,300 | 46% |
| trompa | 8.52 µs | 7.54 to 9.18 | 1.00× | 0.93 to 1.02 | ≥ 59,500 | 51% |
| tokio-postgres | 10.0 µs | 9.46 to 10.5 | 1.16× | 1.09 to 1.25 | ≥ 56,500 | 56% |
| pg.zig | 10.1 µs | 9.32 to 10.6 | 1.16× | 1.10 to 1.24 | ≥ 58,600 | 60% |
| pgx | 14.0 µs | 13.7 to 14.6 | 1.60× | 1.53 to 1.75 | ≥ 58,600 | 83% |
| Postgres.js | 31.3 µs | 28.2 to 33.1 | 3.5× | 3.29 to 3.76 | 32,000 | 100% |
| asyncpg | 32.9 µs | 22.7 to 35.5 | 3.7× | 2.83 to 3.93 | 30,400 | 100% |
| node-postgres | 48.6 µs | 46.9 to 52.7 | 5.8× | 5.28 to 6.05 | 20,600 | 100% |

## Batch of 16, for each statement

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 0.71 µs | 0.67 to 0.79 | 1.00× | 0.98 to 1.08 | ≥ 372,000 | 27% |
| libpq | 1.00 µs | 0.95 to 1.04 | 1.40× | 1.31 to 1.47 | ≥ 348,000 | 35% |
| pgx | 2.71 µs | 2.67 to 2.89 | 3.8× | 3.48 to 4.03 | 350,000 | 95% |
| tokio-postgres | 5.01 µs | 4.55 to 5.22 | 6.7× | 6.45 to 7.37 | 185,000 | 93% |
| Postgres.js | 5.45 µs | 4.99 to 5.85 | 7.6× | 6.84 to 8.25 | 183,000 | 100% |
| node-postgres | 26.2 µs | 24.0 to 26.8 | 35.6× | 33.04 to 37.76 | 38,200 | 100% |

## 100 rows

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 11.7 µs | 10.8 to 12.4 | 1.00× | 0.97 to 1.06 | ≥ 33,600 | 39% |
| pg.zig | 12.7 µs | 11.8 to 13.7 | 1.10× | 1.06 to 1.17 | ≥ 33,500 | 43% |
| libpq | 15.8 µs | 15.1 to 16.5 | 1.37× | 1.32 to 1.40 | ≥ 32,200 | 51% |
| tokio-postgres | 26.7 µs | 26.1 to 27.4 | 2.3× | 2.18 to 2.42 | 33,900 | 91% |
| pgx | 34.1 µs | 33.1 to 35.8 | 3.0× | 2.77 to 3.09 | 29,300 | 100% |
| Postgres.js | 92.1 µs | 87.7 to 96.3 | 7.9× | 7.36 to 8.26 | 10,900 | 100% |
| asyncpg | 189 µs | 186 to 192 | 16.4× | 15.57 to 17.27 | 5,290 | 100% |
| node-postgres | 269 µs | 255 to 280 | 23.4× | 21.28 to 24.28 | 3,720 | 100% |

## Load of 1,000 rows with COPY

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| libpq | 64.4 µs | 60.5 to 67.1 | 0.99× | 0.94 to 1.03 | ≥ 1,570 | 10% |
| trompa | 64.1 µs | 58.6 to 69.9 | 1.00× | 0.93 to 1.04 | ≥ 1,590 | 10% |
| tokio-postgres | 127 µs | 123 to 133 | 2.0× | 1.87 to 2.10 | ≥ 1,610 | 21% |
| pgx | 498 µs | 476 to 506 | 7.5× | 7.28 to 8.25 | ≥ 1,570 | 78% |
| node-postgres | 1,021 µs | 1,007 to 1,045 | 15.6× | 15.20 to 16.63 | 968 | 99% |
| Postgres.js | 1,073 µs | 1,040 to 1,110 | 16.4× | 16.03 to 17.68 | 931 | 100% |
| asyncpg | 1,113 µs | 1,095 to 1,125 | 17.0× | 16.58 to 18.15 | 899 | 100% |

## One row, over TLS

| Library | CPU time | Range | Compared with trompa | Range | A second | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 9.65 µs | 8.73 to 10.4 | 1.00× | 0.95 to 1.04 | ≥ 43,100 | 42% |
| libpq | 12.8 µs | 12.3 to 13.1 | 1.31× | 1.26 to 1.40 | ≥ 40,900 | 52% |
| pg.zig | 14.6 µs | 14.0 to 15.4 | 1.50× | 1.46 to 1.59 | ≥ 42,800 | 63% |
| tokio-postgres | 16.0 µs | 14.7 to 17.0 | 1.67× | 1.57 to 1.72 | ≥ 41,400 | 66% |
| pgx | 17.6 µs | 17.0 to 18.4 | 1.80× | 1.73 to 1.90 | ≥ 42,100 | 74% |
| Postgres.js | 59.9 µs | 56.8 to 63.8 | 6.3× | 5.69 to 6.73 | 16,700 | 100% |
| node-postgres | 77.2 µs | 75.0 to 82.1 | 8.2× | 7.39 to 8.76 | 13,000 | 100% |
| asyncpg | 82.8 µs | 78.8 to 87.3 | 8.7× | 7.86 to 9.23 | 12,100 | 100% |

## One row: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 68 µs | 117 µs | 108 to 137 µs | too few answers | 2% |
| libpq | 1,000 | 71 µs | 119 µs | 113 to 146 µs | too few answers | 4% |
| trompa | 1,000 | 70 µs | 123 µs | 115 to 213 µs | too few answers | 2% |
| tokio-postgres | 1,000 | 75 µs | 127 µs | 116 to 147 µs | too few answers | 3% |
| pgx | 1,000 | 83 µs | 148 µs | 144 to 171 µs | too few answers | 4% |
| asyncpg | 1,000 | 158 µs | 214 µs | 210 to 232 µs | too few answers | 16% |
| node-postgres | 1,000 | 199 µs | 3,030 µs | 2,626 to 3,353 µs | too few answers | 26% |
| Postgres.js | 1,000 | 197 µs | 3,288 µs | 2,946 to 4,352 µs | too few answers | 25% |
| pg.zig | 2,000 | 64 µs | 99 µs | 97 to 105 µs | too few answers | 4% |
| libpq | 2,000 | 67 µs | 102 µs | 97 to 111 µs | too few answers | 5% |
| trompa | 2,000 | 66 µs | 105 µs | 98 to 120 µs | too few answers | 4% |
| tokio-postgres | 2,000 | 71 µs | 115 µs | 105 to 134 µs | too few answers | 5% |
| pgx | 2,000 | 77 µs | 134 µs | 119 to 150 µs | too few answers | 8% |
| asyncpg | 2,000 | 153 µs | 196 µs | 181 to 203 µs | too few answers | 28% |
| node-postgres | 2,000 | 154 µs | 2,222 µs | 1,882 to 2,785 µs | too few answers | 36% |
| Postgres.js | 2,000 | 143 µs | 3,619 µs | 2,940 to 4,147 µs | too few answers | 35% |
| pg.zig | 5,000 | 61 µs | 90 µs | 78 to 104 µs | 609 µs | 8% |
| libpq | 5,000 | 63 µs | 90 µs | 83 to 93 µs | 465 µs | 10% |
| trompa | 5,000 | 62 µs | 93 µs | 81 to 104 µs | 561 µs | 9% |
| tokio-postgres | 5,000 | 67 µs | 95 µs | 88 to 104 µs | 782 µs | 11% |
| pgx | 5,000 | 73 µs | 106 µs | 95 to 136 µs | 332 µs | 18% |
| asyncpg | 5,000 | 145 µs | 173 µs | 157 to 180 µs | 323 µs | 63% |
| node-postgres | 5,000 | 150 µs | 209 µs | 183 to 306 µs | 865 µs | 66% |
| Postgres.js | 5,000 | 126 µs | 2,583 µs | 2,319 to 3,094 µs | 5,658 µs | 58% |
| libpq | 10,000 | 60 µs | 78 µs | 74 to 89 µs | 775 µs | 18% |
| trompa | 10,000 | 60 µs | 78 µs | 75 to 100 µs | 437 µs | 18% |
| pg.zig | 10,000 | 58 µs | 78 µs | 70 to 87 µs | 292 µs | 16% |
| tokio-postgres | 10,000 | 65 µs | 97 µs | 79 to 105 µs | 709 µs | 22% |
| pgx | 10,000 | 70 µs | 106 µs | 93 to 143 µs | 1,007 µs | 35% |
| asyncpg | 10,000 | 203 µs | 307 µs | 291 to 335 µs | 327 µs | 97% |
| Postgres.js | 10,000 | 181 µs | 2,222 µs | 2,102 to 8,271 µs | 5,207 µs | 86% |
| node-postgres | 10,000 | 152 µs | 81,639 µs | 66,419 to 119,221 µs | 93,340 µs | 92% |

## 100 rows: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| pg.zig | 1,000 | 108 µs | 154 µs | 150 to 187 µs | too few answers | 2% |
| trompa | 1,000 | 112 µs | 163 µs | 154 to 175 µs | too few answers | 2% |
| libpq | 1,000 | 116 µs | 166 µs | 157 to 178 µs | too few answers | 4% |
| tokio-postgres | 1,000 | 132 µs | 183 µs | 179 to 189 µs | too few answers | 5% |
| pgx | 1,000 | 144 µs | 222 µs | 207 to 232 µs | too few answers | 7% |
| asyncpg | 1,000 | 340 µs | 391 µs | 381 to 450 µs | too few answers | 31% |
| Postgres.js | 1,000 | 298 µs | 3,764 µs | 3,549 to 4,364 µs | too few answers | 32% |
| node-postgres | 1,000 | 391 µs | 7,368 µs | 6,773 to 9,454 µs | too few answers | 46% |
| pg.zig | 2,000 | 104 µs | 140 µs | 135 to 160 µs | too few answers | 4% |
| libpq | 2,000 | 111 µs | 150 µs | 142 to 165 µs | too few answers | 7% |
| trompa | 2,000 | 107 µs | 152 µs | 133 to 164 µs | too few answers | 4% |
| tokio-postgres | 2,000 | 127 µs | 173 µs | 164 to 183 µs | too few answers | 8% |
| pgx | 2,000 | 141 µs | 230 µs | 215 to 371 µs | too few answers | 14% |
| asyncpg | 2,000 | 335 µs | 365 µs | 360 to 377 µs | too few answers | 58% |
| Postgres.js | 2,000 | 253 µs | 5,073 µs | 3,951 to 5,992 µs | too few answers | 50% |
| node-postgres | 2,000 | 365 µs | 11,104 µs | 10,730 to 13,778 µs | too few answers | 75% |

## One row, over TLS: latency

| Library | Rate | p50 | p99 | p99 of the runs | p99.9 | Core |
| --- | --- | --- | --- | --- | --- | --- |
| trompa | 1,000 | 86 µs | 142 µs | 132 to 237 µs | too few answers | 2% |
| pg.zig | 1,000 | 90 µs | 144 µs | 134 to 168 µs | too few answers | 4% |
| libpq | 1,000 | 97 µs | 155 µs | 146 to 180 µs | too few answers | 5% |
| tokio-postgres | 1,000 | 100 µs | 165 µs | 159 to 1,011 µs | too few answers | 11% |
| pgx | 1,000 | 98 µs | 173 µs | 152 to 189 µs | too few answers | 5% |
| asyncpg | 1,000 | 259 µs | 311 µs | 299 to 327 µs | too few answers | 26% |
| node-postgres | 1,000 | 238 µs | 3,022 µs | 2,721 to 3,312 µs | too few answers | 30% |
| Postgres.js | 1,000 | 234 µs | 3,273 µs | 2,967 to 3,651 µs | too few answers | 29% |
| pg.zig | 2,000 | 83 µs | 123 µs | 113 to 135 µs | too few answers | 6% |
| trompa | 2,000 | 82 µs | 124 µs | 115 to 131 µs | too few answers | 4% |
| libpq | 2,000 | 90 µs | 136 µs | 127 to 148 µs | too few answers | 8% |
| tokio-postgres | 2,000 | 97 µs | 138 µs | 133 to 151 µs | too few answers | 15% |
| pgx | 2,000 | 93 µs | 146 µs | 140 to 158 µs | too few answers | 9% |
| asyncpg | 2,000 | 259 µs | 293 µs | 289 to 304 µs | too few answers | 48% |
| Postgres.js | 2,000 | 193 µs | 2,994 µs | 2,762 to 3,508 µs | too few answers | 43% |
| node-postgres | 2,000 | 201 µs | 3,245 µs | 2,506 to 3,855 µs | too few answers | 44% |
| trompa | 5,000 | 80 µs | 106 µs | 98 to 113 µs | 773 µs | 10% |
| pg.zig | 5,000 | 82 µs | 111 µs | 103 to 160 µs | 737 µs | 12% |
| libpq | 5,000 | 85 µs | 116 µs | 105 to 131 µs | 532 µs | 14% |
| tokio-postgres | 5,000 | 92 µs | 124 µs | 111 to 137 µs | 1,081 µs | 24% |
| pgx | 5,000 | 91 µs | 126 µs | 115 to 166 µs | 413 µs | 21% |
| node-postgres | 5,000 | 191 µs | 343 µs | 334 to 358 µs | 1,032 µs | 81% |
| asyncpg | 5,000 | 318 µs | 433 µs | 425 to 751 µs | 524 µs | 96% |
| Postgres.js | 5,000 | 179 µs | 2,133 µs | 1,624 to 3,205 µs | 6,537 µs | 74% |
| trompa | 10,000 | 79 µs | 107 µs | 91 to 128 µs | 760 µs | 20% |
| libpq | 10,000 | 83 µs | 116 µs | 99 to 140 µs | 755 µs | 25% |
| tokio-postgres | 10,000 | 91 µs | 130 µs | 116 to 151 µs | 701 µs | 39% |
| pg.zig | 10,000 | 81 µs | 136 µs | 97 to 151 µs | 683 µs | 22% |
| pgx | 10,000 | 91 µs | 155 µs | 148 to 210 µs | 705 µs | 39% |
| asyncpg | 10,000 | 1,222 µs | 2,068 µs | 1,661 to 5,578 µs | 2,663 µs | 103% |
| Postgres.js | 10,000 | 45,363 µs | 372,345 µs | 331,470 to 424,528 µs | 377,131 µs | 101% |
| node-postgres | 10,000 | 236,404 µs | 384,548 µs | 342,934 to 486,398 µs | 387,570 µs | 103% |
