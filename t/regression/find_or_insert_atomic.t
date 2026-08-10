# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use DBIx::QuickORM::Schema::Table         ();
use DBIx::QuickORM::Schema::Table::Column ();

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

{

    package Local::FindOrInsert::UndefType;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $DEFLATIONS = 0;

    sub new { bless {}, shift }

    sub qorm_deflate {
        $DEFLATIONS++;
        return undef;
    }
}

{

    package Local::FindOrInsert::MutableDBValue;
    use overload '""' => sub { ${$_[0]} }, fallback => 1;

    sub new {
        my ($class, $value) = @_;
        return bless \$value, $class;
    }
}

require DBIx::QuickORM;

my $dir       = tempdir(CLEANUP => 1);
my $db_id     = 0;
my $schema    = 'CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, note TEXT)';
my $attempt   = 'CREATE TABLE attempts (name TEXT NOT NULL)';
my $parents   = 'CREATE TABLE parents (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE)';
my $children  = 'CREATE TABLE children (id INTEGER PRIMARY KEY, parent_id INTEGER NOT NULL REFERENCES parents(id), name TEXT NOT NULL, UNIQUE(parent_id, name))';
my $typed     = 'CREATE TABLE typed_items (id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE, payload JSON NOT NULL)';
my $generated = q{
    CREATE TABLE generated_items (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL UNIQUE,
        slug TEXT GENERATED ALWAYS AS (lower(name)) STORED UNIQUE
    )
};

