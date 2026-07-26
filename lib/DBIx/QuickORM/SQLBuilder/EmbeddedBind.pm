package DBIx::QuickORM::SQLBuilder::EmbeddedBind;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
sub new;
use Object::HashBase qw{+bind_spec};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::EmbeddedBind - Internal nested-envelope bind marker.

=head1 DESCRIPTION

This private marker carries a complete bind specification through
SQL::Abstract while it embeds a derived query. The outer adapter restores the
specification at its new placeholder position.

=head1 SYNOPSIS

    my $marker = DBIx::QuickORM::SQLBuilder::EmbeddedBind->new(\%bind_spec);
    my $copy = $marker->spec;

=head1 ATTRIBUTES

=over 4

=item bind_spec

The private bind specification.

=back

=head1 PUBLIC METHODS

=over 4

=item $marker = DBIx::QuickORM::SQLBuilder::EmbeddedBind->new(\%spec)

Validate and retain one trusted, private bind specification.

=item $spec = $marker->spec

Return the private specification.

=back

=cut

sub new {
    my $class = shift;
    my ($input) = @_;
    croak 'Embedded bind specification must be a hashref'
        unless ref($input) eq 'HASH';
    croak "Embedded bind specification 'bind_args' must be an arrayref"
        if exists($input->{bind_args}) && ref($input->{bind_args}) ne 'ARRAY';

    return bless {BIND_SPEC() => $input}, $class;
}

sub spec {
    my $self = shift;
    return $self->{+BIND_SPEC};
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
