# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';

use constant HAVE_DBD_MYSQL => eval { require DBD::MariaDB; 1 } || eval { require DBD::mysql; 1 };

BEGIN {
    skip_all 'DBD::MariaDB or DBD::mysql is required for this test'
        unless HAVE_DBD_MYSQL;
}

# Trigger discovery is best-effort: an installation whose trigger catalog cannot
# be read reports no triggers rather than failing introspection. That failure
# repeats on every schema build, so it must be described once per connection and
# never left to the driver's own repeated reporting.

use DBIx::QuickORM::Dialect::MySQL;

{

    package Local::TriggerCatalog::DBH;

    sub new { bless {PrintError => 1}, shift }

    sub selectall_arrayref {
        my $self = shift;
        push @{$self->{queries}} => {print_error => $self->{PrintError}};
        die "DBD::mysql::db selectall_arrayref failed: Table 'mysql.event' doesn't exist\n";
    }

    package Local::TriggerCatalog::QuietDBH;

    sub new { bless {PrintError => 1}, shift }

    sub errstr { $_[0]->{errstr} }

    # A driver whose RaiseError is disabled does not die: it returns nothing and
    # records the failure in its own error state.
    sub selectall_arrayref {
        my $self = shift;
        push @{$self->{queries}} => {print_error => $self->{PrintError}};
        $self->{errstr} = "Table 'mysql.event' doesn't exist";
        return undef;
    }

    package Local::TriggerCatalog::Dialect;
    use parent 'DBIx::QuickORM::Dialect::MySQL';

    # Skip live server-vendor detection; only trigger-catalog behavior is under
    # test here.
    sub init { }
}

my $dbh     = Local::TriggerCatalog::DBH->new;
my $dialect = Local::TriggerCatalog::Dialect->new(dbh => $dbh, db_name => 'testdb');

my @rounds;
for my $round (1 .. 3) {
    my $warnings = warnings { is([$dialect->triggers_for_table('widgets')], [], "round $round reports no triggers") };
    push @rounds => $warnings;

    # Each cache clear makes the next schema build ask the database again.
    $dialect->clear_schema_cache;
}

is(scalar(@{$rounds[0]}), 1, "the failure warns exactly once");
like($rounds[0]->[0], qr/Could not read the trigger catalog for database 'testdb'/, "the warning names the database");
like($rounds[0]->[0], qr/mysql\.event/,                                             "and carries the driver's own failure");
like($rounds[0]->[0], qr/write mutation/,                                           "and says what the caller loses");

is(scalar(@{$rounds[1]}), 0, "a later build after a cache clear does not warn again");
is(scalar(@{$rounds[2]}), 0, "nor any build after that");

is(scalar(@{$dbh->{queries}}),                     3,         "each cleared cache really did re-query");
is([map { $_->{print_error} } @{$dbh->{queries}}], [1, 1, 1], "the configured driver reporting mode is left untouched");
is($dbh->{PrintError},                             1,         "and remains unchanged afterward");

subtest a_driver_that_only_sets_its_error_state => sub {
    my $quiet   = Local::TriggerCatalog::QuietDBH->new;
    my $dialect = Local::TriggerCatalog::Dialect->new(dbh => $quiet, db_name => 'quietdb');

    my $warnings = warnings { is([$dialect->triggers_for_table('widgets')], [], "reports no triggers") };
    is(scalar(@$warnings), 1, "a failure the driver did not raise is still described exactly once");
    like($warnings->[0], qr/Could not read the trigger catalog for database 'quietdb'/, "the warning names the database");
    like($warnings->[0], qr/mysql\.event/,                                              "and carries the driver's own error state");

    $dialect->clear_schema_cache;
    my $again = warnings { $dialect->triggers_for_table('widgets') };
    is(scalar(@$again),      0, "and only once per connection");
    is($quiet->{PrintError}, 1, "the driver keeps its configured reporting mode afterward");
};

done_testing;
