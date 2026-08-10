# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use POSIX ();
use Scalar::Util qw/refaddr/;
use Time::HiRes ();

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::STH::Async;

{

    package Local::InvalidIterator;

    sub from_generator { }
}

{

    package Local::FalseReconnectError;
    use overload (
        'bool'   => sub { 0 },
        '""'     => sub { 'false reconnect failure' },
        fallback => 1,
    );
}

{

    package Local::UnstringifiableError;
    use overload (
        'bool'   => sub { 0 },
        '""'     => sub { die "hook error stringify exploded\n" },
        fallback => 1,
    );
}

{

    package Local::OnceStringifiable;
    use overload (
        '""' => sub {
            my $self = shift;
            die "second stringification exploded\n" if $self->{used}++;
            return $self->{value};
        },
        fallback => 1,
    );

    sub new { bless {value => $_[1], used => 0}, $_[0] }
}

{

    package Local::ReverseBindOrder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstractPlus';

    sub qorm_update {
        my $self     = shift;
        my $envelope = $self->SUPER::qorm_update(@_);
        @{$envelope->{bind}} = reverse @{$envelope->{bind}};
        return $envelope;
    }
}

my $dir       = tempdir(CLEANUP => 1);
my $file      = "$dir/hooks.sqlite";
my $dsn       = "dbi:SQLite:dbname=$file";
my $life_file = "$dir/lifecycle.log";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'one')});
    $dbh->disconnect;
}

sub record_lifecycle {
    my ($phase, $name, $context) = @_;
    open(my $fh, '>>', $life_file) or die "Could not append '$life_file': $!";
    print {$fh} join(':' => $$, $phase, $name, $context->{purpose}) . "\n";
    close($fh) or die "Could not close '$life_file': $!";
    return;
}

sub lifecycle_lines {
    return [] unless -e $life_file;
    open(my $fh, '<', $life_file) or die "Could not read '$life_file': $!";
    my @lines = <$fh>;
    close($fh) or die "Could not close '$life_file': $!";
    chomp @lines;
    return \@lines;
}

my (@query_order, @query_events, %hook_dialect);
my $db = DBIx::QuickORM::DB->new(
    dialect    => 'DBIx::QuickORM::Dialect::SQLite',
    dsn        => $dsn,
    db_name    => $file,
    attributes => {PrintError => 0},
    on_connect => [
        sub {
            my ($dbh, $context) = @_;
            record_lifecycle(connect => db => $context);
            $context->{dialect}->isa('DBIx::QuickORM::Dialect::SQLite')
                or die 'dialect was not ready';
            $hook_dialect{"connect:$context->{purpose}"} = {
                dialect     => $context->{dialect},
                dialect_dbh => refaddr($context->{dialect}->dbh),
                dbh         => refaddr($dbh),
                in_txn      => $context->{dialect}->in_txn ? 1 : 0,
            };
        },
        'PRAGMA foreign_keys = ON',
    ],
    on_disconnect => sub {
        my ($dbh, $context) = @_;
        record_lifecycle(disconnect => db => $context);
        $hook_dialect{"disconnect:$context->{purpose}"} = {
            dialect     => $context->{dialect},
            dialect_dbh => refaddr($context->{dialect}->dbh),
            dbh         => refaddr($dbh),
        };
    },
    on_query => sub {
        push @query_order  => 'db';
        push @query_events => $_[0];
    },
);

my $orm = DBIx::QuickORM::ORM->new(
    db         => $db,
    autofill   => DBIx::QuickORM::Schema::Autofill->new,
    on_connect => sub {
        my ($dbh, $context) = @_;
        record_lifecycle(connect => orm => $context);
        my ($enabled) = $dbh->selectrow_array('PRAGMA foreign_keys');
        die 'SQL connect hook did not run in order' unless $enabled;
    },
    on_disconnect => sub {
        my ($dbh, $context) = @_;
        record_lifecycle(disconnect => orm => $context);
    },
    on_query => sub { push @query_order => 'orm' },
);

