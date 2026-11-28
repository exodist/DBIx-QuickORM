Time per operation, the median of the five passes' medians. Speedup is old over new, so above 1.00x is faster now.
DBIx::Class and DBI do not change between the two, so their old and new columns show the run's noise.

### find_pk

find 500 users by primary key, read name

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 22.14 µs | 21.91 µs | 1.01x | 27.16 µs | 28.63 µs | 0.95x | 25.43 µs | 24.41 µs | 1.04x |
| qorm_hit | 11.08 µs | 11.71 µs | 0.95x | 10.87 µs | 11.21 µs | 0.97x | 10.65 µs | 11.27 µs | 0.94x |
| dbic | 150.74 µs | 149.64 µs | 1.01x | 153.97 µs | 154.10 µs | 1.00x | 159.68 µs | 154.21 µs | 1.04x |
| dbi | 3.61 µs | 3.61 µs | 1.00x | 7.89 µs | 8.06 µs | 0.98x | 7.29 µs | 6.59 µs | 1.11x |

### fetch_all

fetch 1000 posts as objects, read views

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 3.84 µs | 3.23 µs | 1.19x | 3.90 µs | 3.21 µs | 1.22x | 3.72 µs | 3.07 µs | 1.21x |
| qorm_data_only | 2.67 µs | 2.22 µs | 1.20x | 2.68 µs | 2.34 µs | 1.15x | 2.55 µs | 2.09 µs | 1.22x |
| qorm_bare |  | 0.84 µs |  |  | 0.95 µs |  |  | 0.74 µs |  |
| qorm_no_cache | 2.47 µs | 1.80 µs | 1.37x | 2.48 µs | 1.79 µs | 1.38x | 2.34 µs | 1.69 µs | 1.38x |
| dbic | 1.75 µs | 1.76 µs | 1.00x | 1.92 µs | 1.77 µs | 1.08x | 1.74 µs | 1.69 µs | 1.03x |
| dbic_hri | 0.98 µs | 1.03 µs | 0.96x | 1.14 µs | 1.02 µs | 1.12x | 0.96 µs | 0.99 µs | 0.97x |
| dbi | 0.65 µs | 0.68 µs | 0.96x | 0.77 µs | 0.77 µs | 1.00x | 0.55 µs | 0.57 µs | 0.96x |

### iterate

walk 1000 posts one at a time, read views

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 4.77 µs | 4.05 µs | 1.18x | 4.76 µs | 4.09 µs | 1.16x | 4.65 µs | 3.87 µs | 1.20x |
| dbic | 4.36 µs | 4.33 µs | 1.01x | 4.40 µs | 4.40 µs | 1.00x | 4.22 µs | 4.26 µs | 0.99x |
| dbi | 1.07 µs | 1.08 µs | 1.00x | 1.08 µs | 1.06 µs | 1.02x | 1.04 µs | 1.05 µs | 1.00x |

### fk_forward

from 500 posts, follow the key to each author, read name

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 56.90 µs | 55.82 µs | 1.02x | 66.87 µs | 67.51 µs | 0.99x | 56.94 µs | 54.54 µs | 1.04x |
| dbic | 190.97 µs | 189.23 µs | 1.01x | 194.09 µs | 194.99 µs | 1.00x | 197.00 µs | 196.14 µs | 1.00x |
| dbi | 3.62 µs | 3.65 µs | 0.99x | 8.15 µs | 8.16 µs | 1.00x | 6.33 µs | 6.34 µs | 1.00x |

### fk_reverse

from 100 users, follow the key back to their posts (1000 rows), read views

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 97.28 µs | 90.79 µs | 1.07x | 104.08 µs | 99.48 µs | 1.05x | 95.89 µs | 86.11 µs | 1.11x |
| dbic | 201.60 µs | 201.28 µs | 1.00x | 206.06 µs | 202.46 µs | 1.02x | 210.21 µs | 206.01 µs | 1.02x |
| dbi | 11.87 µs | 12.05 µs | 0.99x | 17.46 µs | 17.44 µs | 1.00x | 14.19 µs | 14.21 µs | 1.00x |

### update_rows

update 500 fetched posts one at a time (views)

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 44.07 µs | 47.56 µs | 0.93x | 49.84 µs | 45.32 µs | 1.10x | 40.17 µs | 41.24 µs | 0.97x |
| dbic | 73.93 µs | 73.98 µs | 1.00x | 64.40 µs | 65.28 µs | 0.99x | 76.79 µs | 75.14 µs | 1.02x |
| dbi | 10.39 µs | 10.39 µs | 1.00x | 9.74 µs | 9.73 µs | 1.00x | 13.22 µs | 12.06 µs | 1.10x |

