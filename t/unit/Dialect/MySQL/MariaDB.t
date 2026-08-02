# Test origin: AI
use strict;
use warnings;

use Test2::V0;

BEGIN {
    my $available = eval { require DBD::MariaDB; 1 } || eval { require DBD::mysql; 1 };
    skip_all 'DBD::MariaDB or DBD::mysql is required for this dialect test'
        unless $available;
}

require DBIx::QuickORM::Dialect::MySQL::MariaDB;

{

    package Local::MariaDBMatchDialect;
    use parent -norequire, 'DBIx::QuickORM::Dialect::MySQL::MariaDB';
    sub db_vendor { 'MariaDB' }
}

{

    package Local::MariaDBMismatchDialect;
    use parent -norequire, 'DBIx::QuickORM::Dialect::MySQL::MariaDB';
    sub db_vendor { 'Community' }
}

subtest mariadb_specialization => sub {
    my $dialect = bless {} => 'DBIx::QuickORM::Dialect::MySQL::MariaDB';
    is($dialect->dialect_name, 'MySQL::MariaDB', 'subclass has a vendor-specific identity');
    ok(!$dialect->supports_returning_update, 'MariaDB does not support UPDATE RETURNING');
    ok($dialect->supports_returning_insert,  'MariaDB supports INSERT RETURNING');
    ok($dialect->supports_returning_delete,  'MariaDB supports DELETE RETURNING');
    is($dialect->json_bind_expression('?'), '?', 'MariaDB retains canonical JSON text without a native JSON cast');
};

subtest vendor_guard => sub {
    my $matching = bless {dbh => {}, db_name => 'test'} => 'Local::MariaDBMatchDialect';
    ok(lives { $matching->init }, 'MariaDB dialect accepts a MariaDB server');

    my $mismatch = bless {dbh => {}, db_name => 'test'} => 'Local::MariaDBMismatchDialect';
    like(
        dies { $mismatch->init },
        qr/mysql vendor is 'Community' not MariaDB/,
        'MariaDB dialect rejects a different MySQL-family vendor',
    );
};

done_testing;
