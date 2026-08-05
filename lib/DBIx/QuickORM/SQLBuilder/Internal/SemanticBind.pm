package DBIx::QuickORM::SQLBuilder::Internal::SemanticBind;
use strict;
use warnings;

our $VERSION = '0.000029';

use Object::HashBase qw{
    <value
    <type
    <tracks_field
    <write_assignment
};

use overload q{""} => sub { $_[0]->{+VALUE} }, fallback => 1;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::Internal::SemanticBind - Internal semantic bind marker

=head1 DESCRIPTION

Private immutable marker used while Internal renders JSON values and paths.
Direct SQL-builder callers can pass the marker to DBI as a string; QuickORM's
integration instead recovers its explicit bind type and optional field
provenance.

=head1 SYNOPSIS

    my $bind = DBIx::QuickORM::SQLBuilder::Internal::SemanticBind->new(
        value            => $encoded,
        type             => 'raw',
        tracks_field     => 1,
        write_assignment => 1,
    );

=head1 ATTRIBUTES

=over 4

=item value

The database-ready scalar value.

=item type

The QuickORM bind type, C<raw> or C<untyped>.

=item tracks_field

True when a surrounding SQL::Abstract column name should be retained for row
state synchronization and Type/affinity metadata.

=item write_assignment

True when the tracked field is also the complete value assigned by a plain
write. Predicate and expression binds omit this flag.

=back

=head1 PUBLIC METHODS

=over 4

=item $spec = $bind->qorm_bind_spec($field)

Return a new QuickORM bind specification.

=back

=cut

sub qorm_bind_spec {
    my $self = shift;
    my ($field) = @_;
    return {
        value => $self->{+VALUE},
        type  => $self->{+TYPE},
        (
            $self->{+TRACKS_FIELD} && defined($field)
            ? (
                field => $field,
                ($self->{+WRITE_ASSIGNMENT} ? (write_assignment => 1) : ()),
                )
            : ()
        ),
    };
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