### bulk_update

one UPDATE of 1000 posts (user_id <= 100)

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 176.91 µs | 178.81 µs | 0.99x | 2.7 ms | 2.6 ms | 1.01x | 1.6 ms | 1.6 ms | 0.99x |
| dbic | 216.01 µs | 215.05 µs | 1.00x | 2.8 ms | 3.2 ms | 0.89x | 1.6 ms | 1.6 ms | 0.97x |
| dbi | 105.86 µs | 103.95 µs | 1.02x | 2.5 ms | 2.5 ms | 1.01x | 1.5 ms | 1.5 ms | 1.00x |

### insert_rows

insert 500 posts one at a time, getting each row back

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 34.02 µs | 32.99 µs | 1.03x | 33.93 µs | 31.45 µs | 1.08x | 35.79 µs | 33.69 µs | 1.06x |
| dbic | 109.53 µs | 108.06 µs | 1.01x | 108.37 µs | 109.99 µs | 0.99x | 102.09 µs | 100.55 µs | 1.02x |
| dbi | 11.93 µs | 11.83 µs | 1.01x | 20.09 µs | 18.53 µs | 1.08x | 11.77 µs | 11.60 µs | 1.01x |

### bulk_insert

insert 1000 posts in one call

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm_void | 6.66 µs | 6.71 µs | 0.99x | 11.47 µs | 11.49 µs | 1.00x | 8.65 µs | 8.59 µs | 1.01x |
| qorm_rows | 9.56 µs | 9.09 µs | 1.05x | 13.91 µs | 13.44 µs | 1.03x | 11.62 µs | 10.72 µs | 1.08x |
| dbic_void | 4.01 µs | 3.99 µs | 1.01x | 13.37 µs | 12.98 µs | 1.03x | 13.56 µs | 13.50 µs | 1.00x |
| dbic_rows | 67.77 µs | 68.06 µs | 1.00x | 88.32 µs | 88.63 µs | 1.00x | 79.25 µs | 79.18 µs | 1.00x |
| dbi | 1.04 µs | 1.07 µs | 0.98x | 9.97 µs | 9.81 µs | 1.02x | 9.56 µs | 9.61 µs | 1.00x |

### transactions

200 transactions, each inserting one post and committing

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 59.66 µs | 57.97 µs | 1.03x | 63.40 µs | 61.26 µs | 1.03x | 77.65 µs | 75.34 µs | 1.03x |
| dbic | 121.67 µs | 120.20 µs | 1.01x | 126.60 µs | 125.96 µs | 1.01x | 127.28 µs | 126.78 µs | 1.00x |
| dbi | 13.02 µs | 12.96 µs | 1.00x | 19.25 µs | 18.73 µs | 1.03x | 24.73 µs | 24.76 µs | 1.00x |

### savepoints

one transaction holding 200 nested savepoints, each inserting one post

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 42.99 µs | 41.04 µs | 1.05x | 63.38 µs | 60.59 µs | 1.05x | 63.17 µs | 63.11 µs | 1.00x |
| dbic | 127.10 µs | 125.08 µs | 1.02x | 140.81 µs | 130.21 µs | 1.08x | 121.50 µs | 119.34 µs | 1.02x |
| dbi | 13.50 µs | 13.50 µs | 1.00x | 17.55 µs | 17.70 µs | 0.99x | 17.09 µs | 17.51 µs | 0.98x |

### aggregate

GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 2.9 ms | 2.5 ms | 1.14x | 3.5 ms | 3.0 ms | 1.17x | 2.2 ms | 1.9 ms | 1.15x |
| dbic | 2.1 ms | 2.1 ms | 1.01x | 2.9 ms | 2.8 ms | 1.04x | 1.6 ms | 1.7 ms | 0.99x |
| dbi | 1.0 ms | 1.0 ms | 0.98x | 1.3 ms | 1.4 ms | 0.97x | 452.04 µs | 463.01 µs | 0.98x |

### join

join 1000 posts to their authors, read a field from each side

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 16.05 µs | 15.24 µs | 1.05x | 16.05 µs | 15.30 µs | 1.05x | 15.21 µs | 14.25 µs | 1.07x |
| dbic | 44.76 µs | 44.58 µs | 1.00x | 44.81 µs | 44.32 µs | 1.01x | 44.76 µs | 43.84 µs | 1.02x |
| dbi | 1.00 µs | 1.03 µs | 0.97x | 1.30 µs | 1.27 µs | 1.03x | 0.73 µs | 0.77 µs | 0.94x |

