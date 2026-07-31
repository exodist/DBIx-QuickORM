# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use DBIx::QuickORM::Dialect::SQLite;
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

$dbh->disconnect;
done_testing;
