# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;

BEGIN {
    skip_all 'DBD::SQLite 1.70 is required for this dialect test'
        unless eval { require DBD::SQLite; DBD::SQLite->VERSION(1.70); 1 };
}

use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::Schema::Autofill;

{

    package Local::SQLiteSource;

    sub new     { bless {is_view => $_[1]}, $_[0] }
    sub is_view { $_[0]->{is_view} }
}

my $dbh = DBI->connect(
    'dbi:SQLite:dbname=:memory:',
    '',
    '',
    {
        RaiseError => 1,
        PrintError => 0,
    },
);
my $dialect = DBIx::QuickORM::Dialect::SQLite->new(
    dbh     => $dbh,
    db_name => 'main',
);

subtest specialization => sub {
    is($dialect->dbi_driver,              'DBD::SQLite',                       'dialect selects the SQLite driver');
    is($dialect->dialect_name,            'SQLite',                            'dialect has the SQLite identity');
    is($dialect->db_version,              $dbh->{sqlite_version},              'engine version comes from the live handle');
    is($dialect->default_dbi_attributes,  {sqlite_extended_result_codes => 1}, 'extended result codes default on');
    is($dialect->datetime_formatter,      'DateTime::Format::SQLite',          'dialect selects the SQLite datetime formatter');
    is($dialect->supports_writable_views, 'trigger',                           'view writes require an INSTEAD OF trigger');
    ok($dialect->source_write_is_trigger_handled(Local::SQLiteSource->new(1)),  'view write is classified as trigger handled');
    ok(!$dialect->source_write_is_trigger_handled(Local::SQLiteSource->new(0)), 'table write is not classified as trigger handled');
    ok(!$dialect->source_write_is_trigger_handled(undef),                       'missing source is not trigger handled');
};

subtest native_types_and_json => sub {
    is($dialect->supports_type('INT'),  'INTEGER', 'logical int maps case-insensitively');
    is($dialect->supports_type('blob'), 'BLOB',    'logical blob has native storage');
    is($dialect->supports_type('json'), undef,     'SQLite exposes no native JSON storage type');
    ok($dialect->supports_json_operation('values'),       'JSON values are supported');
    ok($dialect->supports_json_operation('extract'),      'modern SQLite supports JSON extraction');
    ok(!$dialect->supports_json_operation('containment'), 'JSON containment is unsupported');
    is($dialect->json_bind_expression('?'),            '?',             'JSON binds need no cast');
    is([$dialect->json_path_bind_values(['user', 0])], ['$."user"[0]'], 'JSON path becomes one SQLite path string');
    is(
        $dialect->json_path_expression(
            operation    => 'path_exists',
            document     => 'payload',
            placeholders => ['?'],
        ),
        'json_type(payload, ?) IS NOT NULL',
        'path existence distinguishes missing paths from JSON null',
    );
};

subtest live_catalog_and_transactions => sub {
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do('CREATE VIEW item_names AS SELECT name FROM items');
    $dbh->do('CREATE TEMP TABLE scratch (id INTEGER)');

    my %catalog = map { $_->{db_name} => [$_->{type}, $_->{is_temp}] } @{$dialect->table_catalog_from_db};
    is($catalog{items},      ['table', 0], 'permanent table is cataloged');
    is($catalog{item_names}, ['view',  0], 'permanent view is cataloged');
    is($catalog{scratch},    ['table', 1], 'temporary table is cataloged');

    ok(!$dialect->in_txn, 'connection starts outside a transaction');
    $dialect->start_txn;
    ok($dialect->in_txn, 'dialect observes the transaction it starts');
    $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'one')});
    $dialect->rollback_txn;
    ok(!$dialect->in_txn, 'rollback clears the managed transaction');
    is($dbh->selectrow_array('SELECT COUNT(*) FROM items'), 0, 'rollback reaches the SQLite engine');
};

subtest concrete_sql_type_introspection => sub {
    my $autofill = DBIx::QuickORM::Schema::Autofill->new(
        types => {}, affinities => {}, hooks => {}, skip => {},
    );
    my $columns = $dialect->build_columns_from_db(
        'items',
        autofill     => $autofill,
        identity_col => undef,
        column_rows  => [
            {
                cid        => 0,
                name       => 'amount',
                type       => 'DECIMAL(10,2)',
                notnull    => 0,
                dflt_value => undef,
                hidden     => 0,
            },
        ],
    );
    is($columns->{amount}->sql_type, 'DECIMAL(10,2)', 'SQLite preserves the unstripped declaration');
    is(${$columns->{amount}->type},  'DECIMAL',       'SQLite keeps normalized Type lookup metadata separately');
};

$dbh->disconnect;
done_testing;
