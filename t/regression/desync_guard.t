# Test origin: AI
use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

# Exercises desync detection and the save guard in DBIx::QuickORM::Row:
# a refresh that changes stored values underneath pending changes flags the
# affected fields, save() croaks while any flag remains (track_desync is on
# by default), and discard / force_sync / per-field update resolve it.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/desync.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE people (person_id INTEGER PRIMARY KEY, name TEXT NOT NULL, email TEXT, age INTEGER)');
    $dbh->disconnect;
}

sub db_change {
    my ($pk, %set) = @_;
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do("UPDATE people SET $_ = ? WHERE person_id = ?", undef, $set{$_}, $pk) for keys %set;
    $dbh->disconnect;
}

sub db_value {
    my ($col, $pk) = @_;
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($val) = $dbh->selectrow_array("SELECT $col FROM people WHERE person_id = ?", undef, $pk);
    $dbh->disconnect;
    return $val;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $h   = $con->handle('people');

my $column         = 'DBIx::QuickORM::Schema::Table::Column';
my $aliased_source = DBIx::QuickORM::Schema::Table->new(
    name    => 'aliased_people',
    db_name => 'people',
    columns => {
        person_id => $column->new(name => 'person_id', order   => 1,      affinity => 'numeric'),
        full_name => $column->new(name => 'full_name', db_name => 'name', order    => 2, affinity => 'string'),
        email     => $column->new(name => 'email',     order   => 3,      affinity => 'string'),
        age       => $column->new(name => 'age',       order   => 4,      affinity => 'numeric'),
    },
    primary_key => ['person_id'],
);
my $aliased_h = $con->handle($aliased_source);

sub desynced_row {
    my (%fields) = @_;
    my $row      = $h->insert({name => 'sync', email => 'sync@example.com', age => 1, %fields});
    my $pk       = $row->field('person_id');

    $row->field(name => 'mine');
    db_change($pk, name => 'theirs');
    $row->refresh;

    return ($row, $pk);
}

subtest refresh_with_pending_flags_desync => sub {
    my ($row, $pk) = desynced_row();

    ok($row->is_desynced,                 "row is flagged as desynced");
    ok($row->field_is_desynced('name'),   "the conflicted field is flagged");
    ok(!$row->field_is_desynced('email'), "untouched fields are not flagged");
    is($row->stored_field('name'),  'theirs', "stored view has the refreshed value");
    is($row->pending_field('name'), 'mine',   "pending view kept the local edit");

    like(dies { $row->save }, qr/This row is out of sync/, "save() croaks on a desynced row");
    is(db_value(name => $pk), 'theirs', "database value untouched by the failed save");
};

subtest discard_resolves_desync => sub {
    my ($row, $pk) = desynced_row();

    $row->discard;
    ok(!$row->is_desynced, "discard cleared the desync flags");
    ok(!$row->has_pending, "discard cleared the pending data");
    is($row->field('name'), 'theirs', "row now reads the refreshed value");
    ok(lives { $row->save }, "save() is a no-op after discard");
};

subtest force_sync_then_save => sub {
    my ($row, $pk) = desynced_row();

    $row->force_sync;
    ok(!$row->is_desynced, "force_sync cleared the desync flags");
    ok($row->has_pending,  "pending data is still staged");

    ok(lives { $row->save }, "save() works after force_sync");
    is(db_value(name => $pk), 'mine', "local edit overwrote the conflicting value");
};

subtest update_clears_desync_per_field => sub {
    my ($row, $pk) = desynced_row();

    ok(lives { $row->update({name => 'updated'}) }, "update() of the desynced field is an explicit overwrite");
    ok(!$row->is_desynced,                          "no desync flags remain");
    is(db_value(name => $pk), 'updated', "database has the updated value");
};

subtest update_of_other_field_still_croaks => sub {
    my ($row, $pk) = desynced_row();

    like(
        dies { $row->update({email => 'new@example.com'}) },
        qr/This row is out of sync/,
        "updating a different field croaks while another field is desynced",
    );
    is(db_value(email => $pk), 'sync@example.com', "database email unchanged");

    # Updating the conflicted field itself resolves the row.
    ok(lives { $row->update({name => 'resolved', email => 'new@example.com'}) }, "updating all desynced fields resolves the conflict");
    is(db_value(name  => $pk), 'resolved',        "name written");
    is(db_value(email => $pk), 'new@example.com', "email written");
};

subtest failed_update_does_not_arm_pending => sub {
    my ($row, $pk) = desynced_row();

    # update() of a non-desynced field must validate BEFORE staging, so a
    # croak leaves nothing armed; otherwise a later force_sync->save would
    # silently write the failed update's value.
    like(
        dies { $row->update({email => 'leak@example.com'}) },
        qr/This row is out of sync/,
        "update of a non-desynced field croaks while name is desynced",
    );
    ok(!defined $row->pending_field('email'), "the failed update did not arm email in pending");

    $row->force_sync;
    ok(lives { $row->save }, "save works after force_sync past the name desync");
    is(db_value(email => $pk), 'sync@example.com', "the failed update's email value did not leak to the database");
};

subtest update_unknown_field_croaks => sub {
    my $row = $h->insert({name => 'fields', age => 2});
    like(
        dies { $row->update({nope => 1}) },
        qr/This row does not have a 'nope' field/,
        "update() validates field names",
    );
};

subtest physical_setter_names_stage_canonical_pending_state => sub {
    my $row = $aliased_h->insert({full_name => 'sync', email => 'alias@example.com', age => 3});
    my $pk  = $row->field('person_id');

    $row->field(name => 'mine');
    is($row->pending_fields,     {full_name => 'mine'}, 'a physical setter spelling stages the ORM field name');
    is($row->field('name'),      'mine',                'a read through the physical spelling finds that pending value');
    is($row->field('full_name'), 'mine',                'the ORM spelling reads the same slot');
    is(
        [sort keys %{$row->stored_data}],
        [sort qw/person_id full_name email age/],
        'a physical-spelling read adds no stored key',
    );

    db_change($pk, name => 'theirs');
    $row->refresh;
    ok($row->field_is_desynced('full_name'), 'refresh detects desync under the ORM field name');
    is($row->stored_field('full_name'),  'theirs', 'the canonical stored view receives the database change');
    is($row->pending_field('full_name'), 'mine',   'the canonical pending view retains the local edit');
    like(dies { $row->save }, qr/This row is out of sync/, 'the aliased pending conflict blocks save');

    ok(lives { $row->update({name => 'resolved'}) }, 'an explicit physical-spelling update resolves the canonical desync');
    ok(!$row->is_desynced,                           'the physical-spelling update clears the canonical desync flag');
    is(db_value(name => $pk), 'resolved', 'the resolved value reaches the physical column');

    like(
        dies { $row->update({full_name => 'first', name => 'second'}) },
        qr/names field 'full_name' twice/,
        'one setter call rejects duplicate ORM and physical spellings',
    );
};

done_testing;
