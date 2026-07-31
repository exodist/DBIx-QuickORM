# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use Scalar::Util qw/blessed refaddr/;
use File::Temp qw/tempdir/;
use DBI;

use DBIx::QuickORM;
use DBIx::QuickORM::Exception::DB;

{

    package Local::ExplodingValue;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub new          { bless {} => shift }
    sub qorm_deflate { die "deadlock while converting application value\n" }
}

{

    package Local::ExplodingInflation;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_inflate  { die "deadlock while inflating application value\n" }
    sub qorm_deflate  { my $class = shift; my %params = @_; return $params{value} }
    sub qorm_compare  { return $_[1] eq $_[2] }
    sub qorm_affinity { 'string' }
}

{

    package Local::NoReturningSQLite;
    use parent 'DBIx::QuickORM::Dialect::SQLite';
    BEGIN { $INC{'Local/NoReturningSQLite.pm'} = __FILE__ }

    sub supports_returning_insert { 0 }
}

{

    package Local::FetchFailureHandle;
    use parent 'DBIx::QuickORM::Handle';

    our $METHOD;

    sub _make_sync_sth {
        my $self = shift;
        my $out  = $self->SUPER::_make_sync_sth(@_);
        if ($METHOD) {
            $out->sth->{Callbacks}->{$METHOD} = sub { die "database is locked\n" };
        }
        return $out;
    }
}

{

    package Local::PendingAsync;

    sub done { 0 }
}

{

    package Local::MetadataHandle;

    sub new   { bless {state => $_[1], err => $_[2]} => $_[0] }
    sub state { $_[0]->{state} }
    sub err   { $_[0]->{err} }
    sub fail  { die "localized database failure\n" }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/runtime.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE people (id INTEGER PRIMARY KEY, email TEXT UNIQUE, note TEXT)');
    $dbh->do(q{INSERT INTO people (id, email, note) VALUES (1, 'one@example.com', 'one')});
    $dbh->do(q{INSERT INTO people (id, email, note) VALUES (2, 'two@example.com', 'two')});
    $dbh->disconnect;
}

my $connection = DBIx::QuickORM->quick(
    credentials => {
        dsn   => $dsn,
        attrs => {PrintError => 0},
    },
);

db exceptions_runtime_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm exceptions_runtime_orm => sub {
    db 'exceptions_runtime_db';
    autofill;
    schema exceptions_runtime_schema => sub {
        table people => sub {
            column note => sub { type 'Local::ExplodingInflation' };
        };
    };
};

subtest prepare_and_execute_boundaries => sub {
    my $invalid_sql    = 'SELECT FROM';
    my $invalid_source = $connection->source(\$invalid_sql);
    my $prepare_error  = dies { $connection->handle($invalid_source)->all };
    isa_ok($prepare_error, ['DBIx::QuickORM::Exception::DB']);
    is($prepare_error->operation,   'prepare', 'prepare failure records its operation');
    is($prepare_error->source_name, 'LITERAL', 'prepare failure records the source display name');
    ok($prepare_error->is_unknown, 'unmapped prepare failure is still a database exception');

    my $execute_error = dies {
        $connection->handle('people')->insert({id => 3, email => 'one@example.com', note => 'duplicate'});
    };
    isa_ok($execute_error, ['DBIx::QuickORM::Exception::DB']);
    ok($execute_error->is_unique_violation, 'execute failure has a portable category');
    is($execute_error->operation,   'execute', 'execute failure records its operation');
    is($execute_error->source_name, 'people',  'execute failure records the source display name');
    like($execute_error->statement, qr/^INSERT INTO /, 'execute failure records the statement');
};

subtest conversion_errors_remain_application_errors => sub {
    my $error = dies {
        $connection->handle('people')->insert(
            {
                id    => 4,
                email => 'four@example.com',
                note  => Local::ExplodingValue->new,
            },
        );
    };

    ok(!blessed($error), 'type-deflation failure remains a plain exception');
    like($error, qr/deadlock while converting application value/, 'misleading conversion text is not classified');

    my $typed = orm('exceptions_runtime_orm')->connect;
    my $row   = $typed->handle('people')->by_id(1);
    $error = dies { $row->field('note') };
    ok(!blessed($error), 'type-inflation failure remains a plain exception');
    like($error, qr/deadlock while inflating application value/, 'misleading inflation text is not classified');
};

