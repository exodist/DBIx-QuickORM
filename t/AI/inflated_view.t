use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use File::Temp qw/tempdir/;
use DBI ();

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::Counter;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $COUNT = 0;

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        $COUNT++;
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

    sub qorm_compare {
        my ($class, $a, $b) = @_;
        no warnings 'uninitialized';
        return $a == $b;
    }
}

{

    package My::PassThrough;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $COUNT = 0;

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        $COUNT++;
        return $params{value};
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return $params{value};
    }

    sub qorm_affinity { 'numeric' }

    sub qorm_compare {
        my ($class, $a, $b) = @_;
        no warnings 'uninitialized';
        return $a == $b;
    }
}

use DBIx::QuickORM;
use DBIx::QuickORM::Connection::RowData qw/INFLATED STORED/;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/inflated_view.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE things (id INTEGER PRIMARY KEY, n INTEGER, note TEXT, payload TEXT, echo INTEGER)');
    $dbh->do(q{INSERT INTO things (id, n, note, payload, echo) VALUES (1, 60, 'hello', '{"z":26,"a":1}', 5)});
    $dbh->disconnect;
}

db inflated_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm inflated_orm => sub {
    db 'inflated_db';
    autofill;
    schema s => sub {
        table things => sub {
            column n       => sub { type 'My::Counter' };
            column payload => sub { type 'DBIx::QuickORM::Type::JSON'; affinity 'string' };
            column echo    => sub { type 'My::PassThrough' };
        };
    };
};

my $con = orm('inflated_orm')->connect;

subtest entries_hold_values_until_their_raw_field_changes => sub {
    $My::Counter::COUNT = 0;
    my $row = $con->by_id(things => 1);
    is($row->field('n'), 6, 'the typed value inflates');

    my $data  = $row->row_data_obj;
    my $entry = $data->{+INFLATED}->{n};
    is($entry, 6, 'the inflated view stores the value directly');

    $row->refresh;
    is($data->{+INFLATED}->{n}, 6, 'an identical refresh keeps the entry');
    is($My::Counter::COUNT,     1, 'an identical refresh does not re-inflate');

    $con->dbh->do('UPDATE things SET n = 70 WHERE id = 1');
    $row->refresh;
    ok(!exists($data->{+INFLATED}->{n}), 'a changed raw field evicts only its entry');
    is($row->field('n'),    7, 'the changed field re-inflates from new raw state');
    is($My::Counter::COUNT, 2, 'the changed field re-inflated once');
};

subtest untyped_fields_do_not_populate_the_view => sub {
    my $row = $con->by_id(things => 1);

    $My::Counter::COUNT = 0;
    $row->field('note') for 1 .. 5;
    is($My::Counter::COUNT, 0, 'an untyped field never inflates');
    ok(
        !exists(($row->row_data_obj->{+INFLATED} // {})->{note}),
        'an untyped field has no inflated entry'
    );
};

subtest reference_inflation_keeps_stored_pristine => sub {
    my $row   = orm('inflated_orm')->connect->by_id(things => 1);
    my $first = $row->field('payload');

    is($first, {z => 26, a => 1}, 'JSON inflates to a structure');
    ref_is(
        $row->field('payload'),
        $first, 'the reference is stable while its raw field is unchanged'
    );
    is(
        $row->row_data->{+STORED}->{payload},
        '{"z":26,"a":1}', 'stored retains the original bytes'
    );
    ref_is(
        $row->row_data_obj->{+INFLATED}->{payload},
        $first, 'the inflated view owns the reference'
    );
};

subtest passthrough_inflation_is_cached => sub {
    my $row = $con->by_id(things => 1);

    $My::PassThrough::COUNT = 0;
    is($row->field('echo'), 5, 'the pass-through type returns its input');
    $row->field('echo') for 1 .. 4;
    is($My::PassThrough::COUNT, 1, 'the pass-through result inflates once');
};

subtest pending_values_bypass_the_view => sub {
    my $row     = orm('inflated_orm')->connect->by_id(things => 1);
    my $pending = {new => 1};

    $row->field(payload => $pending);
    ref_is(
        $row->field('payload'),
        $pending, 'a pending reference reads back unchanged'
    );
    ok(
        !exists(($row->row_data_obj->{+INFLATED} // {})->{payload}),
        'a pending read creates no inflated entry'
    );
};

done_testing;
