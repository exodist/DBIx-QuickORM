# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/blessed refaddr/;

use DBIx::QuickORM;
use DBIx::QuickORM::Connection;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::Exception::Aggregate;
use DBIx::QuickORM::Exception::DB;

package Local::Txn::Dialect {
    use parent 'DBIx::QuickORM::Dialect::SQLite';

    our %FAIL;

    sub start_txn {
        my $self = shift;
        die $FAIL{start_txn} if exists $FAIL{start_txn};
        return $self->SUPER::start_txn(@_);
    }

    sub create_savepoint {
        my $self = shift;
        die $FAIL{create_savepoint} if exists $FAIL{create_savepoint};
        return $self->SUPER::create_savepoint(@_);
    }

    sub commit_savepoint {
        my $self = shift;
        die $FAIL{commit_savepoint} if exists $FAIL{commit_savepoint};
        return $self->SUPER::commit_savepoint(@_);
    }

    sub rollback_savepoint {
        my $self = shift;
        die $FAIL{rollback_savepoint} if exists $FAIL{rollback_savepoint};
        return $self->SUPER::rollback_savepoint(@_);
    }

    sub commit_txn {
        my $self = shift;
        die $FAIL{commit_txn} if exists $FAIL{commit_txn};
        return $self->SUPER::commit_txn(@_);
    }

    sub rollback_txn {
        my $self = shift;
        die $FAIL{rollback_txn} if exists $FAIL{rollback_txn};
        return $self->SUPER::rollback_txn(@_);
    }
}

package Local::Txn::ScopeConnection {
    use parent 'DBIx::QuickORM::Connection';

    our $SCOPE_ERROR;

    sub _push_row_scope {
        my $self = shift;
        die $SCOPE_ERROR if $SCOPE_ERROR;
        return $self->SUPER::_push_row_scope(@_);
    }
}

package Local::Txn::Error {
    sub new { bless {name => $_[1]}, $_[0] }
}

package Local::Txn::FalseError {
    use overload 'bool' => sub { 0 }, '""' => sub { 'schema cleanup exploded (false)' }, fallback => 1;

    sub new { bless {}, $_[0] }
}

package Local::Txn::UnprintableError {
    use overload '""' => sub { die "this exception cannot be stringified\n" }, fallback => 0;

    sub new { bless {}, $_[0] }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/transactions.sqlite";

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
    $connection->{dialect} = Local::Txn::Dialect->new(
        dbh     => $connection->dbh,
        db_name => 'transactions',
    );
    %Local::Txn::Dialect::FAIL = ();
    return $connection;
}

sub error_addresses {
    my ($errors) = @_;
    return [map { refaddr($_) } @$errors];
}

