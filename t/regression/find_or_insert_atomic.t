# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir      = tempdir(CLEANUP => 1);
my $db_id    = 0;
my $schema   = 'CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, note TEXT)';
my $attempt  = 'CREATE TABLE attempts (name TEXT NOT NULL)';
my $parents  = 'CREATE TABLE parents (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE)';
my $children = 'CREATE TABLE children (id INTEGER PRIMARY KEY, parent_id INTEGER NOT NULL REFERENCES parents(id), name TEXT NOT NULL, UNIQUE(parent_id, name))';

sub fresh_connection {
    my (%params) = @_;
    my $file     = "$dir/find_or_insert_" . ++$db_id . '.sqlite';
    my $dsn      = "dbi:SQLite:dbname=$file";

    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do($schema);
    $dbh->do($attempt);
    $dbh->do($parents);
    $dbh->do($children);
    $dbh->disconnect;

    return DBIx::QuickORM->quick(credentials => {dsn => $dsn}, %params);
}

sub table_count {
    my ($con, $table) = @_;
    return $con->dbh_call(selectrow_array => "SELECT COUNT(*) FROM $table");
}

subtest hit_miss_and_connection_proxy => sub {
    my $con = fresh_connection();
    my $h   = $con->handle('items');

    my $made = $h->find_or_insert({name => 'alpha', note => 'made'});
    isa_ok($made, ['DBIx::QuickORM::Row'], 'Handle find_or_insert returns a Row on a miss');
    is($made->field('name'),       'alpha', 'the miss inserts from the lookup data');
    is(table_count($con, 'items'), 1,       'the miss inserted one row');

    my $found = $con->find_or_insert(items => {name => 'alpha', note => 'made'});
    ref_is($found->row_identity, $made->row_identity, 'the Connection proxy returns the existing Row identity');
    is(table_count($con, 'items'), 1, 'the hit inserts nothing');
};

subtest insert_incompatible_state_is_rejected_before_lookup => sub {
    my @queries;
    my $con      = fresh_connection(on_query => sub { push @queries => 1 });
    my $base     = $con->handle('items');
    my $existing = $base->insert({name => 'existing', note => 'other'});
    my @cases    = (
        ['where',    $base->where({note => 'scope'})],
        ['limit',    $base->limit(1)],
        ['offset',   $base->offset(1)],
        ['order_by', $base->order_by('name')],
        ['distinct', $base->distinct],
    );

    for my $case (@cases) {
        my ($label, $handle) = @$case;
        for my $name (qw/existing missing/) {
            @queries = ();
            like(
                dies { $handle->find_or_insert({name => $name}) },
                qr/Cannot insert/,
                "$label rejects the $name path",
            );
            is(\@queries, [], "$label rejects the $name path before lookup");
        }
    }

    my $mandatory = $base->_with_equality_criteria({note => 'scope'});
    for my $name (qw/existing missing/) {
        @queries = ();
        like(
            dies { $mandatory->find_or_insert({name => $name}) },
            qr/unrelated mandatory criteria/,
            "mandatory criteria reject the $name path",
        );
        is(\@queries, [], "mandatory criteria reject the $name path before lookup");
    }

    @queries = ();
    like(
        dies { $base->row($existing)->find_or_insert({name => 'existing'}) },
        qr/cannot be used with a Row-bound Handle/,
        'a Row-bound Handle is rejected',
    );
    is(\@queries, [], 'a Row-bound Handle is rejected before lookup');

    my $literal_sql    = 'items';
    my $literal_source = $con->source(\$literal_sql);
    @queries = ();
    like(
        dies { $con->handle($literal_source)->find_or_insert({name => 'existing'}) },
        qr/non-writable source/,
        'a non-writable source is rejected',
    );
    is(\@queries, [], 'a non-writable source is rejected before lookup');
};

subtest relationship_state_is_rejected_before_lookup => sub {
    my @queries;
    my $con      = fresh_connection(on_query => sub { push @queries => 1 });
    my $parent   = $con->handle('parents')->insert({id => 1, name => 'parent'});
    my $link     = $con->schema->table('parents')->resolve_link(table => 'children');
    my $children = $parent->follow($link);
    $children->insert({id => 1, name => 'existing'});
    $parent->raw_field(id => 2);

    for my $case (
        [existing => {id => 1, name => 'existing'}],
        [missing  => {id => 2, name => 'missing'}],
        )
    {
        my ($label, $data) = @$case;
        @queries = ();
        like(
            dies { $children->find_or_insert($data) },
            qr/source link field 'id' now has a pending value/,
            "relationship state rejects the $label path",
        );
        is(\@queries, [], "relationship state rejects the $label path before lookup");
    }
};

