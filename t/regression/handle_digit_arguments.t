# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::Handle;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Schema::Table;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/handle_digit_arguments.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

# SQLite accepts a digit-only relation name when it is quoted, and so does
# every other supported flavor; digit-named tables are reachable in the wild.
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE posts (id INTEGER PRIMARY KEY, body TEXT)');
    $dbh->do('CREATE TABLE "2024" (id INTEGER PRIMARY KEY, note TEXT)');
    $dbh->do('INSERT INTO "2024" (note) VALUES (?)', undef, $_) for qw/alpha beta/;

    $dbh->do('INSERT INTO posts (body) VALUES (?)', undef, $_) for qw/one two three/;
    $dbh->disconnect;
}

sub new_dbh {
    return DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
}

sub new_db {
    return DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => \&new_dbh,
    );
}

my $con = DBIx::QuickORM->quick(connect => \&new_dbh);

subtest named_source_accepts_a_name_string => sub {
    my @rows = $con->handle(source => '2024')->all;
    is(scalar(@rows), 2, 'a digit-only table name works as a named source');

    is([sort map { $_->field('note') } @rows], ['alpha', 'beta'], 'the rows come from the digit-named table');

    my $obj = $con->handle(source => $con->source('posts'));
    is($obj->count, 3, 'a resolved source object still works as a named source');

    like(
        dies { $con->handle(source => 'no_such_table') },
        qr/Could not find the 'no_such_table' table in the schema/,
        'an unknown named source gets the ordinary unknown-source croak',
    );

    like(
        dies { $con->handle(source => \'SELECT 1') },
        qr/scalar reference is not a valid source/,
        'a scalar reference is rejected with a clear message rather than resolved',
    );
};

subtest named_source_is_order_independent => sub {
    my $row = $con->handle('posts')->first;

    my $before;
    ok(lives { $before = $con->handle(source => 'posts', $row) }, 'a named source string before a positional Row resolves') or diag($@);
    ref_is($before->row, $row, 'the Row is bound');

    my $after;
    ok(lives { $after = $con->handle($row, source => 'posts') }, 'the reverse order still works') or diag($@);
    ref_is($after->row, $row, 'the Row is bound in the reverse order too');

    my $object;
    ok(lives { $object = $con->handle(source => $con->source('posts'), $row) }, 'the resolved-source form still works') or diag($@);
    ref_is($object->row, $row, 'the Row is bound in the object form too');

    my $foreign  = $con->handle(source => '2024')->first;
    my $mismatch = qr/The row is from source '2024', but this handle uses source 'posts'/;
    like(dies { $con->handle(source => 'posts', $foreign) }, $mismatch, 'a mismatched Row after a named source reports the mismatch');
    like(dies { $con->handle($foreign, source => 'posts') }, $mismatch, 'the reverse order reports the same mismatch');
};

subtest named_source_resolves_a_divergent_key => sub {
    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            0 => DBIx::QuickORM::Schema::Table->new(name => 'internal_notes', db_name => '2024'),
        },
    );
    my $keyed = DBIx::QuickORM::ORM->new(
        db       => new_db(),
        schema   => $declared,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;

    my @rows = $keyed->handle(source => '0')->all;
    is(scalar(@rows), 2, "the falsey Schema key '0' works as a named source");

    like(
        dies { $keyed->handle('0') },
        qr/'0' is ambiguous in positional form/,
        'the same key positionally is reported as ambiguous',
    );
};

subtest named_source_reports_a_deferred_name => sub {
    my $restricted = DBIx::QuickORM::ORM->new(
        db          => new_db(),
        autofill    => DBIx::QuickORM::Schema::Autofill->new,
        only_tables => ['posts'],
    )->connection;

    like(
        dies { $restricted->handle(source => '2024') },
        qr/known but is not loaded; call load_tables\('2024'\)/,
        'a deferred name resolved through the connection suggests load_tables',
    );

    $restricted->load_tables('2024');
    is($restricted->handle(source => '2024')->count, 2, 'the same spelling works once loaded');
};

subtest positional_digits_are_always_limits => sub {
    is($con->handle('posts', '5')->limit, 5, 'a positional digit after a table name is the limit');

    is(scalar(() = $con->handle('posts', '2')->all), 2, 'the limit reaches the query');

    my $partial;
    my $error = dies { $partial = DBIx::QuickORM::Handle->new(connection => $con, '10') };
    like(
        $error,
        qr/'10' is ambiguous in positional form/,
        'a source-less digit-only construction is ambiguous even off the Connection entry points',
    );
    like($error, qr/Use source => '10' or limit => '10'/, 'the diagnostic names both explicit spellings');

    my $multiple = dies { $con->handle('2024', '2') };
    like($multiple, qr/'2024', '2' are ambiguous in positional form/, 'every consumed positional digit is named, not just the last');
    like($multiple, qr/Use source => '2024' and limit => '2'/,        'the diagnostic suggests the plausible reading of each value');
};

subtest named_limits_are_unambiguous => sub {
    like(
        dies { $con->handle(limit => 5) },
        qr/^No source provided/,
        'an explicitly named limit keeps the plain missing-source croak',
    );

    is($con->handle('posts', limit => 3)->limit, 3, 'a named limit works as a constructor argument');
    is($con->handle(source => 'posts', limit => 2)->limit, 2, 'named source and named limit combine');
};

done_testing;