subtest lifecycle_order_and_reconnect => sub {
    my $con                     = $orm->connection;
    my $initial_primary_dialect = refaddr($con->dialect);
    is(
        lifecycle_lines(),
        [
            "$$:connect:db:primary",
            "$$:connect:orm:primary",
        ],
        'DB hooks precede ORM hooks and run after dialect/SQL setup',
    );
    is(\@query_events, [], 'schema introspection and connect SQL are not query events');

    $con->reconnect;
    is(
        lifecycle_lines(),
        [
            "$$:connect:db:primary",
            "$$:connect:orm:primary",
            "$$:disconnect:db:primary",
            "$$:disconnect:orm:primary",
            "$$:connect:db:reconnect",
            "$$:connect:orm:reconnect",
        ],
        'reconnect deterministically releases the old primary then replays connect hooks',
    );
    is(
        refaddr($hook_dialect{'disconnect:primary'}->{dialect}),
        $initial_primary_dialect,
        'the primary disconnect hook receives the retained primary dialect instance',
    );

    my $primary_dbh_addr     = refaddr($con->dbh);
    my $primary_dialect_addr = refaddr($con->dialect);
    my $aside;
    $con->txn(sub {
        ok($con->dialect->in_txn, 'the primary dialect carries active transaction state');
        $aside = $con->_establish_private_dbh('aside');
        is(
            $hook_dialect{'connect:aside'}->{dialect_dbh},
            refaddr($aside),
            'the aside connect-hook dialect is bound to the private handle',
        );
        isnt(
            refaddr($hook_dialect{'connect:aside'}->{dialect}),
            $primary_dialect_addr,
            'the aside connect hook does not receive the primary dialect instance',
        );
        ok(!$hook_dialect{'connect:aside'}->{in_txn}, 'the aside dialect clone has no primary transaction residue');
        is(refaddr($con->dialect->dbh), $primary_dbh_addr, 'the Connection dialect remains bound to the primary handle');
        $con->_release_private_dbh($aside, 'aside', $$);
    });
    is(
        $hook_dialect{'disconnect:aside'}->{dialect_dbh},
        refaddr($aside),
        'the aside disconnect-hook dialect is also bound to the private handle',
    );
    is(
        [@{lifecycle_lines()}[-4 .. -1]],
        [
            "$$:connect:db:aside",
            "$$:connect:orm:aside",
            "$$:disconnect:db:aside",
            "$$:disconnect:orm:aside",
        ],
        'a private aside handle receives ordered connect and disconnect hooks',
    );

    my $before_unmanaged = lifecycle_lines();
    @query_order  = ();
    @query_events = ();
    my $unmanaged = $con->aside_dbh;
    is(
        scalar($unmanaged->selectrow_array('SELECT COUNT(*) FROM items')),
        1,
        'public aside_dbh returns a usable independent raw handle',
    );
    $unmanaged->disconnect;
    is(
        lifecycle_lines(),
        $before_unmanaged,
        'public aside_dbh runs no Connection connect or disconnect hooks',
    );
    is(\@query_events, [], 'public aside_dbh SQL runs no Connection query hooks');

    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
        local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
        local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };
        my $unread = $con->handle('items')->aside->one;
        undef $unread;
    }
    is(scalar(@query_events), 1, 'dropping an unread aside result still delivers its terminal query event');

    @query_order  = ();
    @query_events = ();
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
        local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
        local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };
        local *DBIx::QuickORM::STH::Aside::new                     = sub { die "aside construction failed\n" };
        like(
            dies {
                my $unused = $con->handle('items')->aside->one;
            },
            qr/aside construction failed/,
            'an aside statement-construction failure is propagated',
        );
    }
    is(
        [@{lifecycle_lines()}[-4 .. -1]],
        [
            "$$:connect:db:aside",
            "$$:connect:orm:aside",
            "$$:disconnect:db:aside",
            "$$:disconnect:orm:aside",
        ],
        'aside construction failure releases its private handle through disconnect hooks',
    );
    is(scalar(@query_events), 1, 'aside construction failure completes the query observation');
    like(
        $query_events[0]->{error},
        qr/aside construction failed/,
        'aside construction failure is reported to query observers',
    );

    @query_order  = ();
    @query_events = ();
    my @cleanup_warnings;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
        local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
        local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub {
            warn "driver cleanup detail\n";
            return 1;
        };
        local *DBIx::QuickORM::STH::Async::new = sub { die "async construction failed\n" };
        local $SIG{__WARN__} = sub { push @cleanup_warnings => @_ };
        like(
            dies {
                my $unused = $con->handle('items')->async->one;
            },
            qr/async construction failed/,
            'an async statement-construction failure is propagated',
        );
    }
    is(scalar(@cleanup_warnings), 1, 'statement cleanup reports driver warnings through one controlled diagnostic');
    like(
        $cleanup_warnings[0],
        qr/Failed to clean up async statement.*database driver warning: driver cleanup detail/,
        'the controlled cleanup diagnostic retains the driver warning text',
    );
    is(scalar(@query_events), 1, 'async construction failure completes the query observation');
    like(
        $query_events[0]->{error},
        qr/async construction failed/,
        'async construction failure is reported to query observers',
    );

    @query_order  = ();
    @query_events = ();
    my $before_fatal_cleanup = scalar @{lifecycle_lines()};
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
        local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
        local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub {
            warn "fatal driver cleanup detail\n";
            return 1;
        };
        local *DBIx::QuickORM::STH::Aside::new = sub { die "fatal-warning aside construction failed\n" };
        local $SIG{__WARN__} = sub { die "fatal warning: $_[0]" };
        like(
            dies {
                my $unused = $con->handle('items')->aside->one;
            },
            qr/fatal-warning aside construction failed/,
            'a fatal cleanup-warning handler cannot replace an aside construction failure',
        );
    }
    is(
        [@{lifecycle_lines()}[$before_fatal_cleanup .. $before_fatal_cleanup + 3]],
        [
            "$$:connect:db:aside",
            "$$:connect:orm:aside",
            "$$:disconnect:db:aside",
            "$$:disconnect:orm:aside",
        ],
        'fatal cleanup-warning handling does not interrupt owned aside-handle release',
    );
    is(scalar(@query_events), 1, 'fatal cleanup-warning handling still completes the query observation');
    like(
        $query_events[0]->{error},
        qr/fatal-warning aside construction failed/,
        'fatal cleanup-warning handling preserves the observed primary error',
    );
};

