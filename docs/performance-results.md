# trompa and other PostgreSQL libraries

- trompa 0.1.0, commit 7f0b93e0 on io_uring. GitHub Actions run 51261495138.
- Neoverse-V3, Linux 7.0.0-1020-azure, PostgreSQL 18.7 on the same machine.

| Library | Version |
| --- | --- |
| trompa | 0.1.0, commit 7f0b93e0 |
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
| libpq | 5.66 µs | 1% | 123,217 | 1% | 70% |
| pg.zig | 6.12 µs | 1% | 129,667 | 2% | 79% |
| tokio-postgres | 6.37 µs | 1% | 128,171 | 0% | 82% |
| trompa | 6.80 µs | 1% | 130,044 | 3% | 89% |
| pgx | 7.28 µs | 2% | 132,096 | 5% | 96% |
| Postgres.js | 9.21 µs | 3% | 108,561 | 3% | 100% |
| asyncpg | 12.7 µs | 0% | 78,443 | 0% | 100% |
| node-postgres | 15.0 µs | 4% | 66,822 | 4% | 100% |

## A batch of 16 statements, for each statement

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 0.66 µs | 2% | 583,630 | 1% | 39% |
| libpq | 0.69 µs | 1% | 557,037 | 1% | 38% |
| pgx | 1.78 µs | 1% | 549,995 | 1% | 98% |
| Postgres.js | 1.78 µs | 6% | 559,481 | 6% | 100% |
| tokio-postgres | 3.04 µs | 3% | 327,469 | 4% | 100% |
| node-postgres | 9.66 µs | 2% | 103,519 | 2% | 100% |

## A statement with 100 rows

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| pg.zig | 7.69 µs | 2% | 62,338 | 2% | 48% |
| libpq | 11.4 µs | 1% | 60,505 | 1% | 69% |
| trompa | 11.5 µs | 1% | 61,287 | 0% | 71% |
| tokio-postgres | 19.4 µs | 0% | 51,544 | 1% | 100% |
| pgx | 23.0 µs | 1% | 43,341 | 1% | 100% |
| Postgres.js | 39.8 µs | 4% | 25,105 | 3% | 100% |
| asyncpg | 112.9 µs | 1% | 8,854 | 1% | 100% |
| node-postgres | 135.5 µs | 5% | 7,379 | 5% | 100% |

## A statement with one row, over TLS

| Library | CPU time of a statement | Spread | Statements a second | Spread | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 7.42 µs | 0% | 99,157 | 1% | 74% |
| libpq | 7.53 µs | 1% | 95,862 | 1% | 72% |
| pg.zig | 7.59 µs | 1% | 100,642 | 0% | 76% |
| tokio-postgres | 8.23 µs | 1% | 98,856 | 2% | 81% |
| pgx | 8.77 µs | 0% | 97,449 | 1% | 85% |
| Postgres.js | 13.1 µs | 3% | 76,345 | 3% | 100% |
| node-postgres | 17.7 µs | 2% | 56,396 | 2% | 100% |
| asyncpg | 24.7 µs | 5% | 40,385 | 5% | 100% |

## A statement with one row: latency

