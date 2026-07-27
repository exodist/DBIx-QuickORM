package DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;
use strict;
use warnings;

our $VERSION = '0.000029';

use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::SQLAbstractPlus - SQL::Abstract with QuickORM extensions.

=head1 DESCRIPTION

This builder combines native L<SQL::Abstract> conditions and ordering with
QuickORM's stable extensions. It preserves the historical default behavior:
pagination and distinct selection, structural sources, literal write values,
count, and dialect-assisted upsert.

Internal is the connection default. Select this builder explicitly when the
external SQL::Abstract-backed compatibility language is wanted. The sibling
L<DBIx::QuickORM::SQLBuilder::SQLAbstract> deliberately exposes a narrower
upstream-native contract so future SQL::Abstract features can be adopted there
without changing the stable extension language here.

=head1 SYNOPSIS

    use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

    my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
    my @rows = $connection->handle('people')
        ->sql_builder($builder)
        ->where({surname => 'smith'})
        ->limit(10)
        ->all;

=head1 PUBLIC METHODS

=over 4

=item $caps = $builder->qorm_capabilities

Report the native SQL::Abstract and current QuickORM extension capabilities.

=item $expr = $builder->literal(sql => $sql, binds => \@binds)

Construct a producer-owned trusted SQL value for structural writes. See
L<DBIx::QuickORM::Manual::SQLBuilder/STRUCTURED WRITE EXPRESSIONS>.

=back

=cut

=pod

=head1 PRIVATE METHODS

=over 4

=item @names = $builder->_qorm_capability_names

Report the native SQL::Abstract and adopted QuickORM extension capabilities.

=back

=cut

sub _qorm_capability_names {
    my $self = shift;
    return (
        $self->_qorm_sqlabstract_capability_names,
        qw/sqlabstract_plus pagination distinct literal_writes/,
    );
}

use Role::Tiny::With qw/with/;
with qw{
    DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions
    DBIx::QuickORM::Role::SQLBuilder::Projection
    DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions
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