subtest synchronous_query_events => sub {
    my $con = $orm->connection;
    $con->add_query_hook(sub {
        push @query_order => 'failing';
        die 'observer exploded';
    });
    $con->add_query_hook(sub { push @query_order => 'last' });

    @query_order  = ();
    @query_events = ();
    my @warnings;
    my $row;
    {
        local $SIG{__WARN__} = sub { push @warnings => $_[0] };
        $row = $con->handle('items')->where({id => 1})->one;
    }

    is($row->field('name'), 'one',                     'a failing query observer does not replace the result');
    is(\@query_order,       [qw/db orm failing last/], 'query callbacks retain DB, ORM, and append order');
    like(\@warnings, [qr/on_query hook 3 .*observer exploded/], 'observer failure warns with its list position');

    @query_order  = ();
    @query_events = ();
    my ($fatal_row, $fatal_error);
    {
        local $SIG{__WARN__} = sub { die "fatal warning: $_[0]" };
        $fatal_error = dies {
            $fatal_row = $con->handle('items')->where({id => 1})->one;
        };
    }
    is($fatal_error,              undef,                     'a fatal warning handler cannot promote an observer diagnostic');
    is($fatal_row->field('name'), 'one',                     'a successful query retains its result under a fatal warning handler');
    is(\@query_order,             [qw/db orm failing last/], 'a fatal warning handler does not skip later query hooks');

    my $event = $query_events[0];
    is(
        [sort keys %$event],
        [sort qw/statement binds duration source connection pid error/],
        'query event has the exact public fields',
    );
    is($event->{statement}, D(), 'event contains the generated statement');
    is($event->{binds},     [1], 'event bind values retain driver order');
    ok($event->{duration} >= 0, 'event contains nonnegative executor duration');
    ref_is($event->{source},     $con->handle('items')->source, 'event contains the parent query source');
    ref_is($event->{connection}, $con,                          'event contains the parent Connection');
    is($event->{pid},   $$,    'synchronous execution records the current pid');
    is($event->{error}, undef, 'successful execution records no error');

    my $timing = $con->_begin_query_event;
    $con->_pause_query_event($timing);
    Time::HiRes::sleep(0.05);
    $con->_resume_query_event($timing);
    $con->_pause_query_event($timing);
    my $timing_metadata = $con->_query_event_metadata(
        $timing,
        {statement => 'SELECT timing', bind => []},
    );
    ok(
        $timing_metadata->{duration} < 0.03,
        'deferred timing excludes caller delay while result collection is paused',
    );

    @query_order  = ();
    @query_events = ();
    is(
        scalar($con->dbh_call(selectrow_array => 'SELECT COUNT(*) FROM items')),
        1,
        'raw dbh_call remains usable',
    );
    $con->txn(sub { });
    is(\@query_events, [], 'raw DBI and transaction-control work remain outside query hooks');

    @query_order  = ();
    @query_events = ();
    $con->dbh->do('DROP TABLE items');
    my $error;
    {
        local $SIG{__WARN__} = sub { die "fatal warning: $_[0]" };
        $error = dies { $con->handle('items')->one };
    }
    isa_ok($error, ['DBIx::QuickORM::Exception::DB'], 'database error is classified before observers run');
    ref_is($query_events[0]->{error}, $error, 'observer receives the exact propagated exception');
    is(\@query_order, [qw/db orm failing last/], 'all observers run for an error');
    $con->dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $con->dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'one')});
};

sub observation_orm {
    my (@hooks) = @_;
    return DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            dsn     => $dsn,
            db_name => $file,
        ),
        cache    => 0,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
        @hooks ? (on_query => [@hooks]) : (),
    );
}

subtest query_bind_observations_follow_parameter_order => sub {
    my @events;
    my $con     = observation_orm(sub { push @events => $_[0] })->connection;
    my $builder = Local::ReverseBindOrder->new;

    $con->handle('items')->sql_builder($builder)->where({id => 1})->update({name => 'sync-bind-order'});
    is(scalar(@events),     1,                      'the synchronous update emits one query event');
    is($events[0]->{binds}, ['sync-bind-order', 1], 'synchronous observations follow SQL placeholder order');

    @events = ();
    my $sth = $con->handle('items')->sql_builder($builder)->where({id => 1})->forked->update({name => 'one'});
    $sth->result;
    is(scalar(@events),     1,          'the collected forked update emits one parent event');
    is($events[0]->{binds}, ['one', 1], 'fork-relayed observations retain SQL placeholder order');

    $con->disconnect;
};

subtest unstringifiable_observer_failure => sub {
    my @order;
    my $exploding = bless({}, 'Local::UnstringifiableError');
    my $con       = observation_orm(
        sub { push @order => 'first' },
        sub { push @order => 'exploding'; die $exploding },
        sub { push @order => 'last' },
    )->connection;

    my (@warnings, $row);
    {
        local $SIG{__WARN__} = sub { push @warnings => $_[0] };
        $row = $con->handle('items')->where({id => 1})->one;
    }

    is($row->field('name'), 'one',                      'an observer failure that cannot be stringified does not replace the query result');
    is(\@order,             [qw/first exploding last/], 'later observers still run after an unstringifiable observer failure');
    like(
        \@warnings,
        [qr/on_query hook 2 .*failed: Exception could not be stringified: hook error stringify exploded/],
        'the observer failure warns with the contained fallback diagnostic',
    );
    $con->disconnect;
};

subtest stateful_bind_stringification => sub {
    my $plain_con = observation_orm()->connection;
    my $plain_row = $plain_con->handle('items')->where({name => Local::OnceStringifiable->new('one')})->one;
    is($plain_row->field('id'), 1, 'an unobserved query accepts a bind value that stringifies exactly once');

    my @events;
    my $observed_con = observation_orm(sub { push @events => $_[0] })->connection;
    my $observed_row = $observed_con->handle('items')->where({name => Local::OnceStringifiable->new('one')})->one;

    is($observed_row->field('id'), 1,     'observation does not change the outcome of the same query');
    is(scalar(@events),            1,     'the observed query delivers exactly one event');
    is($events[0]->{error},        undef, 'the observed query records no error');
    like(
        $events[0]->{binds},
        [qr/^Bind value could not be stringified: second stringification exploded/],
        'an unrepresentable bind value is reported as contained diagnostic text',
    );

    $plain_con->disconnect;
    $observed_con->disconnect;
};

