# Test origin: AI
use strict;
use warnings;

use Test2::V0;

BEGIN {
    my $available = eval { require DBD::MariaDB; 1 } || eval { require DBD::mysql; 1 };
    skip_all 'DBD::MariaDB or DBD::mysql is required for this dialect test'
        unless $available;
}

require DBIx::QuickORM::Dialect::MySQL::Percona;

{

    package Local::PerconaMatchDialect;
    use parent -norequire, 'DBIx::QuickORM::Dialect::MySQL::Percona';
    sub db_vendor { 'Percona' }
}

{

    package Local::PerconaMismatchDialect;
    use parent -norequire, 'DBIx::QuickORM::Dialect::MySQL::Percona';
    sub db_vendor { 'MariaDB' }
}

subtest percona_specialization => sub {
    my $dialect = bless {} => 'DBIx::QuickORM::Dialect::MySQL::Percona';
    is($dialect->dialect_name, 'MySQL::Percona', 'subclass has a vendor-specific identity');
    ok(!$dialect->supports_returning_update, 'Percona inherits no UPDATE RETURNING support');
    ok(!$dialect->supports_returning_insert, 'Percona inherits no INSERT RETURNING support');
    ok(!$dialect->supports_returning_delete, 'Percona inherits no DELETE RETURNING support');
};

subtest vendor_guard => sub {
    my $matching = bless {dbh => {}, db_name => 'test'} => 'Local::PerconaMatchDialect';
    ok(lives { $matching->init }, 'Percona dialect accepts a Percona server');

    my $mismatch = bless {dbh => {}, db_name => 'test'} => 'Local::PerconaMismatchDialect';
    like(
        dies { $mismatch->init },
        qr/mysql vendor is 'MariaDB' not Percona/,
        'Percona dialect rejects a different MySQL-family vendor',
    );
};

done_testing;
