package DBIx::QuickORM::Role::Type;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;

use Role::Tiny;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::Type - Role defining the inflate/deflate type contract.

=head1 DESCRIPTION

Type classes (for example L<DBIx::QuickORM::Type::JSON> and
L<DBIx::QuickORM::Type::UUID>) consume this role to convert column values
between their database form and their inflated Perl form.

=head1 SYNOPSIS

    package My::Type;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_inflate { ... }
    sub qorm_deflate { ... }

=head1 THE TYPE CONTRACT

These are the methods a type is expected to provide. The role deliberately
does not enforce them at composition time, because a per-value type (such as
L<DBIx::QuickORM::Type::Raw>) is only ever asked for part of the contract.
Implement whichever ones apply to your type; a caller that reaches an
unimplemented one gets an ordinary missing-method error.

=over 4

=item $perl = $type->qorm_inflate(...)

Convert a raw database value into its inflated Perl form.

=item $raw = $type->qorm_deflate(...)

Convert an inflated value back to the form stored in the database.

=item $bool = $type->qorm_compare($a, $b)

Compare two values for equality. Returns true when the two values are the
same, false when they differ.

=item $affinity = $type->qorm_affinity(...)

Return the storage affinity (C<string>, C<numeric>, C<binary>, C<boolean>).

=item $sql_type = $type->qorm_sql_type($dialect)

Return the SQL column type to use for the given dialect. Reserved: the
shipped types implement it, but nothing in QuickORM calls it today. QuickORM
does not generate schema DDL, so this exists for code that does.

=back

=cut

=pod

=head1 PUBLIC METHODS

=over 4

=item $kind = $type->qorm_value_type(...)

Classify a caller-supplied value as C<raw> or C<inflated>. Return undef when
the representation cannot be determined safely. Row setters use this only
for defined, typed, unblessed values; SQL NULL is raw, blessed values are
inflated, and SQL-literal shapes require explicit disambiguation before this
method is called.

The default is deliberately unable to classify a value.

=item $bool = $type->qorm_valid_as_column_type

Return true when the type may be assigned to a schema column. Per-value
markers override this to return false.

=back

=cut

sub qorm_value_type           { undef }
sub qorm_valid_as_column_type { 1 }

=pod

=over 4

=item $type->qorm_register_type(...)

Register the type for schema autofill. The default croaks because not every
per-value type wrapper is a column type.

=back

=cut

sub qorm_register_type {
    my $this  = shift;
    my $class = ref($this) || $this;
    croak "'$class' does not implement qorm_register_type() and cannot be used with autotype()";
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