subtest fork_events_and_child_lifecycle => sub {
    my $con = $orm->connection;

    @query_order  = ();
    @query_events = ();
    my $pending = $con->handle('items')->where({id => 1})->forked->one;
    my @warnings;
    {
        local $SIG{__WARN__} = sub { push @warnings => $_[0] };
        is($pending->field('name'), 'one', 'forked result materializes normally');
    }
    is(scalar(@warnings), 1, 'one parent-side observer warning was emitted');
    like($warnings[0], qr/observer exploded/, 'parent-side observer failures remain warnings');
    is(\@query_order, [qw/db orm failing last/], 'fork callbacks run once in the parent');
    my $event = $query_events[0];
    isnt($event->{pid}, $$, 'fork event records the child executor pid');
    ref_is($event->{connection}, $con,                          'fork event restores the parent Connection object');
    ref_is($event->{source},     $con->handle('items')->source, 'fork event restores the parent source object');

    my $child_pid = $event->{pid};
    my $lines     = lifecycle_lines();
    ok(
        scalar(grep { $_ eq "$child_pid:connect:db:fork" } @$lines),
        'fork child runs its DB connect hook',
    );
    ok(
        scalar(grep { $_ eq "$child_pid:disconnect:orm:fork" } @$lines),
        'fork child deterministically runs its disconnect hook',
    );

    my $row = $con->handle('items')->by_id(1);
    @query_order  = ();
    @query_events = ();
    @warnings     = ();
    {
        local $SIG{__WARN__} = sub { push @warnings => $_[0] };
        my $write = $con->handle($row)->forked->update({name => 'updated'});
        ok($write->DOES('DBIx::QuickORM::Role::Async'), 'forked write returns a deferred handle');
    }
    my @observer_warnings = grep { m/observer exploded/ } @warnings;
    is(scalar(@observer_warnings), 1, 'the uncollected write reports its parent-side observer failure once');
    like($observer_warnings[0], qr/observer exploded/, 'the uncollected write describes its parent-side observer failure');
    is(scalar(@query_events), 1, 'uncollected forked write fires when its finalizer obtains the result');
    isnt($query_events[0]->{pid}, $$, 'uncollected write retains its child executor pid');

    $con->dbh->do('DROP TABLE items');
    @query_order  = ();
    @query_events = ();
    my $failed = $con->handle('items')->forked->one;
    my $error;
    @warnings = ();
    {
        local $SIG{__WARN__} = sub { push @warnings => $_[0] };
        $error = dies { $failed->field('name') };
    }
    @observer_warnings = grep { m/observer exploded/ } @warnings;
    is(scalar(@observer_warnings), 1, 'the failed fork reports its parent-side observer failure once');
    like($observer_warnings[0], qr/observer exploded/, 'the failed fork describes its parent-side observer failure');
    isa_ok($error, ['DBIx::QuickORM::Exception::DB'], 'forked database error is reconstructed in the parent');
    ref_is($query_events[0]->{error}, $error, 'fork error event sees the exact reconstructed exception');
    isnt($query_events[0]->{pid}, $$, 'fork error event retains the child executor pid');
    $con->dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $con->dbh->do(q{INSERT INTO items (id, name) VALUES (1, 'updated')});
};

subtest inherited_primary_is_not_disconnected_in_child => sub {
    my $con    = $orm->connection;
    my $before = lifecycle_lines();
    my $pid    = fork // die "Could not fork: $!";
    unless ($pid) {
        $con->disconnect;
        POSIX::_exit(0);
    }
    waitpid($pid, 0);
    is(lifecycle_lines(), $before, 'forked copy does not run disconnect hooks for the parent handle');
    ok($con->dbh->ping, 'parent database handle remains usable');
};

