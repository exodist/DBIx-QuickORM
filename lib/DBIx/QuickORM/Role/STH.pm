package DBIx::QuickORM::Role::STH;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/valid_raw_primary_key/;

use Role::Tiny;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::STH - Role for statement-handle wrappers.

=head1 DESCRIPTION

The common interface for the statement-handle wrappers
(L<DBIx::QuickORM::STH> and its async variants). It defines the iteration
contract: fetch the result, check readiness, pull rows, and finalize.

Provides default C<cancel_supported> (false) and C<cancel> (croaks);
cancellable handles override both. Also provides C<cancel_on_destroy> (true):
a handle whose destructor should wait for completion instead of cancelling an
unfinished query overrides it to false.

Provides C<dialect> (lazily taken from the connection) and C<next> (the
C<only_one> policing iteration built on the required C<_next>/C<set_done>).

=head1 REQUIRED METHODS

C<connection>, C<source>, C<row_source>, C<row_identity>, C<only_one>,
C<got_result>, C<result>, C<ready>, C<done>, C<set_done>, C<clear>, C<_next>,
C<row_scope>, C<row_epoch>.

QuickORM's native statement handles also provide optional
C<row_identity_cell> and C<row_primary_key> accessors together for a
Row-bound query.

=head1 PUBLIC METHODS

=over 4

=item $bool = $sth->cancel_supported

=item $sth->cancel

=item $bool = $sth->cancel_on_destroy

Cancellation defaults; see the description above.

=item $dialect = $sth->dialect

The dialect, lazily taken from the connection and cached on the handle.

=item $row_hr = $sth->next

Return the next row as a hashref, or undef once exhausted. With C<only_one>
set, a second row is an error.

=back

=cut

sub cancel_supported { 0 }

sub cancel { croak "cancel() is not supported" }

sub cancel_on_destroy { 1 }

# Cache the dialect in the consumer's 'dialect' slot, populated lazily from the
# connection on first use.
sub dialect { $_[0]->{dialect} //= $_[0]->connection->dialect }

sub next {
    my $self = shift;
    return undef if $self->done;
    $self->connection->_assert_row_scope($self->row_scope, $self->row_epoch)
        if defined $self->row_epoch;
    my $row = $self->_next;

    if ($self->only_one) {
        # Finalize before throwing so the statement is released (child reaped,
        # async/fork slot on the connection freed) even on the error path.
        if ($self->_next) {
            $self->set_done;
            croak "Expected only 1 row, but got more than one";
        }
        $self->set_done;
    }

    return $row;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $sth->_validate_row_identity_snapshot

Validate the optional bound-Row identity cell and raw primary-key tuple.

=back

=cut

sub _validate_row_identity_snapshot {
    my $self = shift;

    my $cell = $self->row_identity_cell;
    my $key  = $self->row_primary_key;
    croak "'row_identity_cell' and 'row_primary_key' must be provided together"
        if defined($cell) != defined($key);
    return unless $cell;

    croak "'row_identity_cell' must be a DBIx::QuickORM::RowIdentity"
        unless blessed($cell) && $cell->isa('DBIx::QuickORM::RowIdentity');
    croak "'row_primary_key' must be a nonempty arrayref of defined plain scalars"
        unless valid_raw_primary_key($key);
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
