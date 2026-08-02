# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use File::Path qw/make_path/;
use File::Temp qw/tempdir/;

use lib 't/lib';
use DBIx::QuickORM::Test ();
use DBIx::QuickORM::Test::SQLite;

my $temp = tempdir(CLEANUP => 1);

subtest 'new owned fixture directory' => sub {
    my $test = "$temp/NewStyle.t";
    make_path("$temp/NewStyle.fixtures");

    is(
        DBIx::QuickORM::Test::_schema_prefix(__PACKAGE__, $test),
        "$temp/NewStyle.fixtures",
        'the suffixed fixture directory wins',
    );
};

subtest 'missing owned fixture directory' => sub {
    my $test = "$temp/Missing.t";

    is(
        DBIx::QuickORM::Test::_schema_prefix(__PACKAGE__, $test),
        "$temp/Missing.fixtures",
        'caller-derived lookup always uses the suffixed fixture path',
    );
};

subtest 'explicit shared fixture directory' => sub {
    is(
        DBIx::QuickORM::Test::_schema_prefix('TestSupport::ExplicitSchema', "$temp/Explicit.t"),
        TestSupport::ExplicitSchema->SCHEMA_DIR,
        'an explicit schema directory is used exactly',
    );
};

subtest 'database timing diagnostics are opt in' => sub {
    my $set = {name => 'postgresql-17.9'};

    my $events = intercept {
        local $ENV{DBIXQORM_TEST_TIMING};
        DBIx::QuickORM::Test::_report_db_timing($set, 'Pg', 1.25);
    };
    is($events, [], 'ordinary output remains silent');

    $events = intercept {
        local $ENV{DBIXQORM_TEST_TIMING} = 1;
        DBIx::QuickORM::Test::_report_db_timing($set, 'Pg', 1.25);
    };
    is(scalar(@$events), 1, 'timing mode emits one diagnostic');
    isa_ok($events->[0], ['Test2::Event::Diag']);
    is($events->[0]->message, 'DB timing: postgresql-17.9 x DBD::Pg: 1.250s', 'diagnostic identifies the set and driver');
};

subtest 'direct QuickDB cleanup is scope-bound and quiet' => sub {
    my $db = bless {destroyed => 0}, 'TestSupport::QuietDB';

    {
        my $guard = DBIx::QuickORM::Test::quiet_db_guard($db);
        is($db->{destroyed}, 0, 'the database remains available within its scope');
    }

    is($db->{destroyed}, 1, 'leaving the scope destroys the database quietly');
};

subtest 'direct SQLite test database helpers' => sub {
    my $dsn = make_sqlite_db(
        'test-support' => sub {
            my ($dbh) = @_;
            $dbh->do('CREATE TABLE example (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
            $dbh->do(q{INSERT INTO example (id, name) VALUES (1, 'ready')});
        }
    );

    like($dsn, qr/^dbi:SQLite:dbname=/, 'the helper returns a SQLite DSN');
    my $dbh = sqlite_dbh($dsn);
    is($dbh->selectrow_array('SELECT name FROM example WHERE id = 1'), 'ready', 'the initialized database can be reopened');
    ok($dbh->{RaiseError},  'helper connections enable RaiseError');
    ok(!$dbh->{PrintError}, 'helper connections disable PrintError');
    ok($dbh->disconnect,    'the reopened database disconnects cleanly');
};

done_testing;

package TestSupport::ExplicitSchema;

sub SCHEMA_DIR { "$temp/shared-fixtures" }

package TestSupport::QuietDB;

sub destroy_quietly { $_[0]->{destroyed}++; return }