subtest hook_failures_and_no_hook_fast_path => sub {
    my @caller_hooks = (sub { });
    my $copied_db    = DBIx::QuickORM::DB->new(
        dialect  => 'DBIx::QuickORM::Dialect::SQLite',
        dsn      => $dsn,
        db_name  => $file,
        on_query => \@caller_hooks,
    );
    push @caller_hooks => sub { };
    is(
        scalar(@{$copied_db->on_query}),
        1,
        'direct hook configuration copies a caller-owned array',
    );

    # The definition-side readers copy the way the Connection's already do, so
    # nothing a caller (or a hook holding the DB definition) does to a returned
    # list can change what later Connections inherit.
    my $copied_orm = DBIx::QuickORM::ORM->new(
        db         => $copied_db,
        autofill   => DBIx::QuickORM::Schema::Autofill->new,
        on_connect => sub { },
        on_query   => sub { },
    );
    for my $owner ([DB => $copied_db], [ORM => $copied_orm]) {
        my ($label, $object) = @$owner;
        for my $name (qw/on_connect on_disconnect on_query/) {
            my $before = scalar @{$object->$name};
            push @{$object->$name} => sub { die 'injected' };
            is(scalar(@{$object->$name}), $before, "$label $name hands out a copy, not the live list");
        }
    }

    like(
        dies {
            DBIx::QuickORM::DB->new(
                dialect  => 'DBIx::QuickORM::Dialect::SQLite',
                dsn      => $dsn,
                db_name  => $file,
                on_query => 'SELECT 1',
            );
        },
        qr/on_query hook entries must be a coderef/,
        'query hook lists reject SQL strings',
    );
    like(
        dies {
            DBIx::QuickORM::DB->new(
                dialect    => 'DBIx::QuickORM::Dialect::SQLite',
                dsn        => $dsn,
                db_name    => $file,
                on_connect => {},
            );
        },
        qr/on_connect hook entries must be a nonempty SQL string or coderef/,
        'lifecycle hook lists reject unsupported entries',
    );

    my $failed_dbh;
    my $bad_db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            return $failed_dbh = DBI->connect(
                $dsn,
                '',
                '',
                {RaiseError => 1, PrintError => 0},
            );
        },
        on_connect => sub { die 'connect hook exploded' },
    );
    my $bad_orm = DBIx::QuickORM::ORM->new(
        db       => $bad_db,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );
    like(
        dies { $bad_orm->connect },
        qr/on_connect hook 1 .*connect hook exploded/,
        'connect failure identifies the ordered hook entry',
    );
    ok(!$failed_dbh->{Active}, 'failed connect hook closes the unusable handle');

    my @initialization_lifecycle;
    my $initialization_orm = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect       => 'DBIx::QuickORM::Dialect::SQLite',
            dsn           => $dsn,
            db_name       => $file,
            on_connect    => sub { push @initialization_lifecycle => 'connect' },
            on_disconnect => sub { push @initialization_lifecycle => 'disconnect' },
        ),
        autofill               => DBIx::QuickORM::Schema::Autofill->new,
        default_iterator_class => 'Local::InvalidIterator',
    );
    like(
        dies { $initialization_orm->connection },
        qr/must implement DBIx::QuickORM::Role::Iterator/,
        'configured Iterator validation fails during Connection initialization',
    );
    is(
        \@initialization_lifecycle,
        [qw/connect disconnect/],
        'failure after on_connect releases the handle through on_disconnect',
    );

    my $fail_reconnect = 0;
    my $retry_orm      = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            db_name => $file,
            connect => sub {
                die "replacement connection failed\n" if $fail_reconnect;
                return DBI->connect(
                    $dsn,
                    '',
                    '',
                    {RaiseError => 1, PrintError => 0},
                );
            },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );
    my $retry_con = $retry_orm->connection;
    my $retry_row = $retry_con->handle('items')->by_id(1);
    $fail_reconnect = 1;
    like(
        dies { $retry_con->reconnect },
        qr/replacement connection failed/,
        'reconnect propagates failure to establish the replacement handle',
    );
    like(
        dies { $retry_con->dbh },
        qr/unavailable because reconnect failed.*replacement connection failed/s,
        'later use diagnoses the failed reconnect instead of returning an absent handle',
    );
    like(
        dies { $retry_row->refresh },
        qr/unavailable because reconnect failed.*replacement connection failed/s,
        'a retained Row reports the failed reconnect instead of a missing-dialect error',
    );
    $fail_reconnect = 0;
    ok(lives { $retry_con->reconnect }, 'a later successful reconnect recovers the Connection');
    ok($retry_con->dbh->ping,           'the recovered Connection has a live handle');

    my $false_error = bless({}, 'Local::FalseReconnectError');
    my $throw_false = 0;
    my $false_orm   = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            db_name => $file,
            connect => sub {
                die $false_error if $throw_false;
                return DBI->connect(
                    $dsn,
                    '',
                    '',
                    {RaiseError => 1, PrintError => 0},
                );
            },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );
    my $false_con = $false_orm->connection;
    $throw_false = 1;
    my ($false_ok, $false_thrown);
    {
        local $@;
        $false_ok = eval {
            $false_con->reconnect;
            1;
        };
        $false_thrown = $@;
    }
    ok(!$false_ok, 'reconnect fails for a false-overloaded exception');
    ref_is(
        $false_thrown,
        $false_error,
        'reconnect propagates the exact false-overloaded exception',
    );
    like(
        dies { $false_con->dbh },
        qr/unavailable because reconnect failed: false reconnect failure/,
        'a false-overloaded reconnect exception still quarantines the Connection',
    );
    $throw_false = 0;
    ok(lives { $false_con->reconnect }, 'explicit reconnect recovers from a false-overloaded failure');

    my ($guard_con, $guard_error, $guard_dbh_live, $guard_release_active, $guard_old_dbh_live, $guard_handle);
    my %guard_release_errors;
    my $guard_orm = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect       => 'DBIx::QuickORM::Dialect::SQLite',
            dsn           => $dsn,
            db_name       => $file,
            on_disconnect => sub {
                my ($dbh) = @_;
                return unless $guard_release_active;
                $guard_old_dbh_live = $dbh->ping ? 1 : 0;
                $guard_handle       = $guard_con->handle('items');

                my %operations = (
                    dbh        => sub { $guard_con->dbh },
                    query      => sub { $guard_con->handle('items')->one },
                    reconnect  => sub { $guard_con->reconnect },
                    disconnect => sub { $guard_con->disconnect },
                );
                for my $name (sort keys %operations) {
                    my $ok;
                    {
                        local $@;
                        $ok = eval {
                            $operations{$name}->();
                            1;
                        };
                        $guard_release_errors{$name} = $@;
                    }
                    die "$name unexpectedly succeeded inside reconnect release hook"
                        if $ok;
                }
            },
            on_connect => sub {
                my ($dbh, $context) = @_;
                return unless $context->{purpose} eq 'reconnect';
                $guard_dbh_live = $dbh->ping ? 1 : 0;

                my $ok;
                {
                    local $@;
                    $ok = eval {
                        $guard_con->dbh;
                        1;
                    };
                    $guard_error = $@;
                }
                die 'Connection unexpectedly became public inside reconnect hook'
                    if $ok;
            },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );
    $guard_con            = $guard_orm->connection;
    $guard_release_active = 1;
    ok(lives { $guard_con->reconnect }, 'reconnect hooks can use their supplied DBHs during the guarded transition');
    $guard_release_active = 0;
    ok($guard_old_dbh_live, 'the supplied disconnect-hook DBH remains live during old-handle release');
    ok($guard_dbh_live,     'the supplied reconnect-hook DBH is live');
    isa_ok(
        $guard_handle,
        ['DBIx::QuickORM::Handle'],
        'pure Handle construction remains available during reconnect',
    );
    like(
        $guard_error,
        qr/unavailable while reconnect is in progress/,
        'public Connection access reports the in-progress transition accurately',
    );
    like(
        \%guard_release_errors,
        {
            dbh        => qr/unavailable while reconnect is in progress/,
            query      => qr/unavailable while reconnect is in progress/,
            reconnect  => qr/Cannot reconnect while reconnect is in progress/,
            disconnect => qr/Cannot disconnect while reconnect is in progress/,
        },
        'old-handle release rejects managed access and reconnect lifecycle re-entry',
    );

    my $disconnect_orm = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            dsn     => $dsn,
            db_name => $file,
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );
    my $disconnect_con = $disconnect_orm->connection;
    my $disconnect_row = $disconnect_con->handle('items')->by_id(1);
    my $disconnect_dbh = $disconnect_con->dbh;
    my $disconnect     = DBI::db->can('disconnect');
    {
        no warnings 'redefine';
        local *DBI::db::disconnect = sub {
            my $dbh = shift;
            die "old database handle disconnect failed\n"
                if refaddr($dbh) == refaddr($disconnect_dbh);
            return $disconnect->($dbh, @_);
        };
        like(
            dies { $disconnect_con->reconnect },
            qr/old database handle disconnect failed/,
            'reconnect propagates old-handle release failure',
        );
    }
    ok(!$disconnect_con->connected, 'release failure leaves no primary handle installed');
    is($disconnect_con->dialect, undef, 'release failure quarantines the stale dialect');
    like(
        dies { $disconnect_con->dbh },
        qr/unavailable because reconnect failed.*old database handle disconnect failed/s,
        'release failure makes the Connection unavailable with the primary error',
    );
    like(
        dies { $disconnect_row->refresh },
        qr/unavailable because reconnect failed.*old database handle disconnect failed/s,
        'release failure invalidates retained Rows before propagating',
    );
    $disconnect->($disconnect_dbh) if $disconnect_dbh->{Active};
    ok(lives { $disconnect_con->reconnect }, 'a later reconnect recovers after old-handle release failure');
    ok($disconnect_con->dbh->ping,           'the recovered Connection has a usable replacement handle');

    my ($quarantine_con, $quarantine_armed, $quarantine_release_count, $quarantine_reentry_error);
    my $quarantine_orm = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect       => 'DBIx::QuickORM::Dialect::SQLite',
            dsn           => $dsn,
            db_name       => $file,
            on_disconnect => sub {
                return unless $quarantine_armed;
                return unless ++$quarantine_release_count == 2;
                local $@;
                my $ok = eval {
                    $quarantine_con->reconnect;
                    1;
                };
                $quarantine_reentry_error = $@;
                die "reconnect unexpectedly succeeded during quarantine cleanup"
                    if $ok;
            },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );
    $quarantine_con = $quarantine_orm->connection;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_cleanup_reconnected_schema = sub {
            die "replacement schema cleanup failed\n";
        };
        $quarantine_armed = 1;
        like(
            dies { $quarantine_con->reconnect },
            qr/replacement schema cleanup failed/,
            'a failed replacement-schema cleanup retains its primary error',
        );
        $quarantine_armed = 0;
    }
    like(
        $quarantine_reentry_error,
        qr/Cannot reconnect while reconnect is in progress/,
        'replacement-handle release remains guarded against reconnect re-entry',
    );
    ok(lives { $quarantine_con->reconnect }, 'the quarantined Connection remains explicitly retryable');

    my (@surviving_private_hooks, $surviving_private_context);
    my $surviving_private_con = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect       => 'DBIx::QuickORM::Dialect::SQLite',
            dsn           => $dsn,
            db_name       => $file,
            on_disconnect => sub {
                my ($dbh, $context) = @_;
                return unless $context->{purpose} eq 'aside';
                push @surviving_private_hooks => 'aside';
                $surviving_private_context = {
                    dialect     => $context->{dialect},
                    dialect_dbh => refaddr($context->{dialect}->dbh),
                    dbh         => refaddr($dbh),
                };
            },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    my $surviving_private         = $surviving_private_con->_establish_private_dbh('aside');
    my $surviving_primary_dialect = refaddr($surviving_private_con->dialect);
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_cleanup_reconnected_schema = sub {
            die "replacement schema cleanup failed with a surviving aside\n";
        };
        like(
            dies { $surviving_private_con->reconnect },
            qr/replacement schema cleanup failed with a surviving aside/,
            'a replacement failure quarantines the primary while an aside survives',
        );
    }
    is($surviving_private_con->dialect, undef, 'the failed reconnect removes the primary dialect');
    ok(
        lives { $surviving_private_con->_release_private_dbh($surviving_private, 'aside', $$) },
        'a surviving aside still releases through its disconnect hooks',
    );
    is(\@surviving_private_hooks, ['aside'], 'the surviving aside runs its disconnect hook exactly once');
    is(
        $surviving_private_context->{dialect_dbh},
        refaddr($surviving_private),
        'the surviving aside disconnect context is bound to its private handle',
    );
    isnt(
        refaddr($surviving_private_context->{dialect}),
        $surviving_primary_dialect,
        'the surviving aside disconnect context receives a fresh clone',
    );

    my @released;
    my $release_orm = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect       => 'DBIx::QuickORM::Dialect::SQLite',
            dsn           => $dsn,
            db_name       => $file,
            on_disconnect => [
                sub { die 'disconnect hook exploded' },
                sub { push @released => 'continued' },
            ],
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    );
    my $release_con = $release_orm->connection;
    my @warnings;
    {
        local $SIG{__WARN__} = sub { push @warnings => $_[0] };
        $release_con->disconnect;
    }
    like(\@warnings, [qr/on_disconnect hook 1 .*disconnect hook exploded/], 'disconnect hook failure warns');
    is(\@released, ['continued'], 'disconnect continues through later hooks');
    ok(!$release_con->connected, 'actual disconnect still occurs');

    my @fatal_released;
    my $fatal_release_con = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect       => 'DBIx::QuickORM::Dialect::SQLite',
            dsn           => $dsn,
            db_name       => $file,
            on_disconnect => [
                sub { die 'fatal disconnect hook exploded' },
                sub { push @fatal_released => $_[1]->{purpose} },
            ],
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    my $private = $fatal_release_con->_establish_private_dbh('aside');
    {
        local $SIG{__WARN__} = sub { die "fatal warning: $_[0]" };
        ok(
            lives { $fatal_release_con->_release_private_dbh($private, 'aside', $$) },
            'a fatal warning handler cannot interrupt private-handle release',
        );
        ok(
            lives { $fatal_release_con->disconnect },
            'a fatal warning handler cannot interrupt primary-handle release',
        );
    }
    is(\@fatal_released, [qw/aside primary/], 'fatal warning handling does not skip later disconnect hooks');
    ok(!$private->{Active},            'private-handle cleanup still reaches DBI disconnect');
    ok(!$fatal_release_con->connected, 'primary-handle cleanup still reaches DBI disconnect');

    my @inactive;
    my $inactive_con = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect       => 'DBIx::QuickORM::Dialect::SQLite',
            dsn           => $dsn,
            db_name       => $file,
            on_disconnect => sub { push @inactive => 'called' },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    $inactive_con->dbh->disconnect;
    $inactive_con->disconnect;
    is(\@inactive, [], 'an already-inactive handle does not run disconnect hooks');

    my $plain = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            dsn     => $dsn,
            db_name => $file,
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    is($plain->_begin_query_event, undef, 'hook-free path allocates no observation or timer state');
    like(
        dies { $plain->add_query_hook() },
        qr/add_query_hook.*requires one coderef/,
        'programmatic query-hook append requires one callback',
    );
    like(
        dies { $plain->add_query_hook('SELECT 1') },
        qr/add_query_hook.*requires one coderef/,
        'programmatic query-hook append rejects SQL',
    );

    my @snapshot_order;
    my $added;
    $plain->add_query_hook(sub {
        push @snapshot_order => 'first';
        return if $added++;
        $plain->add_query_hook(sub { push @snapshot_order => 'later' });
    });
    my $exposed = $plain->on_query;
    push @$exposed => 'not a callback';

    $plain->handle('items')->first;
    is(\@snapshot_order, ['first'], 'a hook appended during delivery waits for the next event');
    @snapshot_order = ();
    $plain->handle('items')->first;
    is(\@snapshot_order,            [qw/first later/], 'the appended hook participates in later events');
    is(scalar(@{$plain->on_query}), 2,                 'mutating an accessor result cannot bypass hook validation');

    my @other_events;
    my $other_con = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            dsn     => $dsn,
            db_name => $file,
        ),
        cache    => 0,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
        on_query => sub { push @other_events => 'other' },
    )->connection;

    my @recursive;
    my $recursive_con;
    $recursive_con = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            dsn     => $dsn,
            db_name => $file,
        ),
        cache    => 0,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
        on_query => sub {
            push @recursive => 'outer';
            my $nested = $recursive_con->handle('items')->where({id => 1})->one;
            is($nested->field('name'), D(), 'a query hook may issue a nested query');
            $other_con->handle('items')->where({id => 1})->one;
        },
    )->connection;
    $recursive_con->handle('items')->where({id => 1})->one;
    is(
        \@recursive,
        ['outer'],
        'a same-Connection query issued by a query hook emits no recursive event',
    );
    is(\@other_events, ['other'], 'another Connection remains observable during query-hook delivery');

    @recursive    = ();
    @other_events = ();
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
        local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
        local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };

        my $pending = $recursive_con->handle('items')->where({id => 1})->async->one;
        my $row     = $pending->row;
        is($row->field('name'), D(), 'native async query returns its Row after terminal observer delivery');
    }
    is(
        \@recursive,
        ['outer'],
        'native async query delivery releases its slot before the non-recursive nested query',
    );
    is(\@other_events, ['other'], 'native async hook delivery still observes work on another Connection');
};