### inflate_datetime

fetch 1000 users and read created as a DateTime (year). _raw reads the stored text

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 25.18 µs | 24.52 µs | 1.03x | 24.99 µs | 24.31 µs | 1.03x | 25.13 µs | 24.19 µs | 1.04x |
| qorm_raw | 4.48 µs | 3.63 µs | 1.23x | 4.51 µs | 3.63 µs | 1.24x | 4.27 µs | 3.43 µs | 1.25x |
| dbic | 25.06 µs | 24.25 µs | 1.03x | 23.23 µs | 23.13 µs | 1.00x | 23.11 µs | 22.67 µs | 1.02x |
| dbic_raw | 2.13 µs | 2.10 µs | 1.01x | 2.26 µs | 2.28 µs | 0.99x | 2.06 µs | 2.06 µs | 1.00x |
| dbi | 17.70 µs | 17.41 µs | 1.02x | 15.93 µs | 15.98 µs | 1.00x | 14.27 µs | 14.09 µs | 1.01x |

### inflate_json

fetch 1000 users and read a key from the JSON prefs. _raw reads the stored text

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 7.61 µs | 6.93 µs | 1.10x | 7.61 µs | 7.01 µs | 1.09x | 7.58 µs | 6.85 µs | 1.11x |
| qorm_fields | 7.62 µs | 7.01 µs | 1.09x | 7.61 µs | 7.01 µs | 1.09x | 7.56 µs | 6.85 µs | 1.10x |
| qorm_raw | 4.65 µs | 3.85 µs | 1.21x | 4.70 µs | 3.87 µs | 1.22x | 4.52 µs | 3.65 µs | 1.24x |
| qorm_auto_omit |  | 35.98 µs |  |  | 42.62 µs |  |  | 39.40 µs |  |
| dbic | 3.73 µs | 3.70 µs | 1.01x | 3.82 µs | 3.78 µs | 1.01x | 3.65 µs | 3.69 µs | 0.99x |
| dbic_raw | 2.29 µs | 2.25 µs | 1.02x | 2.44 µs | 2.45 µs | 1.00x | 2.18 µs | 2.22 µs | 0.98x |
| dbi | 0.97 µs | 0.98 µs | 0.99x | 1.14 µs | 1.15 µs | 0.99x | 0.87 µs | 0.90 µs | 0.97x |

### users_skip_json

fetch 1000 users and read name only. The JSON prefs is never read

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 4.16 µs | 3.56 µs | 1.17x | 4.21 µs | 3.54 µs | 1.19x | 4.06 µs | 3.37 µs | 1.20x |
| qorm_auto_omit |  | 3.42 µs |  |  | 3.36 µs |  |  | 3.25 µs |  |
| dbic | 2.08 µs | 2.11 µs | 0.99x | 2.19 µs | 2.16 µs | 1.02x | 2.02 µs | 2.02 µs | 1.00x |
| dbic_columns | 1.95 µs | 1.96 µs | 0.99x | 2.09 µs | 2.05 µs | 1.02x | 1.92 µs | 1.94 µs | 0.99x |
| dbi | 0.79 µs | 0.81 µs | 0.98x | 0.98 µs | 0.95 µs | 1.03x | 0.71 µs | 0.72 µs | 0.99x |

### docs_skip_json

fetch 1000 documents (about 8 KB of JSON each) and read the title only

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 5.06 µs | 4.58 µs | 1.10x | 5.95 µs | 5.42 µs | 1.10x | 7.36 µs | 6.70 µs | 1.10x |
| qorm_auto_omit |  | 3.46 µs |  |  | 3.12 µs |  |  | 2.99 µs |  |
| dbic | 2.74 µs | 2.98 µs | 0.92x | 4.03 µs | 4.05 µs | 1.00x | 6.04 µs | 6.01 µs | 1.01x |
| dbic_columns | 1.87 µs | 1.86 µs | 1.01x | 1.73 µs | 1.79 µs | 0.97x | 1.66 µs | 1.63 µs | 1.02x |
| dbi | 1.71 µs | 1.92 µs | 0.89x | 3.72 µs | 4.16 µs | 0.89x | 5.12 µs | 4.79 µs | 1.07x |