subtest mandatory_internal_transaction => sub {
    my @in_txn;
    my $con = fresh_connection(
        on_query => sub {
            my $event = shift;
            push @in_txn => $event->{connection}->in_txn ? 1 : 0
                if $event->{statement} =~ m{\A(?:SELECT|INSERT)}i;
        },
    );

    @in_txn = ();
    $con->find_or_insert(items => {name => 'transactional'});

    ok(@in_txn >= 2,            'the miss issued a lookup and insert');
    ok(!(grep { !$_ } @in_txn), 'every operation statement ran inside the managed transaction');

    @in_txn = ();
    $con->find_or_insert(items => {name => 'transactional'});
    ok(@in_txn,                 'the hit issued its lookup');
    ok(!(grep { !$_ } @in_txn), 'the hit lookup also ran inside the managed transaction');
};

subtest caller_transaction_nesting => sub {
    my $con   = fresh_connection();
    my $outer = $con->txn;
    my $row   = $con->handle('items')->find_or_insert({name => 'nested'});

    ok($row->is_stored, 'the nested operation returns stored Row state');
    ref_is($con->current_txn, $outer, 'the internal savepoint returns control to the caller transaction');
    $outer->rollback;

    is(table_count($con, 'items'), 0, 'rolling back the caller transaction discards the nested insert');
};

subtest failure_rolls_back_and_preserves_error => sub {
    my $con = fresh_connection();
    $con->dbh_call(
        do => q{
            CREATE TRIGGER reject_explode BEFORE INSERT ON items
            WHEN NEW.name = 'explode'
            BEGIN
                INSERT INTO attempts (name) VALUES (NEW.name);
                SELECT RAISE(FAIL, 'find-or-insert exploded');
            END
        },
    );

    my $error = dies { $con->find_or_insert(items => {name => 'explode'}) };

    like($error, qr/find-or-insert exploded/, 'the original insert failure is propagated');
    ok(!$con->in_txn, 'the failed internal transaction is closed');
    is(table_count($con, 'items'),    0, 'the rejected row was not inserted');
    is(table_count($con, 'attempts'), 0, 'rollback discarded the trigger effect retained by RAISE(FAIL)');

    my $outer        = $con->txn;
    my $nested_error = dies { $con->find_or_insert(items => {name => 'explode'}) };
    like($nested_error, qr/find-or-insert exploded/, 'a nested failure preserves the original database error');
    ref_is($con->current_txn, $outer, 'the failed internal savepoint returns control to the caller transaction');
    is(table_count($con, 'attempts'), 0, 'the failed savepoint discards its trigger effect');

    my $row = $con->find_or_insert(items => {name => 'after failure'});
    ok($row->is_stored, 'the caller transaction remains usable after the failed savepoint');
    $outer->rollback;
    is(table_count($con, 'items'), 0, 'the caller still controls its outer transaction outcome');
};

subtest rejected_modes_do_not_query => sub {
    my @queries;
    my $con = fresh_connection(on_query => sub { push @queries => 1 });
    my $h   = $con->handle('items');

    for my $mode (qw/async aside forked/) {
        @queries = ();
        like(
            dies { $h->$mode->find_or_insert({name => $mode}) },
            qr/requires a synchronous Handle; call sync\(\) first/,
            "$mode is rejected with the sync conversion",
        );
        is(\@queries, [], "$mode is rejected before lookup");
    }

    @queries = ();
    like(
        dies { $h->data_only->find_or_insert({name => 'data only'}) },
        qr/cannot be used with data_only/,
        'data_only is rejected with the Row-return contract',
    );
    is(\@queries, [], 'data_only is rejected before lookup');

    my $row = $h->async->sync->find_or_insert({name => 'synchronous again'});
    ok($row->is_stored, 'sync converts an execution-mode Handle before find_or_insert');
};

done_testing;
