# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::LiteralSource;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/projection.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE people (person_pk INTEGER PRIMARY KEY, display_name TEXT, payload TEXT)');
$dbh->do(
    q{INSERT INTO people (person_pk, display_name, payload) VALUES
        (1, 'Ada', '{"language":"Perl"}'),
        (2, 'Grace', '{"language":"COBOL"}')}
);
$dbh->do('CREATE TABLE blobs (id INTEGER PRIMARY KEY, blobby BLOB, payload TEXT)');
$dbh->disconnect;

db projection_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub {
        return DBI->connect(
            $dsn,
            '',
            '',
            {
                RaiseError => 1,
                PrintError => 0,
            },
        );
    };
};

orm projection_orm => sub {
    db 'projection_db';

    schema projection_schema => sub {
        table people => sub {
            primary_key 'id';
            column id => sub {
                db_name 'person_pk';
                affinity 'numeric';
            };
            column nickname => sub {
                db_name 'display_name';
                affinity 'string';
            };
            column details => {sql_type => 'TEXT'}, sub {
                db_name 'payload';
                affinity 'string';
                type 'JSON';
            };
        };

        table blobs => sub {
            primary_key 'id';
            column id      => sub { affinity 'numeric' };
            column blobby  => {sql_type => 'BLOB'}, sub { affinity 'binary' };
            column payload => sub {
                affinity 'string';
                type 'JSON';
            };
        };
    };
};

my $con = orm('projection_orm')->connect;

subtest generated_selects_use_stable_labels => sub {
    for my $builder_name (qw/Internal SQLAbstractPlus/) {
        my $handle  = $con->handle('people')->sql_builder($builder_name)->order_by('id');
        my $builder = $handle->sql_builder;
        my $sql     = $builder->qorm_select(%{$handle->sql_builder_request});

        like($sql->{statement}, qr/"person_pk" AS "id"/,          "$builder_name labels the primary key with its ORM name");
        like($sql->{statement}, qr/"display_name" AS "nickname"/, "$builder_name labels a renamed text field");
        like(
            $sql->{statement},
            qr/ORDER BY "people"\."person_pk"/,
            "$builder_name orders through a qualified physical expression",
        );

        my @data = $handle->data_only->all;
        is(
            \@data,
            [
                {
                    id       => 1,
                    nickname => 'Ada',
                    details  => '{"language":"Perl"}',
                },
                {
                    id       => 2,
                    nickname => 'Grace',
                    details  => '{"language":"COBOL"}',
                },
            ],
            "$builder_name fetch translation is idempotent on ORM-labeled results",
        );
    }

    my $native = $con->handle('people')->sql_builder('SQLAbstract')->order_by('id');
    my $sql    = $native->sql_builder->qorm_select(%{$native->sql_builder_request});
    unlike($sql->{statement}, qr/\bAS\b/, 'narrow SQLAbstract does not render projection aliases');
    is(
        [map { $_->{nickname} } $native->data_only->all],
        [qw/Ada Grace/],
        'narrow SQLAbstract retains fetch-time physical-to-ORM translation',
    );
};