subtest begin_and_savepoint_operations => sub {
    my $connection = connection();
    $Local::Txn::Dialect::FAIL{start_txn} = "database is locked\n";
    my $error = dies {
        $connection->txn(sub { })
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_lock_timeout, 'begin failure is classified');
    is($error->operation, 'begin', 'begin failure records its operation');

    $connection = connection();
    $Local::Txn::Dialect::FAIL{create_savepoint} = "database is locked\n";
    my $savepoint_error;
    $connection->txn(sub {
        $savepoint_error = dies {
            $connection->txn(sub { })
        };
    });
    isa_ok($savepoint_error, ['DBIx::QuickORM::Exception::DB']);
    is($savepoint_error->operation, 'savepoint', 'savepoint creation failure records its operation');

    $connection = connection();
    $Local::Txn::Dialect::FAIL{commit_savepoint} = "database is locked\n";
    my $inner;
    $error = dies {
        $connection->txn(sub {
            $connection->txn(action => sub { $inner = shift });
        });
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    is($error->operation, 'release_savepoint', 'savepoint release failure records its operation');
    ref_is($inner->errors->[0], $error, 'release failure survives the enclosing rollback by identity');
    ok($inner->unknown, 'failed savepoint release has an unknown nested outcome');

    $connection = connection();
    my $body = Local::Txn::Error->new('savepoint body');
    $Local::Txn::Dialect::FAIL{rollback_savepoint} = "database is locked\n";
    $error = dies {
        $connection->txn(sub {
            $connection->txn(action => sub { $inner = shift; die $body });
        });
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    ref_is($inner->exception, $body, 'savepoint retains its original body exception');
    is($error->operation,               'rollback_savepoint',                           'failed savepoint rollback is aggregate primary');
    is($error->outcome,                 'unknown',                                      'failed savepoint rollback records unknown outcome');
    is(error_addresses($inner->errors), [refaddr($body), refaddr($error->errors->[1])], 'savepoint errors remain chronological');
};

subtest failed_begin_state_probe_is_reported => sub {
    my $connection      = connection();
    my $original_in_txn = Local::Txn::Dialect->can('in_txn');
    my $begin_attempted = 0;
    my ($error, $warnings);
    {
        no warnings qw/redefine once/;
        local *Local::Txn::Dialect::start_txn = sub {
            $begin_attempted = 1;
            die "database is locked\n";
        };
        local *Local::Txn::Dialect::in_txn = sub {
            my $self = shift;
            die "transaction state probe sentinel\n" if $begin_attempted;
            return $original_in_txn->($self, @_);
        };
        $warnings = warnings {
            $error = dies {
                $connection->txn(sub { })
            };
        };
    }

    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    like($error, qr/database is locked/, 'the original begin failure still surfaces');
    unlike($error, qr/transaction state probe sentinel/, 'the probe failure does not replace the begin failure');
    ok(!$error->transaction_never_began, 'an inconclusive probe does not mark the transaction as never begun');
    is(scalar(@$warnings), 1, 'the discarded state-probe failure is reported once');
    like($warnings->[0], qr/Failed to determine whether the database transaction began.*transaction state probe sentinel/, 'the warning retains the probe failure');
};

subtest root_boundary_and_recovery_failures => sub {
    my $connection = connection();
    $Local::Txn::Dialect::FAIL{commit_txn} = "database is locked\n";
    my $txn;
    my $error = dies {
        $connection->txn(action => sub { $txn = shift })
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_lock_timeout, 'commit failure is classified');
    is($error->operation, 'commit', 'commit failure records its operation');
    ok($txn->rolled_back, 'successful recovery confirms rollback');
    ref_is($txn->errors->[0], $error, 'the exact commit failure is publicly retained');
    ok(!$txn->_retryable, 'a commit failure is not transaction-retry provenance');

    $connection                              = connection();
    $Local::Txn::Dialect::FAIL{commit_txn}   = "database is locked\n";
    $Local::Txn::Dialect::FAIL{rollback_txn} = "database is locked during recovery\n";
    $error                                   = dies {
        $connection->txn(action => sub { $txn = shift })
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    is($error->outcome,               'unknown',                       'commit plus recovery failure records unknown outcome');
    is($error->operation,             'rollback',                      'recovery failure is aggregate primary');
    is(scalar @{$error->errors},      2,                               'both boundary failures are retained');
    is(error_addresses($txn->errors), error_addresses($error->errors), 'public and aggregate errors share exact values');
    ok($txn->unknown, 'transaction facade records unknown outcome');

    $connection = connection();
    my $body = Local::Txn::Error->new('root body');
    $Local::Txn::Dialect::FAIL{rollback_txn} = "database is locked\n";
    $error = dies {
        $connection->txn(action => sub { $txn = shift; die $body })
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    ref_is($txn->exception,     $body, 'rollback failure does not replace the body exception');
    ref_is($error->errors->[0], $body, 'body exception stays first chronologically');
    is($error->operation, 'rollback', 'rollback failure is primary when outcome is unknown');
    ok(!$txn->_retryable, 'rollback failure prevents transaction retry');
};

subtest body_and_callback_identity => sub {
    my $connection = connection();
    my $body       = Local::Txn::Error->new('body');
    my $txn;
    my $error = dies {
        $connection->txn(action => sub { $txn = shift; die $body })
    };
    ref_is($error,            $body, 'an ordinary body failure is rethrown by exact identity');
    ref_is($txn->exception,   $body, 'transaction exception retains the body reference');
    ref_is($txn->errors->[0], $body, 'public errors retain the same body reference');
    ok($txn->_retryable, 'a sole body failure with confirmed rollback is retryable provenance');

    $connection = connection();
    $body       = Local::Txn::Error->new('body');
    my $callback = Local::Txn::Error->new('failure callback');
    $error = dies {
        $connection->txn(
            action     => sub { $txn = shift; die $body },
            on_failure => sub { die $callback },
        );
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    ref_is($error->primary, $body, 'body remains primary after confirmed rollback');
    is(error_addresses($error->errors), [refaddr($body), refaddr($callback)], 'callback aggregate is chronological');
    is(error_addresses($txn->errors),   error_addresses($error->errors),      'transaction errors project exact callback values');
    is($error->operation,               'action',                             'body primary records the action operation');
    ok(!$txn->_retryable, 'callback failure prevents transaction retry');

    $connection = connection();
    my $success = Local::Txn::Error->new('success callback');
    my $durable = Local::Txn::Error->new('durable callback');
    $error = dies {
        $connection->txn(
            action           => sub { $txn = shift },
            on_success       => sub { die $success },
            after_completion => sub { die $durable },
        );
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    ok($txn->committed, 'callback failures do not change a confirmed commit');
    is($error->outcome, 'committed', 'callback aggregate records the confirmed commit outcome');
    ref_is($error->primary, $success, 'first callback failure is primary after commit');
    is($error->operation,             'on_success',                           'aggregate records the primary callback family');
    is(error_addresses($txn->errors), [refaddr($success), refaddr($durable)], 'committed transaction exposes callback errors');
};

subtest confirmed_outcome_schema_cleanup_failure => sub {
    my $connection = connection();
    my $txn;
    my $error;
    {
        no warnings 'redefine';
        local *DBIx::QuickORM::Connection::_schema_txn_outcome = sub {
            die "schema cleanup exploded\n";
        };
        $error = dies {
            $connection->txn(
                action => sub {
                    $txn = shift;
                    $connection->handle('widgets')->insert(
                        {
                            widget_id => 850,
                            name      => 'committed before cleanup failure',
                        },
                    );
                },
            );
        };
    }
    like($error, qr/schema cleanup exploded/, 'post-commit schema cleanup failure is reported exactly');
    ok($txn->committed, 'schema cleanup failure does not rewrite the confirmed transaction state');
    is($txn->result, 1, 'the confirmed database outcome is still reported');
    is(
        $connection->handle('widgets')->where({widget_id => 850})->count,
        1,
        'the committed write remains visible after schema cleanup reports failure',
    );
};

subtest unusable_schema_cleanup_exception_values => sub {
    for my $case (['false', 861, Local::Txn::FalseError->new], ['unstringifiable', 862, Local::Txn::UnprintableError->new]) {
        my ($label, $id, $thrown) = @$case;
        my $connection = connection();
        my ($txn, $ok, $error);
        {
            no warnings 'redefine';
            local *DBIx::QuickORM::Connection::_schema_txn_outcome = sub { die $thrown };
            local $@;
            $ok = eval {
                $connection->txn(
                    action => sub {
                        $txn = shift;
                        $connection->handle('widgets')->insert({widget_id => $id, name => "committed before $label cleanup failure"});
                    },
                );
                1;
            };
            $error = $@;
        }

        ok(!$ok, "a $label schema-cleanup exception is not silently dropped");
        is(refaddr($error), refaddr($thrown), "the exact $label schema-cleanup exception is rethrown");
        ok($txn->committed, "a $label schema-cleanup exception does not rewrite the confirmed commit");
        is($txn->result,                  1,                  "the confirmed database outcome is still reported for a $label cleanup exception");
        is(error_addresses($txn->errors), [refaddr($thrown)], "the $label cleanup failure is recorded exactly");
        is(
            $connection->handle('widgets')->where({widget_id => $id})->count,
            1,
            "the committed write survives a $label schema-cleanup exception",
        );
    }
};

subtest live_statement_error_identity => sub {
    my $connection = connection();
    $connection->handle('widgets')->insert({widget_id => 900, name => 'live duplicate'});

    my ($txn, $seen);
    my $error = dies {
        $connection->txn(
            on_failure => sub { $seen = $_[0]->exception },
            action     => sub {
                $txn = shift;
                $connection->handle('widgets')->insert({widget_id => 901, name => 'live duplicate'});
            },
        );
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_unique_violation, 'a real statement error inside a root transaction is classified');
    ref_is($error,          $seen,  'the classified root error retains identity through rollback callbacks');
    ref_is($txn->exception, $error, 'the root transaction retains the exact classified action error');
    ok($txn->rolled_back, 'the failed root transaction confirms rollback');

    my ($inner, $inner_seen, $inner_error);
    my $outer = $connection->txn(
        sub {
            $inner_error = dies {
                $connection->txn(
                    on_failure => sub { $inner_seen = $_[0]->exception },
                    action     => sub {
                        $inner = shift;
                        $connection->handle('widgets')->insert({widget_id => 902, name => 'live duplicate'});
                    },
                );
            };
        },
    );
    isa_ok($inner_error, ['DBIx::QuickORM::Exception::DB']);
    ok($inner_error->is_unique_violation, 'a real statement error inside a savepoint is classified');
    ref_is($inner_error,      $inner_seen,  'the classified savepoint error retains identity through rollback callbacks');
    ref_is($inner->exception, $inner_error, 'the savepoint retains the exact classified action error');
    ok($inner->rolled_back, 'the failed savepoint confirms rollback');
    ok($outer->committed,   'the outer transaction can commit after the savepoint failure is handled');
};

subtest scope_construction_and_recovery => sub {
    my $connection = connection();
    bless $connection, 'Local::Txn::ScopeConnection';
    my $scope = Local::Txn::Error->new('scope');
    $Local::Txn::ScopeConnection::SCOPE_ERROR = $scope;
    my $error = dies {
        $connection->txn(sub { })
    };
    ref_is($error, $scope, 'sole scope-construction failure retains identity');
    ok(!$connection->in_txn, 'successful recovery closes the boundary');

    $connection = connection();
    bless $connection, 'Local::Txn::ScopeConnection';
    $scope                                    = Local::Txn::Error->new('scope');
    $Local::Txn::ScopeConnection::SCOPE_ERROR = $scope;
    $Local::Txn::Dialect::FAIL{rollback_txn}  = "database is locked\n";
    $error                                    = dies {
        $connection->txn(sub { })
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    ref_is($error->errors->[0], $scope, 'scope failure remains first');
    is($error->operation, 'rollback', 'failed recovery is aggregate primary');
    is($error->outcome,   'unknown',  'failed scope recovery records unknown outcome');
};

subtest facade_construction_and_recovery => sub {
    my $connection = connection();
    my $facade     = Local::Txn::Error->new('facade');
    my $error;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_new_txn_facade = sub { die $facade };
        $error = dies {
            $connection->txn(sub { })
        };
    }
    ref_is($error, $facade, 'sole facade-construction failure retains identity');
    ok(!$connection->in_txn, 'successful facade recovery closes the boundary');

    $connection = connection();
    $facade     = Local::Txn::Error->new('facade');
    my $recovery = Local::Txn::Error->new('recovery');
    $Local::Txn::Dialect::FAIL{rollback_txn} = $recovery;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_new_txn_facade = sub { die $facade };
        $error = dies {
            $connection->txn(sub { })
        };
    }
    isa_ok($error, ['DBIx::QuickORM::Exception::Aggregate']);
    is(
        error_addresses($error->errors),
        [refaddr($facade), refaddr($recovery)],
        'facade and recovery failures retain their exact identities',
    );
    ref_is($error->primary, $recovery, 'recovery failure is aggregate primary');
    is($error->operation, 'rollback', 'facade recovery records the failed operation');
    is($error->outcome,   'unknown',  'failed facade recovery records unknown outcome');
};

done_testing;