subtest streamed_bulk_and_returning_fetch_boundaries => sub {
    my $source = $connection->source('people');

    local $Local::FetchFailureHandle::METHOD = 'fetchrow_hashref';
    my $stream       = Local::FetchFailureHandle->new(connection => $connection, source => $source);
    my $stream_error = dies { $stream->all };
    isa_ok($stream_error, ['DBIx::QuickORM::Exception::DB']);
    ok($stream_error->is_lock_timeout, 'streamed fetch uses database-message classification');
    is($stream_error->operation, 'fetch', 'streamed fetch records its operation');

    local $Local::FetchFailureHandle::METHOD = 'fetchall_arrayref';
    my $bulk       = Local::FetchFailureHandle->new(connection => $connection, source => $source, data_only => 1);
    my $bulk_error = dies { $bulk->all };
    isa_ok($bulk_error, ['DBIx::QuickORM::Exception::DB']);
    is($bulk_error->operation, 'fetch', 'bulk fetch records its operation');

    local $Local::FetchFailureHandle::METHOD = 'fetchrow_hashref';
    my $returning       = Local::FetchFailureHandle->new(connection => $connection, source => $source);
    my $returning_error = dies {
        $returning->insert({id => 5, email => 'five@example.com', note => 'five'});
    };
    isa_ok($returning_error, ['DBIx::QuickORM::Exception::DB']);
    is($returning_error->operation, 'fetch', 'write RETURNING fetch records its operation');
};

subtest database_callback_reference_is_preserved => sub {
    my $foreign = bless({} => 'Local::ForeignDatabaseError');
    my $dbh     = $connection->dbh;
    my $old     = $dbh->{HandleError};
    $dbh->{HandleError} = sub { die $foreign };

    my $caught = dies {
        $connection->handle('people')->insert({id => 6, email => 'one@example.com', note => 'duplicate'});
    };
    $dbh->{HandleError} = $old;
    is(refaddr($caught), refaddr($foreign), 'reference thrown from a DBI callback retains identity');
};

subtest last_insert_id_fetch_boundary => sub {
    my $no_returning = DBIx::QuickORM->quick(
        credentials => {
            dsn   => $dsn,
            attrs => {PrintError => 0},
        },
        dialect => '+Local::NoReturningSQLite',
    );
    $no_returning->source('people');
    my $dbh = $no_returning->dbh;

    local $dbh->{Callbacks} = {
        %{$dbh->{Callbacks} // {}},
        last_insert_id => sub { die "database is locked\n" },
    };
    my $error = dies {
        $no_returning->handle('people')->insert({email => 'last-id@example.com', note => 'last id'});
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_lock_timeout, 'last_insert_id failure is classified');
    is($error->operation, 'fetch', 'last_insert_id is a fetch boundary');
    like($error->statement, qr/^INSERT INTO /, 'last_insert_id retains the insert statement');
};

subtest live_sqlite_lock_classification => sub {
    my $locked = DBIx::QuickORM->quick(
        credentials => {
            dsn   => $dsn,
            attrs => {PrintError => 0},
        },
    );
    $locked->source('people');
    $locked->dbh->sqlite_busy_timeout(1);

    my $blocker = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $blocker->do('BEGIN IMMEDIATE');
    $blocker->do(q{UPDATE people SET note = 'blocked' WHERE id = 1});
    my $error = dies {
        $locked->handle('people')->insert({id => 50, email => 'locked@example.com', note => 'locked'});
    };
    $blocker->do('ROLLBACK');
    $blocker->disconnect;

    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_lock_timeout, 'a live SQLite busy failure maps to lock_timeout');
    is($error->operation, 'execute', 'the live lock failure records the execute boundary');
};

subtest metadata_capture_skips_blank_handle_values => sub {
    my $dialect = DBIx::QuickORM::Dialect->new(dbh => {}, db_name => 'test');
    my $sth     = Local::MetadataHandle->new('',      '');
    my $dbh     = Local::MetadataHandle->new('23505', 1062);

    my $error = dies {
        $dialect->_dbi_call(
            target    => $sth,
            method    => 'fail',
            args      => [],
            sth       => $sth,
            dbh       => $dbh,
            operation => 'execute',
        );
    };

    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_unique_violation, 'later non-empty handle metadata drives classification');
    is($error->sqlstate, '23505', 'blank statement state does not mask the database state');
    is($error->dberr,    1062,    'blank statement error code does not mask the database code');
};

