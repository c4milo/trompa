# trompa and other PostgreSQL libraries

- trompa 0.1.0, commit f1e45171 on io_uring. GitHub Actions run 51345181191.
- Neoverse-N2, Linux 7.0.0-1020-azure, PostgreSQL 18.7 on the same machine.

> [!NOTE]
> The latency is being measured again. The test behind these latency tables was not fair to tokio-postgres, pgx, pg.zig
> and asyncpg, and showed them slower than they are.

| Library | Version |
| --- | --- |
| trompa | 0.1.0, commit f1e45171 |
| libpq | 18.7 (Ubuntu 18.7-1.pgdg24.04+5) |
| tokio-postgres | 0.7.19 on tokio 1.55.0 |
| pg.zig | commit 59e71ce8 |
| pgx | 5.13.0 on go1.26.12 |
| Postgres.js | 4.3.0 on Node v22.24.0 |
| node-postgres | 8.23.1 on Node v22.24.0 |
| asyncpg | 0.32.0 on Python 3.12.3 |

## A statement with one row

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| pg.zig | 8.65 µs | 4% | 64,916 | 1% | 56% |
| libpq | 8.84 µs | 4% | 58,961 | 2% | 52% |
| tokio-postgres | 10.0 µs | 3% | 60,791 | 5% | 61% |
| trompa | 10.7 µs | 10% | 62,442 | 3% | 68% |
| pgx | 13.8 µs | 1% | 63,253 | 2% | 88% |
| asyncpg | 22.8 µs | 20% | 43,760 | 18% | 100% |
| Postgres.js | 23.7 µs | 24% | 42,125 | 21% | 100% |
| node-postgres | 41.2 µs | 4% | 24,283 | 4% | 100% |

## A batch of 16 statements, for each statement

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| libpq | 1.04 µs | 2% | 356,818 | 2% | 37% |
| trompa | 1.12 µs | 3% | 377,359 | 1% | 42% |
| pgx | 2.71 µs | 3% | 352,154 | 3% | 96% |
| Postgres.js | 4.98 µs | 6% | 200,679 | 6% | 100% |
| tokio-postgres | 5.15 µs | 4% | 179,477 | 4% | 92% |
| node-postgres | 22.5 µs | 8% | 44,484 | 8% | 100% |

## A statement with 100 rows

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| pg.zig | 11.0 µs | 14% | 35,090 | 8% | 39% |
| libpq | 16.4 µs | 4% | 33,342 | 3% | 55% |
| trompa | 16.7 µs | 8% | 34,400 | 3% | 57% |
| tokio-postgres | 26.8 µs | 3% | 34,856 | 10% | 93% |
| pgx | 34.0 µs | 3% | 29,295 | 5% | 100% |
| Postgres.js | 85.1 µs | 5% | 11,752 | 5% | 100% |
| asyncpg | 181.6 µs | 4% | 5,507 | 4% | 100% |
| node-postgres | 255.7 µs | 2% | 3,910 | 2% | 100% |

## A load of 1,000 rows with COPY

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| libpq | 66.4 µs | 2% | 1,583 | 1% | 10% |
| trompa | 79.8 µs | 7% | 1,591 | 1% | 13% |
| tokio-postgres | 126.1 µs | 1% | 1,624 | 1% | 20% |
| pgx | 495.1 µs | 2% | 1,582 | 2% | 78% |
| node-postgres | 994.5 µs | 1% | 992 | 1% | 99% |
| Postgres.js | 1,037 µs | 2% | 963 | 2% | 100% |
| asyncpg | 1,101 µs | 1% | 907 | 1% | 100% |

## A statement with one row, over TLS

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 12.1 µs | 10% | 44,141 | 3% | 54% |
| pg.zig | 12.7 µs | 4% | 46,265 | 3% | 59% |
| libpq | 12.9 µs | 4% | 41,963 | 3% | 54% |
| tokio-postgres | 15.5 µs | 5% | 42,820 | 2% | 66% |
| pgx | 17.8 µs | 3% | 43,563 | 4% | 77% |
| Postgres.js | 53.6 µs | 13% | 18,657 | 14% | 100% |
| node-postgres | 69.3 µs | 7% | 14,431 | 7% | 100% |
| asyncpg | 77.5 µs | 4% | 12,896 | 5% | 100% |

