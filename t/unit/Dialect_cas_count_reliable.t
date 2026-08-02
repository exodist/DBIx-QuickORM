# Test origin: human
use Test2::V0 '!meta', '!pass';

require DBIx::QuickORM::Dialect;

ok(DBIx::QuickORM::Dialect->cas_count_reliable({}), "base dialect is always reliable");

unless (eval { require DBIx::QuickORM::Dialect::MySQL; 1 }) {
    note "DBD::mysql / DBD::MariaDB not available, skipping MySQL dialect checks";
    done_testing;
    exit;
}

my $d = 'DBIx::QuickORM::Dialect::MySQL';
ok($d->cas_count_reliable({mysql_client_found_rows => 1}),    "reliable when on");
ok($d->cas_count_reliable({}),                                "reliable when unset (driver defaults on)");
ok(!$d->cas_count_reliable({mysql_client_found_rows => 0}),   "unreliable when explicitly off");
ok(!$d->cas_count_reliable({mariadb_client_found_rows => 0}), "unreliable when mariadb flag off");
ok($d->cas_count_reliable({mariadb_found_rows => 0}),         "unknown mariadb flag spelling is ignored");

done_testing;
