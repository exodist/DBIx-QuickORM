package DBIx::QuickORM::Role::SQLBuilder::StructuralSources;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use Role::Tiny;

requires qw{
    _qorm_capability_names
    _qorm_quote_identifier
    _qorm_trusted_expression
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::StructuralSources - Join and literal-source rendering.

=head1 DESCRIPTION

This producer feature renders QuickORM's structural Join and LiteralSource
objects without asking either source to manufacture SQL. Consumers provide
identifier quoting and decide how to embed the returned SQL in their language.
The required hooks are supplied by the base producer plus that concrete
language adapter.

=head1 SYNOPSIS

    package My::Builder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder::StructuralSources';

    package main;
    my $builder = My::Builder->new;

=head1 PRIVATE METHODS

=over 4

=item $sql = $builder->_qorm_render_join_source($join)

Render ordered join components, aliases, join kinds, and link column pairs.

=item $sql = $builder->_qorm_render_literal_source($source)

Render trusted literal source text, wrapping complete statements and quoting
any alias.

=item $fields = $builder->_qorm_render_join_fields($join, \@fields)

Return a fresh field list in which known structural C<alias.field> values are
quoted and aliased through the consumer's trusted-expression hook. Opaque
expressions pass through.

=back

=cut

sub _qorm_render_join_source {
    my $self = shift;
    my ($join) = @_;

    my $components = $join->components;
    my $order      = $join->order;
    my $out        = '';
    for my $alias (@$order) {
        my $component = $components->{$alias}
            or croak "Join has no component for alias '$alias'";
        my $table = $component->{table};
        croak "Join component '$alias' is not a table source"
            unless blessed($table) && $table->isa('DBIx::QuickORM::Schema::Table');

        my $table_name = $self->_qorm_quote_identifier($table->source_db_moniker);
        my $quoted_as  = $self->_qorm_quote_identifier($alias, single => 1);
        my $type       = $component->{type} // '';

        unless (length $out) {
            $out = "$table_name AS $quoted_as";
            next;
        }

        if ($type eq 'CROSS') {
            $out .= " CROSS JOIN $table_name AS $quoted_as";
            next;
        }

        my $link = $component->{link}
            or croak "Join component '$alias' has no link";
        my $from           = $component->{from};
        my $from_component = $components->{$from}
            or croak "Join component '$alias' refers to unknown alias '$from'";
        my $from_table = $from_component->{table};

        my $local = $link->local_columns;
        my $other = $link->other_columns;
        croak "Join component '$alias' has mismatched link columns"
            unless @$local == @$other;

        my @on;
        for my $i (0 .. $#$local) {
            my $joined_field = $table->field_db_name($other->[$i]);
            my $from_field   = $from_table->field_db_name($local->[$i]);
            push @on => $quoted_as . '.' . $self->_qorm_quote_identifier($joined_field, single => 1) . ' = ' . $self->_qorm_quote_identifier($from, single => 1) . '.' . $self->_qorm_quote_identifier($from_field, single => 1);
        }

        my $join_type = length($type) ? "$type JOIN" : 'JOIN';
        $out .= " $join_type $table_name AS $quoted_as ON (" . join(' AND ' => @on) . ')';
    }

    return $out;
}

sub _qorm_render_literal_source {
    my $self = shift;
    my ($source) = @_;

    my $sql   = $source->sql;
    my $alias = $source->alias;
    return "( $sql ) AS " . $self->_qorm_quote_identifier($alias // 'subquery', single => 1)
        if $source->complete_statement;
    return "$sql AS " . $self->_qorm_quote_identifier($alias, single => 1) if defined $alias;
    return $sql;
}

sub _qorm_render_join_fields {
    my $self = shift;
    my ($source, $fields) = @_;
    return $fields unless ref($fields) eq 'ARRAY';

    return [
        map {
            if (!ref($_) && $source->has_field($_)) {
                my $field = $source->field_db_name($_);
                my ($alias, $column) = split(/\./, $field, 2);
                my $sql = $self->_qorm_quote_identifier($alias, single => 1) . '.' . $self->_qorm_quote_identifier($column, single => 1) . ' AS ' . $self->_qorm_quote_identifier($field, single => 1);
                $self->_qorm_trusted_expression($sql);
            }
            else {
                $_;
            }
        } @$fields
    ];
}

around _qorm_capability_names => sub {
    my $orig = shift;
    my $self = shift;
    return (
        $self->$orig(@_),
        qw/structural_sources join_sources literal_sources/,
    );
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
