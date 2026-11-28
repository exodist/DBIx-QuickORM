Process wall time in ms (median of the runs, after one warmup), then the in-process split: load (compile the code), build (construct the ORM or schema, QuickORM scans here), and the first query.

## SQLite

| tables | config | wall | load | build | query | wall range |
|---:|---|---:|---:|---:|---:|---:|
| 10 | dbi | 16 | 4 | 2 | 0 | 15-17 |
| 10 | qorm_scan | 104 | 25 | 65 | 1 | 104-109 |
| 10 | qorm_scan_raw | 38 | 25 | 3 | 0 | 36-38 |
| 10 | qorm_classes | 107 | 27 | 66 | 1 | 106-109 |
| 10 | dbic_plain | 60 | 28 | 16 | 4 | 59-63 |
| 10 | dbic_inflate | 115 | 31 | 16 | 54 | 113-115 |
| 10 | dbic_loader | 163 | 15 | 130 | 1 | 161-165 |
| 100 | dbi | 16 | 5 | 2 | 0 | 15-17 |
| 100 | qorm_scan | 107 | 25 | 68 | 1 | 106-112 |
| 100 | qorm_scan_raw | 40 | 24 | 7 | 0 | 40-42 |
| 100 | qorm_classes | 120 | 27 | 79 | 1 | 120-122 |
| 100 | dbic_plain | 79 | 44 | 18 | 4 | 76-82 |
| 100 | dbic_inflate | 142 | 54 | 18 | 54 | 141-147 |
| 100 | dbic_loader | 509 | 15 | 475 | 2 | 506-512 |
| 1000 | dbi | 19 | 4 | 5 | 0 | 18-20 |
| 1000 | qorm_scan | 159 | 25 | 116 | 1 | 158-162 |
| 1000 | qorm_scan_raw | 87 | 25 | 45 | 0 | 83-88 |
| 1000 | qorm_classes | 274 | 27 | 226 | 1 | 272-282 |
| 1000 | dbic_plain | 388 | 260 | 87 | 5 | 381-400 |
| 1000 | dbic_inflate | 523 | 330 | 87 | 56 | 518-534 |
| 1000 | dbic_loader | 6775 | 15 | 6696 | 2 | 6720-6803 |

## PostgreSQL

| tables | config | wall | load | build | query | wall range |
|---:|---|---:|---:|---:|---:|---:|
| 10 | dbi | 20 | 4 | 4 | 0 | 19-21 |
| 10 | qorm_scan | 117 | 25 | 76 | 1 | 113-126 |
| 10 | qorm_scan_raw | 49 | 25 | 12 | 0 | 47-51 |
| 10 | qorm_classes | 118 | 27 | 74 | 1 | 115-122 |
| 10 | dbic_plain | 69 | 30 | 21 | 6 | 68-71 |
| 10 | dbic_inflate | 124 | 31 | 21 | 58 | 119-128 |
| 10 | dbic_loader | 265 | 15 | 231 | 2 | 263-290 |
| 100 | dbi | 20 | 4 | 5 | 1 | 19-22 |
| 100 | qorm_scan | 120 | 25 | 80 | 1 | 119-122 |
| 100 | qorm_scan_raw | 54 | 25 | 17 | 1 | 53-55 |
| 100 | qorm_classes | 134 | 27 | 91 | 1 | 131-137 |
| 100 | dbic_plain | 86 | 44 | 22 | 6 | 84-88 |
| 100 | dbic_inflate | 148 | 52 | 22 | 56 | 148-149 |
| 100 | dbic_loader | 1149 | 14 | 1114 | 2 | 1118-1242 |
| 1000 | dbi | 19 | 4 | 5 | 1 | 19-20 |
| 1000 | qorm_scan | 187 | 25 | 142 | 1 | 178-191 |
| 1000 | qorm_scan_raw | 110 | 25 | 72 | 1 | 107-114 |
| 1000 | qorm_classes | 300 | 27 | 253 | 1 | 296-306 |
| 1000 | dbic_plain | 399 | 263 | 89 | 6 | 389-400 |
| 1000 | dbic_inflate | 532 | 332 | 90 | 60 | 524-537 |
| 1000 | dbic_loader | 11925 | 15 | 11841 | 3 | 11550-12194 |

## MariaDB

| tables | config | wall | load | build | query | wall range |
|---:|---|---:|---:|---:|---:|---:|
| 10 | dbi | 17 | 4 | 3 | 0 | 15-19 |
| 10 | qorm_scan | 106 | 25 | 66 | 1 | 104-108 |
| 10 | qorm_scan_raw | 40 | 24 | 5 | 0 | 39-43 |
| 10 | qorm_classes | 107 | 27 | 66 | 1 | 107-108 |
| 10 | dbic_plain | 63 | 29 | 17 | 6 | 62-66 |
| 10 | dbic_inflate | 117 | 30 | 17 | 55 | 115-121 |
| 10 | dbic_loader | 183 | 15 | 150 | 2 | 179-192 |
| 100 | dbi | 17 | 4 | 3 | 0 | 16-19 |
| 100 | qorm_scan | 112 | 25 | 73 | 1 | 111-117 |
| 100 | qorm_scan_raw | 46 | 25 | 11 | 0 | 46-49 |
| 100 | qorm_classes | 127 | 27 | 84 | 1 | 125-129 |
| 100 | dbic_plain | 82 | 45 | 19 | 6 | 79-85 |
| 100 | dbic_inflate | 143 | 52 | 19 | 55 | 141-160 |
| 100 | dbic_loader | 1283 | 14 | 1248 | 2 | 1275-1314 |
| 1000 | dbi | 17 | 4 | 3 | 0 | 16-20 |
| 1000 | qorm_scan | 199 | 25 | 156 | 1 | 198-200 |
| 1000 | qorm_scan_raw | 125 | 25 | 86 | 0 | 121-134 |
| 1000 | qorm_classes | 310 | 27 | 263 | 1 | 310-314 |
| 1000 | dbic_plain | 390 | 261 | 87 | 6 | 383-391 |
| 1000 | dbic_inflate | 528 | 337 | 89 | 57 | 520-539 |
| 1000 | dbic_loader | 73986 | 14 | 73904 | 2 | 73891-75286 |

