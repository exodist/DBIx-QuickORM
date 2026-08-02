# Test origin: AI
use Test2::V0 '!meta', '!pass';

# Regression tests for DBIx::QuickORM::DB::new_dbh failure modes: a connect
# callback or DBI->connect that returns undef without throwing must croak
# with a useful message instead of crashing on the undef handle.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use File::Temp qw/tempdir/;
use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::SQLite;

my $dir = tempdir(CLEANUP => 1);

subtest happy_paths => sub {
    my $db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        dsn     => "dbi:SQLite:dbname=$dir/a.sqlite",
        name    => 'a',
    );

    my $dbh = $db->new_dbh;
    ok($dbh && $dbh->ping,          "new_dbh connects via DSN");
    ok($dbh->{RaiseError},          "RaiseError defaults on");
    ok(!$dbh->{PrintError},         "PrintError defaults off");
    ok($dbh->{AutoInactiveDestroy}, "AutoInactiveDestroy applied");

    require DBI;
    my $cb_db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        name    => 'b',
        connect => sub { DBI->connect("dbi:SQLite:dbname=$dir/b.sqlite", '', '', {RaiseError => 1}) },
    );
    ok($cb_db->new_dbh->ping, "new_dbh connects via callback");
};

subtest callback_returns_undef => sub {
    my $db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        name    => 'c',
        connect => sub { return undef },
    );

    my $err = dies { $db->new_dbh };
    like($err, qr/Could not connect to the database/, "undef from the connect callback croaks instead of crashing");
};

subtest connect_throws => sub {
    my $db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        name    => 'd',
        connect => sub { die "no database for you\n" },
    );

    my $err = dies { $db->new_dbh };
    like($err, qr/no database for you/, "exceptions from the connect attempt propagate");
};

subtest raiseerror_cannot_be_disabled => sub {
    my $err = dies {
        DBIx::QuickORM::DB->new(
            dialect    => 'DBIx::QuickORM::Dialect::SQLite',
            dsn        => "dbi:SQLite:dbname=$dir/no/such/dir/x.sqlite",
            name       => 'e',
            attributes => {RaiseError => 0, PrintError => 0},
        );
    };

    like($err, qr/requires DBI's RaiseError attribute/, "an explicit non-raising configuration is rejected");
};

subtest callback_handle_gets_default_attributes => sub {
    require DBI;
    my $db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        name    => 'attrs',
        connect => sub { DBI->connect("dbi:SQLite:dbname=$dir/attrs.sqlite", '', '', {RaiseError => 1, PrintError => 1}) },
    );

    my $dbh = $db->new_dbh;
    ok($dbh->{RaiseError},          "RaiseError remains enabled on a connect-callback handle");
    ok(!$dbh->{PrintError},         "the quiet default is copied onto a connect-callback handle");
    ok($dbh->{AutoCommit},          "AutoCommit forced onto a connect-callback handle");
    ok($dbh->{AutoInactiveDestroy}, "AutoInactiveDestroy forced onto a connect-callback handle");
};

subtest callback_cannot_supply_a_non_raising_handle => sub {
    require DBI;
    my $db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        name    => 'nonraising',
        connect => sub { DBI->connect("dbi:SQLite:dbname=$dir/nonraising.sqlite", '', '', {RaiseError => 0, PrintError => 0}) },
    );

    like(
        dies { $db->new_dbh },
        qr/requires DBI's RaiseError attribute/,
        "a callback-produced non-raising handle is rejected",
    );
};

subtest printerror_can_be_enabled_explicitly => sub {
    my $db = DBIx::QuickORM::DB->new(
        dialect    => 'DBIx::QuickORM::Dialect::SQLite',
        dsn        => "dbi:SQLite:dbname=$dir/noisy.sqlite",
        name       => 'noisy',
        attributes => {PrintError => 1},
    );

    ok($db->new_dbh->{PrintError}, "an explicit PrintError setting is honored");
};

done_testing;
