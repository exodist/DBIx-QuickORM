# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

# The bare-name form of fields() appends to the effective list, so appending a
# name the list already carries must be a no-op rather than a duplicate output.
# The explicit arrayref form still replaces the list, and a duplicate inside
# that list is still an error.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/fields.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, v TEXT, w TEXT)');
    $dbh->do('CREATE TABLE notes (id INTEGER PRIMARY KEY, item_id INTEGER REFERENCES items(id), body TEXT)');
    $dbh->do('CREATE TABLE keyed (uid INTEGER PRIMARY KEY, v TEXT, w TEXT)');
    $dbh->do(q{INSERT INTO items (id, v, w) VALUES (1, 'vee', 'dub')});
    $dbh->do(q{INSERT INTO keyed (uid, v, w) VALUES (1, 'vee', 'dub')});
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

{

    package Local::FalseName;

    # A blessed value that is false as a boolean and names a real column as a
    # string, which is what makes a truth test on an omit entry hide it.
    use overload
        'bool'   => sub { 0 },
        '""'     => sub { 'value' },
        fallback => 1;

    sub new { bless {}, $_[0] }
}

db aliased_fields_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm aliased_fields_orm => sub {
    db 'aliased_fields_db';
    autofill sub { };
    schema aliased_fields_schema => sub {
        table items => sub {
            column id    => sub { primary_key; affinity 'numeric' };
            column value => sub { db_name 'v'; affinity 'string' };
            column extra => sub { db_name 'w'; affinity 'string' };
        };
        table keyed => sub {
            column id    => sub { db_name 'uid'; primary_key; affinity 'numeric' };
            column value => sub { db_name 'v';   affinity 'string' };
            column extra => sub { db_name 'w';   affinity 'string' };
        };
    };
};

my $aliased = orm('aliased_fields_orm')->connect;

sub select_sql {
    my ($handle) = @_;
    my $built = $handle->sql_builder->qorm_select(source => $handle->source, fields => $handle->fields);
    return $built->{statement};
}

subtest appending_a_present_name_is_a_no_op => sub {
    my $handle = $con->handle('items')->fields('v');

    my $sql   = select_sql($handle);
    my $count = () = $sql =~ m/"v"/g;
    is($count, 1, "the column appears exactly once in the generated SQL");

    my @rows = $handle->data_only->all;
    is(scalar(@rows), 1,     "the query ran");
    is($rows[0]->{v}, 'vee', "the column was selected");

    ok(lives { $con->handle('items')->fields('id', 'v')->data_only->all }, "appending several present names works")
        or note $@;
};

subtest first_occurrence_wins => sub {
    my $handle = $con->handle('items')->fields(['v'])->fields('id', 'v');
    is($handle->fields, ['v', 'id'], "the first occurrence keeps its position and the new name is appended");

    my $sql = select_sql($handle);
    like($sql, qr/"v".*"id"/, "the generated SQL selects them in that order");

    my $count = () = $sql =~ m/"v"/g;
    is($count, 1, "the repeated name was not selected twice");

    my @rows = $handle->data_only->all;
    is($rows[0], {v => 'vee', id => 1}, "the query returns both columns once");
};

subtest row_returning_reads => sub {
    my $row = $con->handle('items')->fields('v')->one({id => 1});
    is($row->field('v'), 'vee', "a Row-returning read survives the additive form");
};

subtest appending_the_physical_spelling_of_an_aliased_column => sub {
    my $handle = $aliased->handle('items')->fields('v');

    is($handle->fields, ['id', 'value', 'extra'], "the physical spelling deduped against the ORM name already carried");

    my $sql   = select_sql($handle);
    my $count = () = $sql =~ m/"v"/g;
    is($count, 1, "the aliased column appears exactly once in the generated SQL");

    my @rows = $handle->data_only->all;
    is(scalar(@rows),     1,     "the query ran");
    is($rows[0]->{value}, 'vee', "the aliased column came back under its ORM name");

    my $row = $aliased->handle('items')->fields('v')->one({id => 1});
    is($row->field('value'), 'vee', "a Row-returning read survives the physical spelling");

    is(
        $aliased->handle('items')->all_fields->fields('w')->fields,
        ['id', 'value', 'extra'],
        "all_fields plus a physical spelling stays deduped",
    );
};

