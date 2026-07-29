package DBIx::QuickORM::STH::Async;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Role::Tiny::With qw/with/;
use DBIx::QuickORM::Util qw/stringify_safely warn_safely/;

# Role::Async composes Role::STH, and this class inherits from DBIx::QuickORM::STH
# (which composes Role::STH) as well, so composing it again here is redundant.
with 'DBIx::QuickORM::Role::Async';

use parent 'DBIx::QuickORM::STH';
use Object::HashBase qw{
    <got_result
    <invalidated
    <result_error
    <query_observation
    +query_event_fired
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::STH::Async - Driver-level asynchronous statement handle.

=head1 DESCRIPTION

A L<DBIx::QuickORM::STH> subclass for queries running asynchronously at the
driver level. The result is deferred: C<ready> polls the driver and C<result>
blocks until the result arrives. Finalizing the handle releases the async
slot on the owning connection, and (where the dialect supports it) an
in-flight query can be cancelled.

The handle belongs to the process that created it. A copy inherited by a
forked child shares the owner's driver socket, so C<ready>, C<result>,
C<wait>, C<cancel>, and pulling rows croak there rather than driving the
query over the owner's connection; only already-collected local state is
still readable.

=head1 SYNOPSIS

    $sth->wait;
    while (my $row_hr = $sth->next) { ... }

=head1 ATTRIBUTES

=over 4

=item got_result

The driver result once it has arrived; absent until then.

=item invalidated

True once the owning connection has reconnected out from under this handle,
closing the driver handle it was running on.

=item result_error

The exact deferred result or cancellation failure after the operation fails.

=item query_observation

Private timing state retained only when this Connection has query hooks.

=back

=head1 PUBLIC METHODS

=over 4

=item $bool = $sth->deferred_result

Always true: the result is fetched lazily.

=item $bool = $sth->cancel_supported

True when the dialect supports cancelling an in-flight async query.

=item $sth->clear

Release the async slot on the owning connection.

=item $sth->set_done

Finalize the statement, releasing the owning Connection's async slot before
delivering a successful query event. This allows an observer to issue a
non-observed nested query on the same Connection.

=cut

# {{{ Role::STH / Role::Async interface

sub deferred_result { 1 }

sub cancel_supported { $_[0]->dialect->async_cancel_supported }

sub clear { $_[0]->{+CONNECTION}->clear_async($_[0]) }

sub set_done {
    my $self = shift;
    return if $self->{+DONE};

    $self->SUPER::set_done;
    $self->_finish_query_event(undef)
        if exists $self->{+GOT_RESULT};
    return;
}

=item $bool = $sth->invalidated

=item $sth->mark_invalidated

=item $sth->finalize_invalidated

Reconnect support. A driver-level async query runs on the connection's shared
database handle; if the connection reconnects (or disconnects) before the
result is collected, that handle is closed and the query can never complete.
C<mark_invalidated> flags this handle (the connection calls it during
C<reconnect>), C<invalidated> reports the flag, and C<finalize_invalidated>
drives the handle to its terminal state without touching the dead driver
handle. Once invalidated, C<ready> and C<result> croak rather than call the
closed driver.

=cut

sub mark_invalidated { $_[0]->{+INVALIDATED} = 1 }

sub finalize_invalidated {
    my $self = shift;

    # The driver handle is gone; mark the fetch spent so set_done neither reads
    # the dead handle for a result nor runs on_ready for a query that never
    # completed, then finalize (releasing the async slot on the connection).
    $self->{+FETCH_CB} = undef;
    $self->set_done;
}

# }}} Role::STH / Role::Async interface

=pod

=item $sth->cancel

Cancel the in-flight query (when no result has arrived yet) and finalize the
handle.

=cut

sub cancel {
    my $self = shift;

    return if $self->{+DONE};

    $self->assert_owner_process;

    unless ($self->ready && defined $self->result) {
        my $dialect = $self->dialect;
        croak "cancel() is not supported" unless $dialect->async_cancel_supported;

        local $@;
        my $cancelled = eval {
            $dialect->_dbi_call(
                target    => $dialect,
                method    => 'async_cancel',
                args      => [dbh => $self->{+DBH}, sth => $self->{+STH}],
                dbh       => $self->{+DBH},
                sth       => $self->{+STH},
                operation => 'async_cancel',
                $self->_db_error_context,
            );
            1;
        };
        my $error = $@;
        $self->_throw_deferred_error($error, 'cancellation') unless $cancelled;

        # The query was cancelled, so there is no result to collect. Mark the
        # fetch spent so set_done's _fetch does not call async_result (e.g.
        # pg_result) on the cancelled query — which croaks — and does not run
        # on_ready (cache maintenance) for a write that never completed.
        $self->{+FETCH_CB} = undef;
    }

    $self->set_done;
}

=pod

=item $row = $sth->next

Rethrow a stored deferred failure before applying the normal completed-handle
short circuit.

=cut

sub next {
    my $self = shift;
    die $self->{+RESULT_ERROR} if exists $self->{+RESULT_ERROR};
    return $self->SUPER::next(@_);
}

=pod

=item $result = $sth->result

Block until the driver result is available, caching and returning it.

=cut

sub result {
    my $self = shift;
    return $self->{+GOT_RESULT} if exists $self->{+GOT_RESULT};
    die $self->{+RESULT_ERROR}  if exists $self->{+RESULT_ERROR};

    $self->assert_owner_process;

    croak "This asynchronous statement handle was invalidated by a database reconnect and can no longer be used"
        if $self->{+INVALIDATED};

    # Blocking
    my $dialect = $self->dialect;
    my $result;
    local $@;
    my $ok = eval {
        $self->{+CONNECTION}->_resume_query_event($self->{+QUERY_OBSERVATION})
            if $self->{+QUERY_OBSERVATION};
        $result = $dialect->_dbi_call(
            target    => $dialect,
            method    => 'async_result',
            args      => [sth => $self->{+STH}, dbh => $self->{+DBH}],
            sth       => $self->{+STH},
            dbh       => $self->{+DBH},
            operation => 'async_result',
            $self->_db_error_context,
        );
        1;
    };
    my $error = $@;
    $self->{+CONNECTION}->_pause_query_event($self->{+QUERY_OBSERVATION})
        if $self->{+QUERY_OBSERVATION};
    unless ($ok) {
        $self->_throw_deferred_error($error, 'result', 1);
    }

    $self->{+GOT_RESULT} = $result;

    if ($self->no_rows) {
        $self->{+READY} = 1;
        $self->next;
        $self->set_done;
    }

    return $self->{+GOT_RESULT};
}

=pod

=item $bool = $sth->ready

Poll the driver; true once the result is available. Drains a no-row statement
on first readiness.

=back

=cut

sub ready {
    my $self = shift;
    die $self->{+RESULT_ERROR} if exists $self->{+RESULT_ERROR};
    return $self->{+READY}     if $self->{+READY};

    $self->assert_owner_process;

    croak "This asynchronous statement handle was invalidated by a database reconnect and can no longer be used"
        if $self->{+INVALIDATED};

    my $ready;
    my $ok;
    my $error;
    {
        local $@;
        $ok = eval {
            $self->{+CONNECTION}->_resume_query_event($self->{+QUERY_OBSERVATION})
                if $self->{+QUERY_OBSERVATION};
            $ready = $self->dialect->async_ready(dbh => $self->{+DBH}, sth => $self->{+STH});
            1;
        };
        $error = $@;
    }
    $self->{+CONNECTION}->_pause_query_event($self->{+QUERY_OBSERVATION})
        if $self->{+QUERY_OBSERVATION};
    unless ($ok) {
        $self->_throw_deferred_error($error, 'readiness', 1);
    }

    $self->{+READY} = $ready;
    return 0 unless $self->{+READY};

    # result() performs the no_rows drain exactly once (it caches GOT_RESULT
    # before finalizing), so on_ready fires a single time; calling next()+
    # set_done() here re-entered _fetch and fired on_ready twice.
    $self->result if $self->no_rows;

    return $self->{+READY};
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $row_hr = $sth->_next

Guard the row fetch: pulling a row runs the fetch callback against the
owner's driver handle even when the result itself was collected earlier, so a
non-owner process croaks here as it does for C<ready>, C<result>, and
C<cancel>. A finished handle still reports its exhaustion locally.

=item $sth->_throw_deferred_error($error, $operation, $observe)

Cache an exact deferred failure, release the async slot, and rethrow it. A
secondary cleanup failure is warned without replacing the original. When
C<$observe> is true, deliver the failed query event after releasing the slot.

=item $sth->_finish_query_event($error)

Fire the deferred query event exactly once after its result or error arrives
and the primary async slot has been released.

=back

=cut

sub _next {
    my $self = shift;
    return if $self->{+DONE};

    $self->assert_owner_process;

    return $self->SUPER::_next(@_);
}

sub _throw_deferred_error {
    my $self = shift;
    my ($error, $operation, $observe) = @_;

    $self->{+RESULT_ERROR} = $error;
    $self->{+FETCH_CB}     = undef;
    $self->{+DONE}         = 1;

    local $@;
    my $cleared       = eval { $self->clear; 1 };
    my $cleanup_error = $@;
    warn_safely("Failed to clear an asynchronous statement after $operation failure: " . stringify_safely($cleanup_error))
        unless $cleared;

    $self->_finish_query_event($error) if $observe;
    die $error;
}

sub _finish_query_event {
    my $self = shift;
    my ($error) = @_;
    return unless $self->{+QUERY_OBSERVATION};
    return if $self->{+QUERY_EVENT_FIRED}++;

    $self->{+CONNECTION}->_finish_query_event(
        $self->{+QUERY_OBSERVATION},
        sql    => $self->{+SQL},
        source => $self->{+SOURCE},
        error  => $error,
    );
    return;
}

1;

__END__

=head1 SOURCE

The source code repository for DBIx::QuickORM can be found at
L<https://github.com/exodist/DBIx-QuickORM>.

=head1 MAINTAINERS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 AUTHORS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 COPYRIGHT

Copyright Chad Granum E<lt>exodist7@gmail.comE<gt>.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

See L<https://dev.perl.org/licenses/>

=cut
