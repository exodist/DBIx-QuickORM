# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Scalar::Util qw/refaddr/;

use DBIx::QuickORM::Exception::DB;

subtest fork_record_round_trip => sub {
    my $error = DBIx::QuickORM::Exception::DB->new(
        message                 => "deadlock detected at Worker.pm line 17.\n",
        category                => 'deadlock',
        sqlstate                => '40001',
        dberr                   => 1213,
        operation               => 'execute',
        dbi_method              => 'do',
        statement               => 'UPDATE widgets SET revision = revision + 1',
        source_name             => 'widgets',
        transaction_never_began => 0,
        retry_count             => 2,
        context                 => 'retried by worker',
    );
    $error->_mark_transaction_never_began;

    my $record = $error->_fork_record;
    is($record->{version},                           1,      'transport record has an explicit version');
    is($record->{fields}->{dberr},                   '1213', 'driver error is forced to a plain scalar string');
    is($record->{fields}->{transaction_never_began}, 1,      'transaction provenance is transported');

    my $copy = DBIx::QuickORM::Exception::DB->_from_fork_record($record);
    isa_ok($copy, ['DBIx::QuickORM::Exception::DB']);
    isnt(refaddr($copy), refaddr($error), 'round trip creates an independent exception object');
    is($copy->category, 'deadlock', 'round trip retains the portable category');
    ok($copy->is_deadlock,  'round trip retains category predicates');
    ok($copy->is_transient, 'round trip retains transient classification');
    is($copy->message,   'deadlock detected',        'round trip retains normalized message');
    is($copy->location,  " at Worker.pm line 17.\n", 'round trip retains source location');
    is($copy->statement, $error->statement,          'round trip retains statement metadata');
    is($copy->context,   'retried by worker',        'round trip retains retry context');

    $record->{fields}->{message} = 'changed after reconstruction';
    is($copy->message, 'deadlock detected', 'reconstructed exception does not alias the record');
};

subtest transport_validation => sub {
    like(
        dies { DBIx::QuickORM::Exception::DB->_from_fork_record([]) },
        qr/Invalid forked database exception record/,
        'record must be a hashref',
    );
    like(
        dies { DBIx::QuickORM::Exception::DB->_from_fork_record({version => 2, fields => {}}) },
        qr/Unsupported forked database exception record version/,
        'unknown record versions are rejected',
    );
    like(
        dies { DBIx::QuickORM::Exception::DB->_from_fork_record({version => 1, fields => {}, extra => 1}) },
        qr/Unknown forked database exception record fields/,
        'unknown envelope fields are rejected',
    );

    my $record = DBIx::QuickORM::Exception::DB->new(message => 'failure')->_fork_record;
    delete $record->{fields}->{category};
    like(
        dies { DBIx::QuickORM::Exception::DB->_from_fork_record($record) },
        qr/Incomplete forked database exception fields/,
        'missing payload fields are rejected',
    );

    $record = DBIx::QuickORM::Exception::DB->new(message => 'failure')->_fork_record;
    $record->{fields}->{extra} = 1;
    like(
        dies { DBIx::QuickORM::Exception::DB->_from_fork_record($record) },
        qr/Unknown forked database exception fields/,
        'unknown payload fields are rejected',
    );
};

done_testing;
