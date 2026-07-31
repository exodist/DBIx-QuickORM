# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM ();

is(DBIx::QuickORM->_dialect_for_driver('SQLite'),                 'SQLite',     'quick interface detects SQLite');
is(DBIx::QuickORM->_dialect_for_driver('Pg'),                     'PostgreSQL', 'quick interface detects PostgreSQL driver names');
is(DBIx::QuickORM->_quick_dbname('dbname=sample;host=localhost'), 'sample',     'quick interface extracts a database name from a DSN');

is(
    [DBIx::QuickORM->_quick_runtime_flags(0, undef, 0, undef, 0, undef)],
    [1, 1, undef],
    'quick runtime defaults enable deduplication and its cache',
);
like(
    dies { DBIx::QuickORM->_quick_runtime_flags(1, 0, 1, 1, 0, undef) },
    qr/Row caching requires deduplication/,
    'quick runtime rejects a cache without identity deduplication',
);

my $builder = DBIx::QuickORM->new(package => 'Local::QuickORMDSL');
DBIx::QuickORM::import_into($builder, 'Local::QuickORMConsumer', 'qorm_probe');
ref_is(Local::QuickORMConsumer::qorm_probe(), $builder, 'generated accessor returns the owning DSL builder');
is($builder->_merge({left => 1}, {right => 2}), {left => 1, right => 2}, 'DSL merge combines disjoint metadata');

done_testing;
