package DBIx::QuickORM::Role::JoinRow;
use strict;
use warnings;

our $VERSION = '0.000029';

use Role::Tiny;
with 'DBIx::QuickORM::Role::RawValueFactory';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::JoinRow - Contract for joined result facades.

=head1 DESCRIPTION

A joined result has component Rows rather than one RowIdentity and RowState.
This role distinguishes that contract from L<DBIx::QuickORM::Role::Row>.

=head1 SYNOPSIS

    package My::JoinRow;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::JoinRow';

=head1 REQUIRED METHODS

=cut

requires qw{
    source
    connection
    by_alias
    by_source
    field
    fields
    raw_field
    raw_fields
    is_valid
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
