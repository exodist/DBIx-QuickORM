# DBIx::QuickORM benchmarks

```
started: 2026-11-28T01:21:37-08:00
host: abydos, 32 cpus, AMD RYZEN AI MAX+ PRO 395 w/ Radeon 8060S
perl: v5.44.0
DBI 1.654
DBD::SQLite 1.78
DBD::Pg 3.21.2
DBD::MariaDB 1.24
DBIx::Class 0.082844
SQL::Abstract 2.000001
git: 8710c41b
finished: 2026-11-28T01:27:59-08:00
```

Time per operation, the mean of each pass's median. `spread` is how far the passes' medians differ.
Ratios compare against the QuickORM implementation named `qorm` in the same scenario.

## SQLite (SQLite 3.51.1)

### find_pk

find 500 users by primary key, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 21.4 µs | 7% | 1.00x |
| qorm_hit | 10.6 µs | 6% | 0.50x |
| dbic | 150.3 µs | 4% | 7.01x |
| dbi | 3.6 µs | 2% | 0.17x |

### fetch_all

fetch 1000 posts as objects, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.9 µs | 3% | 1.00x |
| qorm_data_only | 2.7 µs | 2% | 0.69x |
| qorm_no_cache | 2.5 µs | 5% | 0.64x |
| dbic | 1.8 µs | 9% | 0.45x |
| dbic_hri | 1.0 µs | 7% | 0.26x |
| dbi | 0.7 µs | 8% | 0.17x |

### iterate

walk 1000 posts one at a time, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.8 µs | 5% | 1.00x |
| dbic | 4.4 µs | 4% | 0.92x |
| dbi | 1.1 µs | 8% | 0.22x |

### fk_forward

from 500 posts, follow the key to each author, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 56.1 µs | 6% | 1.00x |
| dbic | 189.4 µs | 4% | 3.37x |
| dbi | 3.6 µs | 1% | 0.06x |

### fk_reverse

from 100 users, follow the key back to their posts (1000 rows), read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 98.3 µs | 4% | 1.00x |
| dbic | 199.8 µs | 4% | 2.03x |
| dbi | 11.9 µs | 6% | 0.12x |

### update_rows

update 500 fetched posts one at a time (views)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 44.2 µs | 6% | 1.00x |
| dbic | 75.2 µs | 7% | 1.70x |
| dbi | 10.3 µs | 4% | 0.23x |

### bulk_update

one UPDATE of 1000 posts (user_id <= 100)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 176.8 µs | 3% | 1.00x |
| dbic | 211.2 µs | 4% | 1.19x |
| dbi | 105.4 µs | 3% | 0.60x |

### insert_rows

insert 500 posts one at a time, getting each row back

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 34.4 µs | 6% | 1.00x |
| dbic | 108.4 µs | 4% | 3.16x |
| dbi | 11.9 µs | 7% | 0.35x |

### bulk_insert

insert 1000 posts in one call

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm_void | 6.8 µs | 6% |  |
| qorm_rows | 9.6 µs | 4% |  |
| dbic_void | 4.0 µs | 4% |  |
| dbic_rows | 68.5 µs | 3% |  |
| dbi | 1.1 µs | 5% |  |

### transactions

200 transactions, each inserting one post and committing

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 59.3 µs | 6% | 1.00x |
| dbic | 120.8 µs | 5% | 2.04x |
| dbi | 13.0 µs | 3% | 0.22x |

### savepoints

one transaction holding 200 nested savepoints, each inserting one post

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 42.7 µs | 6% | 1.00x |
| dbic | 125.2 µs | 6% | 2.93x |
| dbi | 13.3 µs | 2% | 0.31x |

### aggregate

GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 2.88 ms | 2% | 1.00x |
| dbic | 2.13 ms | 4% | 0.74x |
| dbi | 1.05 ms | 4% | 0.36x |

### join

join 1000 posts to their authors, read a field from each side

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 15.3 µs | 5% | 1.00x |
| dbic | 44.6 µs | 4% | 2.91x |
| dbi | 1.0 µs | 5% | 0.07x |

### inflate_datetime

fetch 1000 users and read created as a DateTime (year); _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 24.9 µs | 3% | 1.00x |
| qorm_raw | 4.3 µs | 3% | 0.17x |
| dbic | 25.2 µs | 7% | 1.01x |
| dbic_raw | 2.1 µs | 6% | 0.08x |
| dbi | 17.6 µs | 4% | 0.71x |

### inflate_json

fetch 1000 users and read a key from the JSON prefs; _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 37.3 µs | 5% | 1.00x |
| qorm_fields | 7.7 µs | 3% | 0.21x |
| qorm_raw | 32.4 µs | 6% | 0.87x |
| dbic | 3.7 µs | 6% | 0.10x |
| dbic_raw | 2.2 µs | 4% | 0.06x |
| dbi | 1.0 µs | 5% | 0.03x |

