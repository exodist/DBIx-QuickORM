# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/refaddr/;

use DBIx::QuickORM;
use DBIx::QuickORM::Connection;
use DBIx::QuickORM::Exception::Aggregate;
use DBIx::QuickORM::Exception::DB;

package Local::Retry::Connection {
    use parent 'DBIx::QuickORM::Connection';

    our $RECONNECT_ERROR;

    sub reconnect {
        my $self = shift;
        $self->{retry_reconnects}++;
        die $RECONNECT_ERROR if $RECONNECT_ERROR;
        return $self->SUPER::reconnect(@_);
    }
}

package Local::Retry::ForeignError {
    sub new { bless {name => $_[1]}, $_[0] }
}

my $dir          = tempdir(CLEANUP => 1);
my $dsn          = "dbi:SQLite:dbname=$dir/retry.sqlite";
my $lock_fixture = 0;

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE widgets (widget_id INTEGER PRIMARY KEY, name TEXT UNIQUE)');
    $dbh->disconnect;
}

sub connection {
    my $connection = DBIx::QuickORM->quick(
        credentials => {
            dsn   => $dsn,
            attrs => {PrintError => 0},
        },
    );
    bless $connection, 'Local::Retry::Connection';
    $Local::Retry::Connection::RECONNECT_ERROR = undef;
    return $connection;
}

sub locked_connection {
    my $lock_dsn = "dbi:SQLite:dbname=$dir/retry-lock-" . ++$lock_fixture . '.sqlite';
    my $setup    = DBI->connect($lock_dsn, '', '', {RaiseError => 1, PrintError => 0});
    $setup->do('CREATE TABLE locked_widgets (widget_id INTEGER PRIMARY KEY, name TEXT)');
    $setup->disconnect;

    my $connection = DBIx::QuickORM->quick(
        credentials => {
            dsn   => $lock_dsn,
            attrs => {
                PrintError                       => 0,
                sqlite_use_immediate_transaction => 1,
            },
        },
        on_connect => sub { $_[0]->sqlite_busy_timeout(50) },
    );
    bless $connection, 'Local::Retry::Connection';
    my $widgets = $connection->handle('locked_widgets');

    my $holder = DBI->connect($lock_dsn, '', '', {RaiseError => 1, PrintError => 0});
    $holder->do('BEGIN IMMEDIATE TRANSACTION');
    $holder->do(q{INSERT INTO locked_widgets (widget_id, name) VALUES (99, 'held')});

    return ($connection, $widgets, $holder);
}

sub db_error {
    my ($category) = @_;
    return DBIx::QuickORM::Exception::DB->new(
        message  => "$category failure\n",
        category => $category,
    );
}