subtest omitting_the_physical_spelling_of_an_aliased_column => sub {
    my @rows = $aliased->handle('items')->omit('v')->data_only->all;
    is([sort keys %{$rows[0]}], ['extra', 'id'], "the physical spelling omitted the column");

    @rows = $aliased->handle('items')->omit('value')->data_only->all;
    is([sort keys %{$rows[0]}], ['extra', 'id'], "the ORM spelling still omits the column");

    like(
        dies { my $h = $aliased->handle('items')->omit('id') },
        qr/Cannot omit primary key field 'id'/,
        "omitting a primary key still croaks",
    );
};

subtest omitting_a_spelling_present_in_an_explicit_field_list => sub {
    # The explicit list itself may carry the physical spelling; omission must
    # compare canonical names on both sides.
    my @rows = $aliased->handle('items')->fields(['id', 'v', 'extra'])->omit('v')->data_only->all;
    is([sort keys %{$rows[0]}], ['extra', 'id'], "a physical-spelling list entry is omitted by the physical spelling");

    @rows = $aliased->handle('items')->fields(['id', 'v', 'extra'])->omit('value')->data_only->all;
    is([sort keys %{$rows[0]}], ['extra', 'id'], "a physical-spelling list entry is omitted by the ORM spelling");
};

subtest omitting_with_a_physically_spelled_primary_key_in_the_list => sub {
    # Reconciliation prepends the primary key under its ORM name, so a list that
    # already spells the primary key physically must not select it twice.
    my $handle = $aliased->handle('keyed')->fields(['uid', 'v', 'extra'])->omit('extra');
    is($handle->fields, ['id', 'v'], "the primary key is carried exactly once");

    my @rows = $handle->data_only->all;
    is([sort keys %{$rows[0]}], ['id', 'value'], "the physically spelled primary key produced one output");

    @rows = $aliased->handle('keyed')->fields(['id', 'v', 'extra'])->omit('extra')->data_only->all;
    is([sort keys %{$rows[0]}], ['id', 'value'], "the ORM spelling behaves the same way");
};

subtest a_contradictory_hash_form_omit_croaks => sub {
    like(
        dies { $aliased->handle('items', omit => {v => 0, value => 1}) },
        qr/'omit' names field 'value' twice, as 'v' and as 'value', with conflicting values/,
        "two spellings of one field that disagree are rejected instead of resolved by hash order",
    );

    my $handle;
    ok(lives { $handle = $aliased->handle('items', omit => {v => 1, value => 1}) }, "two spellings that agree collapse")
        or note $@;
    is([sort keys %{($handle->data_only->all)[0]}], ['extra', 'id'], "and omit the field once");

    ok(lives { $aliased->handle('items', omit => {v => 0, value => 0}) }, "two agreeing falsey spellings collapse too")
        or note $@;
};

subtest accumulating_omit_preserves_hash_values => sub {
    my $keep = $aliased->handle('items', omit => {value => 0});
    is([sort keys %{($keep->data_only->all)[0]}], ['extra', 'id', 'value'], "a falsey hash value does not omit the field");

    my @rows = $keep->omit('extra')->data_only->all;
    is([sort keys %{$rows[0]}], ['id', 'value'], "and it survives a later omit() of another field");

    @rows = $aliased->handle('items')->omit({value => 1})->data_only->all;
    is([sort keys %{$rows[0]}], ['extra', 'id'], "a hashref handed to the appending form omits its field");

    @rows = $keep->omit('value')->data_only->all;
    is([sort keys %{$rows[0]}], ['extra', 'id'], "naming the field itself later omits it after all");

    # An appended name addresses the same field under either spelling, so only
    # one hash argument naming both spellings can contradict itself.
    @rows = $keep->omit('v')->data_only->all;
    is([sort keys %{$rows[0]}], ['extra', 'id'], "the physical spelling omits it the same way the ORM spelling does");

    like(
        dies { my $h = $keep->omit({v => 0, value => 1}) },
        qr/'omit' names field 'value' twice, as 'v' and as 'value', with conflicting values/,
        "one hashref naming both spellings with disagreeing values still reports the contradiction",
    );

    # A falsey value prevents omission while it is present when the field list is
    # reconciled; it cannot restore a field the list has already dropped, so the
    # hash omit() reports is the instructions given, not the effective list.
    my $dropped = $aliased->handle('items')->omit('extra')->omit({extra => 0});
    is($dropped->omit,                               {extra => 0},    "the later 'do not omit' instruction is recorded");
    is([sort keys %{($dropped->data_only->all)[0]}], ['id', 'value'], "but the dropped field is not restored");
};

