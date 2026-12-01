package DBIx::QuickORM::SchemaBuilder::Table::Temp;
use strict;
use warnings;

our $VERSION = '0.000033';

use parent 'DBIx::QuickORM::SchemaBuilder::Table';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SchemaBuilder::Table::Temp - Describe a temporary table, then build it.

=head1 DESCRIPTION

What C<< $orm->temp_table >> returns or passes to its block. It describes the
table as L<DBIx::QuickORM::SchemaBuilder::Table> does, and C<build> creates it
as a temporary table on the ORM's current connection.

=head1 SYNOPSIS

    my $builder = $orm->temp_table(name => 'staged');
    $builder->add_field(id => db_type => 'integer', primary_key => 1);
    my $temp = $builder->build;

=head1 PUBLIC METHODS

=over 4

=item $temp = $builder->build

Creates the table and returns its L<DBIx::QuickORM::Source::Table::Temp>.
Croaks when called twice, when there are no fields, or when the primary key
is given both ways or names a field not added.

=back

=cut

sub build {
    my $self = shift;
    return $self->_finish(sub { $self->orm->_build_temp_table($self) });
}

1;

__END__

=head1 SOURCE

The source code repository for DBIx-QuickORM can be found at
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