sub fresh_connection {
    my (%params) = @_;
    my $file     = "$dir/find_or_insert_" . ++$db_id . '.sqlite';
    my $dsn      = "dbi:SQLite:dbname=$file";

    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do($schema);
    $dbh->do($attempt);
    $dbh->do($parents);
    $dbh->do($children);
    $dbh->do($typed);
    $dbh->do($generated);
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

subtest maintained_sql_builders_cover_hit_and_miss => sub {
    for my $builder (qw/Internal SQLAbstract SQLAbstractPlus LiteralSQL/) {
        my $con = fresh_connection();
        my $h   = $con->handle('items')->sql_builder($builder);

        my $made = $h->find_or_insert({name => "made by $builder", note => 'same'});
        is($made->field('name'), "made by $builder", "$builder inserts on a miss");

        my $found = $h->find_or_insert({name => "made by $builder", note => 'same'});
        ref_is($found->row_identity, $made->row_identity, "$builder returns the existing Row on a hit");
        is(table_count($con, 'items'), 1, "$builder leaves one database row after hit and miss");
    }
};

subtest exact_typed_row_data => sub {
    my $con     = fresh_connection(auto_types => ['JSON']);
    my $h       = $con->handle('typed_items');
    my $payload = {'>' => 5};

    my $made = $h->find_or_insert({name => 'operator shaped data', payload => $payload});
    is($made->field('payload'), $payload, 'an operator-shaped hash is inserted as typed row data');

    my $found = $h->find_or_insert({name => 'operator shaped data', payload => {'>' => 5}});
    ref_is($found->row_identity, $made->row_identity, 'the typed hash is an exact equality on the lookup path');
    is(table_count($con, 'typed_items'), 1, 'the exact typed lookup does not insert a duplicate');
};

subtest lookup_and_insert_share_a_frozen_snapshot => sub {
    my ($armed, $input);
    my $con = fresh_connection(
        on_query => sub {
            my $event = shift;
            return unless $armed && $event->{statement} =~ m{\ASELECT}i;
            $armed = 0;
            $input->{note} = 'mutated during lookup';
        },
    );
    my $h = $con->handle('items');

    $input = {name => 'frozen input', note => 'original'};
    $armed = 1;
    my $row = $h->find_or_insert($input);

    is($input->{note},      'mutated during lookup', 'the query hook mutated the caller-owned input');
    is($row->field('note'), 'original',              'the miss inserts from the snapshot used by the lookup');
};

subtest blessed_typed_values_freeze_before_lookup => sub {
    my ($mode, $raw, $json, $db_value);
    my $con = fresh_connection(
        auto_types => ['JSON'],
        on_query   => sub {
            my $event = shift;
            return unless $mode && $event->{statement} =~ m{\ASELECT}i;
            if ($mode eq 'raw') {
                $$raw = 'mutated raw';
            }
            elsif ($mode eq 'json') {
                $json->{value} = 'mutated JSON';
            }
            elsif ($mode eq 'database value') {
                $$db_value = 'mutated database value';
            }
            $mode = undef;
        },
    );
    my $items = $con->handle('items');
    my $typed = $con->handle('typed_items');

    $raw  = DBIx::QuickORM::Type::Raw->new('original raw');
    $mode = 'raw';
    my $raw_row = $items->find_or_insert({name => 'raw snapshot', note => $raw});
    is($$raw,                   'mutated raw',  'the query hook mutated the caller-owned Raw carrier');
    is($raw_row->field('note'), 'original raw', 'lookup and insert reuse its frozen database representation');

    $json = bless {value => 'original JSON'}, 'Local::FindOrInsert::MutableJSON';
    $mode = 'json';
    my $json_row = $typed->find_or_insert({name => 'JSON snapshot', payload => $json});
    is($json,                       {value => 'mutated JSON'},  'the query hook mutated the caller-owned JSON object');
    is($json_row->field('payload'), {value => 'original JSON'}, 'lookup and insert reuse its deflated snapshot');

    $db_value = Local::FindOrInsert::MutableDBValue->new('original database value');
    $raw      = DBIx::QuickORM::Type::Raw->new($db_value);
    $mode     = 'database value';
    my $db_value_row = $items->find_or_insert({name => 'blessed database snapshot', note => $raw});
    is("$db_value",                  'mutated database value',  'the query hook mutated the blessed database value');
    is($db_value_row->field('note'), 'original database value', 'the bound database representation was frozen before lookup');

    $Local::FindOrInsert::UndefType::DEFLATIONS = 0;
    my $undef_row = $items->find_or_insert(
        {name => 'undef snapshot', note => Local::FindOrInsert::UndefType->new},
    );
    is($Local::FindOrInsert::UndefType::DEFLATIONS, 1,     'an undef result is deflated only once across lookup and insert');
    is($undef_row->raw_stored_field('note'),        undef, 'the raw undef snapshot is inserted as SQL NULL');

    $Local::FindOrInsert::UndefType::DEFLATIONS = 0;
    my $undef_found = $items->find_or_insert(
        {name => 'undef snapshot', note => Local::FindOrInsert::UndefType->new},
    );
    is($Local::FindOrInsert::UndefType::DEFLATIONS, 1, 'an undef lookup also deflates only once');
    ref_is($undef_found->row_identity, $undef_row->row_identity, 'the raw undef criteria render as an exact SQL NULL lookup');
};

subtest aliased_field_names_are_canonical => sub {
    my @queries;
    my $con    = fresh_connection(on_query => sub { push @queries => 1 });
    my $col    = 'DBIx::QuickORM::Schema::Table::Column';
    my $source = DBIx::QuickORM::Schema::Table->new(
        name        => 'items',
        db_name     => 'items',
        primary_key => ['id'],
        columns     => {
            id      => $col->new(name => 'id', db_name => 'id', order => 1, affinity => 'numeric'),
            my_name => $col->new(
                name         => 'my_name',
                db_name      => 'name',
                order        => 2,
                affinity     => 'string',
                perl_default => sub { 'default name' },
            ),
            note => $col->new(name => 'note', db_name => 'note', order => 3, affinity => 'string'),
        },
    );
    my $h = $con->handle($source);

    my $made = $h->find_or_insert({name => 'physical spelling', note => 'same'});
    is($made->field('my_name'), 'physical spelling', 'a lone physical spelling is canonicalized before insertion');

    my $found = $h->find_or_insert({my_name => 'physical spelling', note => 'same'});
    ref_is($found->row_identity, $made->row_identity, 'the ORM spelling finds the row inserted through the physical spelling');

    @queries = ();
    like(
        dies { $h->find_or_insert({my_name => 'ORM value', name => 'physical value'}) },
        qr/names field 'my_name' twice/,
        'two spellings of one physical field are rejected',
    );
    is(\@queries, [], 'duplicate field spellings are rejected before a query');
};

subtest perl_defaults_apply_only_to_the_insert_path => sub {
    my $calls  = 0;
    my $con    = fresh_connection();
    my $col    = 'DBIx::QuickORM::Schema::Table::Column';
    my $source = DBIx::QuickORM::Schema::Table->new(
        name        => 'items',
        db_name     => 'items',
        primary_key => ['id'],
        columns     => {
            id   => $col->new(name => 'id',   db_name => 'id',   order => 1, affinity => 'numeric'),
            name => $col->new(name => 'name', db_name => 'name', order => 2, affinity => 'string'),
            note => $col->new(
                name         => 'note',
                db_name      => 'note',
                order        => 3,
                affinity     => 'string',
                perl_default => sub { $calls++; return 'generated note' },
            ),
        },
    );
    my $h = $con->handle($source);

    my $made = $h->find_or_insert({name => 'defaulted'});
    is($calls,               1,                'a miss invokes an eligible Perl default once');
    is($made->field('note'), 'generated note', 'the miss inserts the generated default');

    my $found = $h->find_or_insert({name => 'defaulted'});
    is($calls, 1, 'a hit does not invoke the insert-only default');
    ref_is($found->row_identity, $made->row_identity, 'the default-free lookup returns the existing Row');
};

subtest ambiguous_inputs_are_rejected_before_work => sub {
    my @queries;
    my $con                 = fresh_connection(on_query => sub { push @queries => 1 });
    my $h                   = $con->handle('items');
    my $transaction_entries = 0;
    no warnings 'redefine';
    local *DBIx::QuickORM::Handle::_internal_txn = sub {
        $transaction_entries++;
        die "unexpected find_or_insert transaction entry\n";
    };

    for my $case (
        ['no arguments',       sub { $h->find_or_insert() }],
        ['a non-hash value',   sub { $h->find_or_insert('name') }],
        ['an arrayref value',  sub { $h->find_or_insert(['name']) }],
        ['multiple arguments', sub { $h->find_or_insert({name => 'one'}, {name => 'two'}) }],
        )
    {
        my ($label, $call) = @$case;
        @queries = ();
        like(dies { $call->() }, qr/requires exactly one row-data hashref/, "$label is rejected clearly");
        is(\@queries, [], "$label is rejected before a query");
    }

    my $sql = 'CURRENT_TIMESTAMP';
    for my $case (
        ['a scalarref literal', {name => 'scalar literal', note => \$sql}],
        ['a bound literal',     {name => 'bound literal',  note => [\'upper(?)', 'value']}],
        )
    {
        my ($label, $data) = @$case;
        @queries = ();
        like(dies { $h->find_or_insert($data) }, qr/cannot use literal SQL value.*'note'/, "$label is rejected clearly");
        is(\@queries, [], "$label is rejected before a query");
    }

    my $generated_h = $con->handle('generated_items');
    @queries = ();
    like(
        dies { $generated_h->find_or_insert({name => 'Generated', slug => 'generated'}) },
        qr/cannot use database-generated field.*'slug'/,
        'a supplied generated field is rejected clearly',
    );
    is(\@queries, [], 'a supplied generated field is rejected before a query');

    @queries = ();
    like(
        dies { $h->find_or_insert({id => undef, name => 'undefined identity'}) },
        qr/cannot use undefined identity field.*'id'/,
        'an undefined identity value is rejected clearly',
    );
    is(\@queries,            [], 'an undefined identity value is rejected before a query');
    is($transaction_entries, 0,  'argument and value validation opens no managed transaction');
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

    # An undefined value asks the source about its identity columns, which only
    # a Table can answer. The non-writable rejection must still win.
    @queries = ();
    like(
        dies { $con->handle($literal_source)->find_or_insert({name => undef}) },
        qr/non-writable source/,
        'a non-writable source with an undefined value is rejected',
    );
    is(\@queries, [], 'a non-writable source with an undefined value is rejected before lookup');
};

subtest relationship_scope_handles_valid_state_and_rejects_stale_state => sub {
    my @queries;
    my $con  = fresh_connection(on_query => sub { push @queries => 1 });
    my $link = $con->schema->table('parents')->resolve_link(table => 'children');

    my $other = $con->handle('parents')->insert({id => 1, name => 'other parent'});
    $other->follow($link)->insert({id => 1, name => 'scoped name'});

    my $parent   = $con->handle('parents')->insert({id => 2, name => 'parent'});
    my $children = $parent->follow($link);
    my $made     = $children->find_or_insert({name => 'scoped name'});
    is($made->field('parent_id'), 2, 'a relationship-scoped miss inserts the source-link value');
    isnt($made->field('id'), 1, 'the scoped lookup does not return another parent\'s matching child');

    my $found = $children->find_or_insert({name => 'scoped name'});
    ref_is($found->row_identity, $made->row_identity, 'a valid relationship-scoped hit returns the inserted Row');

    $children->insert({id => 20, name => 'existing'});
    $parent->raw_field(id => 3);

    for my $case (
        [existing => {id => 20, name => 'existing'}],
        [missing  => {id => 21, name => 'missing'}],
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

subtest a_unique_conflict_propagates_without_retry => sub {
    my ($armed, @statements);
    my $con = fresh_connection(
        on_query => sub {
            my $event = shift;
            push @statements => $event->{statement};
            return unless $armed && $event->{statement} =~ m{\ASELECT}i;
            $armed = 0;
            $event->{connection}->dbh_call(
                do => q{INSERT INTO items (name, note) VALUES ('collision', 'other writer')},
            );
        },
    );

    $armed = 1;
    my $error = dies { $con->find_or_insert(items => {name => 'collision', note => 'candidate'}) };

    like($error, qr/unique constraint failed.*items\.name/i, 'the losing insert propagates its unique-constraint error');
    is(scalar(grep { m{\ASELECT}i } @statements), 1, 'the conflict does not retry the lookup');
    is(table_count($con, 'items'),                0, 'the failed transaction rolls back the colliding insert used by the query hook');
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