| Library | Rate | p50 | p99 | p99.9 | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 2,000 | 40 µs | 46 µs | 244 µs | 3% |
| trompa | 5,000 | 39 µs | 44 µs | 337 µs | 8% |
| trompa | 10,000 | 40 µs | 47 µs | 128 µs | 16% |
| trompa | 15,000 | 40 µs | 46 µs | 76 µs | 23% |
| trompa | 20,000 | 40 µs | 46 µs | 199 µs | 31% |
| trompa | 30,000 | 39 µs | 45 µs | 571 µs | 44% |
| trompa | 40,000 | 47 µs | 50 µs | 66 µs | 55% |
| trompa | 50,000 | 42 µs | 48 µs | 66 µs | 68% |
| libpq | 2,000 | 39 µs | 45 µs | 1,312 µs | 4% |
| libpq | 5,000 | 39 µs | 43 µs | 167 µs | 7% |
| libpq | 10,000 | 38 µs | 44 µs | 405 µs | 13% |
| libpq | 15,000 | 38 µs | 44 µs | 173 µs | 19% |
| libpq | 20,000 | 39 µs | 44 µs | 792 µs | 24% |
| libpq | 30,000 | 38 µs | 54 µs | 505 µs | 35% |
| libpq | 40,000 | 44 µs | 48 µs | 89 µs | 42% |
| libpq | 50,000 | 39 µs | 48 µs | 119 µs | 53% |
| tokio-postgres | 2,000 | 56 µs | 63 µs | 109 µs | 3% |
| tokio-postgres | 5,000 | 56 µs | 60 µs | 121 µs | 7% |
| tokio-postgres | 10,000 | 56 µs | 63 µs | 89 µs | 15% |
| tokio-postgres | 15,000 | 55 µs | 63 µs | 90 µs | 22% |
| tokio-postgres | 20,000 | 52 µs | 59 µs | 107 µs | 26% |
| tokio-postgres | 30,000 | 56 µs | 62 µs | 100 µs | 38% |
| tokio-postgres | 40,000 | 52 µs | 60 µs | 384 µs | 51% |
| tokio-postgres | 50,000 | 54 µs | 72 µs | 1,981 µs | 58% |
| pg.zig | 2,000 | 63 µs | 74 µs | 134 µs | 8% |
| pg.zig | 5,000 | 61 µs | 72 µs | 103 µs | 19% |
| pg.zig | 10,000 | 61 µs | 74 µs | 148 µs | 37% |
| pg.zig | 15,000 | 58 µs | 78 µs | 110 µs | 55% |
| pg.zig | 20,000 | 67 µs | 102 µs | 146 µs | 68% |
| pg.zig | 30,000 | 75 µs | 175 µs | 269 µs | 97% |
| pg.zig | 40,000 | 100 µs | 211 µs | 266 µs | 100% |
| pg.zig | 50,000 | 111 µs | 225 µs | 284 µs | 100% |
| pgx | 2,000 | 58 µs | 65 µs | 185 µs | 5% |
| pgx | 5,000 | 58 µs | 63 µs | 207 µs | 11% |
| pgx | 10,000 | 58 µs | 68 µs | 132 µs | 22% |
| pgx | 15,000 | 56 µs | 65 µs | 189 µs | 31% |
| pgx | 20,000 | 53 µs | 71 µs | 177 µs | 37% |
| pgx | 30,000 | 57 µs | 67 µs | 206 µs | 51% |
| pgx | 40,000 | 52 µs | 123 µs | 766 µs | 65% |
| pgx | 50,000 | 55 µs | 197 µs | 571 µs | 71% |
| Postgres.js | 2,000 | 46 µs | 2,544 µs | 7,348 µs | 12% |
| Postgres.js | 5,000 | 43 µs | 1,064 µs | 3,639 µs | 18% |
| Postgres.js | 10,000 | 44 µs | 1,856 µs | 2,909 µs | 32% |
| Postgres.js | 15,000 | 43 µs | 2,065 µs | 3,015 µs | 41% |
| Postgres.js | 20,000 | 43 µs | 1,244 µs | 1,552 µs | 48% |
| Postgres.js | 30,000 | 41 µs | 1,287 µs | 1,462 µs | 64% |
| Postgres.js | 40,000 | 50 µs | 1,339 µs | 1,484 µs | 77% |
| Postgres.js | 50,000 | 45 µs | 1,377 µs | 1,580 µs | 89% |
| node-postgres | 2,000 | 50 µs | 1,313 µs | 3,843 µs | 12% |
| node-postgres | 5,000 | 48 µs | 57 µs | 490 µs | 19% |
| node-postgres | 10,000 | 49 µs | 63 µs | 415 µs | 33% |
| node-postgres | 15,000 | 48 µs | 73 µs | 572 µs | 43% |
| node-postgres | 20,000 | 48 µs | 1,490 µs | 6,515 µs | 55% |
| node-postgres | 30,000 | 52 µs | 498 µs | 1,368 µs | 71% |
| node-postgres | 40,000 | 52 µs | 3,775 µs | 8,014 µs | 91% |
| node-postgres | 50,000 | 49 µs | 1,294 µs | 3,998 µs | 101% |
| asyncpg | 2,000 | 71 µs | 78 µs | 224 µs | 10% |
| asyncpg | 5,000 | 71 µs | 75 µs | 125 µs | 22% |
| asyncpg | 10,000 | 71 µs | 78 µs | 88 µs | 42% |
| asyncpg | 15,000 | 69 µs | 76 µs | 142 µs | 61% |
| asyncpg | 20,000 | 93 µs | 97 µs | 103 µs | 75% |
| asyncpg | 30,000 | 106 µs | 133 µs | 147 µs | 101% |
| asyncpg | 40,000 | 150 µs | 172 µs | 190 µs | 101% |
| asyncpg | 50,000 | 180 µs | 206 µs | 547 µs | 101% |

