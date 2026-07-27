package DBIx::QuickORM::Util::Type;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Role::Tiny ();

use Importer Importer => 'import';

our @EXPORT_OK = qw/assert_column_type/;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Util::Type - Shared type-contract validation.

=head1 DESCRIPTION

Centralizes validation used by schema and DSL paths that accept QuickORM
column types.

=head1 SYNOPSIS

    use DBIx::QuickORM::Util::Type qw/assert_column_type/;

    my $type = assert_column_type($candidate);

=head1 EXPORTS

=over 4

=item $type = assert_column_type($type, $label)

Require a class or object to consume the QuickORM type role and permit use as
a schema column type.

=back

=cut

sub assert_column_type {
    my ($type, $label) = @_;
    $label //= "'$type'";

    croak "$label does not implement 'DBIx::QuickORM::Role::Type'"
        unless defined($type) && Role::Tiny::does_role($type, 'DBIx::QuickORM::Role::Type');

    croak "$label is a per-value type and cannot be used as a column type; use raw() or RAW() for individual values"
        unless $type->qorm_valid_as_column_type;

    return $type;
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
