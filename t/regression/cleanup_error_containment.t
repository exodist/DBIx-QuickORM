# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

# Cleanup paths diagnose a failure they cannot act on. Building that diagnostic
# must not itself throw, so a caught error is converted through the safe
# stringifier before it reaches the warning text.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::STH::Aside;
use DBIx::QuickORM::STH::Async;

{

    package My::UnprintableError;

    use overload '""' => sub { die "this error cannot be stringified\n" }, fallback => 0;

    sub new { bless {}, shift }
}

{

    package My::BrokenHandle;

    sub new { bless {Active => 1}, shift }

    sub disconnect { die My::UnprintableError->new }
    sub finish     { die My::UnprintableError->new }
}

{

    package My::DeferredError;

    sub new { bless {}, shift }
}

{

    package My::EventRecorder;

    sub new { bless {events => []}, shift }

    sub events { $_[0]->{events} }

    sub _finish_query_event {
        my $self = shift;
        my ($observation, %params) = @_;
        push @{$self->{events}} => \%params;
        return;
    }
}

{

    package My::CleanupAsyncSTH;

    use parent 'DBIx::QuickORM::STH::Async';

    sub clear { die My::UnprintableError->new }
}

{

    package My::ReconnectConnection;

    use parent 'DBIx::QuickORM::Connection';

    our @RELEASE_ERRORS;

    sub _release_dbh {
        my $self = shift;
        die shift(@RELEASE_ERRORS) if @RELEASE_ERRORS;
        return $self->SUPER::_release_dbh(@_);
    }
}

{

    package My::InitFailureConnection;

    our @ISA = ('My::ReconnectConnection');

    sub _initialize_connected_state { die "connected-state initialization failed\n" }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/cleanup.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE t (id INTEGER PRIMARY KEY)');
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn});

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

subtest failed_connect_cleanup => sub {
    my ($warnings, $ok, $error) = warnings_from(sub { $con->_cleanup_failed_dbh(My::BrokenHandle->new, 'primary') });

    ok($ok, "cleanup after a failed connect did not throw") or note $error;
    is(scalar(@$warnings), 1, "exactly one warning was emitted");
    like($warnings->[0], qr/Failed to disconnect unusable primary database handle/, "the warning names the cleanup");
    like($warnings->[0], qr/could not be stringified/,                              "the unprintable error was contained");
};

subtest private_handle_release => sub {
    my ($warnings, $ok, $error) = warnings_from(sub { $con->_release_private_dbh(My::BrokenHandle->new, 'aside', $$) });

    ok($ok, "releasing a private handle did not throw") or note $error;
    is(scalar(@$warnings), 1, "exactly one warning was emitted");
    like($warnings->[0], qr/Failed to disconnect aside database handle/, "the warning names the handle");
    like($warnings->[0], qr/could not be stringified/,                   "the unprintable error was contained");
};

subtest aside_statement_cleanup => sub {
    my %state = (
        DBIx::QuickORM::STH::Aside->STH        => My::BrokenHandle->new,
        DBIx::QuickORM::STH::Aside->CONNECTION => $con,
        DBIx::QuickORM::STH::Aside->OWNER_PID  => $$,
        DBIx::QuickORM::STH::Aside->DONE       => 1,
    );
    my $aside = bless \%state, 'DBIx::QuickORM::STH::Aside';

    my ($warnings, $ok, $error) = warnings_from(sub { $aside->clear });

    ok($ok, "clearing an aside statement did not throw") or note $error;
    is(scalar(@$warnings), 1, "exactly one warning was emitted");
    like($warnings->[0], qr/Failed to finish an aside statement during cleanup/, "the warning names the cleanup");
    like($warnings->[0], qr/could not be stringified/,                           "the unprintable error was contained");
};

