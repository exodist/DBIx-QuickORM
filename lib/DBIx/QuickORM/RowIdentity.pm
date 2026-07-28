package DBIx::QuickORM::RowIdentity;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;

use Object::HashBase qw{
    +connection
    <source
    <lineage
    <epoch
    <token
    <detached_state
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::RowIdentity - Internal canonical identity for Row facades.

=head1 DESCRIPTION

One identity cell represents a live Row lineage within a Connection epoch.
Any number of public Row facades may share the cell. RowScope owns mutable
state and primary-key coordinates; the cell owns neither a global key nor a
public facade.

=head1 SYNOPSIS

    my $cell = DBIx::QuickORM::RowIdentity->new(
        connection => $connection,
        source     => $source,
        lineage    => $lineage,
        epoch      => $epoch,
    );

=head1 ATTRIBUTES

=over 4

=item connection

Owning Connection. A public facade keeps its connection epoch alive through
this cell.

=item source

Exact Row source object.

=item lineage

Stable identifier within the Connection.

=item epoch

Connection epoch in which the cell was created.

=item token

Opaque inert public comparison token. The token does not retain this identity
cell, its Row state, any facade, or the owning Connection.

=item detached_state

Immutable RowState for a detached identity.

=back

=head1 PUBLIC METHODS

=over 4

=item $cell->init

Validate managed or detached identity storage.

=item $connection = $cell->connection

Return the owning Connection while it remains alive.

=item $bool = $cell->detached

True for a detached snapshot identity.

=item $cell = DBIx::QuickORM::RowIdentity->coerce($candidate)

Return a RowIdentity unchanged or extract the canonical cell from a public Row
facade. Other values croak.

=back

=cut

sub init {
    my $self = shift;

    my $connection = $self->{+CONNECTION};
    croak "'connection' must be a DBIx::QuickORM::Connection instance"
        unless blessed($connection) && $connection->isa('DBIx::QuickORM::Connection');
    croak "'source' must be a Row source"
        unless blessed($self->{+SOURCE})
        && $self->{+SOURCE}->DOES('DBIx::QuickORM::Role::Source');

    my $managed  = defined $self->{+LINEAGE};
    my $detached = $self->{+DETACHED_STATE};
    croak "A Row identity must be managed or detached, not both"
        if $managed && $detached;
    croak "A Row identity requires 'lineage' or 'detached_state'"
        unless $managed || $detached;
    croak "A managed Row identity requires a positive epoch"
        if $managed
        && (!defined($self->{+EPOCH})
        || ref($self->{+EPOCH})
        || $self->{+EPOCH} !~ m{\A[1-9][0-9]*\z});
    croak "Invalid detached Row state"
        if $detached
        && !(blessed($detached) && $detached->isa('DBIx::QuickORM::RowState'));

    $self->{+TOKEN} //= [];
    return;
}

sub connection { $_[0]->{+CONNECTION} }
sub detached   { $_[0]->{+DETACHED_STATE} ? 1 : 0 }

sub coerce {
    my $class = shift;
    my ($candidate) = @_;
    croak "A blessed Row identity is required" unless blessed($candidate);
    return $candidate if $candidate->isa($class);
    return $candidate->_identity_cell
        if $candidate->DOES('DBIx::QuickORM::Role::Row');
    croak "A DBIx::QuickORM::RowIdentity or Row facade is required";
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