{

    package My::HookTest::BuildPlugin;
    use parent 'DBIx::QuickORM::Plugin';
    $INC{'My/HookTest/BuildPlugin.pm'} = __FILE__;

    sub munge {
        my $self = shift;
        my ($frame) = @_;
        return unless $frame->{building} eq 'ORM';
        push @{$frame->{meta}->{on_connect} //= []} => sub {
            push @My::HookTest::DSL::ORDER => 'plugin';
        };
        return;
    }
}

{

    package My::HookTest::DSL;
    use DBIx::QuickORM;

    our @ORDER;

    db hook_db => sub {
        dialect 'SQLite';
        dsn $dsn;
        db_name $file;
        on_connect sub { push @ORDER => 'db-one' };
        on_connect [sub { push @ORDER => 'db-two' }];
    };

    orm hook_orm => sub {
        plugin '+My::HookTest::BuildPlugin';
        db 'hook_db';
        autofill;
        on_connect sub { push @ORDER => 'orm' };
    };
}

subtest dsl_quick_and_plugin_configuration => sub {
    @My::HookTest::DSL::ORDER = ();
    my $dsl_con = My::HookTest::DSL->can('orm')->('hook_orm')->connection;
    is(
        \@My::HookTest::DSL::ORDER,
        [qw/db-one db-two orm plugin/],
        'repeated DSL and build-time plugin contributions append in effective order',
    );

    my $before   = [@My::HookTest::DSL::ORDER];
    my $composed = ref($dsl_con)->P({marker => sub { 'composed' }});
    is($composed->marker, 'composed', 'runtime class composition remains available');
    is(
        \@My::HookTest::DSL::ORDER,
        $before,
        'ad-hoc runtime plugin activation does not replay lifecycle hooks',
    );
    is(
        scalar(@{$dsl_con->orm->on_connect}),
        2,
        'effective Connection hook composition does not mutate ORM metadata',
    );

    my @quick;
    my $quick_con = DBIx::QuickORM->quick(
        credentials   => {dsn => $dsn},
        on_connect    => sub { push @quick => 'connect' },
        on_disconnect => sub { push @quick => 'disconnect' },
        on_query      => sub { push @quick => 'query' },
    );
    is(\@quick, ['connect'], 'quick() accepts lifecycle hook configuration');
    $quick_con->handle('items')->one;
    is(\@quick, [qw/connect query/], 'quick() query hook observes generated SQL');
    $quick_con->disconnect;
    is(\@quick, [qw/connect query disconnect/], 'quick() disconnect hook runs');

    my ($probe_connects, @probe_hooks);
    my $probe_con = DBIx::QuickORM->quick(
        connect => sub {
            $probe_connects++;
            return DBI->connect(
                $dsn,
                '',
                '',
                {RaiseError => 1, PrintError => 0},
            );
        },
        on_connect => sub { push @probe_hooks => 'managed' },
    );
    is($probe_connects, 2,           'connect callback provides one probe and one managed handle');
    is(\@probe_hooks,   ['managed'], 'dialect-detection probe does not run lifecycle hooks');
    $probe_con->disconnect;
};

