# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/cas_vol.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE docs (id INTEGER PRIMARY KEY, token TEXT, body TEXT)');
    $dbh->do('CREATE TRIGGER docs_upd AFTER UPDATE OF token ON docs BEGIN UPDATE docs SET body = \'DB:\' || NEW.token WHERE id = NEW.id; END');
    $dbh->do('CREATE TABLE notes (id INTEGER PRIMARY KEY, token TEXT, label TEXT)');
    $dbh->do('CREATE TABLE stamps (id INTEGER PRIMARY KEY, token TEXT, label TEXT)');
    $dbh->do('CREATE TRIGGER stamps_upd AFTER UPDATE OF token ON stamps BEGIN UPDATE stamps SET label = \'DB:\' || NEW.token WHERE id = NEW.id; END');
    $dbh->disconnect;
}

db casvol_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};
orm casvol_orm => sub {
    db 'casvol_db';
    schema casvol_schema => sub {
        table docs => sub {
            column id    => sub { primary_key; affinity 'numeric' };
            column token => sub { affinity 'string' };
            column body  => sub { affinity 'string'; volatile; omit };
        };
        table notes => sub {
            column id    => sub { primary_key; affinity 'numeric' };
            column token => sub { affinity 'string' };
            column label => sub { affinity 'string'; volatile };
        };
        table stamps => sub {
            column id    => sub { primary_key; affinity 'numeric' };
            column token => sub { affinity 'string' };
            column label => sub { affinity 'string'; volatile };
        };
    };
};

my $con = orm('casvol_orm')->connect;
my $h   = $con->handle('docs');

sub db_body {
    my ($id)    = @_;
    my ($value) = $con->dbh->selectrow_array("SELECT body FROM docs WHERE id = ?", undef, $id);
    return $value;
}

subtest cas_win_drops_untrusted_volatile => sub {
    $h->insert({id => 1, token => 'a'});
    my $row = $h->where({id => 1})->one;
    ok(!exists $row->stored_data->{body}, "omit volatile column starts absent from stored data");

    my $res = $h->row($row)->cas('token', {token => 'b', body => 'SENT'});
    ok($res, "cas won");

    is(db_body(1),          'DB:b', "the database trigger owns body");
    is($row->field('body'), 'DB:b', "cas win serves the real stored value, not the untrusted caller-sent value");

    my $fresh = $con->handle('docs')->all_fields->where({id => 1})->one;
    is($row->field('body'), $fresh->field('body'), "the cas-updated row agrees with a fresh fetch");
};

subtest cas_matches_update => sub {
    $h->insert({id => 2, token => 'a'});
    $h->insert({id => 3, token => 'a'});

    my $cas_row = $h->where({id => 2})->one;
    $cas_row->cas('token', {token => 'c', body => 'SENT'});

    my $upd_row = $h->where({id => 3})->one;
    $con->handle('docs')->row($upd_row)->update({token => 'c', body => 'SENT'});

    is($cas_row->field('body'), 'DB:c',                  "cas resolves the volatile column to the database value");
    is($upd_row->field('body'), 'DB:c',                  "update resolves the volatile column to the database value");
    is($cas_row->field('body'), $upd_row->field('body'), "cas and update agree on volatile handling");
};

subtest cas_win_distrusts_sent_volatile => sub {
    my $sh = $con->handle('stamps');
    $sh->insert({id => 1, token => 'a', label => 'start'});
    my $row = $sh->where({id => 1})->one;

    my $res = $sh->row($row)->cas('label', {token => 'b', label => 'CALLER'});
    ok($res, "cas won");

    ok(!exists($row->stored_data->{label}), "the caller-supplied volatile value is not trusted as stored state");
    is($row->field('label'), 'DB:b', "the trigger-computed volatile value is fetched after the cas win");

    my ($db_label) = $con->dbh->selectrow_array("SELECT label FROM stamps WHERE id = ?", undef, 1);
    is($db_label, 'DB:b', "the refreshed value matches the database");
};

subtest cas_raw_guard_keeps_proven_value => sub {
    my $nh = $con->handle('notes');
    $nh->insert({id => 2, token => 'a', label => 'guarded'});
    my $row = $nh->where({id => 2})->one;

    my $res;
    my $warns = warnings { $res = $nh->row($row)->cas('label', {token => 'b'}) };
    ok($res, "cas won");
    is($row->stored_data->{label}, 'guarded', "the untouched raw volatile guard remains stored");
};

subtest cas_raw_guard_distrusts_omitted_volatile => sub {
    $h->insert({id => 4, token => 'a', body => 'seed'});
    my $row = $h->where({id => 4})->one;
    is($row->field('body'), 'seed', "the omitted guard field was fetched into stored data");

    my $res;
    my $warns = warnings { $res = $h->row($row)->cas('body', {token => 'd'}) };
    ok($res,                               "cas won");
    ok(!exists($row->stored_data->{body}), "an omitted volatile raw guard is still distrusted after the win");
    is($row->field('body'), 'DB:d', "the omitted volatile guard lazily fetches its database-owned result");
};

done_testing;
