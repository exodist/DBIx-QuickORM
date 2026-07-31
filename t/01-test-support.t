# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use File::Path qw/make_path/;
use File::Temp qw/tempdir/;

use lib 't/lib';
use DBIx::QuickORM::Test ();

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

subtest 'legacy owned fixture directory' => sub {
    my $test = "$temp/Legacy.t";
    make_path("$temp/Legacy");

    is(
        DBIx::QuickORM::Test::_schema_prefix(__PACKAGE__, $test),
        "$temp/Legacy",
        'the unsuffixed fixture directory remains a migration fallback',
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

done_testing;

package TestSupport::ExplicitSchema;

sub SCHEMA_DIR { "$temp/shared-fixtures" }