## A statement with one row: latency

| Library | Rate | p50 | p99 | p99.9 | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 1,000 | 75 µs | 133 µs | 829 µs | 3% |
| trompa | 2,000 | 73 µs | 108 µs | 584 µs | 5% |
| trompa | 5,000 | 68 µs | 97 µs | 721 µs | 12% |
| trompa | 10,000 | 65 µs | 84 µs | 256 µs | 23% |
| libpq | 1,000 | 70 µs | 117 µs | 740 µs | 4% |
| libpq | 2,000 | 67 µs | 96 µs | 256 µs | 5% |
| libpq | 5,000 | 65 µs | 91 µs | 628 µs | 10% |
| libpq | 10,000 | 63 µs | 82 µs | 674 µs | 19% |
| tokio-postgres | 1,000 | 123 µs | 158 µs | 513 µs | 3% |
| tokio-postgres | 2,000 | 109 µs | 136 µs | 750 µs | 5% |
| tokio-postgres | 5,000 | 104 µs | 121 µs | 1,295 µs | 12% |
| tokio-postgres | 10,000 | 99 µs | 118 µs | 679 µs | 21% |
| pg.zig | 1,000 | 123 µs | 163 µs | 275 µs | 5% |
| pg.zig | 2,000 | 114 µs | 145 µs | 304 µs | 9% |
| pg.zig | 5,000 | 108 µs | 131 µs | 207 µs | 22% |
| pg.zig | 10,000 | 99 µs | 150 µs | 650 µs | 37% |
| pgx | 1,000 | 134 µs | 173 µs | 231 µs | 5% |
| pgx | 2,000 | 123 µs | 158 µs | 597 µs | 10% |
| pgx | 5,000 | 115 µs | 134 µs | 355 µs | 21% |
| pgx | 10,000 | 108 µs | 150 µs | 391 µs | 34% |
| Postgres.js | 1,000 | 178 µs | 3,266 µs | 6,596 µs | 23% |
| Postgres.js | 2,000 | 134 µs | 4,331 µs | 9,625 µs | 34% |
| Postgres.js | 5,000 | 121 µs | 2,541 µs | 5,151 µs | 55% |
| Postgres.js | 10,000 | 131 µs | 2,080 µs | 3,915 µs | 80% |
| node-postgres | 1,000 | 184 µs | 2,935 µs | 6,342 µs | 24% |
| node-postgres | 2,000 | 142 µs | 1,878 µs | 4,676 µs | 34% |
| node-postgres | 5,000 | 140 µs | 199 µs | 809 µs | 63% |
| node-postgres | 10,000 | 142 µs | 775 µs | 3,155 µs | 88% |
| asyncpg | 1,000 | 195 µs | 233 µs | 551 µs | 15% |
| asyncpg | 2,000 | 184 µs | 209 µs | 317 µs | 26% |
| asyncpg | 5,000 | 171 µs | 195 µs | 381 µs | 59% |
| asyncpg | 10,000 | 201 µs | 228 µs | 322 µs | 93% |

## A statement with 100 rows: latency

