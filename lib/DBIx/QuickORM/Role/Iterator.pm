package DBIx::QuickORM::Role::Iterator;
use strict;
use warnings;

our $VERSION = '0.000029';

use Role::Tiny;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::Iterator - Behavioral contract for query iterators.

=head1 DESCRIPTION

Iterator classes selected by a Handle consume this role and provide the stable
C<from_generator> construction entry point plus the ordinary cursor methods.

=head1 SYNOPSIS

    package My::Iterator;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::Iterator';

=head1 REQUIRED METHODS

The class method C<from_generator> receives named arguments. C<generator> is a
required coderef which returns one item per call and C<ready> is an optional
coderef used by asynchronous iterators. It returns a fully initialized
instance of the selected class.

The instance methods C<next>, C<first>, C<last>, C<list>, and C<ready> provide
the ordinary cursor contract.

=cut

requires qw{
    from_generator
    next
    first
    last
    list
    ready
};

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
