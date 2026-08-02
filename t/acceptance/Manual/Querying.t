# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    querying => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE people (id INTEGER PRIMARY KEY, surname TEXT NOT NULL, first_name TEXT NOT NULL, active INTEGER NOT NULL)');
        $dbh->do(q{INSERT INTO people (id, surname, first_name, active) VALUES (1, 'smith', 'Bob', 1), (2, 'smith', 'Ann', 1), (3, 'jones', 'Cal', 0)});
    }
);

my $con  = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $base = $con->handle('people');

# Acceptance contract: DBIx::QuickORM::Manual::Querying / THE IMMUTABLE BUILDER MODEL and REFINING A HANDLE
my $smiths = $base->where({surname => 'smith'})->order_by('first_name')->limit(1);
ref_is_not($smiths, $base, 'refining a Handle produces a new object');
is($base->where, undef, 'the original Handle remains unrestricted');
my ($first_smith) = $smiths->all;
is($first_smith->field('first_name'), 'Ann', 'where, order_by, and limit compose into the requested query');

# Acceptance contract: DBIx::QuickORM::Manual::Querying / FETCHING ROWS and DATA-ONLY MODE
is($con->count(people => {surname => 'smith'}), 2,       'the Connection count shortcut executes through a Handle');
is($con->by_id(people => 3)->field('surname'),  'jones', 'by_id fetches one primary-key identity');

my @plain = $base->where({active => 1})->order_by('id')->data_only->all;
is(
    \@plain, [
        {active => 1, first_name => 'Bob', id => 1, surname => 'smith'},
        {active => 1, first_name => 'Ann', id => 2, surname => 'smith'},
    ],
    'data_only returns plain result hashes'
);

# Acceptance contract: DBIx::QuickORM::Manual::Querying / CREATING, UPDATING, AND DELETING
my $new = $con->insert(people => {id => 4, surname => 'doe', first_name => 'Dee', active => 1});
is($new->field('surname'), 'doe', 'insert returns the new Row');

$new->update({active => 0});
is($con->by_id(people => 4)->field('active'), 0, 'Row update persists the change');

$con->delete(people => {id => 4});
is($con->by_id(people => 4), undef, 'delete removes the matching row');

done_testing;
