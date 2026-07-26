package DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter;
use strict;
use warnings;

our $VERSION = '0.000029';

use parent 'SQL::Abstract';
use Role::Tiny::With qw/with/;
use DBIx::QuickORM::SQLBuilder::EmbeddedBind;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter - Upstream SQL::Abstract integration base

=head1 DESCRIPTION

Private base for the upstream-backed SQL builders. It supplies the
SQL::Abstract engine, its QuickORM bind adapter, and identifier quoting required
by the shared QuickORM integration role.

=head1 SYNOPSIS

    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter';

=head1 PUBLIC METHODS

=over 4

=item $builder = $class->new(%args)

Construct a builder using SQL::Abstract's normal constructor defaults. Direct
calls therefore return flat binds unless C<bindtype> is explicitly changed;
C<qorm_*> calls always normalize columns-shaped binds.

=back

=cut

sub new {
    my $class  = shift;
    my %params = @_ == 1 && ref($_[0]) eq 'HASH' ? %{$_[0]} : @_;

    my $self = $class->SUPER::new(%params);
    $self->_qorm_record_explicit_quoting(\%params);
    $self->_qorm_dialect_rebound(undef, $params{dialect}) if $params{dialect};
    return $self;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item @result = $builder->_qorm_engine_call($method, @args)

Call an upstream engine method with columns-shaped binds for QuickORM envelope
normalization.

=item @result = $builder->_qorm_render_select_statement($from, \%params, @args)

Expand and render a SELECT statement through SQL::Abstract's statement tree.
DISTINCT is inserted as a keyword node rather than by rewriting rendered SQL;
the shared integration appends pagination after normalizing engine binds.

=item @names = $builder->_qorm_sqlabstract_capability_names

Return the common native SQL::Abstract capability names.

=item $builder->_qorm_make_select_distinct($statement)

Insert a DISTINCT keyword node into an expanded SELECT statement.

=back

=cut

sub _qorm_engine_call {
    my $self = shift;
    my ($method, @args) = @_;
    local $self->{bindtype} = 'columns';
    return $self->$method(@args);
}

sub _qorm_sqlabstract_capability_names {
    my $self = shift;
    return qw{
        select insert update delete where condition_composition
        mandatory_criteria guard_analysis sqlabstract_native single_table_sources
    };
}

sub _qorm_render_select_statement {
    my $self = shift;
    my ($from, $params, $fields, $where, $order_by) = @_;

    my $statement = $self->_expand_statement(
        select => {
            from     => $from,
            select   => $fields,
            where    => $where,
            order_by => $order_by,
        },
    );
    $self->_qorm_make_select_distinct($statement)
        if $params->{distinct};

    local $self->{bindtype} = 'columns';
    return $self->render_statement($statement);
}

sub _qorm_make_select_distinct {
    my $self = shift;
    my ($statement) = @_;

    my $select = $statement->{'-select'}->{select};
    my @fields =
        ref($select) eq 'HASH' && ref($select->{'-op'}) eq 'ARRAY' && $select->{'-op'}->[0] eq ','
        ? @{$select->{'-op'}}
        : (',', $select);
    shift @fields;
    my $first = shift @fields;
    $statement->{'-select'}->{select} = {
        '-op' => [
            ',',
            {'-op' => [' ', {'-keyword' => 'distinct'}, $first]},
            @fields,
        ],
    };
    return;
}

with 'DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration';

# The base role is composed last because its qorm_* methods are fallbacks for
# operations the integration role above does not implement.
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
