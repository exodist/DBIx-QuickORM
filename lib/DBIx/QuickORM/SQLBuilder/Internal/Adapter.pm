package DBIx::QuickORM::SQLBuilder::Internal::Adapter;
use strict;
use warnings;

our $VERSION = '0.000029';

use parent 'DBIx::QuickORM::SQLBuilder::Internal::Engine';
use Role::Tiny::With qw/with/;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::Internal::Adapter - Private Internal producer base

=head1 DESCRIPTION

This private base composes the SQL::Abstract-compatible producer integration
and fallback transport role over the Internal engine. The public Internal
facade subclasses it before adopting optional producer feature roles, so
those roles can declare and verify their complete base-hook requirements.

=head1 SYNOPSIS

    use parent 'DBIx::QuickORM::SQLBuilder::Internal::Adapter';

=head1 PRIVATE METHODS

=over 4

=item @result = $builder->_qorm_engine_call($method, @args)

Call an Internal engine method with columns-shaped binds for execution-envelope
normalization.

=back

=cut

sub _qorm_engine_call {
    my $self = shift;
    my ($method, @args) = @_;
    local $self->{bindtype} = 'columns';
    return $self->$method(@args);
}

with 'DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration';
with 'DBIx::QuickORM::Role::SQLBuilder';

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
