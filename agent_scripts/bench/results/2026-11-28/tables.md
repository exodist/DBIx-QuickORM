# DBIx::QuickORM benchmarks

```
started: 2026-11-28T00:58:37-08:00
host: abydos, 32 cpus, AMD RYZEN AI MAX+ PRO 395 w/ Radeon 8060S
perl: v5.44.0
DBI 1.654
DBD::SQLite 1.78
DBD::Pg 3.21.2
DBD::MariaDB 1.24
DBIx::Class 0.082844
SQL::Abstract 2.000001
git: b9ea1b0f
finished: 2026-11-28T01:04:33-08:00
```

Time per operation, the mean of each pass's median. `spread` is how far the passes' medians differ.
Ratios compare against the QuickORM implementation named `qorm` in the same scenario.

## SQLite (SQLite 3.51.1)

### find_pk

find 500 users by primary key, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 21.9 µs | 1% | 1.00x |
| qorm_hit | 11.0 µs | 1% | 0.50x |
| dbic | 151.6 µs | 4% | 6.91x |
| dbi | 3.6 µs | 2% | 0.16x |

### fetch_all

fetch 1000 posts as objects, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.8 µs | 4% | 1.00x |
| qorm_data_only | 2.6 µs | 2% | 0.69x |
| qorm_no_cache | 2.5 µs | 4% | 0.65x |
| dbic | 1.7 µs | 4% | 0.46x |
| dbic_hri | 1.0 µs | 14% | 0.26x |
| dbi | 0.7 µs | 8% | 0.17x |

### iterate

walk 1000 posts one at a time, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.8 µs | 3% | 1.00x |
| dbic | 4.3 µs | 3% | 0.90x |
| dbi | 1.1 µs | 3% | 0.22x |

### fk_forward

from 500 posts, follow the key to each author, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 57.5 µs | 5% | 1.00x |
| dbic | 190.6 µs | 3% | 3.31x |
| dbi | 3.6 µs | 3% | 0.06x |

### fk_reverse

from 100 users, follow the key back to their posts (1000 rows), read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 98.4 µs | 4% | 1.00x |
| dbic | 201.9 µs | 2% | 2.05x |
| dbi | 11.7 µs | 4% | 0.12x |

### update_rows

update 500 fetched posts one at a time (views)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 44.7 µs | 6% | 1.00x |
| dbic | 75.4 µs | 6% | 1.69x |
| dbi | 10.4 µs | 6% | 0.23x |

### bulk_update

one UPDATE of 1000 posts (user_id <= 100)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 176.1 µs | 8% | 1.00x |
| dbic | 213.4 µs | 4% | 1.21x |
| dbi | 105.0 µs | 7% | 0.60x |

### insert_rows

insert 500 posts one at a time, getting each row back

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 34.3 µs | 4% | 1.00x |
| dbic | 109.3 µs | 2% | 3.19x |
| dbi | 12.1 µs | 5% | 0.35x |

### bulk_insert

insert 1000 posts in one call

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm_void | 6.7 µs | 3% |  |
| qorm_rows | 9.6 µs | 3% |  |
| dbic_void | 4.0 µs | 4% |  |
| dbic_rows | 68.7 µs | 3% |  |
| dbi | 1.1 µs | 3% |  |

### transactions

200 transactions, each inserting one post and committing

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 59.7 µs | 2% | 1.00x |
| dbic | 121.9 µs | 2% | 2.04x |
| dbi | 12.9 µs | 4% | 0.22x |

### savepoints

one transaction holding 200 nested savepoints, each inserting one post

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 42.8 µs | 10% | 1.00x |
| dbic | 129.1 µs | 2% | 3.02x |
| dbi | 13.4 µs | 3% | 0.31x |

### aggregate

GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 2.85 ms | 5% | 1.00x |
| dbic | 2.07 ms | 6% | 0.73x |
| dbi | 1.03 ms | 5% | 0.36x |

### join

join 1000 posts to their authors, read a field from each side

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 16.0 µs | 5% | 1.00x |
| dbic | 44.5 µs | 3% | 2.78x |
| dbi | 1.0 µs | 7% | 0.06x |

### inflate_datetime

fetch 1000 users and read created as a DateTime (year); _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 24.9 µs | 4% | 1.00x |
| qorm_raw | 4.4 µs | 2% | 0.18x |
| dbic | 24.7 µs | 2% | 0.99x |
| dbic_raw | 2.1 µs | 3% | 0.08x |
| dbi | 17.4 µs | 4% | 0.70x |

### inflate_json

fetch 1000 users and read a key from the JSON prefs; _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 7.6 µs | 4% | 1.00x |
| qorm_fields | 7.6 µs | 4% | 1.01x |
| qorm_raw | 4.6 µs | 3% | 0.61x |
| dbic | 3.7 µs | 4% | 0.49x |
| dbic_raw | 2.2 µs | 4% | 0.29x |
| dbi | 1.0 µs | 5% | 0.13x |

