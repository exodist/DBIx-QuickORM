# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';

# Trigger discovery is best-effort on PostgreSQL too: an installation whose
# pg_catalog trigger query fails reports no triggers rather than failing
# introspection, and says so once per connection instead of discarding the
# failure and leaving the driver to print it on every schema build.

use DBIx::QuickORM::Dialect::PostgreSQL;

{

    package Local::PgTriggerCatalog::DBH;

    sub new { bless {PrintError => 1, @_[1 .. $#_]}, $_[0] }

    sub errstr { $_[0]->{errstr} }

    sub selectall_arrayref {
        my $self = shift;
        push @{$self->{queries}} => {print_error => $self->{PrintError}};

        die "DBD::Pg::db selectall_arrayref failed: permission denied for table pg_trigger\n"
            if $self->{raises};

        $self->{errstr} = 'permission denied for table pg_trigger';
        return undef;
    }

    package Local::PgTriggerCatalog::Dialect;
    use parent 'DBIx::QuickORM::Dialect::PostgreSQL';

    # The catalog query's schema list normally comes from a live probe; only
    # trigger-catalog failure handling is under test here.
    sub _search_path_schemas { ['public'] }

    package Local::PgTriggerCatalog::View;

    sub new               { bless {}, $_[0] }
    sub is_view           { 1 }
    sub source_db_moniker { 'widgets' }
}

for my $case (['a driver that dies', 1], ['a driver that only sets its error state', 0]) {
    my ($name, $raises) = @$case;

    subtest $name => sub {
        my $dbh     = Local::PgTriggerCatalog::DBH->new(raises => $raises);
        my $dialect = Local::PgTriggerCatalog::Dialect->new(dbh => $dbh, db_name => 'pgdb');

        my $warnings = warnings { is([$dialect->triggers_for_table('widgets')], [], 'reports no triggers') };
        is(scalar(@$warnings), 1, 'the failure warns exactly once');
        like($warnings->[0], qr/Could not read the trigger catalog for database 'pgdb'/, 'the warning names the database');
        like($warnings->[0], qr/pg_trigger/,                                             "and carries the driver's own failure");
        ok(
            !$dialect->source_affected_count_trustworthy(Local::PgTriggerCatalog::View->new),
            'a view count is conservative when trigger metadata is unavailable',
        );

        $dialect->clear_schema_cache;
        my $again = warnings { $dialect->triggers_for_table('widgets') };
        is(scalar(@$again), 0, 'a later build after a cache clear does not warn again');

        is(scalar(@{$dbh->{queries}}),                     2,      'the cleared cache really did re-query');
        is([map { $_->{print_error} } @{$dbh->{queries}}], [1, 1], 'the configured driver reporting mode is left untouched');
        is($dbh->{PrintError},                             1,      'and remains unchanged afterward');
    };
}

done_testing;