subtest dbh_call_success_context_and_error => sub {
    is($connection->dbh_call(quote => q{O'Reilly}), q{'O''Reilly'}, 'scalar context and return value are preserved');

    my @row = $connection->dbh_call(selectrow_array => 'SELECT id, email FROM people WHERE id = 1');
    is(\@row, [1, 'one@example.com'], 'list context and values are preserved');

    $connection->dbh_call(do => q{INSERT INTO people (id, email, note) VALUES (7, 'seven@example.com', 'seven')});
    is($connection->dbh_call(selectrow_array => 'SELECT note FROM people WHERE id = 7'), 'seven', 'void-context call executes once');

    my $error = dies {
        $connection->dbh_call(
            do => q{INSERT INTO people (id, email, note) VALUES (8, 'one@example.com', 'secret bind')},
        );
    };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_unique_violation, 'dbh_call promotes a plain database error');
    is($error->operation,   'dbh_call', 'dbh_call records its stable operation');
    is($error->dbi_method,  'do',       'dbh_call records the requested DBI method');
    is($error->statement,   undef,      'dbh_call does not retain its SQL argument as statement metadata');
    is($error->source_name, undef,      'dbh_call does not invent a source');

    my $raw_sth = $connection->dbh_call(prepare => q{INSERT INTO people (id, email) VALUES (9, 'one@example.com')});
    isa_ok($raw_sth, ['DBI::st']);
    my $raw_error = dies { $raw_sth->execute };
    ok(!blessed($raw_error), 'later calls on a returned raw statement handle are not promoted');
};

subtest dbh_call_lifecycle_and_state_guards => sub {
    like(dies { $connection->dbh_call('method_that_does_not_exist') }, qr/has no .* method/, 'method typo remains a plain API error');

    for my $method (qw/begin_work commit rollback disconnect clone DESTROY/) {
        like(
            dies { $connection->dbh_call($method) },
            qr/cannot manage the DBI connection lifecycle/,
            "$method is denied",
        );
    }

    for my $sql (
        'BEGIN',
        'START TRANSACTION',
        'COMMIT',
        'END',
        'ROLLBACK TO savepoint_name',
        'SAVEPOINT savepoint_name',
        'RELEASE SAVEPOINT savepoint_name',
        'SET SESSION CHARACTERISTICS AS TRANSACTION ISOLATION LEVEL SERIALIZABLE',
        "/* leading comment */\nBEGIN IMMEDIATE",
        )
    {
        like(dies { $connection->dbh_call(do => $sql) }, qr/transaction-control SQL/, "transaction SQL is denied: $sql");
    }

    my $pending = bless({} => 'Local::PendingAsync');
    $connection->set_async($pending);
    like(dies { $connection->dbh_call(quote => 'x') }, qr/async query running/, 'active primary async query blocks dbh_call');
    $connection->clear_async($pending);

    $connection->dbh->begin_work;
    like(dies { $connection->dbh_call(quote => 'x') }, qr/external transaction/, 'external transaction blocks dbh_call');
    $connection->dbh->rollback;
};

subtest transaction_delegate_and_work_marking => sub {
    my $completed = $connection->txn(
        sub {
            my ($txn) = @_;
            my $scope = $connection->_current_row_scope;
            ok(!$scope->work_started, 'new transaction has no database work marked');
            is($txn->dbh_call(quote => 'value'), q{'value'}, 'active transaction delegates dbh_call');
            ok($scope->work_started, 'even quote conservatively marks database work');
        },
    );
    like(dies { $completed->dbh_call(quote => 'x') }, qr/already complete/, 'completed facade rejects dbh_call');

    $connection->txn(
        sub {
            my ($outer) = @_;
            $connection->txn(
                sub {
                    my ($inner) = @_;
                    like(
                        dies { $outer->dbh_call(quote => 'x') },
                        qr/outer transaction.*nested transaction/,
                        'outer facade rejects dbh_call while a child is active',
                    );
                    is($inner->dbh_call(quote => 'inner'), q{'inner'}, 'innermost facade remains usable');
                },
            );
        },
    );

    $connection->txn(
        sub {
            my ($txn) = @_;
            $connection->_current_row_scope->doom('test rollback-only guard');
            like(dies { $txn->dbh_call(quote => 'x') }, qr/rollback-only/, 'rollback-only transaction blocks dbh_call');
            $txn->rollback('test cleanup');
        },
    );
};

done_testing;
