package DBIx::QuickORM::STH::Fork;
use strict;
use warnings;

our $VERSION = '0.000029';

use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::STH';
with 'DBIx::QuickORM::Role::Async';

use Carp qw/croak/;
use POSIX qw/WNOHANG/;
use Cpanel::JSON::XS qw/decode_json/;
use Scalar::Util qw/weaken/;

use DBIx::QuickORM::Exception::DB();
use DBIx::QuickORM::Util qw/warn_safely/;

use Object::HashBase qw{
    <connection
    <source
    <row_source
    <row_identity
    <row_identity_cell
    <row_primary_key

    only_one

    +dialect
    +ready
    <got_result
    <done
    <pid
    <owner_pid
    <pipe

    on_finish
    +terminated
    +clean
    <sent_values
    <row_scope
    <row_epoch
    <query_observation
    +query_event_fired
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::STH::Fork - Statement handle backed by a forked child process.

=head1 DESCRIPTION

An asynchronous statement-handle variant whose query runs in a forked child
process that streams JSON-encoded messages back over a pipe. Every message is
an envelope: C<result> (always first, the driver result, optionally accompanied
by C<sent_values> for a write), C<row> (one row), then a terminal C<done> on
success or C<error> on failure. A native database error also carries a
versioned scalar record so the parent can reconstruct it; other child errors
remain generic fork failures.
The terminal frame lets the parent tell a clean end from a child that died
mid-stream: end-of-file with no terminal frame is reported as a truncated
result rather than silently looking like the last row. C<ready> peeks the pipe
without blocking, C<result> and row fetches block on it. Finalizing the handle
drains the pipe, reaps the child, and releases the connection's fork slot;
cancelling additionally signals the child with C<TERM>.

The reap, cancel, and slot-release operations are guarded by the owning
process id: if the owner forks again the child inherits this object, and its
destructor must not disturb the owner's child process or connection state.

=head1 SYNOPSIS

    while (my $row_hr = $sth->next) { ... }

=head1 ATTRIBUTES

=over 4

=item connection

The owning connection.

=item source

The structural query source used for SQL generation and diagnostics.

=item row_source

The exact source object materialized Rows carry.

=item row_identity

True when the selected Projection proves whether a complete primary key is
present. False forces fetched Rows to remain detached.

=item row_identity_cell

=item row_primary_key

For a Row-bound query, the exact canonical identity cell and raw primary-key
tuple used to build the statement criteria. They are absent together for
unbound queries.

=item only_one

When true, more than one row is an error.

=item dialect

The dialect, lazily taken from the connection.

=item ready

True once the result message has been read from the pipe.

=item got_result

The driver result once it has been read; absent until then.

=item sent_values

For a forked write, the database-format field values the child bound, keyed by
ORM field name. The parent uses them for row-cache maintenance.

=item done

True once iteration has finished and the handle has been finalized.

=item pid

PID of the forked child process.

=item owner_pid

PID of the process that created this handle. Reap/cancel/clear operations
no-op unless they run in this process, so an inherited copy in a forked child
cannot disturb the owner's child process or connection state.

=item on_finish

Optional parent-side completion callback. It runs once, in the owning process,
after the child has completed cleanly (used to apply row-cache maintenance for
a forked write, where the work happened in the child but the parent owns the
cache). It is skipped if the child errored or its stream was truncated.

=item pipe

The pipe object messages are read from.

=item row_scope

Weak reference to the base Row scope in which results are materialized.

=item row_epoch

Connection epoch captured when the forked statement was created.

=item query_observation

Private parent-side marker present only when this Connection has query hooks.
The child returns execution PID, duration, statement, binds, and outcome in
its normal result or error frame. The parent constructs and delivers the
public event when it consumes that frame.

=back

=head1 PUBLIC METHODS

=over 4

=item $bool = $sth->cancel_supported

Always true: a forked query can be cancelled by signalling the child.

=item $sth->clear

Release the fork slot on the owning connection.

=cut

# {{{ Role::STH / Role::Async interface

sub cancel_supported { 1 }

sub clear { $_[0]->{+CONNECTION}->clear_fork($_[0]) }

# }}} Role::STH / Role::Async interface

=pod

=item $sth->init

Constructor hook that validates required attributes.

=cut

sub init {
    my $self = shift;

    croak "'pid' is a required attribute"          unless $self->{+PID};
    croak "'pipe' is a required attribute"         unless $self->{+PIPE};
    croak "'connection' is a required attribute"   unless $self->{+CONNECTION};
    croak "'source' is a required attribute"       unless $self->{+SOURCE};
    croak "'row_source' is a required attribute"   unless $self->{+ROW_SOURCE};
    croak "'row_identity' is a required attribute" unless exists $self->{+ROW_IDENTITY};
    $self->_validate_row_identity_snapshot;
    $self->{+ROW_EPOCH} //= $self->{+ROW_SCOPE}->epoch if $self->{+ROW_SCOPE};

    # The process that owns this handle. If the owner forks again, the child
    # inherits this object; its destructor must not reap the child process,
    # signal it, or release the parent's fork slot. Guarded operations no-op
    # unless they run in the owning process.
    $self->{+OWNER_PID} //= $$;
    weaken($self->{+ROW_SCOPE}) if $self->{+ROW_SCOPE};
}

=pod

=item $bool = $sth->in_owner_process

True when running in the process that created this handle. The reap/cancel/
clear operations are no-ops elsewhere so an inherited copy in a forked child
cannot disturb the owner's child process or connection state.

=cut

sub in_owner_process { $_[0]->{+OWNER_PID} == $$ }

=pod

=item $bool = $sth->ready

Non-blocking peek at the pipe; true once the result message has been read.

=cut

sub ready {
    my $self = shift;
    return 1 if $self->{+READY};
    return 1 if exists $self->{+GOT_RESULT};

    my $msg = $self->_read_message(0);    # non-blocking peek for the result message
    unless (defined $msg) {
        # read_message returns undef both for "no complete frame yet" and for
        # EOF. If the child died before sending its result the pipe is at EOF
        # and no frame will ever arrive; report ready so the next result()/next()
        # surfaces the truncation error instead of spinning forever (wait() and
        # DESTROY both poll ready()).
        return 1 if $self->{+PIPE} && $self->{+PIPE}->eof;
        return 0;
    }

    $self->{+GOT_RESULT} = $self->_decode_result($msg);
    return $self->{+READY} = 1;
}

=pod

=item $result = $sth->result

Block on the pipe until the result message arrives, caching and returning it.

=cut

sub result {
    my $self = shift;
    return $self->{+GOT_RESULT} if exists $self->{+GOT_RESULT};

    my $msg = $self->_read_message(1);    # blocking
    $self->{+READY} //= 1;
    return $self->{+GOT_RESULT} = $self->_decode_result($msg);
}

=pod

=item $sth->cancel

Signal and reap the child process and finalize the handle. Reaping never
changes C<$?>.

=cut

sub cancel {
    my $self = shift;

    # Reaping the child sets $?, which perl also uses for the process exit
    # status; scoping it keeps a caller's own wait status intact across a read.
    local $?;

    return if $self->{+DONE};

    # An inherited copy in a forked child must not signal or reap the owner's
    # child process; only mark itself spent locally.
    unless ($self->in_owner_process) {
        $self->{+DONE} = 1;
        return;
    }

    delete $self->{+PIPE};

    if (waitpid($self->{+PID}, WNOHANG) <= 0) {
        kill('TERM', $self->{+PID});
        waitpid($self->{+PID}, 0);
    }

    $self->clear;
    $self->{+DONE} = 1;
}

=pod

=item $row_hr = $sth->next

Return the next row as a hashref, or undef once exhausted. With C<only_one>
set, a second row is an error.

=cut

sub next {
    my $self = shift;
    return undef if $self->done;
    $self->connection->_assert_row_scope($self->row_scope, $self->row_epoch)
        if defined $self->row_epoch;
    my $row = $self->_next;

    if ($self->{+ONLY_ONE}) {
        # Finalize before throwing so the child is reaped and the connection's
        # fork slot is released even on the error path.
        if ($self->_next) {
            $self->set_done;
            croak "Expected only 1 row, but got more than one";
        }
        $self->set_done;
    }

    return $row;
}

=pod

=item $bool = $sth->cancel_on_destroy

False when an C<on_finish> callback is set: such a handle wraps a write that
must run to completion, so its destructor waits for the child instead of
signalling it.

=cut

sub cancel_on_destroy { $_[0]->{+ON_FINISH} ? 0 : 1 }

=pod

=item $sth->set_done

Drive the stream to its terminal frame (when nothing else has), reap the
child, release the fork slot, mark the handle done, and run any C<on_finish>
callback if the child completed cleanly. Idempotent. Reaping never changes
C<$?>.

=back

=cut

sub set_done {
    my $self = shift;

    # Reaping the child sets $?, which perl also uses for the process exit
    # status; scoping it keeps a caller's own wait status intact across a read.
    local $?;

    return if $self->{+DONE};

    # An inherited copy in a forked child must not reap the owner's child or
    # release the owner's fork slot; only mark itself spent locally.
    unless ($self->in_owner_process) {
        $self->{+DONE} = 1;
        return;
    }

    # If nothing drove the stream to its terminal frame (e.g. a forked write
    # that no one iterated) read it to completion now, so we know whether the
    # child finished cleanly before running the parent-side completion.
    $self->_drive_to_terminal unless $self->{+TERMINATED};

    delete $self->{+PIPE};
    waitpid($self->{+PID}, 0) if $self->{+PID};
    $self->clear;
    $self->{+DONE} = 1;

    if (my $on_finish = $self->{+ON_FINISH}) {
        $on_finish->($self->{+SENT_VALUES}) if $self->{+CLEAN};
    }
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $row_hr = $sth->_next

Read and decode the next row message from the pipe, finalizing when the child
signals exhaustion.

=cut

sub _next {
    my $self = shift;

    return if $self->{+DONE};

    $self->result unless exists $self->{+GOT_RESULT};

    my $msg = $self->_read_message(1);    # blocking

    # EOF with no terminal frame: the child died before signalling completion,
    # so the streamed rows are truncated.
    $self->_fail_stream(message => "Forked query ended before the child signalled completion (result was truncated)")
        unless defined $msg;

    my ($frame, $decode_error) = $self->_decode_message($msg);
    $self->_fail_stream(message => "Forked query sent an invalid message: $decode_error")
        unless $frame;

    if ($frame->{done}) {    # clean end of stream
        $self->{+TERMINATED} = 1;
        $self->{+CLEAN}      = 1;
        $self->set_done;
        return;
    }

    $self->_fail_stream(error_frame => $frame) if exists $frame->{error};

    return $frame->{row} if exists $frame->{row};

    $self->_fail_stream(message => "Got invalid data from pipe: $msg");
}

=pod

=item $msg = $sth->_read_message($blocking)

Read one raw message from the pipe, blocking or not per the argument.

=cut

sub _read_message {
    my $self = shift;
    my ($blocking) = @_;

    # ready/result/next all funnel through here. An inherited copy in a forked
    # child must not read (and steal) frames off the pipe the owner is draining.
    croak "Cannot read a forked statement handle from a different process than the one that created it"
        unless $self->in_owner_process;

    my $pipe = $self->{+PIPE} or return undef;
    $pipe->read_blocking($blocking ? 1 : 0);
    return $pipe->read_message;
}

=pod

=item $result = $sth->_decode_result($msg)

Decode the JSON result message and return its C<result> payload, croaking on
invalid data.

=cut

sub _decode_result {
    my $self = shift;
    my ($msg) = @_;

    my ($data, $decode_error) = $self->_decode_message($msg);
    if ($data && exists $data->{result}) {
        return $self->_accept_result_frame($data);
    }

    # An error frame or EOF arrived where the result frame was expected.
    # Finalize so the child is reaped and the fork slot released, then surface
    # the failure rather than hanging or returning bad data.
    $self->_fail_stream(error_frame => $data) if $data && exists $data->{error};
    $self->_fail_stream(message     => "Forked query sent an invalid result message: $decode_error")
        if defined $decode_error;
    $self->_fail_stream(message => "Forked query produced no result before the child exited");
}

=pod

=item $sth->_fail_stream(message => $str)

=item $sth->_fail_stream(error_frame => \%frame)

Mark the stream terminated without a clean completion, finalize the handle
(reaping the child and releasing the fork slot), then throw a reconstructed
native database exception or report the generic child failure.

=cut

sub _fail_stream {
    my $self   = shift;
    my %params = @_;

    $self->{+TERMINATED} = 1;
    $self->{+CLEAN}      = 0;

    if (exists $params{error_frame}) {
        my $error = $self->_child_error_value($params{error_frame});
        $self->_finish_query_event($params{error_frame}->{query}, $error);
        $self->set_done;
        die $error if ref($error);
        croak $error;
    }

    $self->set_done;
    croak $params{message};
}

=pod

=item $error = $sth->_child_error_value(\%frame)

Reconstruct a valid native database exception. Invalid structured records and
all other child failures retain the generic fork-error text.

=item $result = $sth->_accept_result_frame(\%frame)

Store a child result and fire its parent-side query event.

=item $sth->_finish_query_event(\%metadata, $error)

Fire the forked query event once with parent Connection/source objects and
child execution metadata.

=cut

sub _child_error_value {
    my $self = shift;
    my ($frame) = @_;

    my $err = ref($frame) eq 'HASH' ? $frame->{error} : undef;
    if (ref($frame) eq 'HASH' && exists $frame->{qorm_db_exception}) {
        my $exception;
        local $@;
        my $ok = eval {
            $exception = DBIx::QuickORM::Exception::DB->_from_fork_record($frame->{qorm_db_exception});
            1;
        };
        my $record_error = $@;
        return $exception if $ok;

        $err = 'unknown error' if !defined($err) || ref($err) || !length($err);
        $err .= "\nForked database exception metadata was invalid: $record_error";
    }

    $err = 'unknown error' if !defined($err) || ref($err) || !length($err);
    return "Forked query failed in the child process: $err";
}

sub _accept_result_frame {
    my $self = shift;
    my ($frame) = @_;
    $self->{+SENT_VALUES} = $frame->{sent_values}
        if exists $frame->{sent_values};
    $self->_finish_query_event($frame->{query}, undef);
    return $frame->{result};
}

sub _finish_query_event {
    my $self = shift;
    my ($metadata, $error) = @_;
    return unless $self->{+QUERY_OBSERVATION};
    return unless $metadata;
    return if $self->{+QUERY_EVENT_FIRED}++;

    $self->{+CONNECTION}->_finish_query_event(
        $self->{+QUERY_OBSERVATION},
        metadata => $metadata,
        source   => $self->{+SOURCE},
        error    => $error,
    );
    return;
}

=pod

=item $sth->_drive_to_terminal

Read and discard frames until the terminal C<done> or C<error> frame (or EOF),
recording whether the child finished cleanly. Used by C<set_done> for handles
whose stream nobody iterated, such as forked writes. Warns rather than croaks
on an unclean end, since it usually runs from a destructor.

=cut

sub _drive_to_terminal {
    my $self = shift;
    return if $self->{+TERMINATED};

    unless (exists $self->{+GOT_RESULT}) {
        my $msg = $self->_read_message(1);
        my ($data, $decode_error) = $self->_decode_message($msg);

        if ($data && exists $data->{result}) {
            $self->{+GOT_RESULT} = $self->_accept_result_frame($data);
        }
        elsif ($data && exists $data->{error}) {
            my $error = $self->_child_error_value($data);
            $self->_finish_query_event($data->{query}, $error);
            return $self->_terminate_unclean($data->{error});
        }
        elsif (defined $decode_error) {
            return $self->_terminate_unclean("invalid result message: $decode_error");
        }
        else {
            return $self->_terminate_unclean();
        }
    }

    while (1) {
        my $msg = $self->_read_message(1);
        return $self->_terminate_unclean() unless defined $msg;

        my ($frame, $decode_error) = $self->_decode_message($msg);
        return $self->_terminate_unclean("invalid message: $decode_error") unless $frame;

        if ($frame->{done}) {
            $self->{+TERMINATED} = 1;
            $self->{+CLEAN}      = 1;
            return;
        }

        if (exists $frame->{error}) {
            my $error = $self->_child_error_value($frame);
            $self->_finish_query_event($frame->{query}, $error);
            return $self->_terminate_unclean($frame->{error});
        }

        # Any stray row frames are discarded: a write streams none, and a
        # select abandoned here no longer has a consumer.
    }
}

=pod

=item ($frame, $error) = $sth->_decode_message($message)

Decode one JSON object. Invalid JSON and non-object values return a plain
transport error for the caller to report or warn about.

=cut

sub _decode_message {
    my $self = shift;
    my ($message) = @_;

    return (undef, undef) unless defined $message;

    my $frame;
    local $@;
    my $ok = eval {
        $frame = decode_json($message);
        1;
    };
    my $error = $@;

    return ($frame, undef) if $ok && ref($frame) eq 'HASH';
    return (undef,  $ok ? 'expected a JSON object' : $error);
}

=pod

=item $sth->_terminate_unclean($message)

Mark the stream terminated without a clean completion and warn. Used when the
child errored or died while C<set_done> was draining the pipe.

=back

=cut

sub _terminate_unclean {
    my $self = shift;
    my ($err) = @_;

    $self->{+TERMINATED} = 1;
    $self->{+CLEAN}      = 0;

    my $detail = (defined($err) && length($err)) ? ": $err" : " (child died before completion)";
    warn_safely("Forked query did not complete cleanly$detail\n");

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
