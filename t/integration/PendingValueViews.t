# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI ();
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::ClassifyingType;
    use Scalar::Util qw/blessed/;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $CLASSIFICATIONS = 0;
    our $DEFLATIONS      = 0;

    sub qorm_value_type {
        my $class  = shift;
        my %params = @_;
        $CLASSIFICATIONS++;
        my $value = $params{value};
        return 'raw'      if $value =~ m/^R:/;
        return 'inflated' if $value =~ m/^I:/;
        return undef;
    }

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return undef unless defined $params{value};
        return "I<$params{value}>";
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        $DEFLATIONS++;
        my $value = $params{value};
        return undef unless defined $value;
        $value = $value->value if blessed($value) && $value->can('value');
        return "D<$value>";
    }

    sub qorm_affinity { 'string' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        return 1 unless defined($left) || defined($right);
        return 0 unless defined($left) && defined($right);
        return $left eq $right;
    }
}

{

    package My::InflatedObject;
    use Object::HashBase qw/value/;
}

use DBIx::QuickORM;
use DBIx::QuickORM::Util qw/literal_write_value/;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/pending-value-views.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, plain TEXT, typed TEXT, payload TEXT)');
    $dbh->do(q{INSERT INTO items (id, plain, typed, payload) VALUES (1, 'plain', 'R:stored', '{"old":1}')});
    $dbh->disconnect;
}

db pending_views_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm pending_views_orm => sub {
    db 'pending_views_db';
    autofill;
    schema pending_views_schema => sub {
        table items => sub {
            column typed   => sub { type 'My::ClassifyingType' };
            column payload => sub { type 'DBIx::QuickORM::Type::JSON'; affinity 'string' };
        };
    };
};

sub new_row {
    return orm('pending_views_orm')->connect->by_id(items => 1);
}

subtest automatic_classification => sub {
    my $row = new_row();

    $row->field(plain => 'new plain');
    is($row->pending_raw_data, {plain => 'new plain'}, 'an untyped scalar is pending raw');
    ok(!$row->pending_inflated_data, 'an untyped scalar needs no inflated cache');

    $row->field(typed => 'R:new');
    is($row->raw_pending_field('typed'),     'R:new',    'the type classified a scalar as raw');
    is($row->pending_field('typed'),         'I<R:new>', 'a raw typed value inflates on read');
    is($row->pending_inflated_data->{typed}, 'I<R:new>', 'the pending inflation is cached');

    $row->field(typed => 'I:new');
    is($row->pending_field('typed'),     'I:new',    'the type classified a scalar as inflated');
    is($row->raw_pending_field('typed'), 'D<I:new>', 'inflated input is deflated when staged');
};

subtest blessed_defaults_to_inflated => sub {
    my $row    = new_row();
    my $object = My::InflatedObject->new(value => 'object');
    my $before = $My::ClassifyingType::CLASSIFICATIONS;

    $row->field(typed => $object);
    ref_is($row->pending_field('typed'), $object, 'a blessed value is pending inflated');
    is($row->raw_pending_field('typed'),      'D<object>', 'the column type deflated the blessed value');
    is($My::ClassifyingType::CLASSIFICATIONS, $before,     'the scalar classifier was not consulted');
};

subtest ambiguous_values_require_explicit_accessors => sub {
    my $row = new_row();

    like(
        dies { $row->field(typed => 'unknown') },
        qr/Cannot tell whether value for typed field 'typed' is raw or inflated.*raw_field.*inflated_field/,
        'an ambiguous typed scalar explains the explicit alternatives',
    );
    ok(!$row->has_pending, 'classification failure stages nothing');

    $row->raw_field(typed => 'unknown');
    is($row->raw_pending_field('typed'), 'unknown',    'raw_field accepts an ambiguous raw scalar');
    is($row->pending_field('typed'),     'I<unknown>', 'the explicit raw value inflates on read');

    $row->inflated_field(typed => 'unknown');
    is($row->pending_field('typed'),     'unknown',    'inflated_field preserves the caller value');
    is($row->raw_pending_field('typed'), 'D<unknown>', 'inflated_field stages its deflated snapshot');

    my $before = $My::ClassifyingType::DEFLATIONS;
    $row->inflated_field(typed => undef);
    ok(exists($row->pending_raw_data->{typed}), 'an explicit undefined value is staged');
    is($row->raw_pending_field('typed'), undef,   'an explicit undefined value is raw SQL NULL');
    is($My::ClassifyingType::DEFLATIONS, $before, 'SQL NULL bypasses type deflation even through inflated_field');
};

