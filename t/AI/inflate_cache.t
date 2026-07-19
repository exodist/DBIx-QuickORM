use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use File::Temp qw/tempdir/;
use DBI ();

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::Counting;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $INFLATIONS = 0;

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        $INFLATIONS++;
        my $value = $params{value};
        return defined($value) ? $value / 10 : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        my $value  = $params{value};
        return defined($value) ? $value * 10 : undef;
    }

    sub qorm_affinity { 'numeric' }

    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $a, $b) = @_;
        no warnings 'uninitialized';
        return $a == $b;
    }
}

use DBIx::QuickORM;
use DBIx::QuickORM::Connection::RowData qw/INFLATED STORED_CLEAR/;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/inflate_cache.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, val INTEGER, other INTEGER, meta TEXT)');
    $dbh->do(q{INSERT INTO items (id, val, other, meta) VALUES (1, 60, 40, '{"a":1}'), (2, NULL, NULL, NULL)});
    $dbh->disconnect;
}

db mydb => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm my_orm => sub {
    db 'mydb';
    autofill;
    schema s => sub {
        table items => sub {
            column val   => sub { type 'My::Counting' };
            column other => sub { type 'My::Counting' };
            column meta  => sub { type 'DBIx::QuickORM::Type::JSON'; affinity 'string' };
        };
    };
};

my $con = orm('my_orm')->connect;

subtest repeated_reads_inflate_once => sub {
    $My::Counting::INFLATIONS = 0;
    my $row = $con->by_id(items => 1);

    is($row->field('val'),        6, 'the first read inflates the stored value');
    is($My::Counting::INFLATIONS, 1, 'the first read inflates once');

    $row->field('val') for 1 .. 5;
    is(
        $My::Counting::INFLATIONS, 1,
        'repeated reads reuse the cached inflation'
    );
    is($row->raw_stored_field('val'), 60, 'the raw stored view is untouched');
};

subtest stored_change_recomputes => sub {
    $My::Counting::INFLATIONS = 0;
    my $row = $con->by_id(items => 1);

    is($row->field('val'),   6, 'the initial value inflates');
    is($row->field('other'), 4, 'an unrelated value inflates');
    $row->update({val => 7});

    ok(!exists($row->row_data_obj->{+INFLATED}->{val}),  'the changed field was evicted');
    ok(exists($row->row_data_obj->{+INFLATED}->{other}), 'the unchanged field stayed cached');
    is($row->field('other'),      4, 'the unchanged cached value is reused');
    is($row->field('val'),        7, 'the updated value inflates');
    is($My::Counting::INFLATIONS, 3, 'only the changed field recomputes');

    $row->field('val') for 1 .. 3;
    is($My::Counting::INFLATIONS, 3, 'the replacement inflation remains cached');
};

subtest refresh_evicts_only_changed_fields => sub {
    my $row = $con->by_id(items => 1);
    $row->field('val');
    $row->field('other');

    $My::Counting::INFLATIONS = 0;
    $row->refresh;
    is($row->field('val'),        7, 'refresh preserves an unchanged value');
    is($My::Counting::INFLATIONS, 0, 'an identical refresh keeps the inflation cached');

    $con->dbh->do('UPDATE items SET val = 30 WHERE id = 1');
    $row->refresh;
    is($row->field('val'),        3, 'refresh sees an out-of-band change');
    is($My::Counting::INFLATIONS, 1, 'the changed value recomputes');
    is($row->field('other'),      4, 'an unrelated inflation survives the changed refresh');
    is($My::Counting::INFLATIONS, 1, 'the unrelated field does not recompute');
};

subtest pending_changes_do_not_evict_stored => sub {
    my $row = $con->by_id(items => 1);
    $row->field('val');

    $My::Counting::INFLATIONS = 0;
    $row->field(val => 8);
    is($row->field('val'), 8, 'the pending value reads back directly');
    ok(exists($row->row_data_obj->{+INFLATED}->{val}), 'the stored inflation remains cached behind pending data');

    $row->discard;
    is($row->field('val'),        3, 'discard reveals the stored value');
    is($My::Counting::INFLATIONS, 0, 'discard reuses the still-valid stored inflation');
};

subtest rollback_restores_and_recomputes => sub {
    my $other = orm('my_orm')->connect;
    $other->dbh->do('UPDATE items SET val = 60 WHERE id = 1');
    my $row = $other->by_id(items => 1);
    is($row->field('val'), 6, 'the row starts with the database value');

    my $txn = $other->txn;
    $row->refresh;
    $row->update({val => 9});
    is($row->field('val'), 9, 'the transaction has its own inflated value');

    $txn->rollback;
    is(
        $row->field('val'), 6,
        'rollback restores and re-inflates the old value'
    );
};

subtest undef_is_cached => sub {
    $My::Counting::INFLATIONS = 0;
    my $row = $con->by_id(items => 2);

    is($row->field('val'), undef, 'a typed NULL inflates to undef');
    my $first = $My::Counting::INFLATIONS;
    $row->field('val') for 1 .. 3;
    is($My::Counting::INFLATIONS, $first, 'an undef result is cached');
};

subtest reference_type_is_cached_outside_stored => sub {
    my $row   = $con->by_id(items => 1);
    my $first = $row->field('meta');

    is($first, {a => 1}, 'JSON inflates to a structure');
    ref_is($row->field('meta'), $first, 'the inflated reference is reused');
    is($row->stored_data->{meta}, '{"a":1}', 'stored retains the raw JSON');
};

subtest stored_clear_evicts_only_its_typed_field => sub {
    my $other = orm('my_orm')->connect;
    my $row   = $other->by_id(items => 1);
    my $data  = $row->row_data_obj;

    $row->field('val');
    $row->field('other');
    my $cached_other = $data->{+INFLATED}->{other};

    $data->change_state({STORED_CLEAR() => {val => 1}});

    ok(!exists($data->{+INFLATED}->{val}), 'the cleared typed field lost its stored inflation');
    is($data->{+INFLATED}->{other}, $cached_other, 'an unrelated typed field kept its stored inflation');
    ok(!exists($row->stored_data->{val}),  'the cleared field was removed from stored data');
    ok(exists($row->stored_data->{other}), 'an unrelated stored field remains present');
};

done_testing;
