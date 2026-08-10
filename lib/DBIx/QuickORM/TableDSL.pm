package DBIx::QuickORM::TableDSL;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM ();

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::TableDSL - Compile a standalone table declaration and remove its DSL.

=head1 DESCRIPTION

This compile-time helper is the preferred way to define a table in its own row
class. It passes its arguments to the C<DBIx::QuickORM> table builder while the
file is compiling. Finishing that standalone declaration removes exactly the
DSL wrappers still installed by C<DBIx::QuickORM>, before later methods in the
package are compiled.

The package must first import C<DBIx::QuickORM> with C<< type => 'table' >> and
must leave the C<builder> import under its usual name. Because the declaration
runs during compilation, a custom C<row_class> must already be loadable: a
declared C<row_class> is loaded with C<require>, so it needs its own file or an
existing C<%INC> entry. Use the ordinary C<table(...)> call after compilation
when a circular class-loading arrangement prevents that.

=head1 SYNOPSIS

    package My::ORM::Table::User;
    use DBIx::QuickORM type => 'table';

    use DBIx::QuickORM::TableDSL users => sub {
        column id => sub {
            primary_key;
            affinity 'numeric';
        };
    };

    sub display_name {
        my $self = shift;
        return $self->field('name');
    }

=head1 PUBLIC METHODS

=over 4

=item DBIx::QuickORM::TableDSL->import($name, sub { ... })

Compile one standalone table declaration in the calling package.

=back

=cut

sub import {
    my $class  = shift;
    my $caller = caller;

    my $builder_sub = do {
        no strict 'refs';
        *{"$caller\::builder"}{CODE};
    };

    croak "DBIx::QuickORM::TableDSL requires 'use DBIx::QuickORM type => \"table\"' first, leaving 'builder' under its own name"
        unless $builder_sub;

    my $builder = $builder_sub->();
    croak "DBIx::QuickORM::TableDSL requires the 'builder' import from DBIx::QuickORM, but '${caller}::builder' is something else"
        unless blessed($builder) && $builder->isa('DBIx::QuickORM');
    croak "DBIx::QuickORM::TableDSL requires 'use DBIx::QuickORM type => \"table\"' first, but $caller imported type '$builder->{type}'"
        unless $builder->{type} eq 'table';

    return $builder->table(@_);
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