## A statement with 100 rows: latency

| Library | Rate | p50 | p99 | p99.9 | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 2,000 | 69 µs | 80 µs | 472 µs | 4% |
| trompa | 5,000 | 69 µs | 76 µs | 192 µs | 11% |
| trompa | 10,000 | 68 µs | 75 µs | 172 µs | 21% |
| libpq | 2,000 | 69 µs | 78 µs | 199 µs | 5% |
| libpq | 5,000 | 68 µs | 75 µs | 612 µs | 10% |
| libpq | 10,000 | 68 µs | 74 µs | 451 µs | 19% |
| tokio-postgres | 2,000 | 94 µs | 104 µs | 268 µs | 6% |
| tokio-postgres | 5,000 | 93 µs | 102 µs | 266 µs | 14% |
| tokio-postgres | 10,000 | 93 µs | 100 µs | 148 µs | 28% |
| pg.zig | 2,000 | 89 µs | 101 µs | 138 µs | 8% |
| pg.zig | 5,000 | 88 µs | 101 µs | 128 µs | 20% |
| pg.zig | 10,000 | 87 µs | 104 µs | 152 µs | 42% |
| pgx | 2,000 | 95 µs | 111 µs | 194 µs | 8% |
| pgx | 5,000 | 94 µs | 159 µs | 194 µs | 19% |
| pgx | 10,000 | 93 µs | 201 µs | 451 µs | 36% |
| Postgres.js | 2,000 | 105 µs | 2,915 µs | 5,454 µs | 19% |
| Postgres.js | 5,000 | 99 µs | 1,761 µs | 5,316 µs | 35% |
| Postgres.js | 10,000 | 98 µs | 1,579 µs | 2,124 µs | 61% |
| node-postgres | 2,000 | 163 µs | 4,600 µs | 7,863 µs | 36% |
| node-postgres | 5,000 | 162 µs | 8,006 µs | 9,446 µs | 77% |
| node-postgres | 10,000 | 1,054,762 µs | 1,553,855 µs | 1,564,628 µs | 101% |
| asyncpg | 2,000 | 190 µs | 202 µs | 475 µs | 29% |
| asyncpg | 5,000 | 189 µs | 199 µs | 252 µs | 71% |
| asyncpg | 10,000 | 363,131 µs | 575,819 µs | 579,526 µs | 101% |

## A statement with one row, over TLS: latency

