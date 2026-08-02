# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/refaddr/;

# Recovery before a retry reports failure by returning the exact caught value,
# so the callers must test it for definedness rather than truth: a foreign
# exception that is boolean-false must still stop the retry helper. The
# diagnostics along the way must not stringify a foreign error outside the safe
# stringifier either.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::Connection;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::Exception::DB;

package Local::Retry::FalseError {
    use overload 'bool' => sub { 0 }, '""' => sub { 'recovery exploded (false)' }, fallback => 1;

    sub new { bless {}, $_[0] }
}

package Local::Retry::UnprintableError {
    use overload '""' => sub { die "this exception cannot be stringified\n" }, fallback => 0;

    sub new { bless {}, $_[0] }
}

package Local::Retry::Connection {
    use parent 'DBIx::QuickORM::Connection';

    our $RECONNECT_ERROR;
    our $RECONNECT_QUIET;

    sub reconnect {
        my $self = shift;
        die $RECONNECT_ERROR if defined $RECONNECT_ERROR;
        return 1             if $RECONNECT_QUIET;
        return $self->SUPER::reconnect(@_);
    }
}

package Local::Retry::BadPing {
    sub new  { bless {}, $_[0] }
    sub ping { die Local::Retry::UnprintableError->new }
}

package Local::Retry::BadStateHandle {
    sub new   { bless {}, $_[0] }
    sub boom  { die "driver call failed\n" }
    sub state { die Local::Retry::UnprintableError->new }
    sub err   { return 0 }
}

package Local::Retry::UnclassifiableDialect {
    use parent 'DBIx::QuickORM::Dialect::SQLite';

    sub db_exception { die Local::Retry::UnprintableError->new }
}

package main;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/retry.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE widgets (widget_id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->disconnect;
}

sub connection {
    my $connection = DBIx::QuickORM->quick(credentials => {dsn => $dsn, attrs => {PrintError => 0}});
    return bless $connection, 'Local::Retry::Connection';
}

sub connection_lost_error {
    return DBIx::QuickORM::Exception::DB->new(
        message  => 'server closed the connection unexpectedly',
        category => 'connection_lost',
    );
}

sub warnings_from {
    my ($code) = @_;
    my @warnings;
    my $ok;
    {
        local $SIG{__WARN__} = sub { push @warnings => $_[0] };
        $ok = eval { $code->(); 1 };
    }
    my $error = $@;
    return (\@warnings, $ok, $error);
}

subtest auto_retry_stops_on_a_false_recovery_error => sub {
    my $con      = connection();
    my $trigger  = connection_lost_error();
    my $recovery = Local::Retry::FalseError->new;
    local $Local::Retry::Connection::RECONNECT_ERROR = $recovery;

    my $attempts = 0;
    my ($warnings, $ok, $error) = warnings_from(
        sub {
            $con->auto_retry(
                {count => 1, retry_if => sub { 1 }},
                sub { $attempts++; die $trigger },
            );
        },
    );

    ok(!$ok, 'auto_retry failed');
    is($attempts, 1, 'the callback was not replayed after recovery failed');
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    is(
        [map { refaddr($_) } @{$error->errors}],
        [refaddr($trigger), refaddr($recovery)],
        'trigger and false recovery error are both retained exactly',
    );
    is(scalar(@$warnings), 0, 'no retry warning was emitted');
};

subtest auto_retry_txn_stops_on_a_false_recovery_error => sub {
    my $con      = connection();
    my $trigger  = connection_lost_error();
    my $recovery = Local::Retry::FalseError->new;
    local $Local::Retry::Connection::RECONNECT_ERROR = $recovery;

    my $attempts = 0;
    my ($warnings, $ok, $error) = warnings_from(
        sub {
            $con->auto_retry_txn(
                count    => 1,
                retry_if => sub { 1 },
                action   => sub { $attempts++; die $trigger },
            );
        },
    );

    ok(!$ok, 'auto_retry_txn failed');
    is($attempts, 1, 'the transaction body was not replayed after recovery failed');
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    is(
        [map { refaddr($_) } @{$error->errors}],
        [refaddr($trigger), refaddr($recovery)],
        'trigger and false recovery error are both retained exactly',
    );
    is(scalar(@$warnings), 0, 'no retry warning was emitted');
};

subtest unstringifiable_ping_failure_is_contained => sub {
    my $con = connection();
    local $Local::Retry::Connection::RECONNECT_QUIET = 1;
    $con->{dbh} = Local::Retry::BadPing->new;

    my $result;
    my ($warnings, $ok, $error) = warnings_from(sub { $result = $con->_recover_for_retry('a plain trigger') });

    ok($ok, 'the health check did not throw') or note $error;
    is($result,            undef, 'recovery succeeded after the failed health check');
    is(scalar(@$warnings), 1,     'exactly one warning was emitted');
    like($warnings->[0], qr/Connection ping failed while preparing a retry/, 'the warning names the health check');
    like($warnings->[0], qr/could not be stringified/,                       'the unprintable ping error was contained');
};

subtest unstringifiable_classification_failure_is_contained => sub {
    my $con     = connection();
    my $dialect = Local::Retry::UnclassifiableDialect->new(dbh => $con->dbh, db_name => 'retry');

    my ($warnings, $ok, $error) = warnings_from(sub { $dialect->throw_db_exception("original driver error\n") });

    ok(!$ok, 'the original driver error was still thrown');
    is($error,             "original driver error\n", 'classification failure did not replace the original error');
    is(scalar(@$warnings), 1,                         'exactly one warning was emitted');
    like($warnings->[0], qr/Failed to classify database error, propagating the original/, 'the warning names the failure');
    like($warnings->[0], qr/could not be stringified/,                                    'the unprintable error was contained');
};

subtest unstringifiable_metadata_capture_failure_is_contained => sub {
    my $con     = connection();
    my $dialect = DBIx::QuickORM::Dialect::SQLite->new(dbh => $con->dbh, db_name => 'retry');

    my ($warnings, $ok, $error) = warnings_from(
        sub {
            $dialect->_dbi_call(
                target => Local::Retry::BadStateHandle->new,
                method => 'boom',
            );
        },
    );

    ok(!$ok, 'the original driver error was still thrown');
    is($error,             "driver call failed\n", 'metadata capture failure did not replace the original error');
    is(scalar(@$warnings), 1,                      'exactly one warning was emitted');
    like($warnings->[0], qr/Failed to capture database error metadata, propagating the original/, 'the warning names the failure');
    like($warnings->[0], qr/could not be stringified/,                                            'the unprintable error was contained');
};

done_testing;
