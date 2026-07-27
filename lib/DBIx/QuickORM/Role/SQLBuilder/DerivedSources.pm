package DBIx::QuickORM::Role::SQLBuilder::DerivedSources;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed refaddr/;
use Role::Tiny;

requires qw{
    qorm_select
    _qorm_capability_names
    _qorm_quote_identifier
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::DerivedSources - Same-language Handle source rendering.

=head1 DESCRIPTION

This producer feature recursively builds a Handle used as a derived-table
source. The consuming producer renders the inner Handle, quotes its alias, and
retains every inner bind specification. Cross-producer and cross-connection
delegation is not performed: the inner Handle must select this exact producer
instance.
Consumers provide selection, capability, and identifier hooks.

=head1 SYNOPSIS

    package My::Builder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder::DerivedSources';

    package main;
    my $builder = My::Builder->new;

=head1 PRIVATE METHODS

=over 4

=item ($sql, $binds) = $builder->_qorm_render_derived_source($handle)

Build and wrap a compatible inner Handle. The returned bind list belongs to
the producer-owned inner envelope. Fresh bind specifications retain the inner
source as private deflation metadata after they are embedded into the outer
statement. The inner envelope is structurally checked when debug validation
is enabled.

=back

=cut

sub _qorm_render_derived_source {
    my $self = shift;
    my ($source) = @_;

    croak 'Derived source must be a DBIx::QuickORM::Handle'
        unless blessed($source) && $source->isa('DBIx::QuickORM::Handle');

    my $inner_builder = $source->sql_builder;
    croak ref($self) . ' cannot embed a derived Handle using incompatible producer ' . ref($inner_builder)
        unless refaddr($inner_builder) == refaddr($self);

    my $inner = $self->qorm_select(%{$source->sql_builder_request});
    $inner = DBIx::QuickORM::Role::SQLBuilder::_qorm_execution_envelope($self, $inner);
    my $alias = $source->subquery_alias // 'subquery';
    croak 'Derived source alias must be a defined plain scalar'
        if !defined($alias) || ref($alias);

    my $sql = '( ' . $inner->{statement} . ' ) AS ' . $self->_qorm_quote_identifier($alias, single => 1);
    return (
        $sql,
        [
            map {
                +{
                    %$_,
                    qorm_source => $_->{qorm_source} // $inner->{source},
                }
            } @{$inner->{bind}}
        ],
    );
}

around _qorm_capability_names => sub {
    my $orig = shift;
    my $self = shift;
    return ($self->$orig(@_), 'derived_sources');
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