{

    package My::HookTest::Dialect;

    sub new { bless {result => $_[1], error => $_[2], ready => $_[3] // 1}, $_[0] }

    sub async_supported        { 1 }
    sub async_cancel_supported { 1 }
    sub async_ready            { $_[0]->{ready} }
    sub async_cancel           { 1 }

    sub async_result {
        my $self = shift;
        die $self->{error} if $self->{error};
        return $self->{result};
    }

    sub _dbi_call {
        my $self   = shift;
        my %params = @_;
        my $method = $params{method};
        return $params{target}->$method(@{$params{args} // []});
    }
}

{

    package My::HookTest::Connection;

    sub new                 { bless {dialect => $_[1], events => [], cleared => 0}, $_[0] }
    sub dialect             { $_[0]->{dialect} }
    sub clear_async         { $_[0]->{cleared}++ }
    sub _assert_row_scope   { 1 }
    sub _pause_query_event  { return }
    sub _resume_query_event { return }

    sub _finish_query_event {
        my $self = shift;
        my ($observation, %params) = @_;
        push @{$self->{events}} => $params{error};
        return;
    }
}

{

    package My::HookTest::Handle;
    sub new { bless {}, shift }
}

sub fake_async {
    my (%params) = @_;
    my $dialect = My::HookTest::Dialect->new(
        $params{result},
        $params{error},
        $params{ready},
    );
    my $connection = My::HookTest::Connection->new($dialect);
    my $native     = bless({}, 'My::HookTest::Handle');
    my $async      = DBIx::QuickORM::STH::Async->new(
        connection        => $connection,
        source            => $native,
        row_source        => $native,
        row_identity      => 1,
        dbh               => $native,
        sth               => $native,
        sql               => {statement => 'SELECT 1', bind => []},
        query_observation => {started   => 1},
    );
    return ($async, $connection);
}

subtest deferred_event_terminal_paths => sub {
    my ($success, $success_con) = fake_async(result => 7);
    is($success->result,       7,  'fake deferred result is collected');
    is($success_con->{events}, [], 'deferred success waits for statement finalization');
    is($success->result,       7,  'cached result remains available');
    is($success_con->{events}, [], 'cached result does not fire before finalization');
    $success->set_done;
    is($success_con->{events}, [undef], 'deferred success fires once after releasing its async slot');
    $success->set_done;
    is($success_con->{events}, [undef], 'repeated finalization does not fire again');

    my $sentinel = bless({}, 'My::HookTest::Error');
    my ($failed, $failed_con) = fake_async(error => $sentinel);
    ref_is(dies { $failed->result },   $sentinel, 'deferred error retains exact identity');
    ref_is($failed_con->{events}->[0], $sentinel, 'deferred event sees the exact error first');

    my ($cancelled, $cancelled_con) = fake_async(ready => 0);
    $cancelled->cancel;
    is($cancelled_con->{events}, [], 'explicit cancellation with no result produces no event');

    my ($invalidated, $invalidated_con) = fake_async(result => 9);
    $invalidated->mark_invalidated;
    $invalidated->finalize_invalidated;
    is($invalidated_con->{events}, [], 'reconnect invalidation with no result produces no event');
};

done_testing;
