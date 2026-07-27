package DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions;
use strict;
use warnings;

our $VERSION = '0.000029';

use Role::Tiny;
use Role::Tiny::With qw/with/;

with qw{
    DBIx::QuickORM::Role::SQLBuilder::StructuralSources
    DBIx::QuickORM::Role::SQLBuilder::DerivedSources
    DBIx::QuickORM::Role::SQLBuilder::Count
    DBIx::QuickORM::Role::SQLBuilder::Upsert
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions - Shipped reusable SQL-builder extensions.

=head1 DESCRIPTION

This umbrella composes the reusable QuickORM producer features for structural
Join and LiteralSource rendering, same-language derived Handles, semantic
counting, and dialect-assisted upserts. Producers may consume the individual
roles instead when they intentionally support only a subset. Generated SELECT
projection rendering is adopted separately because LiteralSQL consumes this
umbrella while intentionally retaining opaque result shapes.

The umbrella does not define a condition or expression language. Its consumers
still own their opaque query language and must supply the quoting and operation
hooks required by the feature roles.

=head1 SYNOPSIS

    package My::Builder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions';

    package main;
    my $builder = My::Builder->new;

=cut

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