### users_skip_json

fetch 1000 users and read name only; the JSON prefs is never read

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.1 µs | 4% | 1.00x |
| dbic | 2.1 µs | 5% | 0.50x |
| dbic_columns | 1.9 µs | 7% | 0.46x |
| dbi | 0.8 µs | 5% | 0.19x |

### docs_skip_json

fetch 1000 documents (about 8 KB of JSON each) and read the title only

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 5.0 µs | 5% | 1.00x |
| dbic | 2.9 µs | 23% | 0.59x |
| dbic_columns | 1.9 µs | 4% | 0.37x |
| dbi | 1.8 µs | 16% | 0.36x |

### docs_read_json

fetch 1000 documents and read a value from each JSON body; _fields asks for the body up front

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 142.0 µs | 29% | 1.00x |
| qorm_fields | 150.2 µs | 22% | 1.06x |
| dbic | 89.9 µs | 65% | 0.63x |
| dbi | 32.2 µs | 6% | 0.23x |

### count

200 COUNT(*) queries over posts

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 14.9 µs | 4% | 1.00x |
| dbic | 137.9 µs | 5% | 9.25x |
| dbi | 5.8 µs | 6% | 0.39x |

### startup

construct a fresh ORM or schema and run one find; QuickORM scans the live schema, DBIx::Class clones already-compiled Result classes (not like for like)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 448.2 µs | 7% | 1.00x |
| dbic | 429.3 µs | 13% | 0.96x |

## PostgreSQL (PostgreSQL 18.7)

### find_pk

find 500 users by primary key, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 27.6 µs | 10% | 1.00x |
| qorm_hit | 10.9 µs | 8% | 0.40x |
| dbic | 156.5 µs | 10% | 5.67x |
| dbi | 8.0 µs | 4% | 0.29x |

### fetch_all

fetch 1000 posts as objects, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.9 µs | 8% | 1.00x |
| qorm_data_only | 2.7 µs | 8% | 0.69x |
| qorm_no_cache | 2.5 µs | 6% | 0.65x |
| dbic | 1.9 µs | 14% | 0.49x |
| dbic_hri | 1.1 µs | 19% | 0.28x |
| dbi | 0.8 µs | 14% | 0.22x |

### iterate

walk 1000 posts one at a time, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.8 µs | 3% | 1.00x |
| dbic | 4.5 µs | 5% | 0.92x |
| dbi | 1.1 µs | 10% | 0.22x |

### fk_forward

from 500 posts, follow the key to each author, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 73.4 µs | 19% | 1.00x |
| dbic | 197.5 µs | 7% | 2.69x |
| dbi | 8.5 µs | 17% | 0.12x |

### fk_reverse

from 100 users, follow the key back to their posts (1000 rows), read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 115.9 µs | 32% | 1.00x |
| dbic | 208.7 µs | 8% | 1.80x |
| dbi | 17.1 µs | 11% | 0.15x |

### update_rows

update 500 fetched posts one at a time (views)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 42.6 µs | 9% | 1.00x |
| dbic | 71.1 µs | 22% | 1.67x |
| dbi | 10.2 µs | 13% | 0.24x |

### bulk_update

one UPDATE of 1000 posts (user_id <= 100)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 2.48 ms | 154% | 1.00x |
| dbic | 2.84 ms | 169% | 1.14x |
| dbi | 2.14 ms | 176% | 0.86x |

### insert_rows

insert 500 posts one at a time, getting each row back

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 34.5 µs | 25% | 1.00x |
| dbic | 110.5 µs | 8% | 3.20x |
| dbi | 19.4 µs | 14% | 0.56x |

### bulk_insert

insert 1000 posts in one call

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm_void | 11.4 µs | 3% |  |
| qorm_rows | 14.2 µs | 5% |  |
| dbic_void | 12.9 µs | 8% |  |
| dbic_rows | 93.9 µs | 14% |  |
| dbi | 9.9 µs | 13% |  |

### transactions

200 transactions, each inserting one post and committing

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 66.4 µs | 41% | 1.00x |
| dbic | 136.4 µs | 18% | 2.05x |
| dbi | 19.5 µs | 19% | 0.29x |

### savepoints

one transaction holding 200 nested savepoints, each inserting one post

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 66.0 µs | 31% | 1.00x |
| dbic | 142.2 µs | 19% | 2.16x |
| dbi | 18.7 µs | 19% | 0.28x |

### aggregate

GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.42 ms | 13% | 1.00x |
| dbic | 2.93 ms | 9% | 0.86x |
| dbi | 1.49 ms | 30% | 0.43x |

### join

