package DBIx::QuickORM::SQLBuilder::Base;
use strict;
use warnings;

our $VERSION = '0.000029';

use Object::HashBase;
use Role::Tiny::With qw/with/;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::Base - Private partial-producer base class

=head1 DESCRIPTION

This private Object::HashBase class consumes the SQL-producer transport role
so concrete subclasses inherit construction and can adopt reusable feature
roles whose complete base-hook requirements are checked during composition.

=head1 SYNOPSIS

    use parent 'DBIx::QuickORM::SQLBuilder::Base';

=head1 ATTRIBUTES

The SQL-producer role supplies the builder attributes documented by
L<DBIx::QuickORM::Role::SQLBuilder>.

=cut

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
