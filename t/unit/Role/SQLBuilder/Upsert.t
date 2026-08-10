# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::SQLBuilder::Internal;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

my $dbh     = DBI->connect('dbi:SQLite:dbname=:memory:', '', '', {RaiseError => 1, PrintError => 0});
my $dialect = DBIx::QuickORM::Dialect::SQLite->new(dbh => $dbh, db_name => 'main');
my $column  = 'DBIx::QuickORM::Schema::Table::Column';
my $source  = DBIx::QuickORM::Schema::Table->new(
    name    => 'things',
    columns => {
        id   => $column->new(name => 'id',   order => 1, affinity => 'numeric'),
        name => $column->new(name => 'name', order => 2, affinity => 'string'),
    },
    primary_key => ['id'],
);
my $builder  = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new(dialect => $dialect);
my $envelope = $builder->qorm_upsert(source => $source, insert => {id => 4, name => 'Ada'}, returning => ['id']);

like($envelope->{statement}, qr/ON CONFLICT\("id"\) DO UPDATE SET "name" = \?/, 'upsert role delegates conflict syntax to the active dialect');
like($envelope->{statement}, qr/RETURNING "id"$/,                               'upsert role renders requested returning fields');
is([map { $_->{value} } @{$envelope->{bind}}], [4, 'Ada', 'Ada'], 'upsert role appends update binds after insert binds');

for my $case (
    ['role path',       DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new(dialect => $dialect)],
    ['structural path', DBIx::QuickORM::SQLBuilder::Internal->new(dialect => $dialect)],
    )
{
    my ($label, $producer) = @$case;

    for my $payload_name (qw/insert update/) {
        my $sql = $producer->qorm_upsert(
            source          => $source,
            $payload_name   => {id => 5,  name => 'insert-name'},
            conflict_update => {id => 99, name => 'hook-name'},
        );

        like($sql->{statement}, qr/DO UPDATE SET "name" = \?/, "$label accepts the $payload_name payload with a conflict-only overlay");
        unlike($sql->{statement}, qr/SET\s+"id"\s*=/, "$label excludes primary-key conflict assignments after the overlay");
        is([map { $_->{value} } @{$sql->{bind}}], [5, 'insert-name', 'hook-name'], "$label overlays the conflict value without changing the insert binds");
    }

    my $hook_only = $producer->qorm_upsert(
        source          => $source,
        insert          => {id   => 6},
        conflict_update => {name => 'hook-only'},
    );
    like($hook_only->{statement}, qr/DO UPDATE SET "name" = \?/, "$label uses a real conflict hook instead of a primary-key no-op");
    unlike($hook_only->{statement}, qr/SET\s+"id"\s*=/, "$label does not retain the no-op beside a real hook");
    is([map { $_->{value} } @{$hook_only->{bind}}], [6, 'hook-only'], "$label binds the hook only on the conflict arm");
}

like(
    dies { $builder->qorm_upsert(source => $source, insert => {id => 7}, conflict_update => undef) },
    qr/conflict_update must be a hashref/,
    'an explicitly invalid conflict-update payload is rejected',
);

$dbh->disconnect;
done_testing;
