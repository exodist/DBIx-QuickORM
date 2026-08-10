# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Schema::Table::Column;

{

    package Local::ColumnStorageType;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $AFFINITY_ARGS;
    sub qorm_affinity { my $class = shift; $AFFINITY_ARGS = {@_}; return 'string' }
}

my $column = DBIx::QuickORM::Schema::Table::Column->new(
    name     => 'payload',
    db_name  => 'payload_json',
    order    => 2,
    type     => \q{JSON},
    nullable => 1,
);

is($column->affinity,             'string', 'column derives affinity from its SQL type');
is($column->_projection_affinity, 'string', 'column exposes usable projection affinity metadata');
is($column->sql_type,             'JSON',   'a scalar-ref Type also records its concrete SQL declaration');
ok(!$column->fills_on_insert, 'an ordinary column does not claim database insert filling');

my $copy = $column->clone(name => 'document');
is($copy->name,    'document',     'clone applies caller metadata overrides');
is($copy->db_name, 'payload_json', 'clone retains independent physical naming');
is($column->name,  'payload',      'clone does not mutate the source column');

subtest fills_on_insert_derivation => sub {
    my $declared = sub {
        my %params = @_;
        return DBIx::QuickORM::Schema::Table::Column->new(
            name  => 'created_at',
            order => 1,
            type  => \q{TIMESTAMP},
            %params,
        );
    };

    ok($declared->(sql_default => 'CURRENT_TIMESTAMP')->fills_on_insert, 'a real declared server default fills on insert');
    ok(!$declared->()->fills_on_insert,                                  'no declared server default does not fill on insert');
    ok(!$declared->(sql_default => undef)->fills_on_insert,              'an undefined server default does not fill on insert');
    ok(!$declared->(sql_default => '  ')->fills_on_insert,               'a blank server default does not fill on insert');
    ok(!$declared->(sql_default => 'NULL')->fills_on_insert,             'a bare NULL server default does not fill on insert');
    ok(
        $declared->(sql_default => 'NOW()', perl_default => sub { 'fallback' })->fills_on_insert,
        'a server default remains fillable when a Perl default may skip'
    );
    ok(
        !$declared->(sql_default => 'NOW()', fills_on_insert => 0)->fills_on_insert,
        'an explicit false fills_on_insert value is authoritative'
    );

    my $cleared = $declared->(sql_default => 'NOW()', fills_on_insert => 0);
    ok(!$cleared->clone->fills_on_insert, 'an authoritative false value survives clone');

    my $base = $declared->(sql_default => 'NOW()', fills_on_insert => 1);
    ok(!$base->merge($cleared)->fills_on_insert,     'an authoritative false value survives as the winning merge overlay');
    ok($cleared->merge($base)->fills_on_insert,      'a later winning true value still wins');
    ok($declared->(identity => 1)->fills_on_insert,  'identity metadata fills on insert');
    ok($declared->(generated => 1)->fills_on_insert, 'generated metadata fills on insert');
};

subtest perl_default_validation => sub {
    my $callback = sub { 'value' };
    my $valid    = DBIx::QuickORM::Schema::Table::Column->new(
        name         => 'generated',
        order        => 1,
        perl_default => $callback,
    );
    ref_is($valid->perl_default, $callback, 'a coderef is retained as the Perl default generator');

    like(
        dies {
            DBIx::QuickORM::Schema::Table::Column->new(
                name         => 'invalid',
                order        => 1,
                perl_default => 0,
            );
        },
        qr/'perl_default' must be a coderef/,
        'defined false non-coderef metadata is rejected rather than silently skipped',
    );
};

subtest perl_on_update_validation => sub {
    my $callback = sub { 'value' };
    my $valid    = DBIx::QuickORM::Schema::Table::Column->new(
        name           => 'updated',
        order          => 1,
        perl_on_update => $callback,
    );
    ref_is($valid->perl_on_update, $callback, 'a coderef is retained as the Perl update generator');

    like(
        dies {
            DBIx::QuickORM::Schema::Table::Column->new(
                name           => 'invalid',
                order          => 1,
                perl_on_update => '',
            );
        },
        qr/'perl_on_update' must be a coderef/,
        'defined false non-coderef update metadata is rejected',
    );

    like(
        dies {
            DBIx::QuickORM::Schema::Table::Column->new(
                name           => 'computed',
                order          => 1,
                generated      => 1,
                perl_on_update => $callback,
            );
        },
        qr/database-generated column cannot have a 'perl_on_update' hook/i,
        'database-generated and Perl-updated metadata is contradictory',
    );

    my $generated = DBIx::QuickORM::Schema::Table::Column->new(
        name      => 'computed',
        order     => 1,
        generated => 1,
    );
    like(
        dies { $generated->merge($valid) },
        qr/database-generated column cannot have a 'perl_on_update' hook/i,
        'merge revalidates the generated-column contradiction',
    );
};

subtest concrete_sql_type => sub {
    my $explicit = DBIx::QuickORM::Schema::Table::Column->new(
        name     => 'code',
        order    => 1,
        type     => \q{VARCHAR},
        sql_type => 'CHAR(12)',
    );
    is($explicit->sql_type, 'CHAR(12)', 'an explicit concrete SQL type wins over scalar-ref derivation');

    my $typed = DBIx::QuickORM::Schema::Table::Column->new(
        name     => 'stamp',
        order    => 1,
        type     => 'Local::ColumnStorageType',
        sql_type => 'timestamp(6)',
    );
    is($typed->affinity('dialect'), 'string', 'a semantic Type still resolves affinity');
    is(
        $Local::ColumnStorageType::AFFINITY_ARGS,
        {column => $typed, dialect => 'dialect', sql_type => 'timestamp(6)'},
        'Column passes concrete SQL type into Type affinity resolution',
    );

    $Local::ColumnStorageType::AFFINITY_ARGS = undef;
    my $explicit_affinity = DBIx::QuickORM::Schema::Table::Column->new(
        name     => 'opaque_stamp',
        order    => 1,
        type     => 'Local::ColumnStorageType',
        sql_type => 'timestamp(6)',
        affinity => 'binary',
    );
    is($explicit_affinity->affinity('dialect'),  'binary', 'an explicit affinity wins over concrete SQL-type inference');
    is($Local::ColumnStorageType::AFFINITY_ARGS, undef,    'explicit affinity avoids consulting the semantic Type');
};

done_testing;
