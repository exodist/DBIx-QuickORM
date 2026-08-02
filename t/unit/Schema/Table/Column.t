# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Schema::Table::Column;

my $column = DBIx::QuickORM::Schema::Table::Column->new(
    name     => 'payload',
    db_name  => 'payload_json',
    order    => 2,
    type     => \q{JSON},
    nullable => 1,
);

is($column->affinity,             'string', 'column derives affinity from its SQL type');
is($column->_projection_affinity, 'string', 'column exposes usable projection affinity metadata');
$column->mark_volatile;
ok($column->volatile, 'column can be marked volatile after introspection');
$column->clear_volatile;
ok(!$column->volatile, 'column volatility can be cleared by an authoritative hook');
is($column->{volatile}, 0, 'clearing volatility stores an explicit false value');

my $copy = $column->clone(name => 'document');
is($copy->name,    'document',     'clone applies caller metadata overrides');
is($copy->db_name, 'payload_json', 'clone retains independent physical naming');
is($column->name,  'payload',      'clone does not mutate the source column');

subtest declared_default_volatility => sub {
    my $declared = sub {
        my %params = @_;
        return DBIx::QuickORM::Schema::Table::Column->new(
            name  => 'created_at',
            order => 1,
            type  => \q{TIMESTAMP},
            %params,
        );
    };

    ok($declared->(sql_default => 'CURRENT_TIMESTAMP')->volatile, 'a real declared server default is volatile');
    ok(!$declared->()->volatile,                                  'no declared server default is not volatile');
    ok(!$declared->(sql_default => undef)->volatile,              'an undefined server default is not volatile');
    ok(!$declared->(sql_default => '  ')->volatile,               'a blank server default is not volatile');
    ok(!$declared->(sql_default => 'NULL')->volatile,             'a bare NULL server default is not volatile');
    ok(
        !$declared->(sql_default => 'NOW()', perl_default => sub { 'fallback' })->volatile,
        'a Perl default takes precedence over server-default volatility'
    );
    ok(
        !$declared->(sql_default => 'NOW()', volatile => 0)->volatile,
        'an explicit false volatile value is authoritative'
    );

    my $cleared = $declared->(sql_default => 'NOW()');
    $cleared->clear_volatile;
    ok(!$cleared->clone->volatile, 'an authoritative clear survives clone');

    my $base = $declared->(sql_default => 'NOW()', volatile => 1);
    ok(!$base->merge($cleared)->volatile, 'an authoritative clear survives as the winning merge overlay');
    ok($cleared->merge($base)->volatile,  'a later winning true volatile value still wins');
};

done_testing;
