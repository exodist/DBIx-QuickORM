# Benchmarks: the json-omit branch against master, 2026-11-28

The same harness and machine as `../2026-11-28/`, run with the QuickORM code of
branch `json-omit` at `8710c41b`, which leaves JSON fields out of default
selects and fetches them when read. Tables are in `tables.md`.

QuickORM time per row, master then branch (higher than 1.00x means the branch
is faster):

| case | SQLite | PostgreSQL | MariaDB |
|---|---:|---:|---:|
| users, JSON never read | 4.1 → 4.0 µs (1.04x) | 4.2 → 4.0 µs (1.05x) | 4.1 → 3.9 µs (1.05x) |
| 8 KB docs, JSON never read | 5.0 → 3.9 µs (1.28x) | 6.0 → 3.6 µs (1.66x) | 7.7 → 3.6 µs (2.12x) |
| small JSON read, no hint | 7.6 → 37.3 µs (0.20x) | 7.7 → 43.4 µs (0.18x) | 7.6 → 40.6 µs (0.19x) |
| small JSON read with `fields` | 7.6 → 7.7 µs (0.99x) | 7.7 → 7.8 µs (0.99x) | 7.5 → 7.6 µs (0.99x) |
| 8 KB docs read, no hint | 142 → 187 µs (0.76x) | 149 → 200 µs (0.74x) | 149 → 193 µs (0.77x) |
| 8 KB docs read with `fields` | 150 → 158 µs (0.95x) | 159 → 164 µs (0.97x) | 160 → 166 µs (0.96x) |

- Leaving JSON out pays off when it is not read: with 8 KB documents rows
  come back 1.3-2.1x faster, and QuickORM beats DBIx::Class (which still
  fetches the JSON) on PostgreSQL and MariaDB.
- Reading JSON in a loop with no `fields` hint now costs one query per row:
  5x slower for a small field, about 25% slower for 8 KB documents. Asking
  for the field up front gives master's speed back.
- Every other scenario is within run-to-run noise of master, and DBIx::Class
  times match between the two runs to within a few percent.

Open before merging (from the branch's review): a write's returned row holds
only the default fields, so it drops the JSON it just wrote, and `cas` on a
JSON field the row never read croaks.