### docs_read_json

fetch 1000 documents and read a value from each JSON body. _fields asks for the body up front

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 137.75 µs | 148.64 µs | 0.93x | 134.11 µs | 148.19 µs | 0.91x | 132.26 µs | 156.79 µs | 0.84x |
| qorm_fields | 143.90 µs | 155.54 µs | 0.93x | 148.39 µs | 155.66 µs | 0.95x | 147.80 µs | 159.70 µs | 0.93x |
| qorm_auto_omit |  | 198.15 µs |  |  | 207.45 µs |  |  | 204.39 µs |  |
| qorm_auto_omit_fields |  | 165.15 µs |  |  | 160.34 µs |  |  | 165.58 µs |  |
| dbic | 82.24 µs | 105.21 µs | 0.78x | 91.44 µs | 100.63 µs | 0.91x | 95.72 µs | 106.15 µs | 0.90x |
| dbi | 32.14 µs | 30.76 µs | 1.04x | 32.35 µs | 31.37 µs | 1.03x | 32.48 µs | 33.19 µs | 0.98x |

### count

200 COUNT(*) queries over posts

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 14.90 µs | 14.82 µs | 1.01x | 357.78 µs | 357.51 µs | 1.00x | 15.64 µs | 15.90 µs | 0.98x |
| dbic | 136.17 µs | 137.85 µs | 0.99x | 487.98 µs | 510.31 µs | 0.96x | 146.60 µs | 143.10 µs | 1.02x |
| dbi | 5.76 µs | 5.76 µs | 1.00x | 344.86 µs | 346.44 µs | 1.00x | 6.59 µs | 6.62 µs | 1.00x |

### startup

construct a fresh ORM or schema and run one find. QuickORM scans the live schema, DBIx::Class clones already-compiled Result classes (not like for like)

| player | SQLite old | new | speedup | PostgreSQL old | new | speedup | MariaDB old | new | speedup |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| qorm | 470.88 µs | 450.13 µs | 1.05x | 6.2 ms | 6.1 ms | 1.01x | 724.08 µs | 734.09 µs | 0.99x |
| dbic | 437.02 µs | 443.22 µs | 0.99x | 2.1 ms | 2.5 ms | 0.85x | 564.81 µs | 551.94 µs | 1.02x |

## Startup

Process wall time in ms, median of 5 fresh processes after a warmup. DBIx::Class and DBI configs ran once.

### SQLite

| config | 10 old | 10 new | 100 old | 100 new | 1000 old | 1000 new |
|---|---:|---:|---:|---:|---:|---:|
| dbi |  | 16 |  | 17 |  | 18 |
| qorm_scan_raw | 38 | 38 | 44 | 42 | 87 | 84 |
| qorm_scan | 106 | 103 | 114 | 106 | 157 | 159 |
| qorm_classes | 106 | 105 | 122 | 122 | 271 | 270 |
| dbic_plain |  | 59 |  | 79 |  | 387 |
| dbic_inflate |  | 117 |  | 140 |  | 526 |
| dbic_loader |  | 160 |  | 511 |  | 6686 |

### PostgreSQL

| config | 10 old | 10 new | 100 old | 100 new | 1000 old | 1000 new |
|---|---:|---:|---:|---:|---:|---:|
| dbi |  | 19 |  | 20 |  | 20 |
| qorm_scan_raw | 51 | 48 | 55 | 56 | 111 | 112 |
| qorm_scan | 116 | 118 | 124 | 124 | 188 | 184 |
| qorm_classes | 124 | 123 | 137 | 132 | 301 | 306 |
| dbic_plain |  | 67 |  | 85 |  | 395 |
| dbic_inflate |  | 121 |  | 150 |  | 523 |
| dbic_loader |  | 265 |  | 1197 |  | 11743 |

### MariaDB

| config | 10 old | 10 new | 100 old | 100 new | 1000 old | 1000 new |
|---|---:|---:|---:|---:|---:|---:|
| dbi |  | 18 |  | 19 |  | 17 |
| qorm_scan_raw | 40 | 41 | 47 | 49 | 120 | 121 |
| qorm_scan | 108 | 109 | 114 | 113 | 195 | 197 |
| qorm_classes | 110 | 108 | 126 | 125 | 308 | 310 |
| dbic_plain |  | 62 |  | 84 |  | 383 |
| dbic_inflate |  | 116 |  | 143 |  | 520 |
| dbic_loader |  | 180 |  | 1266 |  | 73664 |