subtest complete_derived_shapes => sub {
    my $inner = $con->handle('people')->fields([qw/id nickname details/])->subquery_alias('selected_people');

    is($inner->fields_to_fetch, [qw/id nickname details/], 'complete derived source exposes its exact outputs');
    ok($inner->has_field('nickname'), 'complete derived source recognizes a selected output');
    ok(!$inner->has_field('missing'), 'complete derived source rejects an unknown output');

    my $outer = $con->handle($inner)->omit('details')->order_by('id');
    is($outer->fields, [qw/id nickname/], 'derived omit removes an enumerable output');

    my $sql = $outer->sql_builder->qorm_select(%{$outer->sql_builder_request});
    like($sql->{statement}, qr/FROM \( SELECT .*"person_pk" AS "id"/, 'inner projection aliases survive one derived level');
    like($sql->{statement}, qr/"selected_people"\."id"/,              'outer projection addresses the stable derived output');
    unlike($sql->{statement}, qr/"selected_people"\."details"/, 'omitted derived output is not selected');

    my @data = $outer->data_only->all;
    is(
        \@data,
        [
            {id => 1, nickname => 'Ada'},
            {id => 2, nickname => 'Grace'},
        ],
        'derived rows contain only the stable selected outputs',
    );

    my $middle = $outer->subquery_alias('twice');
    my @twice  = $con->handle($middle)->order_by('id')->data_only->all;
    is(\@twice, \@data, 'stable output names survive two derived levels');

    my $typed_filter = $con->handle('people')->fields(['id'])->where({details => bless({language => 'Perl'}, 'DBIx::QuickORM::Type::JSON')})->subquery_alias('typed_filter');
    my $typed_middle = $con->handle($typed_filter)->subquery_alias('typed_middle');
    is(
        $con->handle($typed_middle)->data_only->one,
        {id => 1},
        'nested derived binds retain their originating source for type deflation',
    );

    like(
        dies { $con->handle($inner)->fields(['missing'])->all },
        qr/Derived source 'selected_people' has no output field 'missing'/,
        'an outer selection of an absent enumerable output croaks before SQL execution',
    );
};

subtest derived_metadata_and_opaque_shapes => sub {
    my $typed = $con->handle('people')->fields([qw/id details/])->subquery_alias('typed');
    ok($typed->field_type('details')->DOES('DBIx::QuickORM::Role::Type'), 'derived output retains its type');
    is($typed->field_affinity('details', $con->dialect), 'string', 'derived output retains its affinity');
    is($typed->field_sql_type('details'),                'TEXT',   'derived output retains its declared SQL type');

    my @rows = $con->handle($typed)->order_by('id')->all;
    is($rows[0]->field('details'), {language => 'Perl'}, 'derived typed output still inflates');

    my $opaque = $con->handle('people')->fields(['id', \'display_name || "!" AS decorated'])->subquery_alias('opaque');
    is($opaque->fields_to_fetch, ['*'], 'an opaque inner expression makes derived outputs non-enumerable');
    ok($opaque->has_field('anything'), 'opaque derived shape conservatively accepts field probes');
    like(
        dies { my $unused = $con->handle($opaque)->omit('decorated') },
        qr/Cannot omit fields on a source whose columns are not enumerable/,
        'omit remains unavailable for an opaque derived shape',
    );

    my $literal = DBIx::QuickORM::LiteralSource->new(
        'SELECT person_pk AS id FROM people',
        complete_statement => 1,
        alias              => 'literal_people',
    );
    my $literal_handle = $con->handle($literal);
    is($literal_handle->fields, ['*'], 'literal SQL remains opaque without parsing');
    like(
        dies { my $unused = $literal_handle->omit('id') },
        qr/Cannot omit fields on a source whose columns are not enumerable/,
        'literal-source omit remains conservatively rejected',
    );
};

subtest non_enumerable_derived_shapes_delegate_metadata => sub {
    # A non-enumerable inner projection cannot answer a metadata probe at all,
    # so type and affinity have to come from the inner source: a binary
    # comparison value must still be bound as binary, and a typed column must
    # still inflate.
    my $bytes = pack('C*', 0, 1, 2, 250, 255);
    $con->handle('blobs')->insert({id => 1, blobby => $bytes, payload => {language => 'Perl'}});

    my $opaque = $con->handle('blobs')->fields(['*'])->subquery_alias('any_blob');
    is($opaque->fields_to_fetch,                         ['*'],    'a wildcard field list is not enumerable');
    is($opaque->field_affinity('blobby', $con->dialect), 'binary', 'a non-enumerable shape reports the inner column affinity');
    my $payload_type = $opaque->field_type('payload');
    ok($payload_type && $payload_type->DOES('DBIx::QuickORM::Role::Type'), 'and the inner column type');
    is($opaque->field_type('nope'),                    undef,    'an unknown name has no type');
    is($opaque->field_affinity('nope', $con->dialect), 'string', 'and falls back to the default affinity');
    is($opaque->field_sql_type('blobby'),              'BLOB',   'an opaque derived shape delegates known SQL-type metadata');
    is($opaque->field_sql_type('nope'),                undef,    'an opaque derived shape has no SQL type for an unknown field');

    my @rows = $con->handle($opaque)->where({blobby => $bytes})->all;
    is(scalar(@rows),              1,                    'a binary condition through a non-enumerable derived source matches its row');
    is($rows[0]->field('payload'), {language => 'Perl'}, 'and a typed column fetched through it still inflates');
};

subtest forked_results_keep_stable_labels => sub {
    my $iterator = $con->handle('people')->fields([qw/id nickname/])->order_by('id')->forked->iterator;
    my $first    = $iterator->next;
    is($first->field('id'),       1,     'forked materialization retains the stable primary-key label');
    is($first->field('nickname'), 'Ada', 'forked materialization retains a renamed stable label');
};

done_testing;