subtest sql_literals_are_explicit => sub {
    my $row    = new_row();
    my $sql    = q{'direct'};
    my $before = $My::ClassifyingType::CLASSIFICATIONS;

    like(
        dies { $row->field(typed => \$sql) },
        qr/Cannot tell whether value for field 'typed' is data or a SQL literal.*literal_field/,
        'a literal-shaped value is ambiguous through field',
    );
    ok(!$row->has_pending, 'literal ambiguity stages nothing');
    is($My::ClassifyingType::CLASSIFICATIONS, $before, 'a literal shape never reaches the type classifier');

    my $json_row = new_row();
    like(
        dies { $json_row->field(payload => [\$sql, 'bind']) },
        qr/Cannot tell whether value for field 'payload' is data or a SQL literal/,
        'a literal-with-binds shape is ambiguous even for a reference-valued type',
    );

    my $literal = $row->literal_field(typed => $sql);
    ok(literal_write_value($literal), 'literal_field accepts a plain SQL string');
    ref_is($row->literal_field('typed'), $literal, 'literal_field returns the pending literal');
    ok(!$row->pending_raw_data, 'a literal is not pending raw data');

    my $clone = $row->clone;
    ok(literal_write_value($clone->literal_field('typed')), 'clone preserves explicit literal provenance');
    ok(!exists(($clone->pending_raw_data // {})->{typed}),  'clone does not turn a literal into raw data');

    $row->save;
    is($row->raw_stored_field('typed'), 'direct', 'the database result replaces the literal after save');

    my $bound = q{upper(?)};
    $literal = $row->literal_field(typed => \$bound, 'bound');
    is($literal, [\$bound, 'bound'], 'literal_field accepts a scalar reference and binds');
    $row->save;
    is($row->raw_stored_field('typed'), 'D<BOUND>', 'literal binds still honor the field type');
};

subtest pending_raw_is_authoritative => sub {
    my $row     = new_row();
    my $payload = {new => 1};

    $row->field(payload => $payload);
    my $raw = $row->raw_pending_field('payload');
    $payload->{mutated_after_staging} = 1;

    is($row->pending_field('payload'),     $payload, 'the pending inflated cache remains the caller object');
    is($row->raw_pending_field('payload'), $raw,     'mutating the cache does not alter the raw snapshot');
    $row->save;
    is($row->field('payload'), {new => 1}, 'save writes the authoritative raw snapshot');
};

subtest pending_views_follow_transactions => sub {
    my $row    = new_row();
    my $before = $row->field('typed');
    my $txn    = $row->connection->txn;
    $row->refresh;

    $row->inflated_field(typed => 'inside');
    is($row->pending_raw_data->{typed},      'D<inside>', 'the transaction has pending raw data');
    is($row->pending_inflated_data->{typed}, 'inside',    'the transaction has pending inflated data');

    $txn->rollback;
    ok(!$row->has_pending, 'rollback discards both pending views');
    is($row->field('typed'), $before, 'rollback restores the stored view');
};

subtest committed_restage_keeps_pending_maps_exclusive => sub {
    my $row = new_row();

    $row->inflated_field(payload => {first => 1});
    my $outer = $row->connection->txn;
    $row->refresh;
    my $txn = $row->connection->txn;
    $row->refresh;
    $row->raw_field(payload => '{"second":2}');

    # Do not read payload before commit: an inflated read would repopulate the
    # transaction frame and hide a stale-cache resurrection during the fold.
    $txn->commit;
    $outer->commit;

    is($row->raw_pending_field('payload'), '{"second":2}', 'the committed raw restage is authoritative');
    ok(!exists(($row->pending_inflated_data // {})->{payload}), 'the older pending inflation was not resurrected');
    is($row->field('payload'), {second => 2}, 'the committed pending value inflates from the new raw snapshot');

    $row->discard;
    $row->literal_field(plain => q{'literal'});
    $outer = $row->connection->txn;
    $row->refresh;
    $txn = $row->connection->txn;
    $row->refresh;
    $row->raw_field(plain => 42);
    $txn->commit;
    $outer->commit;

    ok(!exists(($row->pending_literal_data // {})->{plain}), 'the replaced literal was not resurrected');
    is($row->field('plain'), 42, 'the committed raw value wins over the old literal');
};

done_testing;
