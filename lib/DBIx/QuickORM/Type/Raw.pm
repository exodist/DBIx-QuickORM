package DBIx::QuickORM::Type::Raw;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::Type';

use Importer Importer => 'import';

our @EXPORT_OK = qw/raw/;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Type::Raw - Mark one value as already in database form.

=head1 DESCRIPTION

A thin wrapper around a single value that is already in its database
(deflated) form. When used as a value in a query it binds as-is rather than
being deflated again, which matters for types whose deflation is not
idempotent (JSON re-encodes a string, for example).

The row layer uses this wrapper when handing C<PENDING_RAW> values to the SQL
bind path.

This is intentionally B<not> a column type and cannot be used with C<autotype>;
it only ever wraps an individual value. It consumes the type role purely so the
existing bind path recognizes it and calls its C<qorm_deflate>, which hands the
value back untouched.

=head1 SYNOPSIS

    use DBIx::QuickORM::Type::Raw qw/raw/;

    my $value = raw($row->raw_stored_field('data'));
    my $other = $handle->RAW($stored_value);

=head1 EXPORTS

=over 4

=item $raw = raw($value)

Wrap one database-form value. An existing C<Type::Raw> value is returned
unchanged.

=back

=cut

sub raw {
    croak "raw() requires exactly one value" unless @_ == 1;
    my $value = shift;

    return $value if blessed($value) && $value->isa(__PACKAGE__);
    return __PACKAGE__->new($value);
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $raw = DBIx::QuickORM::Type::Raw->new($value)

Wrap a database-form value.

=item $value = $raw->qorm_deflate(%args)

Return the wrapped value unchanged; it is already in database form.

=item $bool = $raw->qorm_valid_as_column_type

Always false. This carrier marks individual values, not schema columns.

=back

=cut

sub new {
    my $class = shift;
    croak "new() requires exactly one value" unless @_ == 1;
    my ($value) = @_;
    return bless \$value, $class;
}

sub qorm_deflate              { ${$_[0]} }
sub qorm_valid_as_column_type { 0 }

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
