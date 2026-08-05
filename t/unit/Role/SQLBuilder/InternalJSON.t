# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite and Cpanel::JSON::XS are required for these tests'
        unless eval { require DBD::SQLite; require Cpanel::JSON::XS; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::SQLBuilder::Internal;

{

    package Local::OldSQLite;
    use parent 'DBIx::QuickORM::Dialect::SQLite';

    sub db_version { '3.34.1' }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/internal-json.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE documents (id INTEGER PRIMARY KEY, payload JSON)');
$dbh->disconnect;

my $con = DBIx::QuickORM->quick(
    credentials => {dsn => $dsn},
    auto_types  => ['JSON'],
);
my $handle  = $con->handle('documents')->sql_builder('Internal');
my $builder = $handle->sql_builder;

subtest values_and_canonical_storage => sub {
    my $input = {
        z      => 26,
        a      => 1,
        nested => [{name => "caf\x{e9}"}],
        null   => undef,
        flag   => Cpanel::JSON::XS::true,
    };
    my $row = $handle->insert({id => 1, payload => {-json => $input}});
    is($row->field('payload'), $input, '-json round-trips a Perl JSON value');

    my ($raw) = $con->dbh->selectrow_array('SELECT payload FROM documents WHERE id = 1');
    like($raw, qr/^\{"a":1,"flag":true,"nested":/, 'JSON is stored with canonical key order');

    my $envelope = $builder->qorm_update(
        source => $handle->source,
        update => {payload => {-json => {b => 2, a => 1}}},
        where  => {id      => 1},
    );
    is($envelope->{bind}->[0]->{value},            '{"a":1,"b":2}', 'the execution envelope contains database-ready canonical JSON');
    is($envelope->{bind}->[0]->{type},             'raw',           'the encoded JSON bind is not deflated a second time');
    is($envelope->{bind}->[0]->{field},            'payload',       'the JSON bind retains its target field for row synchronization');
    is($envelope->{bind}->[0]->{write_assignment}, 1,               'the JSON bind identifies its complete assigned value');

    my $predicate = $builder->qorm_select(
        source => $handle->source,
        fields => ['id'],
        where  => {payload => {'=' => {-json => {a => 1, b => 2}}}},
    );
    my ($json_predicate) = grep { ($_->{field} // '') eq 'payload' } @{$predicate->{bind}};
    is($json_predicate->{type}, 'raw', 'a semantic JSON predicate retains raw field metadata');
    ok(!exists($json_predicate->{write_assignment}), 'a semantic JSON predicate does not claim write-assignment provenance');

    $handle->where({id => 1})->update({payload => {-json => {b => 2, a => 1}}});
    is($handle->by_id(1)->field('payload'), {a => 1, b => 2}, 'updates synchronize the semantic bound value');

    $handle->insert({id => 2, payload => {-json => undef}});
    is(
        scalar($con->dbh->selectrow_array('SELECT payload FROM documents WHERE id = 2')),
        'null',
        'an undefined semantic JSON value stores JSON null',
    );
    $handle->insert({id => 3, payload => undef});
    is(
        scalar($con->dbh->selectrow_array('SELECT payload FROM documents WHERE id = 3')),
        undef,
        'an ordinary undefined write stores SQL NULL',
    );
};

subtest extraction_and_existence => sub {
    $handle->where({id => 1})->update({
        payload => {
            -json => {
                nested       => [{name => 'first'}, {name => 'second'}],
                present_null => undef,
            }
        },
    });

    is(
        scalar($handle->where({-json_path_exists => ['payload', ['present_null']]})->data_only->all),
        1,
        'path existence distinguishes a present JSON null',
    );
    is(
        scalar($handle->where({-json_path_exists => ['payload', ['missing']]})->data_only->all),
        0,
        'path existence rejects a missing path',
    );

    my ($text_sql, @text_bind) = $builder->render_expr({
        -json_extract_text => ['payload', ['nested', 1, 'name']],
    });
    my ($text) = $con->dbh->selectrow_array(
        "SELECT $text_sql FROM documents WHERE id = 1",
        undef,
        map { ref($_) eq 'ARRAY' ? $_->[1] : $_ } @text_bind,
    );
    is($text, 'second', 'structured string/index paths extract text');

    my ($json_sql, @json_bind) = $builder->render_expr({
        -json_extract => ['payload', ['present_null']],
    });
    my ($json_null) = $con->dbh->selectrow_array(
        "SELECT $json_sql FROM documents WHERE id = 1",
        undef,
        map { ref($_) eq 'ARRAY' ? $_->[1] : $_ } @json_bind,
    );
    is("$json_null", 'null', 'JSON extraction preserves JSON null as JSON');
};

subtest capabilities_and_failures => sub {
    my $caps = $builder->qorm_capabilities;
    ok($caps->{json_values},       'Internal reports semantic JSON values');
    ok($caps->{json_extract},      'Internal reports JSON extraction');
    ok($caps->{json_path_exists},  'Internal reports path existence');
    ok(!$caps->{json_containment}, 'SQLite does not report containment');

    like(
        dies { $builder->render_expr({-json_contains => ['payload', {a => 1}]}) },
        qr/SQLite.*does not support JSON containment/,
        'unsupported containment fails before producing SQL',
    );
    like(
        dies { $builder->render_expr({-json_extract => ['payload', [{key => '0', index => 0}]]}) },
        qr/exactly one 'key' or 'index'/,
        'a JSON path step cannot ambiguously name both a key and an index',
    );
    like(
        dies { $builder->render_expr({-json_extract => ['payload', [{index => -1}]]}) },
        qr/index must be a nonnegative integer/,
        'a structured JSON path index is validated',
    );

    my $unbound = DBIx::QuickORM::SQLBuilder::Internal->new;
    like(
        dies { $unbound->render_expr({-json => {a => 1}}) },
        qr/requires a dialect for JSON values/,
        'dialect-dependent direct rendering fails clearly when unbound',
    );
    ok(!$INC{'Mojo/JSON.pm'}, 'native JSON support does not load Mojo JSON');

    my $old_dialect = Local::OldSQLite->new(dbh => $con->dbh, db_name => 'main');
    ok($old_dialect->supports_json_operation('values'),   'old SQLite can bind semantic JSON values');
    ok(!$old_dialect->supports_json_operation('extract'), 'SQLite before 3.38 does not advertise JSON extraction');
    my $old_builder = DBIx::QuickORM::SQLBuilder::Internal->new(dialect => $old_dialect);
    ok(!$old_builder->qorm_supports('json_extract'), 'the bound builder capability follows the SQLite version gate');
    like(
        dies { $old_builder->render_expr({-json_extract => ['payload', ['a']]}) },
        qr/does not support JSON extract/,
        'old SQLite rejects extraction before producing SQL',
    );
};

done_testing;