subtest accumulating_omit_rejects_invalid_arguments => sub {
    my $handle = $aliased->handle('items');
    my $code   = sub { 1 };

    like(dies { my $h = $handle->omit(\'value') },           qr/is not a valid 'omit' value/,                 "a scalar reference is rejected");
    like(dies { my $h = $handle->omit($code) },              qr/is not a valid 'omit' value/,                 "a coderef is rejected");
    like(dies { my $h = $handle->omit('extra', ['value']) }, qr/is not a valid 'omit' value/,                 "an arrayref alongside other names is rejected");
    like(dies { my $h = $handle->omit(undef) },              qr/undefined value is not a valid 'omit' value/, "an undefined name is rejected");

    # A list entry that is not a name used to be stringified into a key nothing
    # could match: an undefined entry into an empty string, which Perl warned
    # about, and a reference into its address, which omitted nothing silently. An
    # object whose boolean overload is false is still a reference; screening the
    # entry by truth instead of by presence let it through, and its string
    # overload then named a real column nobody asked to omit.
    my @kinds = (
        ['an undefined',               undef,                 qr/undefined value is not a valid 'omit' value/],
        ['a reference',                \'value',              qr/is not a valid 'omit' value/],
        ['a false-overloading object', Local::FalseName->new, qr/is not a valid 'omit' value/],
    );

    for my $kind (@kinds) {
        my ($what, $entry, $expect) = @$kind;
        for my $shape (['the constructor list', sub { $aliased->handle('items', omit => [$entry]) }], ['an appended list', sub { my $h = $handle->omit([$entry]) }]) {
            my ($label, $code) = @$shape;
            my $error;
            my $warnings = warns {
                $error = dies { $code->() }
            };
            like($error, $expect, "$what entry in $label is rejected");
            is($warnings, 0, "and rejecting it warns about nothing");
        }
    }

    my $replaced;
    ok(lives { $replaced = $handle->omit(['value']) }, "a sole arrayref still replaces the omit set") or note $@;
    is([sort keys %{($replaced->data_only->all)[0]}],              ['extra', 'id'],    "and omits what it names");
    is([sort keys %{($handle->omit('extra')->data_only->all)[0]}], ['id',    'value'], "a plain name still omits");
};

subtest source_field_memos_are_not_shared_with_handles => sub {
    my $source = $con->handle('items')->source;
    my $before = [@{$source->fields_list_all}];

    my $fields = $con->handle('items')->all_fields->fields;
    push @$fields => 'INJECTED';
    is($source->fields_list_all,                  $before, "all_fields copied the source memo instead of aliasing it");
    is($con->handle('items')->all_fields->fields, $before, "a later all_fields handle still fetches the original list");

    # A join builds its fetch list fresh on every call, so a joined handle has
    # nothing shared to corrupt; prove that rather than assume it.
    my $joined = $con->handle('items')->left_join('notes');
    my $first  = $joined->source->fields_to_fetch;
    push @$first => 'INJECTED';
    ok(!grep { $_ eq 'INJECTED' } @{$joined->source->fields_to_fetch}, "a join's fetch list is built fresh per call");
};

subtest either_spelling_on_an_alias_free_join => sub {
    # A join's canonical spelling for a bare unique field is the qualified
    # alias.field form its field list uses, whether or not any component renames
    # a column. Only the source can say that, so canonicalization asks the source
    # instead of testing for table-style aliases.
    my $joined = $con->handle('items')->left_join('notes');
    ok(!$joined->source->source_has_aliases, "no component of this join renames a column");

    my $appended = $joined->fields('v');
    is($appended->fields, $joined->fields, "appending a bare name the qualified list already carries is a no-op");
    ok(lives { $appended->data_only->all }, "so the read still runs") or note $@;

    my $bare      = $joined->omit('v');
    my $qualified = $joined->omit('a.v');
    is($bare->fields, $qualified->fields, "omitting by the bare name drops the same field the qualified name does");
    ok(!(grep { $_ eq 'a.v' } @{$bare->fields}), "and the field really left the field list");

    my @rows = $bare->data_only->all;
    ok(!exists($rows[0]->{'a.v'}), "the omitted column is not fetched");
};

subtest explicit_duplicates_still_croak => sub {
    like(
        dies { $con->handle('items')->fields(['v', 'v'])->data_only->all },
        qr/Duplicate projection output name 'v'/,
        "an explicit list carrying a duplicate is still rejected",
    );
};

done_testing;