### users_skip_json

fetch 1000 users and read name only; the JSON prefs is never read

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.0 µs | 4% | 1.00x |
| dbic | 2.1 µs | 5% | 0.52x |
| dbic_columns | 1.9 µs | 4% | 0.48x |
| dbi | 0.8 µs | 1% | 0.20x |

### docs_skip_json

fetch 1000 documents (about 8 KB of JSON each) and read the title only

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.9 µs | 3% | 1.00x |
| dbic | 2.8 µs | 6% | 0.72x |
| dbic_columns | 1.8 µs | 6% | 0.47x |
| dbi | 1.8 µs | 22% | 0.46x |

### docs_read_json

fetch 1000 documents and read a value from each JSON body; _fields asks for the body up front

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 186.9 µs | 21% | 1.00x |
| qorm_fields | 158.3 µs | 31% | 0.85x |
| dbic | 93.2 µs | 78% | 0.50x |
| dbi | 31.8 µs | 7% | 0.17x |

### count

200 COUNT(*) queries over posts

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 15.0 µs | 4% | 1.00x |
| dbic | 137.5 µs | 6% | 9.14x |
| dbi | 5.8 µs | 3% | 0.39x |

### startup

construct a fresh ORM or schema and run one find; QuickORM scans the live schema, DBIx::Class clones already-compiled Result classes (not like for like)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 472.5 µs | 8% | 1.00x |
| dbic | 438.2 µs | 7% | 0.93x |

## PostgreSQL (PostgreSQL 18.7)

### find_pk

find 500 users by primary key, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 26.5 µs | 8% | 1.00x |
| qorm_hit | 10.4 µs | 3% | 0.39x |
| dbic | 154.3 µs | 4% | 5.83x |
| dbi | 8.1 µs | 9% | 0.30x |

### fetch_all

fetch 1000 posts as objects, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.9 µs | 4% | 1.00x |
| qorm_data_only | 2.7 µs | 5% | 0.71x |
| qorm_no_cache | 2.5 µs | 8% | 0.65x |
| dbic | 1.9 µs | 6% | 0.48x |
| dbic_hri | 1.1 µs | 23% | 0.27x |
| dbi | 0.8 µs | 27% | 0.20x |

### iterate

walk 1000 posts one at a time, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.9 µs | 3% | 1.00x |
| dbic | 4.5 µs | 6% | 0.92x |
| dbi | 1.0 µs | 9% | 0.21x |

### fk_forward

from 500 posts, follow the key to each author, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 65.2 µs | 4% | 1.00x |
| dbic | 195.9 µs | 2% | 3.00x |
| dbi | 8.3 µs | 11% | 0.13x |

### fk_reverse

from 100 users, follow the key back to their posts (1000 rows), read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 119.2 µs | 33% | 1.00x |
| dbic | 202.7 µs | 3% | 1.70x |
| dbi | 16.9 µs | 7% | 0.14x |

### update_rows

update 500 fetched posts one at a time (views)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 45.4 µs | 20% | 1.00x |
| dbic | 67.4 µs | 19% | 1.49x |
| dbi | 9.9 µs | 14% | 0.22x |

### bulk_update

one UPDATE of 1000 posts (user_id <= 100)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 2.58 ms | 169% | 1.00x |
| dbic | 2.83 ms | 158% | 1.10x |
| dbi | 2.12 ms | 178% | 0.82x |

### insert_rows

insert 500 posts one at a time, getting each row back

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 35.8 µs | 19% | 1.00x |
| dbic | 110.9 µs | 25% | 3.10x |
| dbi | 19.1 µs | 6% | 0.53x |

### bulk_insert

insert 1000 posts in one call

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm_void | 11.5 µs | 6% |  |
| qorm_rows | 14.1 µs | 3% |  |
| dbic_void | 13.3 µs | 7% |  |
| dbic_rows | 93.5 µs | 13% |  |
| dbi | 9.8 µs | 12% |  |

### transactions

200 transactions, each inserting one post and committing

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 74.5 µs | 40% | 1.00x |
| dbic | 136.0 µs | 20% | 1.83x |
| dbi | 19.9 µs | 19% | 0.27x |

### savepoints

one transaction holding 200 nested savepoints, each inserting one post

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 69.3 µs | 36% | 1.00x |
| dbic | 134.8 µs | 23% | 1.95x |
| dbi | 19.6 µs | 16% | 0.28x |

### aggregate

GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.42 ms | 16% | 1.00x |
| dbic | 2.87 ms | 20% | 0.84x |
| dbi | 1.55 ms | 28% | 0.45x |

### join

join 1000 posts to their authors, read a field from each side

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 15.4 µs | 3% | 1.00x |
| dbic | 45.3 µs | 3% | 2.94x |
| dbi | 1.3 µs | 21% | 0.08x |

