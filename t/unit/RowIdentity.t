# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Connection;
use DBIx::QuickORM::RowIdentity;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

{

    package Local::IdentityConnection;
    use parent 'DBIx::QuickORM::Connection';
    sub DESTROY { }
}

my $connection = bless {}, 'Local::IdentityConnection';
my $column     = DBIx::QuickORM::Schema::Table::Column->new(name => 'id', order => 1, affinity => 'numeric');
my $source     = DBIx::QuickORM::Schema::Table->new(name => 'people', columns => {id => $column}, primary_key => ['id']);
my $identity   = DBIx::QuickORM::RowIdentity->new(
    connection => $connection,
    source     => $source,
    lineage    => 4,
    epoch      => 2,
);

ref_is($identity->connection, $connection, 'identity retains its owning connection');
ok(!$identity->detached, 'lineage-backed identity is managed');
is(ref($identity->token), 'ARRAY', 'identity exposes an inert comparison token');
ref_is(DBIx::QuickORM::RowIdentity->coerce($identity), $identity, 'coercion preserves an identity cell');
like(dies { DBIx::QuickORM::RowIdentity->coerce(bless({}, 'Local::WrongIdentity')) }, qr/RowIdentity or Row facade/, 'coercion rejects unrelated objects');
like(
    dies {
        DBIx::QuickORM::RowIdentity->new(
            connection => $connection,
            source     => $source,
            lineage    => 5,
            epoch      => 0,
        );
    },
    qr/requires a positive epoch/,
    'managed identity validates its connection epoch',
);

done_testing;
