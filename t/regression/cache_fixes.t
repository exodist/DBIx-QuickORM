# Test origin: AI
use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/refaddr weaken/;

# Exercise product-level composite identity and weak facade retention.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/cache.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

my $sep = chr(31);

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE pairs (k1 TEXT NOT NULL, k2 TEXT NOT NULL, val TEXT, PRIMARY KEY (k1, k2))');
    $dbh->do('CREATE TABLE solo (solo_id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $h   = $con->handle('pairs');

subtest composite_keys_with_separator_and_backslash => sub {
    my $row_a = $h->insert({k1 => "a${sep}b",  k2 => "c",        val => 'A'});
    my $row_b = $h->insert({k1 => "a",         k2 => "b${sep}c", val => 'B'});
    my $row_c = $h->insert({k1 => "x\\",       k2 => "${sep}y",  val => 'C'});
    my $row_d = $h->insert({k1 => "x\\${sep}", k2 => "y",        val => 'D'});

    ref_is($h->by_id({k1 => "a${sep}b",  k2 => "c"})->row_identity,        $row_a->row_identity, "row A found under its own key");
    ref_is($h->by_id({k1 => "a",         k2 => "b${sep}c"})->row_identity, $row_b->row_identity, "row B found under its own key");
    ref_is($h->by_id({k1 => "x\\",       k2 => "${sep}y"})->row_identity,  $row_c->row_identity, "row C found under its own key");
    ref_is($h->by_id({k1 => "x\\${sep}", k2 => "y"})->row_identity,        $row_d->row_identity, "row D found under its own key");
};

subtest dead_facades_are_not_retained => sub {
    my $sh   = $con->handle('solo');
    my $row  = $sh->insert({name => 'collectible'});
    my $id   = $row->field('solo_id');
    my $addr = refaddr($row);
    my $weak = $row;
    weaken($weak);
    undef $row;

    ok(!$weak, 'dropping the facade releases it');
    my $fresh = $sh->by_id($id);
    isnt(refaddr($fresh), $addr, 'a later query creates a fresh facade');
};

done_testing;
