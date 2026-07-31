# Test origin: AI
use Test2::V0 '!meta', '!pass';

use Atomic::Pipe;
use Cpanel::JSON::XS ();
use POSIX            ();
use Scalar::Util qw/blessed refaddr/;

use DBIx::QuickORM::Dialect;
use DBIx::QuickORM::Exception::DB;
use DBIx::QuickORM::Handle;
use DBIx::QuickORM::STH::Aside;
use DBIx::QuickORM::STH::Async;
use DBIx::QuickORM::STH::Fork;

package Local::Deferred::Handle {
    sub new    { bless {state => $_[1], err => $_[2]}, $_[0] }
    sub state  { $_[0]->{state} }
    sub err    { $_[0]->{err} }
    sub finish { $_[0]->{finished}++; return }
}

package Local::Deferred::Source {
    sub new             { bless {}, shift }
    sub source_orm_name { 'widgets' }
}

package Local::Deferred::Dialect {
    our @ISA = ('DBIx::QuickORM::Dialect');

    sub new                    { bless {}, shift }
    sub async_cancel_supported { $_[0]->{cancel_supported} // 1 }
    sub async_ready            { $_[0]->{ready_calls}++; return 0 }
    sub async_result           { die $_[0]->{result_error} }
    sub async_cancel           { die $_[0]->{cancel_error} }
}

package Local::Deferred::Connection {
    sub new                  { bless {dialect => $_[1]}, $_[0] }
    sub dialect              { $_[0]->{dialect} }
    sub clear_async          { $_[0]->{async_cleared}++;    return }
    sub clear_aside          { $_[0]->{aside_cleared}++;    return }
    sub _release_private_dbh { $_[0]->{private_released}++; return }
}

package Local::Deferred::ForeignError {
    sub new { bless {}, shift }
}

package Local::Fork::Connection {
    sub new        { bless {cleared => 0}, shift }
    sub clear_fork { $_[0]->{cleared}++; return }
}

my $JSON = Cpanel::JSON::XS->new->utf8(1)->allow_nonref(1);

sub deferred_sth {
    my ($class, $dialect) = @_;
    my $connection = Local::Deferred::Connection->new($dialect);
    my $source     = Local::Deferred::Source->new;
    my $sth        = $class->new(
        connection   => $connection,
        source       => $source,
        row_source   => $source,
        row_identity => 1,
        sth          => Local::Deferred::Handle->new(undef, 5),
        dbh          => Local::Deferred::Handle->new(undef, 5),
        sql          => {statement => 'SELECT * FROM widgets'},
    );
    return ($sth, $connection);
}

sub fork_sth {
    my (@messages) = @_;

    my ($rh, $wh) = Atomic::Pipe->pair(compression => 'zstd');
    my $pid = fork // die "Could not fork test child: $!";

    unless ($pid) {
        undef $rh;
        $wh->write_message($_) for @messages;
        undef $wh;
        POSIX::_exit(0);
    }

    undef $wh;
    my $connection = Local::Fork::Connection->new;
    my $sth        = DBIx::QuickORM::STH::Fork->new(
        connection   => $connection,
        source       => 'widgets',
        row_source   => 'widgets',
        row_identity => 1,
        pid          => $pid,
        pipe         => $rh,
    );

    return ($sth, $connection);
}

subtest async_result_and_aside_classification => sub {
    for my $case (
        ['async', 'DBIx::QuickORM::STH::Async', 'async_cleared'],
        ['aside', 'DBIx::QuickORM::STH::Aside', 'aside_cleared'],
        )
    {
        my ($name, $class, $clear_key) = @$case;
        my $dialect = Local::Deferred::Dialect->new;
        $dialect->{result_error} = "database is locked\n";

        my ($sth, $connection) = deferred_sth($class, $dialect);
        my $error = dies { $sth->result };

        isa_ok($error, ['DBIx::QuickORM::Exception::DB'], "$name result is promoted");
        ok($error->is_lock_timeout, "$name result is classified");
        is($error->operation,   'async_result',          "$name records the deferred operation");
        is($error->statement,   'SELECT * FROM widgets', "$name retains statement context");
        is($error->source_name, 'widgets',               "$name retains source context");
        ok($sth->done, "$name handle is finalized after a result failure");
        is($connection->{$clear_key}, 1, "$name slot is released after a result failure");
        ref_is(dies { $sth->result }, $error, "$name rethrows the same cached failure");
        ref_is(dies { $sth->ready },  $error, "$name ready rethrows the same cached failure");
        ref_is(dies { $sth->next },   $error, "$name iteration rethrows the same cached failure");
        is($dialect->{ready_calls}, undef, "$name ready does not poll the driver after a result failure");
    }
};

subtest async_reference_and_cancel_boundaries => sub {
    my $foreign = Local::Deferred::ForeignError->new;
    my $dialect = Local::Deferred::Dialect->new;
    $dialect->{result_error} = $foreign;

    my ($sth) = deferred_sth('DBIx::QuickORM::STH::Async', $dialect);
    ref_is(dies { $sth->result }, $foreign, 'a deferred reference exception retains identity');

    $dialect = Local::Deferred::Dialect->new;
    $dialect->{cancel_error} = "database is locked\n";
    my $connection;
    ($sth, $connection) = deferred_sth('DBIx::QuickORM::STH::Async', $dialect);
    my $error = dies { $sth->cancel };
    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    ok($error->is_lock_timeout, 'a database-backed cancellation failure is classified');
    is($error->operation, 'async_cancel', 'cancellation records its stable operation');
    ok($sth->done, 'a cancellation failure finalizes the async handle');
    is($connection->{async_cleared}, 1, 'a cancellation failure releases the async slot');
    ref_is(dies { $sth->result }, $error, 'result rethrows the cached cancellation failure');
    ref_is(dies { $sth->ready },  $error, 'ready rethrows the cached cancellation failure');
    ref_is(dies { $sth->next },   $error, 'iteration rethrows the cached cancellation failure');
    is($dialect->{ready_calls}, 1, 'ready does not poll the driver again after cancellation failure');

    $dialect = Local::Deferred::Dialect->new;
    $dialect->{cancel_supported} = 0;
    ($sth) = deferred_sth('DBIx::QuickORM::STH::Async', $dialect);
    my $unsupported = dies { $sth->cancel };
    ok(!blessed($unsupported), 'unsupported cancellation remains a plain API error');
    like($unsupported, qr/cancel\(\) is not supported/, 'unsupported cancellation is explained');
    $sth->finalize_invalidated;
};

subtest fork_native_exception_reconstruction => sub {
    my $native = DBIx::QuickORM::Exception::DB->new(
        message     => 'duplicate widget',
        location    => " at child.pl line 9.\n",
        retry_count => 2,
        context     => "inner retry\nouter retry",
        category    => 'unique_violation',
        sqlstate    => '23505',
        dberr       => 2067,
        operation   => 'execute',
        dbi_method  => 'do',
        statement   => 'INSERT INTO widgets(name) VALUES (?)',
        source_name => 'widgets',
    );
    my $handle = bless {}, 'DBIx::QuickORM::Handle';
    my $frame  = $handle->_fork_error_frame($native);
    ok(exists $frame->{qorm_db_exception}, 'native child errors get a structured record');

    my ($sth, $connection) = fork_sth($JSON->encode($frame));
    my $rebuilt = dies { $sth->result };
    isa_ok($rebuilt, ['DBIx::QuickORM::Exception::DB']);
    isnt(refaddr($rebuilt), refaddr($native), 'the parent constructs a new reference');

    for my $field (qw/message location retry_count context category sqlstate dberr operation dbi_method statement source_name/) {
        is($rebuilt->$field, $native->$field, "fork transport preserves $field");
    }
    is("$rebuilt", "$native", 'fork transport preserves readable text');
    ok($rebuilt->is_unique_violation, 'fork transport preserves category predicates');
    is($connection->{cleared}, 1, 'native child failure releases the fork slot');

    ($sth, $connection) = fork_sth(
        $JSON->encode({result => 1}),
        $JSON->encode($frame),
    );
    $rebuilt = dies { $sth->next };
    isa_ok($rebuilt, ['DBIx::QuickORM::Exception::DB'], 'a native fetch failure is reconstructed after the result frame');
    is($rebuilt->operation,    'execute', 'the transported operation is not reinterpreted by the parent');
    is($connection->{cleared}, 1,         'native fetch failure releases the fork slot');
};

subtest fork_generic_malformed_and_truncated_failures => sub {
    my $handle  = bless {}, 'DBIx::QuickORM::Handle';
    my $foreign = Local::Deferred::ForeignError->new;
    my $generic = $handle->_fork_error_frame($foreign);
    ok(!exists $generic->{qorm_db_exception}, 'arbitrary child references do not get structured records');

    my ($sth, $connection) = fork_sth($JSON->encode({error => 'deadlock detected'}));
    my $error = dies { $sth->result };
    ok(!blessed($error), 'plain child failure remains generic despite database-looking text');
    like($error, qr/Forked query failed.*deadlock detected/s, 'generic child text remains readable');
    is($connection->{cleared}, 1, 'generic child failure releases the fork slot');

    ($sth, $connection) = fork_sth($JSON->encode({
        error             => 'child database failure',
        qorm_db_exception => {version => 99, fields => {}},
    }));
    $error = dies { $sth->result };
    ok(!blessed($error), 'malformed structured metadata remains a generic fork failure');
    like($error, qr/metadata was invalid/, 'malformed structured metadata is explained');
    is($connection->{cleared}, 1, 'malformed structured failure releases the fork slot');

    ($sth, $connection) = fork_sth('{not json');
    $error = dies { $sth->result };
    ok(!blessed($error), 'invalid JSON remains a generic fork failure');
    like($error, qr/invalid result message/, 'invalid JSON is reported as a transport failure');
    is($connection->{cleared}, 1, 'invalid JSON releases the fork slot');

    ($sth, $connection) = fork_sth();
    $error = dies { $sth->result };
    ok(!blessed($error), 'a truncated stream remains a generic fork failure');
    like($error, qr/produced no result/, 'truncated stream is explained');
    is($connection->{cleared}, 1, 'truncated stream releases the fork slot');
};

done_testing;