| Library | Rate | p50 | p99 | p99.9 | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 1,000 | 122 µs | 177 µs | 513 µs | 3% |
| trompa | 2,000 | 118 µs | 154 µs | 466 µs | 6% |
| libpq | 1,000 | 119 µs | 165 µs | 394 µs | 5% |
| libpq | 2,000 | 117 µs | 152 µs | 824 µs | 7% |
| tokio-postgres | 1,000 | 190 µs | 221 µs | 268 µs | 5% |
| tokio-postgres | 2,000 | 178 µs | 204 µs | 306 µs | 9% |
| pg.zig | 1,000 | 176 µs | 213 µs | 280 µs | 5% |
| pg.zig | 2,000 | 161 µs | 191 µs | 592 µs | 10% |
| pgx | 1,000 | 198 µs | 263 µs | 810 µs | 8% |
| pgx | 2,000 | 190 µs | 250 µs | 433 µs | 15% |
| Postgres.js | 1,000 | 282 µs | 4,152 µs | 8,500 µs | 31% |
| Postgres.js | 2,000 | 244 µs | 4,620 µs | 8,354 µs | 48% |
| node-postgres | 1,000 | 372 µs | 7,439 µs | 12,390 µs | 45% |
| node-postgres | 2,000 | 349 µs | 11,275 µs | 13,950 µs | 73% |
| asyncpg | 1,000 | 382 µs | 418 µs | 588 µs | 30% |
| asyncpg | 2,000 | 371 µs | 405 µs | 815 µs | 56% |

## A statement with one row, over TLS: latency

| Library | Rate | p50 | p99 | p99.9 | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 1,000 | 90 µs | 156 µs | 1,493 µs | 3% |
| trompa | 2,000 | 87 µs | 131 µs | 994 µs | 6% |
| trompa | 5,000 | 83 µs | 127 µs | 2,146 µs | 13% |
| trompa | 10,000 | 81 µs | 106 µs | 322 µs | 25% |
| libpq | 1,000 | 100 µs | 155 µs | 683 µs | 5% |
| libpq | 2,000 | 94 µs | 136 µs | 645 µs | 8% |
| libpq | 5,000 | 91 µs | 123 µs | 1,159 µs | 16% |
| libpq | 10,000 | 88 µs | 107 µs | 214 µs | 28% |
| tokio-postgres | 1,000 | 166 µs | 210 µs | 713 µs | 12% |
| tokio-postgres | 2,000 | 143 µs | 171 µs | 230 µs | 16% |
| tokio-postgres | 5,000 | 138 µs | 155 µs | 451 µs | 27% |
| tokio-postgres | 10,000 | 139 µs | 160 µs | 854 µs | 39% |
| pg.zig | 1,000 | 163 µs | 196 µs | 314 µs | 7% |
| pg.zig | 2,000 | 144 µs | 174 µs | 297 µs | 13% |
| pg.zig | 5,000 | 135 µs | 158 µs | 429 µs | 28% |
| pg.zig | 10,000 | 160 µs | 175 µs | 212 µs | 58% |
| pgx | 1,000 | 167 µs | 212 µs | 764 µs | 6% |
| pgx | 2,000 | 139 µs | 176 µs | 915 µs | 11% |
| pgx | 5,000 | 129 µs | 155 µs | 278 µs | 24% |
| pgx | 10,000 | 142 µs | 173 µs | 1,061 µs | 37% |
| Postgres.js | 1,000 | 223 µs | 3,452 µs | 6,975 µs | 29% |
| Postgres.js | 2,000 | 166 µs | 3,006 µs | 7,808 µs | 41% |
| Postgres.js | 5,000 | 159 µs | 1,785 µs | 3,545 µs | 70% |
| Postgres.js | 10,000 | 216 µs | 318,209 µs | 323,840 µs | 100% |
| node-postgres | 1,000 | 215 µs | 2,719 µs | 5,966 µs | 29% |
| node-postgres | 2,000 | 177 µs | 2,718 µs | 7,024 µs | 41% |
| node-postgres | 5,000 | 177 µs | 340 µs | 1,062 µs | 79% |
| node-postgres | 10,000 | 306 µs | 297,474 µs | 303,110 µs | 102% |
| asyncpg | 1,000 | 307 µs | 346 µs | 399 µs | 25% |
| asyncpg | 2,000 | 291 µs | 319 µs | 927 µs | 46% |
| asyncpg | 5,000 | 326 µs | 428 µs | 455 µs | 93% |
| asyncpg | 10,000 | 1,039 µs | 1,898 µs | 2,595 µs | 103% |
