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
    $dbh->do(q{INSERT INTO items (id, v, w) VALUES (1, 'vee', 'dub')});
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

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
    is(scalar(@rows), 1,     "the query ran");
    is($rows[0]->{value}, 'vee', "the aliased column came back under its ORM name");

    my $row = $aliased->handle('items')->fields('v')->one({id => 1});
    is($row->field('value'), 'vee', "a Row-returning read survives the physical spelling");

    is(
        $aliased->handle('items')->all_fields->fields('w')->fields,
        ['id', 'value', 'extra'],
        "all_fields plus a physical spelling stays deduped",
    );
};

subtest explicit_duplicates_still_croak => sub {
    like(
        dies { $con->handle('items')->fields(['v', 'v'])->data_only->all },
        qr/Duplicate projection output name 'v'/,
        "an explicit list carrying a duplicate is still rejected",
    );
};

done_testing;