### inflate_datetime

fetch 1000 users and read created as a DateTime (year); _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 24.7 µs | 2% | 1.00x |
| qorm_raw | 4.3 µs | 6% | 0.17x |
| dbic | 23.3 µs | 4% | 0.94x |
| dbic_raw | 2.2 µs | 4% | 0.09x |
| dbi | 16.1 µs | 5% | 0.65x |

### inflate_json

fetch 1000 users and read a key from the JSON prefs; _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 43.4 µs | 12% | 1.00x |
| qorm_fields | 7.8 µs | 4% | 0.18x |
| qorm_raw | 38.1 µs | 8% | 0.88x |
| dbic | 3.9 µs | 5% | 0.09x |
| dbic_raw | 2.4 µs | 5% | 0.06x |
| dbi | 1.1 µs | 9% | 0.03x |

### users_skip_json

fetch 1000 users and read name only; the JSON prefs is never read

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.0 µs | 5% | 1.00x |
| dbic | 2.2 µs | 8% | 0.55x |
| dbic_columns | 2.1 µs | 4% | 0.53x |
| dbi | 1.0 µs | 19% | 0.24x |

### docs_skip_json

fetch 1000 documents (about 8 KB of JSON each) and read the title only

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.6 µs | 5% | 1.00x |
| dbic | 4.0 µs | 5% | 1.11x |
| dbic_columns | 1.7 µs | 5% | 0.48x |
| dbi | 4.1 µs | 35% | 1.14x |

### docs_read_json

fetch 1000 documents and read a value from each JSON body; _fields asks for the body up front

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 199.5 µs | 16% | 1.00x |
| qorm_fields | 163.9 µs | 34% | 0.82x |
| dbic | 99.2 µs | 74% | 0.50x |
| dbi | 32.7 µs | 13% | 0.16x |

### count

200 COUNT(*) queries over posts

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 438.7 µs | 8% | 1.00x |
| dbic | 577.1 µs | 7% | 1.32x |
| dbi | 419.1 µs | 4% | 0.96x |

### startup

construct a fresh ORM or schema and run one find; QuickORM scans the live schema, DBIx::Class clones already-compiled Result classes (not like for like)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 5.78 ms | 11% | 1.00x |
| dbic | 2.30 ms | 33% | 0.40x |

## MariaDB (MariaDB 12.3.4-MariaDB)

### find_pk

find 500 users by primary key, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 24.2 µs | 7% | 1.00x |
| qorm_hit | 10.3 µs | 4% | 0.43x |
| dbic | 155.9 µs | 3% | 6.45x |
| dbi | 6.3 µs | 24% | 0.26x |

### fetch_all

fetch 1000 posts as objects, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.8 µs | 5% | 1.00x |
| qorm_data_only | 2.5 µs | 9% | 0.67x |
| qorm_no_cache | 2.4 µs | 6% | 0.63x |
| dbic | 1.7 µs | 3% | 0.46x |
| dbic_hri | 1.0 µs | 11% | 0.26x |
| dbi | 0.6 µs | 6% | 0.15x |

### iterate

walk 1000 posts one at a time, read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 4.7 µs | 3% | 1.00x |
| dbic | 4.3 µs | 3% | 0.92x |
| dbi | 1.1 µs | 5% | 0.22x |

### fk_forward

from 500 posts, follow the key to each author, read name

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 55.7 µs | 8% | 1.00x |
| dbic | 195.8 µs | 2% | 3.52x |
| dbi | 6.4 µs | 18% | 0.12x |

### fk_reverse

from 100 users, follow the key back to their posts (1000 rows), read views

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 93.9 µs | 4% | 1.00x |
| dbic | 207.8 µs | 3% | 2.21x |
| dbi | 14.2 µs | 5% | 0.15x |

### update_rows

update 500 fetched posts one at a time (views)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 46.3 µs | 32% | 1.00x |
| dbic | 76.8 µs | 7% | 1.66x |
| dbi | 12.5 µs | 13% | 0.27x |

### bulk_update

one UPDATE of 1000 posts (user_id <= 100)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 1.56 ms | 4% | 1.00x |
| dbic | 1.66 ms | 11% | 1.06x |
| dbi | 1.46 ms | 7% | 0.94x |

### insert_rows

insert 500 posts one at a time, getting each row back

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 36.1 µs | 22% | 1.00x |
| dbic | 103.5 µs | 13% | 2.87x |
| dbi | 12.3 µs | 11% | 0.34x |

### bulk_insert

insert 1000 posts in one call

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm_void | 9.1 µs | 8% |  |
| qorm_rows | 11.7 µs | 5% |  |
| dbic_void | 13.8 µs | 2% |  |
| dbic_rows | 80.5 µs | 10% |  |
| dbi | 9.9 µs | 7% |  |

