package DBIx::QuickORM::SQLBuilder::CriterionBind;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
sub new;
use Object::HashBase qw{
    +value
    <representation
    +bind_args
    <guard_observation
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::CriterionBind - Internal SQL::Abstract criterion bind marker.

=head1 DESCRIPTION

This private marker carries a mandatory criterion's value provenance and DBI
arguments through SQL::Abstract. The shared adapter removes the marker while
normalizing the final bind specifications, before any value reaches DBI or a
field type.

=head1 SYNOPSIS

    my $marker = DBIx::QuickORM::SQLBuilder::CriterionBind->new(
        value             => $value,
        representation    => 'raw',
        bind_args         => \@bind_args,
        guard_observation => 1,
    );

=head1 ATTRIBUTES

=over 4

=item value

The value to bind.

=item representation

C<ordinary> when field deflation is required, or C<raw> when the value is
already in database form.

=item bind_args

Optional arrayref of arguments passed after the value to C<bind_param>.

=item guard_observation

True when this criterion is an exact CAS guard observation whose sent value
must be retained for Row-state synchronization.

=back

=head1 PUBLIC METHODS

=over 4

=item $marker = $class->new(%params)

Validate and retain the value provenance and optional DBI arguments supplied
by trusted criteria rendering.

=item $value = $marker->value

Return the private value.

=item $bind_args = $marker->bind_args

Return the private DBI bind arguments, or undef.

=item $bool = $marker->guard_observation

Return whether this criterion is an exact CAS guard observation.

=back

=cut

sub new {
    my $class  = shift;
    my %params = @_;

    croak "Criterion bind representation must be 'ordinary' or 'raw'"
        unless defined($params{representation})
        && ($params{representation} eq 'ordinary' || $params{representation} eq 'raw');
    croak "Criterion bind 'bind_args' must be an arrayref"
        if defined($params{bind_args}) && ref($params{bind_args}) ne 'ARRAY';
    croak "Criterion bind 'guard_observation' must be exactly 1"
        if exists($params{guard_observation})
        && (!defined($params{guard_observation})
        || ref($params{guard_observation})
        || $params{guard_observation} ne '1');

    return bless(
        {
            VALUE()          => $params{value},
            REPRESENTATION() => $params{representation},
            (defined($params{bind_args})        ? (BIND_ARGS()         => $params{bind_args}) : ()),
            (exists($params{guard_observation}) ? (GUARD_OBSERVATION() => 1)                  : ()),
        },
        $class,
    );
}

sub value {
    my $self = shift;
    return $self->{+VALUE};
}

sub bind_args {
    my $self = shift;
    return $self->{+BIND_ARGS};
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
