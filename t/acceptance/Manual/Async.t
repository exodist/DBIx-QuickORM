# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;
use DBIx::QuickORM::STH::Async;

my $dsn = make_sqlite_db(
    async => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE events (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO events (id, name) VALUES (1, 'one'), (2, 'two')});
    }
);

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

# Acceptance contract: DBIx::QuickORM::Manual::Async / THE THREE MODES
my $base = $con->handle('events');
ok($base->is_sync,           'the original Handle is synchronous');
ok($base->async->is_async,   'async mode can be selected immutably');
ok($base->aside->is_aside,   'aside mode can be selected immutably');
ok($base->forked->is_forked, 'forked mode can be selected immutably');

like(
    dies { my $invalid = $con->handle('events', async => 1, aside => 1) },
    qr/mutually exclusive|exclusive options|cannot.*async.*aside|multiple.*mode/i,
    'the asynchronous modes are mutually exclusive',
);

# Acceptance contract: DBIx::QuickORM::Manual::Async / RUNNING AN ASYNC QUERY / unavailable blocking methods
subtest 'blocking terminal methods are unavailable on asynchronous handles' => sub {
    like(dies { $base->forked->all },   qr/all\(\) cannot be used asynchronously/,       'all is unavailable');
    like(dies { $base->forked->count }, qr/count\(\) cannot be used on an async handle/, 'count is unavailable');
    like(
        dies {
            $base->forked->iterate(sub { })
        },
        qr/iterate\(\) cannot be used on an async handle/,
        'iterate is unavailable'
    );
    like(
        dies { $base->forked->data_only->first },
        qr/Cannot return 'data_only' for first\(\) with async\/aside\/forked/,
        'data-only first is unavailable',
    );
    like(
        dies { $base->forked->data_only->one },
        qr/Cannot return 'data_only' for one\(\) with async\/aside\/forked/,
        'data-only one is unavailable',
    );
};

{

    package Local::Manual::PendingAsync;
    use parent 'DBIx::QuickORM::STH::Async';
    sub done    { 0 }
    sub DESTROY { }
}

# Acceptance contract: DBIx::QuickORM::Manual::Async / RULES AND CONSTRAINTS / one driver-async query
subtest 'the primary connection admits one driver-async query at a time' => sub {
    my $active = bless({}, 'Local::Manual::PendingAsync');
    my $other  = bless({}, 'Local::Manual::PendingAsync');

    $con->set_async($active);
    ref_is($con->in_async, $active, 'the connection records its active driver-async query');
    like(
        dies { $con->set_async($other) },
        qr/There is already an async query in progress/,
        'a second driver-async query is rejected until the first completes',
    );
    $con->clear_async($active);
    ok(!$con->in_async, 'clearing the completed query releases the primary slot');
};

# Acceptance contract: DBIx::QuickORM::Manual::Async / RUNNING AN ASYNC QUERY
my $iter = $base->forked->order_by('id')->iterator;
isa_ok($iter, ['DBIx::QuickORM::Iterator']);
is($base->count, 2, 'the primary connection remains usable while a forked query is in flight');

my @names;
while (my $row = $iter->next) {
    push @names => $row->field('name');
}
is(\@names, [qw{one two}], 'forked mode streams SQLite rows through the normal iterator API');

done_testing;