subtest failing_on_ready_still_releases_the_private_handle => sub {
    my @lifecycle;
    my $hooked = DBIx::QuickORM->quick(
        credentials   => {dsn => $dsn},
        on_connect    => sub { push @lifecycle => "connect:$_[1]->{purpose}" },
        on_disconnect => sub { push @lifecycle => "disconnect:$_[1]->{purpose}" },
    );

    my $sources = DBIx::QuickORM::Connection->PRIVATE_DIALECT_SOURCES;
    my $private = $hooked->_establish_private_dbh('aside');
    is(scalar(keys %{$hooked->{$sources}}), 1, "the private handle registered a dialect source");

    my $aside = bless {
        DBIx::QuickORM::STH::Aside->CONNECTION => $hooked,
        DBIx::QuickORM::STH::Aside->DBH        => $private,
        DBIx::QuickORM::STH::Aside->STH        => $private->prepare('SELECT 1'),
        DBIx::QuickORM::STH::Aside->OWNER_PID  => $$,
        DBIx::QuickORM::STH::Aside->GOT_RESULT => 1,
        DBIx::QuickORM::STH::Aside->ON_READY   => sub { die "on_ready sentinel\n" },
    } => 'DBIx::QuickORM::STH::Aside';

    my ($warnings, $ok, $error) = warnings_from(sub { $aside->set_done });

    ok(!$ok, "the on_ready failure still reaches the caller");
    is($error,             "on_ready sentinel\n", "the original callback error is unchanged");
    is(scalar(@$warnings), 0,                     "cleanup after the failed callback was silent");
    ok($aside->done, "the handle is finished, so destruction does not retry it");
    is(scalar(keys %{$hooked->{$sources}}), 0, "the failed statement released its private dialect source");
    is(
        \@lifecycle,
        ['connect:primary', 'connect:aside', 'disconnect:aside'],
        "the private handle ran its disconnect hooks exactly once",
    );
    ok(!$private->{Active}, "the private handle was disconnected");

    $hooked->disconnect;
};

subtest async_deferred_error_survives_cleanup_failure => sub {
    my $recorder = My::EventRecorder->new;
    my $sth      = bless {
        DBIx::QuickORM::STH::Async->CONNECTION        => $recorder,
        DBIx::QuickORM::STH::Async->QUERY_OBSERVATION => {id => 1},
    } => 'My::CleanupAsyncSTH';

    my $deferred = My::DeferredError->new;
    my ($warnings, $ok, $error) = warnings_from(sub { $sth->_throw_deferred_error($deferred, 'result', 1) });

    ok(!$ok, "the deferred error was still thrown");
    ref_is($error, $deferred, "the original deferred query error was not replaced by a stringification failure");
    is(scalar(@{$recorder->events}), 1, "the terminal query event was still delivered");
    ref_is($recorder->events->[0]->{error}, $deferred, "the query event carries the real error");
    is(scalar(@$warnings), 1, "exactly one warning was emitted");
    like($warnings->[0], qr/Failed to clear an asynchronous statement after result failure/, "the warning names the cleanup");
    like($warnings->[0], qr/could not be stringified/,                                       "the unprintable error was contained");
};

subtest reconnect_preserves_the_primary_release_failure => sub {
    my $reconnecting = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    bless $reconnecting, 'My::ReconnectConnection';

    local @My::ReconnectConnection::RELEASE_ERRORS = ("primary handle release failed\n", My::UnprintableError->new);
    my ($warnings, $ok, $error) = warnings_from(sub { $reconnecting->reconnect });

    ok(!$ok, "reconnect failed");
    is($error, "primary handle release failed\n", "the primary release failure reached the caller unchanged");
    like(
        join('' => @$warnings),
        qr/Failed to release replacement database handle after reconnect failed.*could not be stringified/s,
        "the unprintable replacement-cleanup error was contained in a warning",
    );
};

subtest connection_init_failure_cleanup => sub {
    local @My::ReconnectConnection::RELEASE_ERRORS = (My::UnprintableError->new);
    my ($warnings, $ok, $error) = warnings_from(
        sub {
            My::InitFailureConnection->new(orm => $con->orm);
        },
    );

    ok(!$ok, "construction failed");
    is($error, "connected-state initialization failed\n", "the original construction failure reached the caller");
    like(
        join('' => @$warnings),
        qr/Failed to release primary database handle after Connection initialization failed.*could not be stringified/s,
        "the unprintable cleanup error was contained in a warning",
    );
};

subtest deferred_statement_construction_cleanup => sub {
    my $handle = $con->handle('t');
    my ($warnings, $ok, $error) = warnings_from(
        sub {
            $handle->_cleanup_deferred_construction_failure(
                My::BrokenHandle->new,
                My::BrokenHandle->new,
                undef,
                {DBIx::QuickORM::Handle->SOURCE => $handle->source},
                "construction failed\n",
                'aside',
            );
        },
    );

    ok($ok, "cleaning up a failed deferred construction did not throw") or note $error;
    like(
        join('' => @$warnings),
        qr/Failed to clean up aside statement after construction failure/,
        "the warning names the cleanup",
    );
    like(join('' => @$warnings), qr/could not be stringified/, "the unprintable error was contained");
};

done_testing;