| Library | Rate | p50 | p99 | p99.9 | Core |
| --- | --- | --- | --- | --- | --- |
| trompa | 2,000 | 44 µs | 57 µs | 214 µs | 4% |
| trompa | 5,000 | 42 µs | 49 µs | 1,375 µs | 8% |
| trompa | 10,000 | 42 µs | 47 µs | 219 µs | 16% |
| trompa | 15,000 | 43 µs | 49 µs | 98 µs | 24% |
| trompa | 20,000 | 43 µs | 49 µs | 137 µs | 32% |
| trompa | 30,000 | 40 µs | 54 µs | 344 µs | 44% |
| trompa | 40,000 | 47 µs | 50 µs | 196 µs | 57% |
| libpq | 2,000 | 44 µs | 53 µs | 422 µs | 4% |
| libpq | 5,000 | 42 µs | 47 µs | 175 µs | 8% |
| libpq | 10,000 | 42 µs | 48 µs | 147 µs | 15% |
| libpq | 15,000 | 43 µs | 49 µs | 158 µs | 22% |
| libpq | 20,000 | 42 µs | 49 µs | 84 µs | 29% |
| libpq | 30,000 | 41 µs | 54 µs | 693 µs | 40% |
| libpq | 40,000 | 47 µs | 50 µs | 245 µs | 51% |
| tokio-postgres | 2,000 | 65 µs | 77 µs | 97 µs | 10% |
| tokio-postgres | 5,000 | 63 µs | 68 µs | 121 µs | 14% |
| tokio-postgres | 10,000 | 62 µs | 68 µs | 92 µs | 22% |
| tokio-postgres | 15,000 | 62 µs | 70 µs | 186 µs | 31% |
| tokio-postgres | 20,000 | 60 µs | 68 µs | 273 µs | 35% |
| tokio-postgres | 30,000 | 57 µs | 68 µs | 333 µs | 51% |
| tokio-postgres | 40,000 | 58 µs | 100 µs | 841 µs | 63% |
| pg.zig | 2,000 | 69 µs | 82 µs | 117 µs | 9% |
| pg.zig | 5,000 | 68 µs | 79 µs | 309 µs | 20% |
| pg.zig | 10,000 | 68 µs | 80 µs | 106 µs | 39% |
| pg.zig | 15,000 | 64 µs | 111 µs | 122 µs | 52% |
| pg.zig | 20,000 | 91 µs | 108 µs | 193 µs | 84% |
| pg.zig | 30,000 | 78 µs | 201 µs | 279 µs | 98% |
| pg.zig | 40,000 | 110 µs | 233 µs | 396 µs | 100% |
| pgx | 2,000 | 65 µs | 78 µs | 372 µs | 5% |
| pgx | 5,000 | 64 µs | 71 µs | 147 µs | 12% |
| pgx | 10,000 | 63 µs | 73 µs | 169 µs | 23% |
| pgx | 15,000 | 61 µs | 72 µs | 362 µs | 32% |
| pgx | 20,000 | 58 µs | 78 µs | 231 µs | 36% |
| pgx | 30,000 | 58 µs | 229 µs | 559 µs | 53% |
| pgx | 40,000 | 58 µs | 423 µs | 821 µs | 66% |
| Postgres.js | 2,000 | 53 µs | 2,133 µs | 7,208 µs | 13% |
| Postgres.js | 5,000 | 48 µs | 2,069 µs | 3,682 µs | 22% |
| Postgres.js | 10,000 | 49 µs | 1,941 µs | 3,046 µs | 36% |
| Postgres.js | 15,000 | 48 µs | 1,145 µs | 1,505 µs | 45% |
| Postgres.js | 20,000 | 48 µs | 1,318 µs | 5,466 µs | 57% |
| Postgres.js | 30,000 | 61 µs | 1,699 µs | 1,994 µs | 75% |
| Postgres.js | 40,000 | 53 µs | 1,845 µs | 2,953 µs | 92% |
| node-postgres | 2,000 | 56 µs | 1,233 µs | 3,300 µs | 13% |
| node-postgres | 5,000 | 53 µs | 67 µs | 594 µs | 22% |
| node-postgres | 10,000 | 52 µs | 80 µs | 666 µs | 36% |
| node-postgres | 15,000 | 52 µs | 118 µs | 533 µs | 49% |
| node-postgres | 20,000 | 51 µs | 251 µs | 637 µs | 61% |
| node-postgres | 30,000 | 65 µs | 955 µs | 1,133 µs | 82% |
| node-postgres | 40,000 | 57 µs | 2,361 µs | 5,257 µs | 99% |
| asyncpg | 2,000 | 91 µs | 103 µs | 298 µs | 13% |
| asyncpg | 5,000 | 89 µs | 99 µs | 130 µs | 29% |
| asyncpg | 10,000 | 89 µs | 98 µs | 117 µs | 57% |
| asyncpg | 15,000 | 120 µs | 132 µs | 139 µs | 79% |
| asyncpg | 20,000 | 106 µs | 121 µs | 172 µs | 100% |
| asyncpg | 30,000 | 284 µs | 388 µs | 738 µs | 102% |
| asyncpg | 40,000 | 134,682 µs | 210,814 µs | 211,705 µs | 102% |
