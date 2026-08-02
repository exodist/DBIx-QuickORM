# Test origin: AI
use strict;
use warnings;

use Test2::V0;

BEGIN {
    my $available = eval { require DBD::MariaDB; 1 } || eval { require DBD::mysql; 1 };
    skip_all 'DBD::MariaDB or DBD::mysql is required for this dialect test'
        unless $available;
}

require DBIx::QuickORM::Dialect::MySQL::Community;

{

    package Local::CommunityMatchDialect;
    use parent -norequire, 'DBIx::QuickORM::Dialect::MySQL::Community';
    sub db_vendor { 'Community' }
}

{

    package Local::CommunityMismatchDialect;
    use parent -norequire, 'DBIx::QuickORM::Dialect::MySQL::Community';
    sub db_vendor { 'Percona' }
}

subtest community_specialization => sub {
    my $dialect = bless {} => 'DBIx::QuickORM::Dialect::MySQL::Community';
    is($dialect->dialect_name, 'MySQL::Community', 'subclass has a vendor-specific identity');
    ok(!$dialect->supports_returning_update, 'Community inherits no UPDATE RETURNING support');
    ok(!$dialect->supports_returning_insert, 'Community inherits no INSERT RETURNING support');
    ok(!$dialect->supports_returning_delete, 'Community inherits no DELETE RETURNING support');
};

subtest vendor_guard => sub {
    my $matching = bless {dbh => {}, db_name => 'test'} => 'Local::CommunityMatchDialect';
    ok(lives { $matching->init }, 'Community dialect accepts a Community server');

    my $mismatch = bless {dbh => {}, db_name => 'test'} => 'Local::CommunityMismatchDialect';
    like(
        dies { $mismatch->init },
        qr/mysql vendor is 'Percona' not Community/,
        'Community dialect rejects a different MySQL-family vendor',
    );
};

done_testing;