### transactions

200 transactions, each inserting one post and committing

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 76.4 µs | 28% | 1.00x |
| dbic | 127.2 µs | 11% | 1.67x |
| dbi | 25.6 µs | 8% | 0.34x |

### savepoints

one transaction holding 200 nested savepoints, each inserting one post

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 67.4 µs | 27% | 1.00x |
| dbic | 119.0 µs | 4% | 1.77x |
| dbi | 17.2 µs | 7% | 0.25x |

### aggregate

GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 2.27 ms | 6% | 1.00x |
| dbic | 1.63 ms | 7% | 0.72x |
| dbi | 462.2 µs | 5% | 0.20x |

### join

join 1000 posts to their authors, read a field from each side

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 14.6 µs | 4% | 1.00x |
| dbic | 44.6 µs | 4% | 3.06x |
| dbi | 0.8 µs | 10% | 0.05x |

### inflate_datetime

fetch 1000 users and read created as a DateTime (year); _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 24.6 µs | 3% | 1.00x |
| qorm_raw | 4.1 µs | 4% | 0.17x |
| dbic | 23.0 µs | 4% | 0.94x |
| dbic_raw | 2.1 µs | 3% | 0.08x |
| dbi | 14.1 µs | 3% | 0.57x |

### inflate_json

fetch 1000 users and read a key from the JSON prefs; _raw reads the stored text

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 40.6 µs | 7% | 1.00x |
| qorm_fields | 7.6 µs | 4% | 0.19x |
| qorm_raw | 35.0 µs | 8% | 0.86x |
| dbic | 3.7 µs | 4% | 0.09x |
| dbic_raw | 2.2 µs | 3% | 0.06x |
| dbi | 0.9 µs | 7% | 0.02x |

### users_skip_json

fetch 1000 users and read name only; the JSON prefs is never read

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.9 µs | 4% | 1.00x |
| dbic | 2.1 µs | 4% | 0.53x |
| dbic_columns | 1.9 µs | 2% | 0.49x |
| dbi | 0.7 µs | 5% | 0.19x |

### docs_skip_json

fetch 1000 documents (about 8 KB of JSON each) and read the title only

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 3.6 µs | 16% | 1.00x |
| dbic | 6.2 µs | 12% | 1.70x |
| dbic_columns | 1.6 µs | 3% | 0.45x |
| dbi | 5.3 µs | 14% | 1.48x |

### docs_read_json

fetch 1000 documents and read a value from each JSON body; _fields asks for the body up front

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 193.2 µs | 21% | 1.00x |
| qorm_fields | 165.7 µs | 32% | 0.86x |
| dbic | 103.6 µs | 74% | 0.54x |
| dbi | 34.7 µs | 5% | 0.18x |

### count

200 COUNT(*) queries over posts

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 16.8 µs | 9% | 1.00x |
| dbic | 143.6 µs | 4% | 8.56x |
| dbi | 6.7 µs | 17% | 0.40x |

### startup

construct a fresh ORM or schema and run one find; QuickORM scans the live schema, DBIx::Class clones already-compiled Result classes (not like for like)

| impl | per op | spread | vs qorm |
|---|---:|---:|---:|
| qorm | 694.4 µs | 11% | 1.00x |
| dbic | 514.7 µs | 10% | 0.74x |

## Summary: DBIx::Class time divided by QuickORM time

Above 1.00 means QuickORM is faster.

| scenario | SQLite | PostgreSQL | MariaDB |
|---|---:|---:|---:|
| find_pk | 7.01 | 5.83 | 6.45 |
| fetch_all | 0.45 | 0.48 | 0.46 |
| iterate | 0.92 | 0.92 | 0.92 |
| fk_forward | 3.37 | 3.00 | 3.52 |
| fk_reverse | 2.03 | 1.70 | 2.21 |
| update_rows | 1.70 | 1.49 | 1.66 |
| bulk_update | 1.19 | 1.10 | 1.06 |
| insert_rows | 3.16 | 3.10 | 2.87 |
| bulk_insert | 0.59 | 1.16 | 1.53 |
| transactions | 2.04 | 1.83 | 1.67 |
| savepoints | 2.93 | 1.95 | 1.77 |
| aggregate | 0.74 | 0.84 | 0.72 |
| join | 2.91 | 2.94 | 3.06 |
| inflate_datetime | 1.01 | 0.94 | 0.94 |
| inflate_json | 0.10 | 0.09 | 0.09 |
| users_skip_json | 0.52 | 0.55 | 0.53 |
| docs_skip_json | 0.72 | 1.11 | 1.70 |
| docs_read_json | 0.50 | 0.50 | 0.54 |
| count | 9.14 | 1.32 | 8.56 |
| startup | 0.93 | 0.40 | 0.74 |
