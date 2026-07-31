# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

# Two LiteralSQL producer defects:
#
#   * qorm_where() silently ignored a 'distinct' parameter instead of
#     rejecting it the way the shared SQL::Abstract integration does.
#   * _returning() dereferenced its argument as an arrayref, so a single
#     field name died with a strict-refs error instead of rendering.

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/literal_validation.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->disconnect;
}

my $con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $builder = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
my $source  = $con->handle('items')->sql_builder($builder)->source;

like(
    dies { $builder->qorm_where(source => $source, where => ['id = ?', 1], distinct => 1) },
    qr/where\(\) with distinct set is not supported/,
    'qorm_where rejects distinct instead of silently dropping it',
);

is(
    $builder->_returning($source, 'name'),
    ' RETURNING "name"',
    'a single returning field name renders as a one-field list',
);

is(
    $builder->_returning($source, ['id', 'name']),
    ' RETURNING "id", "name"',
    'an arrayref of returning fields still renders',
);

is($builder->_returning($source, undef), '', 'no returning clause renders nothing');
is($builder->_returning($source, []),    '', 'an empty returning list renders nothing');

is(
    $builder->_returning($source, '0'),
    $builder->_returning($source, ['0']),
    'a falsey field name renders the same alone as it does in a list',
);
like($builder->_returning($source, '0'), qr/RETURNING/, 'the falsey field name is not silently dropped');

like(
    dies { $builder->_returning($source, {name => 1}) },
    qr/returning fields must be an arrayref/,
    'a returning value that is neither a name nor a list croaks cleanly',
);

done_testing;
