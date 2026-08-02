# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

# A literal source carries no fields, primary key, or row class, so no write
# through it can be correct. Writes must be rejected before any SQL is built or
# sent, exactly like joins and derived Handles.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/literal-writes.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE t (id INTEGER PRIMARY KEY, n TEXT)');
    $dbh->do(q{INSERT INTO t (id, n) VALUES (1, 'one'), (2, 'two')});
    $dbh->disconnect;
}

my @events;
my $con = DBIx::QuickORM->quick(
    credentials => {dsn => $dsn},
    on_query    => sub { push @events => $_[0]->{statement} },
);

my $literal = $con->source(\'t');

subtest not_writable => sub {
    is($literal->is_writable, 0, "a literal source is not writable");
};

subtest writes_are_rejected_before_sql => sub {
    my %args = (
        update => [{n => 'ZAPPED'}],
        delete => [],
        insert => [{id => 3, n => 'three'}],
        upsert => [{id => 1, n => 'one-b'}],
        cas    => [{id => 1, n => 'one'}, {n => 'one-b'}],
    );

    for my $op (sort keys %args) {
        @events = ();
        like(
            dies { $con->handle($literal)->$op(@{$args{$op}}) },
            qr/Cannot use \Q$op\E\(\) through a non-writable source/,
            "$op() through a literal source croaks",
        );
        is(\@events, [], "$op() issued no query");
    }

    my $dbh  = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my $rows = $dbh->selectall_arrayref('SELECT id, n FROM t ORDER BY id');
    $dbh->disconnect;
    is($rows, [[1, 'one'], [2, 'two']], "the database is unchanged");
};

subtest reads_still_work => sub {
    @events = ();
    my @rows = $con->handle($literal)->data_only->all;
    is(scalar(@rows),   2, "reading through a literal source still works");
    is(scalar(@events), 1, "the read issued exactly one query");
};

done_testing;