join 1000 posts to their authors, read a field from each side

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 16.1 µs | 2% | 1.00x |
| dbic | 45.0 µs | 4% | 2.79x |
| dbi | 1.2 µs | 31% | 0.08x |

### inflate_datetime

fetch 1000 users and read created as a DateTime (year); _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 25.2 µs | 2% | 1.00x |
| qorm_raw | 4.5 µs | 5% | 0.18x |
| dbic | 23.3 µs | 5% | 0.93x |
| dbic_raw | 2.3 µs | 8% | 0.09x |
| dbi | 16.0 µs | 3% | 0.64x |

### inflate_json

fetch 1000 users and read a key from the JSON prefs; _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 7.7 µs | 2% | 1.00x |
| qorm_fields | 7.7 µs | 2% | 1.00x |
| qorm_raw | 4.7 µs | 6% | 0.61x |
| dbic | 3.8 µs | 2% | 0.50x |
| dbic_raw | 2.4 µs | 6% | 0.31x |
| dbi | 1.1 µs | 10% | 0.15x |

### users_skip_json

fetch 1000 users and read name only; the JSON prefs is never read

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.2 µs | 4% | 1.00x |
| dbic | 2.2 µs | 7% | 0.52x |
| dbic_columns | 2.1 µs | 3% | 0.50x |
| dbi | 0.9 µs | 15% | 0.23x |

### docs_skip_json

fetch 1000 documents (about 8 KB of JSON each) and read the title only

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 6.0 µs | 3% | 1.00x |
| dbic | 4.0 µs | 1% | 0.67x |
| dbic_columns | 1.7 µs | 10% | 0.29x |
| dbi | 3.8 µs | 32% | 0.64x |

### docs_read_json

fetch 1000 documents and read a value from each JSON body; _fields asks for the body up front

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 148.6 µs | 29% | 1.00x |
| qorm_fields | 158.8 µs | 26% | 1.07x |
| dbic | 94.8 µs | 60% | 0.64x |
| dbi | 32.4 µs | 13% | 0.22x |

### count

200 COUNT(*) queries over posts

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 437.1 µs | 4% | 1.00x |
| dbic | 580.7 µs | 3% | 1.33x |
| dbi | 418.9 µs | 4% | 0.96x |

### startup

construct a fresh ORM or schema and run one find; QuickORM scans the live schema, DBIx::Class clones already-compiled Result classes (not like for like)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 5.86 ms | 9% | 1.00x |
| dbic | 2.21 ms | 32% | 0.38x |

## MariaDB (MariaDB 12.3.4-MariaDB)

### find_pk

find 500 users by primary key, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 25.2 µs | 6% | 1.00x |
| qorm_hit | 10.7 µs | 3% | 0.42x |
| dbic | 156.8 µs | 4% | 6.23x |
| dbi | 6.6 µs | 18% | 0.26x |

### fetch_all

fetch 1000 posts as objects, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.8 µs | 4% | 1.00x |
| qorm_data_only | 2.6 µs | 9% | 0.68x |
| qorm_no_cache | 2.4 µs | 7% | 0.63x |
| dbic | 1.7 µs | 6% | 0.46x |
| dbic_hri | 1.0 µs | 12% | 0.26x |
| dbi | 0.5 µs | 7% | 0.15x |

### iterate

walk 1000 posts one at a time, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.7 µs | 6% | 1.00x |
| dbic | 4.3 µs | 3% | 0.92x |
| dbi | 1.1 µs | 3% | 0.22x |

### fk_forward

from 500 posts, follow the key to each author, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 57.7 µs | 6% | 1.00x |
| dbic | 197.9 µs | 3% | 3.43x |
| dbi | 6.1 µs | 4% | 0.11x |

### fk_reverse

from 100 users, follow the key back to their posts (1000 rows), read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 93.8 µs | 3% | 1.00x |
| dbic | 206.0 µs | 3% | 2.20x |
| dbi | 14.5 µs | 8% | 0.15x |

### update_rows

update 500 fetched posts one at a time (views)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 40.6 µs | 5% | 1.00x |
| dbic | 78.9 µs | 15% | 1.94x |
| dbi | 12.3 µs | 15% | 0.30x |

### bulk_update

one UPDATE of 1000 posts (user_id <= 100)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 1.58 ms | 9% | 1.00x |
| dbic | 1.65 ms | 9% | 1.04x |
| dbi | 1.46 ms | 3% | 0.92x |

### insert_rows

insert 500 posts one at a time, getting each row back

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 36.4 µs | 15% | 1.00x |
| dbic | 103.1 µs | 11% | 2.83x |
| dbi | 12.0 µs | 12% | 0.33x |

### bulk_insert

insert 1000 posts in one call

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm_void | 8.9 µs | 6% |  |
| qorm_rows | 11.8 µs | 3% |  |
| dbic_void | 13.7 µs | 6% |  |
| dbic_rows | 79.1 µs | 5% |  |
| dbi | 9.7 µs | 4% |  |

