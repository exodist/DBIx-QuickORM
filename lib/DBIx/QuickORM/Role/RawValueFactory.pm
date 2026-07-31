package DBIx::QuickORM::Role::RawValueFactory;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp                      ();
use DBIx::QuickORM::Type::Raw ();
use Role::Tiny;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::RawValueFactory - Shared raw-value construction method.

=head1 DESCRIPTION

Provides C<RAW($value)> to common QuickORM runtime objects. It returns a
L<DBIx::QuickORM::Type::Raw> value without conversion.

=head1 SYNOPSIS

    my $stored = $row->RAW($row->raw_stored_field('payload'));

=head1 PUBLIC METHODS

=over 4

=item $raw = $object->RAW($value)

Wrap exactly one database-form value. An existing raw wrapper is returned
unchanged.

=back

=cut

sub RAW {
    shift;
    Carp::croak("RAW() requires exactly one value") unless @_ == 1;
    return DBIx::QuickORM::Type::Raw::raw($_[0]);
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
