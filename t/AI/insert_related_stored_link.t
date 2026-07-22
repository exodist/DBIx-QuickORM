use Test2::V0 '!meta', '!pass';
use DBI ();
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::LinkValue;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $DEFLATIONS = 0;

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? "inflated:$params{value}" : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        $DEFLATIONS++;
        return defined($params{value}) ? "deflated:$params{value}" : undef;
    }

    sub qorm_affinity   { 'string' }
    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        return !defined($left) && !defined($right) unless defined($left) && defined($right);
        return $left eq $right;
    }
}

use DBIx::QuickORM;
use DBIx::QuickORM::Connection::Rows;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/insert-related.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('PRAGMA foreign_keys = OFF');
    $dbh->do('CREATE TABLE parents (id INTEGER PRIMARY KEY, code TEXT UNIQUE)');
    $dbh->do('CREATE TABLE children (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parents(id), name TEXT)');
    $dbh->do('CREATE TABLE typed_children (id INTEGER PRIMARY KEY, parent_code TEXT REFERENCES parents(code), name TEXT)');
    $dbh->do(q{INSERT INTO parents (id, code) VALUES (2, 'raw-key'), (3, NULL)});
    $dbh->disconnect;
}

db related_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub {
        my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
        $dbh->do('PRAGMA foreign_keys = OFF');
        return $dbh;
    };
};

orm related_orm => sub {
    db 'related_db';
    autofill;
    schema related_schema => sub {
        table parents => sub {
            column code => sub { type 'My::LinkValue' };
        };
        table typed_children => sub {
            column parent_code => sub { type 'My::LinkValue' };
        };
    };
};

my $con          = orm('related_orm')->connect;
my $parents      = $con->schema->table('parents');
my $children     = $parents->resolve_link(table => 'children');
my $typed_child  = $parents->resolve_link(table => 'typed_children');
my $child_handle = $con->handle('children');

subtest unstored_parent_writes_no_orphan_without_fk_enforcement => sub {
    is($con->dbh->selectrow_array('PRAGMA foreign_keys'), 0, "foreign-key enforcement is disabled");
    $child_handle->insert({id => 90, parent_id => 900, name => 'proof'});
    is($child_handle->where({parent_id => 900})->count, 1, "the database accepts a direct orphan");

    my $ghost = $con->handle('parents')->vivify({id => 901, code => 'ghost'});
    my $error = dies { $ghost->insert_related($children, {id => 91, name => 'orphan'}) };
    like($error, qr/not in storage/,                                      "an unstored parent croaks");
    like($error, qr/insert it or call insert_or_save\(\) before linking/, "the croak explains how to store the endpoint first");
    is($child_handle->where({parent_id => 901})->count, 0, "no orphan was written for the unstored parent");
};

subtest pending_raw_link_change_croaks => sub {
    my $parent = $con->handle('parents')->insert({id => 1, code => 'one'});
    $parent->raw_field(id => 101);

    my $error = dies { $parent->insert_related($children, {id => 1, name => 'raw'}) };
    like($error, qr/pending raw value or SQL literal for link field 'id'/, "a pending raw linking value croaks");
    like($error, qr/save or discard it before linking/,                    "the croak explains how to resolve the pending value");
    is($child_handle->where({parent_id => 101})->count, 0, "no child was wired to the pending raw key");
    $parent->discard;
};

subtest pending_literal_link_change_croaks => sub {
    my $parent = $con->by_id(parents => 1);
    $parent->literal_field(id => 'id + 200');

    my $error = dies { $parent->insert_related($children, {id => 2, name => 'literal'}) };
    like($error, qr/pending raw value or SQL literal for link field 'id'/, "a pending literal linking value croaks");
    is($child_handle->where({parent_id => 201})->count, 0, "no child was wired to the pending literal key");
    $parent->discard;
};

subtest stored_parent_wires_normally => sub {
    my $parent = $con->by_id(parents => 1);
    my $child  = $parent->insert_related($children, {id => 3, name => 'normal'});

    is($child->raw_stored_field('parent_id'),         1, "the child received the parent's stored key");
    is($child_handle->where({parent_id => 1})->count, 1, "the related row was inserted");
};

subtest typed_link_transfers_database_format => sub {
    my $parent = $con->handle('parents')->fields(['id'])->by_id(2);
    ok(!exists($parent->stored_data->{code}), "the stored link field starts unfetched");

    $My::LinkValue::DEFLATIONS = 0;
    my $child = $parent->insert_related($typed_child, {id => 1, name => 'typed'});

    is($My::LinkValue::DEFLATIONS,              0,                  "the stored link value was not deflated again");
    is($parent->field('code'),                  'inflated:raw-key', "the lazily fetched raw link retains a distinct inflated view");
    is($child->raw_stored_field('parent_code'), 'raw-key',          "the child retained the parent's raw database value");
    is(
        $con->dbh->selectrow_array('SELECT parent_code FROM typed_children WHERE id = 1'),
        'raw-key',
        "the database received the exact stored link value",
    );
};

subtest null_link_remains_sql_null => sub {
    my $parent = $con->by_id(parents => 3);
    my $child  = $parent->insert_related($typed_child, {id => 2, name => 'null'});

    is($child->raw_stored_field('parent_code'),                                           undef, "an undef stored link remains SQL NULL");
    is($con->dbh->selectrow_array('SELECT parent_code FROM typed_children WHERE id = 2'), undef, "the database stored NULL");
};

subtest detached_link_requires_fetched_field => sub {
    my $rows     = DBIx::QuickORM::Connection::Rows->new(connection => $con);
    my $detached = $rows->select(
        scope   => $con->_current_row_scope,
        source  => $parents,
        fetched => {code => 'one'},
    );

    like(
        dies { $detached->insert_related($children, {id => 4, name => 'missing key'}) },
        qr/field 'id'.*detached row snapshot did not fetch/s,
        'a missing detached relationship field croaks instead of becoming NULL',
    );
};

done_testing;
