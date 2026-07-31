# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Table;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/schema_key_empty.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

# SQLite is the only supported flavor that accepts an unnamed relation;
# PostgreSQL, MySQL, MariaDB, and DuckDB all reject the DDL outright.
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE posts (id INTEGER PRIMARY KEY, body TEXT)');
    $dbh->do('CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT)');
    $dbh->do('CREATE TABLE "" (id INTEGER PRIMARY KEY, note TEXT)');
    $dbh->disconnect;
}

sub new_table {
    my ($name, $db_name) = @_;
    return DBIx::QuickORM::Schema::Table->new(name => $name, db_name => $db_name);
}

sub connect_orm {
    my (@args) = @_;
    return DBIx::QuickORM->quick(
        connect => sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) },
        @args,
    );
}

subtest empty_key_is_rejected_at_declaration => sub {
    like(
        dies {
            DBIx::QuickORM::Schema->new(tables => {'' => new_table('alpha', 'alpha')});
        },
        qr/A Schema key must be a nonempty string/,
        'Schema construction rejects an empty-string key',
    );

    my $schema = DBIx::QuickORM::Schema->new(tables => {posts => new_table('posts', 'posts')});
    like(
        dies { $schema->add_table('' => new_table('alpha', 'alpha')) },
        qr/A Schema key must be a nonempty string/,
        'add_table rejects an empty-string key',
    );

    like(
        dies { $schema->_install_table('' => new_table('alpha', 'alpha')) },
        qr/A Schema key must be a nonempty string/,
        'the installation seam rejects an empty-string key',
    );

    my $error;
    my $count = warns {
        $error = dies { $schema->add_table(undef, new_table('alpha', 'alpha')) }
    };
    like($error, qr/A Schema key and Table are required/, 'add_table rejects a missing key');
    is($count, 0, 'the rejection is warning-free');

    like(
        dies { $schema->add_table(undef, undef) },
        qr/A Schema key and Table are required/,
        'add_table with nothing at all is rejected instead of installing an empty key',
    );
    is($schema->maybe_table(''), undef, 'no declaration was installed under the empty key');
};

subtest falsey_key_still_lives => sub {
    my $schema;
    ok(
        lives { $schema = DBIx::QuickORM::Schema->new(tables => {0 => new_table('internal', 'zero_things')}) },
        'a digit-only falsey key is still a valid Schema key',
    ) or return;

    ok($schema->maybe_table('0'), "key '0' is a loaded declaration");

    ok(
        lives { $schema->add_table('00' => new_table('other', 'other_things')) },
        'another falsey-looking key still adds',
    );
};

subtest autofill_rejects_an_unnamed_relation => sub {
    like(
        dies { connect_orm() },
        qr/empty name.+only_tables/s,
        'eager autofill croaks and names only_tables as the escape',
    );

    my $con;
    ok(
        lives { $con = connect_orm(only_tables => ['posts']) },
        'only_tables really is an escape: the unnamed relation is excluded',
    ) or return;

    is([sort map { $_->name } $con->schema->tables], ['posts'], 'only the selected relation loaded');
    ok(lives { $con->load_tables('posts') }, 'reloading a named relation is unaffected');

    ok(lives { $con->load_all }, 'load_all completes on a restricted schema instead of croaking forever') or diag($@);
    is([sort map { $_->name } $con->schema->tables], ['notes', 'posts'], 'load_all loaded the remaining named relations');
    is($con->schema->maybe_table(''),                undef,              'nothing was installed under the empty key');
    ok(!$con->schema->restricted, 'the schema is unrestricted afterwards');

    my $patterned;
    ok(lives { $patterned = connect_orm(only_tables => ['posts']) }, 'a second restricted connection is fine')                   or return;
    ok(lives { $patterned->load_tables(qr/^/) },                     'a pattern that would match the unnamed relation skips it') or diag($@);
    is([sort map { $_->name } $patterned->schema->tables], ['notes', 'posts'], 'the pattern loaded only the named relations');
};

done_testing;