### transactions

200 transactions, each inserting one post and committing

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 79.6 µs | 23% | 1.00x |
| dbic | 126.7 µs | 8% | 1.59x |
| dbi | 25.7 µs | 18% | 0.32x |

### savepoints

one transaction holding 200 nested savepoints, each inserting one post

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 62.6 µs | 3% | 1.00x |
| dbic | 125.8 µs | 18% | 2.01x |
| dbi | 18.2 µs | 16% | 0.29x |

### aggregate

GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 2.25 ms | 7% | 1.00x |
| dbic | 1.61 ms | 2% | 0.72x |
| dbi | 457.6 µs | 2% | 0.20x |

### join

join 1000 posts to their authors, read a field from each side

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 15.2 µs | 4% | 1.00x |
| dbic | 44.7 µs | 4% | 2.93x |
| dbi | 0.8 µs | 8% | 0.05x |

### inflate_datetime

fetch 1000 users and read created as a DateTime (year); _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 24.7 µs | 4% | 1.00x |
| qorm_raw | 4.3 µs | 3% | 0.17x |
| dbic | 23.1 µs | 2% | 0.93x |
| dbic_raw | 2.1 µs | 3% | 0.08x |
| dbi | 14.0 µs | 5% | 0.57x |

### inflate_json

fetch 1000 users and read a key from the JSON prefs; _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 7.6 µs | 8% | 1.00x |
| qorm_fields | 7.5 µs | 4% | 0.99x |
| qorm_raw | 4.5 µs | 4% | 0.59x |
| dbic | 3.7 µs | 8% | 0.49x |
| dbic_raw | 2.3 µs | 5% | 0.30x |
| dbi | 0.9 µs | 9% | 0.12x |

### users_skip_json

fetch 1000 users and read name only; the JSON prefs is never read

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.1 µs | 9% | 1.00x |
| dbic | 2.0 µs | 6% | 0.49x |
| dbic_columns | 1.9 µs | 6% | 0.46x |
| dbi | 0.7 µs | 7% | 0.18x |

### docs_skip_json

fetch 1000 documents (about 8 KB of JSON each) and read the title only

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 7.7 µs | 9% | 1.00x |
| dbic | 5.9 µs | 17% | 0.77x |
| dbic_columns | 1.7 µs | 8% | 0.22x |
| dbi | 5.1 µs | 11% | 0.66x |

### docs_read_json

fetch 1000 documents and read a value from each JSON body; _fields asks for the body up front

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 149.2 µs | 26% | 1.00x |
| qorm_fields | 159.6 µs | 26% | 1.07x |
| dbic | 101.3 µs | 51% | 0.68x |
| dbi | 34.2 µs | 7% | 0.23x |

### count

200 COUNT(*) queries over posts

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 15.8 µs | 2% | 1.00x |
| dbic | 144.1 µs | 6% | 9.14x |
| dbi | 6.8 µs | 20% | 0.43x |

### startup

construct a fresh ORM or schema and run one find; QuickORM scans the live schema, DBIx::Class clones already-compiled Result classes (not like for like)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 757.8 µs | 51% | 1.00x |
| dbic | 539.2 µs | 26% | 0.71x |

## Summary: DBIx::Class time divided by QuickORM time

Above 1.00 means QuickORM is faster.

| scenario | SQLite | PostgreSQL | MariaDB |
|---|---:|---:|---:|
| find_pk | 6.91 | 5.67 | 6.23 |
| fetch_all | 0.46 | 0.49 | 0.46 |
| iterate | 0.90 | 0.92 | 0.92 |
| fk_forward | 3.31 | 2.69 | 3.43 |
| fk_reverse | 2.05 | 1.80 | 2.20 |
| update_rows | 1.69 | 1.67 | 1.94 |
| bulk_update | 1.21 | 1.14 | 1.04 |
| insert_rows | 3.19 | 3.20 | 2.83 |
| bulk_insert | 0.59 | 1.13 | 1.54 |
| transactions | 2.04 | 2.05 | 1.59 |
| savepoints | 3.02 | 2.16 | 2.01 |
| aggregate | 0.73 | 0.86 | 0.72 |
| join | 2.78 | 2.79 | 2.93 |
| inflate_datetime | 0.99 | 0.93 | 0.93 |
| inflate_json | 0.49 | 0.50 | 0.49 |
| users_skip_json | 0.50 | 0.52 | 0.49 |
| docs_skip_json | 0.59 | 0.67 | 0.77 |
| docs_read_json | 0.63 | 0.64 | 0.68 |
| count | 9.25 | 1.33 | 9.14 |
| startup | 0.96 | 0.38 | 0.71 |
