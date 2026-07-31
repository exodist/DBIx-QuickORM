package DBIx::QuickORM::Role::Async;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Time::HiRes qw/sleep/;
use Role::Tiny;

with 'DBIx::QuickORM::Role::STH';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::Async - Role for asynchronous statement handles.

=head1 DESCRIPTION

Extends L<DBIx::QuickORM::Role::STH> for statement handles whose results
arrive asynchronously (driver-level async or a forked child). Provides
C<wait> (poll C<ready> until the result is available), C<assert_owner_process>
(the process-ownership guard for operations that reach the driver or pipe),
and a C<DESTROY> that cancels or drains an unfinished handle so it never leaks
an in-flight query. Finalization runs through the owning connection, so a
handle destroyed after its connection is already gone (possible only during
global destruction) finalizes nothing and reports nothing. Destruction never
changes C<$?>, so reaping a forked child cannot alter the process exit status.

=head1 PUBLIC METHODS

=over 4

=item $sth->wait

Poll C<ready> until the result is available.

=item $sth->assert_owner_process

Croak unless the calling process is the one that created this handle. An
inherited copy in a forked child shares the owner's driver socket or result
pipe, so driving it there would corrupt the owner's connection or steal its
result frames. Operations that only report already-collected local state do
not need the guard.

=back

=cut

sub wait { sleep 0.1 until $_[0]->ready }

sub assert_owner_process {
    my $self = shift;
    croak "Cannot use an asynchronous statement handle from a different process than the one that created it"
        unless $self->in_owner_process;
    return 1;
}

sub DESTROY {
    my $self = shift;

    # Reaping a forked child sets $?, which perl also uses for the process exit
    # status, so finalizing an uncollected handle at global destruction would
    # otherwise hand the child's wait status to the caller's exit code.
    local $?;

    return if $self->done;

    # An inherited copy in a forked child shares the owner's pipe read-end (Fork)
    # or driver socket (Async/Aside). Waiting, reading, cancelling, or fetching
    # here would steal the owner's frames or corrupt its connection protocol, so
    # a non-owner process must touch nothing and let the owner finalize.
    return if $self->can('in_owner_process') && !$self->in_owner_process;

    # Every finalization step below reaches the owning Connection: cancellation
    # support, the result fetch, releasing a private handle, and the terminal
    # query event. Perl does not honor references during global destruction, so
    # the Connection may already be gone; there is nothing left to finalize
    # through and nobody left to deliver to, so degrade quietly rather than call
    # a method on undef out of a destructor.
    return unless $self->connection;

    # A driver-async handle can be invalidated when its connection reconnects
    # (the shared driver handle is closed under it). Finalize it without reading
    # or cancelling the dead handle.
    return $self->finalize_invalidated if $self->can('finalize_invalidated') && $self->invalidated;

    # Cancel only a cancellable handle whose destructor is allowed to abort it.
    # Otherwise (e.g. a forked write that must run to completion) fall through to
    # set_done, which drives the query to its terminal state without re-reading
    # the child's result frame (which could croak out of this destructor). The
    # destructor's own policy is asked first because it is a plain constant,
    # while cancel_supported may have to reach the dialect.
    my $should_cancel = !$self->got_result;
    $should_cancel &&= $self->cancel_on_destroy;
    $should_cancel &&= $self->cancel_supported;

    $self->cancel if $should_cancel;

    $self->set_done;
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