subtest generic_default_policy => sub {
    for my $category (qw/deadlock serialization_failure lock_timeout/) {
        my $connection = connection();
        my $error      = db_error($category);
        my $attempts   = 0;
        my $warnings   = warnings {
            is(
                $connection->auto_retry(1, sub { die $error unless ++$attempts > 1; return $category }),
                $category,
                "$category retry succeeds",
            );
        };
        is($attempts,         1 + 1, "$category is retried by default");
        is(scalar @$warnings, 1,     "$category emits one warning for the actual retry");
        like($warnings->[0], qr/attempt 2 of 2/, "$category warning identifies the next attempt");
    }

    for my $category (qw/connection_lost unique_violation unknown/) {
        my $connection = connection();
        my $error      = db_error($category);
        my $attempts   = 0;
        my $caught     = dies {
            $connection->auto_retry(2, sub { $attempts++; die $error })
        };
        ref_is($caught, $error, "$category final value retains identity");
        is($attempts,           1, "$category is not retried by generic default policy");
        is($error->retry_count, 0, "$category records zero actual retries");
        like($error->context, qr/policy did not approve replay/, "$category records why replay stopped");
        is($connection->{retry_reconnects} // 0, 0, "$category policy stop does not reconnect");
    }
};

subtest generic_policy_override_and_identity => sub {
    my $connection = connection();
    my $error      = db_error('connection_lost');
    my $attempts   = 0;
    my @seen;
    my $warnings = warnings {
        is(
            $connection->auto_retry(
                {
                    count    => 1,
                    retry_if => sub { push @seen => $_[0]; return 1 },
                },
                sub { die $error unless ++$attempts > 1; return 'connected' },
            ),
            'connected',
            'retry_if can authorize replay-safe connection-loss work',
        );
    };
    ref_is($seen[0], $error, 'generic retry_if receives the untouched caught value');
    is($connection->{retry_reconnects}, 1, 'approved connection loss reconnects directly');
    is(scalar @$warnings,               1, 'successful override emits one actual-retry warning');

    $connection = connection();
    $error      = db_error('lock_timeout');
    my $caught;
    $warnings = warnings {
        $caught = dies {
            $connection->auto_retry({count => 2, retry_if => sub { 0 }}, sub { die $error });
        };
    };
    ref_is($caught, $error, 'retry_if can deny a default transient category');
    is($error->retry_count, 0, 'denied replay records no retries');
    is(scalar @$warnings,   0, 'denied replay emits no retry warning');

    $connection = connection();
    my $plain = "plain callback failure\n";
    $attempts = 0;
    $warnings = warnings {
        is(
            $connection->auto_retry(
                {count => 1, retry_if => sub { is($_[0], $plain, 'plain error reaches retry_if unchanged'); return 1 }},
                sub { die $plain unless ++$attempts > 1; return 'plain recovered' },
            ),
            'plain recovered',
            'retry_if can authorize a plain replay-safe callback',
        );
    };
    is(scalar @$warnings, 1, 'approved plain replay emits one retry warning');

    $connection = connection();
    my $policy_error = Local::Retry::ForeignError->new('policy');
    $error    = db_error('lock_timeout');
    $warnings = warnings {
        $caught = dies {
            $connection->auto_retry(
                {count => 2, retry_if => sub { die $policy_error }},
                sub { die $error },
            );
        };
    };
    ref_is($caught, $policy_error, 'a retry_if exception propagates by identity');
    is($error->context,   undef, 'policy failure does not enrich the action error');
    is(scalar @$warnings, 0,     'policy failure emits no retry warning');
};

subtest generic_plain_and_foreign_exhaustion => sub {
    my $connection = connection();
    my $attempts   = 0;
    my $plain      = "plain failure\n";
    my $caught;
    my $warnings = warnings {
        $caught = dies {
            $connection->auto_retry({count => 2}, sub { $attempts++; die $plain });
        };
    };
    is($caught,           $plain, 'a plain error is rethrown unchanged without retry_if');
    is($attempts,         1,      'a plain error gets one attempt under the default policy');
    is(scalar @$warnings, 0,      'default policy stop emits no retry warning');

    $connection = connection();
    $attempts   = 0;
    my $foreign = Local::Retry::ForeignError->new('foreign exhaustion');
    $warnings = warnings {
        $caught = dies {
            $connection->auto_retry(
                {count => 1, retry_if => sub { 1 }},
                sub { $attempts++; die $foreign },
            );
        };
    };
    ref_is($caught, $foreign, 'foreign exhaustion preserves reference identity');
    is($attempts,         2, 'foreign exhaustion performs the approved retry');
    is(scalar @$warnings, 1, 'foreign exhaustion warns for its approved retry');

    $connection = connection();
    $attempts   = 0;
    $warnings   = warnings {
        $caught = dies {
            $connection->auto_retry(
                {count => 1, retry_if => sub { 1 }},
                sub { $attempts++; die $plain },
            );
        };
    };
    is($caught,           $plain, 'plain exhaustion preserves the exact scalar value');
    is($attempts,         2,      'plain exhaustion performs the approved retry');
    is(scalar @$warnings, 1,      'plain exhaustion warns for its approved retry');
};

subtest exhaustion_and_recovery_failure => sub {
    my $connection = connection();
    my $error      = db_error('lock_timeout');
    my $alias      = $error;
    my @policy_seen;
    my $warnings;
    my $caught;
    $warnings = warnings {
        $caught = dies {
            $connection->auto_retry(
                {
                    count    => 2,
                    retry_if => sub {
                        push @policy_seen => [$_[0]->retry_count, $_[0]->context];
                        return 1;
                    },
                },
                sub { die $error },
            );
        };
    };
    ref_is($caught, $error, 'exhaustion rethrows the exact native exception');
    ref_is($caught, $alias, 'aliases retain the exhausted exception identity');
    is($error->retry_count, 2,                                                   'exhaustion records actual retries, not attempts');
    is($error->context,     'auto_retry exhausted after 3 attempts (2 retries)', 'exhaustion appends readable context');
    is(\@policy_seen,       [[0, undef], [0, undef]],                            'retry_if sees no partial enrichment');
    is(scalar @$warnings,   2,                                                   'one warning is emitted per actual retry');
    like($warnings->[0], qr/attempt 2 of 3/, 'first warning identifies attempt two');
    like($warnings->[1], qr/attempt 3 of 3/, 'second warning identifies attempt three');

    $connection = connection();
    my $trigger  = db_error('connection_lost');
    my $recovery = Local::Retry::ForeignError->new('reconnect');
    $Local::Retry::Connection::RECONNECT_ERROR = $recovery;
    $caught                                    = dies {
        $connection->auto_retry(
            {count => 1, retry_if => sub { 1 }},
            sub { die $trigger },
        );
    };
    isa_ok($caught, ['DBIx::QuickORM::Exception::Aggregate']);
    is(
        [map { refaddr($_) } @{$caught->errors}],
        [refaddr($trigger), refaddr($recovery)],
        'failed recovery preserves both exact errors',
    );
    ref_is($caught->primary, $recovery, 'recovery failure is aggregate primary');
    is($caught->operation,   'reconnect', 'recovery aggregate records its operation');
    is($caught->retry_count, 0,           'failed recovery performs no retry');
    like($caught->context, qr/recovery failed/, 'failed recovery is recorded in context');
};

subtest transaction_policy_and_provenance => sub {
    for my $category (qw/deadlock serialization_failure connection_lost lock_timeout/) {
        my $connection = connection();
        my $error      = db_error($category);
        my $attempts   = 0;
        my $txn;
        my $warnings = warnings {
            $txn = $connection->auto_retry_txn(
                count  => 1,
                action => sub { die $error unless ++$attempts > 1 },
            );
        };
        ok($txn->committed, "$category transaction eventually commits");
        is($attempts,                            2,                                      "$category is retried after confirmed rollback");
        is($error->retry_count,                  0,                                      'a later success does not enrich the prior failure');
        is($connection->{retry_reconnects} // 0, $category eq 'connection_lost' ? 1 : 0, 'only connection loss reconnects directly');
        is(scalar @$warnings,                    1,                                      "$category emits one retry warning");
    }

    my $connection = connection();
    my $plain      = "plain transaction failure\n";
    my $attempts   = 0;
    my @seen;
    my $txn;
    my $warnings = warnings {
        $txn = $connection->auto_retry_txn(
            count    => 1,
            retry_if => sub { push @seen => $_[0]; return 1 },
            action   => sub { die $plain unless ++$attempts > 1 },
        );
    };
    ok($txn->committed, 'transaction retry_if can approve a plain action error');
    is(\@seen,            [$plain], 'transaction retry_if receives txn->exception rather than annotated propagation text');
    is(scalar @$warnings, 1,        'approved plain transaction replay emits one retry warning');

    $connection = connection();
    my $body         = db_error('lock_timeout');
    my $callback     = Local::Retry::ForeignError->new('callback');
    my $policy_calls = 0;
    my $caught;
    $warnings = warnings {
        $caught = dies {
            $connection->auto_retry_txn(
                count      => 2,
                retry_if   => sub { $policy_calls++; return 1 },
                on_failure => sub { die $callback },
                action     => sub { $attempts++; die $body },
            );
        };
    };
    isa_ok($caught, ['DBIx::QuickORM::Exception::Aggregate']);
    is($policy_calls, 0, 'unsafe transaction provenance is checked before retry_if');
    like($caught->context, qr/transaction provenance did not permit replay/, 'provenance stop is recorded');
    is(scalar @$warnings, 0, 'unsafe transaction provenance emits no retry warning');

    $connection = connection();
    $body       = db_error('lock_timeout');
    $attempts   = 0;
    $warnings   = warnings {
        $caught = dies {
            $connection->auto_retry_txn(count => 2, action => sub { $attempts++; die $body });
        };
    };
    ref_is($caught, $body, 'transaction exhaustion preserves native identity');
    is($attempts,          3,                                                       'transaction exhaustion performs count plus one attempts');
    is($body->retry_count, 2,                                                       'transaction exhaustion records actual retries');
    is($body->context,     'auto_retry_txn exhausted after 3 attempts (2 retries)', 'transaction exhaustion appends context');
    is(scalar @$warnings,  2,                                                       'transaction exhaustion warns for both retries');

    $connection = connection();
    my $trigger  = db_error('connection_lost');
    my $recovery = Local::Retry::ForeignError->new('transaction reconnect');
    $Local::Retry::Connection::RECONNECT_ERROR = $recovery;
    $warnings                                  = warnings {
        $caught = dies {
            $connection->auto_retry_txn(count => 1, action => sub { die $trigger });
        };
    };
    isa_ok($caught, ['DBIx::QuickORM::Exception::Aggregate']);
    is($caught->outcome, 'rolled_back', 'transaction retry recovery retains confirmed rollback outcome');
    ref_is($caught->primary, $recovery, 'transaction retry recovery failure is primary');
    is(
        [map { refaddr($_) } @{$caught->errors}],
        [refaddr($trigger), refaddr($recovery)],
        'transaction retry recovery preserves exact errors',
    );
    is(scalar @$warnings, 0, 'failed transaction recovery emits no retry warning');

    $connection = connection();
    my $committed_callback = db_error('lock_timeout');
    $warnings = warnings {
        $caught = dies {
            $connection->auto_retry_txn(
                count        => 1,
                after_commit => sub { die $committed_callback },
                action       => sub { $connection->handle('widgets')->insert({name => 'committed callback'}) },
            );
        };
    };
    ref_is($caught, $committed_callback, 'a committed callback failure preserves native identity');
    is($committed_callback->retry_count, 0, 'a committed callback failure is never retried');
    like(
        $committed_callback->context,
        qr/transaction committed; replay not applicable/,
        'retry context distinguishes a committed transaction from unsafe rollback provenance',
    );
    is(
        $connection->handle('widgets')->where({name => 'committed callback'})->count,
        1,
        'the failed post-commit callback does not hide the committed write',
    );
    is(scalar @$warnings, 0, 'committed callback failure emits no retry warning');

    $connection = connection();
    my $flat_error = db_error('lock_timeout');
    $attempts = 0;
    $warnings = warnings {
        $txn = $connection->auto_retry_txn(
            action => sub { die $flat_error unless ++$attempts > 1 },
        );
    };
    ok($txn->committed, 'the two-element action form can retry a native transient exception');
    is($attempts,         2, 'the two-element action parser reaches the retry loop');
    is(scalar @$warnings, 1, 'the two-element action form warns for its one retry');
};

subtest transaction_begin_retry_provenance => sub {
    my ($connection, $widgets, $holder) = locked_connection();
    my $action_calls = 0;
    my @warnings;
    my $released = 0;
    my $release  = sub {
        return if $released++;
        $holder->do('ROLLBACK');
        $holder->disconnect;
    };

    my ($txn, $begin_error);
    {
        local $SIG{__WARN__} = sub {
            push @warnings => @_;
            $release->();
        };
        $begin_error = dies {
            $txn = $connection->auto_retry_txn(
                count  => 1,
                action => sub {
                    $action_calls++;
                    $widgets->insert({widget_id => 1, name => 'retried'});
                    return;
                },
            );
        };
    }
    $release->();

    ok(!$begin_error,           'a lock failure before the transaction boundary is retried');
    ok($txn && $txn->committed, 'the retried transaction commits');
    is($action_calls,     1, 'the action runs only after a transaction actually begins');
    is(scalar(@warnings), 1, 'the pre-boundary replay emits one retry warning');
    like($warnings[0], qr/attempt 2 of 2/, 'the warning reports the second transaction attempt');
    my $row = $widgets->by_id(1);
    is($row ? $row->field('name') : undef, 'retried', 'the retried transaction returns its committed result');

    ($connection, $widgets, $holder) = locked_connection();
    $action_calls = 0;
    my ($seen, $caught);
    my $warnings = warnings {
        $caught = dies {
            $connection->auto_retry_txn(
                count    => 1,
                retry_if => sub { $seen = $_[0]; return 0 },
                action   => sub { $action_calls++ },
            );
        };
    };

    $holder->do('ROLLBACK');
    $holder->disconnect;

    ref_is($seen, $caught, 'retry_if receives the caught classified begin error');
    ok(
        $caught->can('transaction_never_began') && $caught->transaction_never_began,
        'the begin error records that no database transaction began',
    );
    is($action_calls,      0, 'a rejected begin retry never invokes the action');
    is(scalar(@$warnings), 0, 'a policy rejection emits no retry warning');
    like($caught->context, qr/policy did not approve replay/, 'policy can still reject the pre-boundary retry');
};

subtest nested_retry_enrichment => sub {
    my $connection = connection();
    my $error      = db_error('lock_timeout');
    my $caught;
    my $warnings = warnings {
        $caught = dies {
            $connection->auto_retry(
                1,
                sub {
                    $connection->auto_retry(1, sub { die $error });
                },
            );
        };
    };

    ref_is($caught, $error, 'nested retry layers preserve one native exception object');
    is($error->retry_count, 3, 'inner and outer retry counts accumulate');
    is(
        [split m/\n/, $error->context],
        [
            'auto_retry exhausted after 2 attempts (1 retry)',
            'auto_retry exhausted after 2 attempts (1 retry)',
            'auto_retry exhausted after 2 attempts (1 retry)',
        ],
        'nested retry context appends in propagation order',
    );
    is(scalar @$warnings, 3, 'each actual inner or outer retry emits one warning');
};

done_testing;
