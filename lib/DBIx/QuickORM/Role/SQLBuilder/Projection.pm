package DBIx::QuickORM::Role::SQLBuilder::Projection;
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

DBIx::QuickORM::Role::SQLBuilder::Projection - Render generated SELECT projections.

=head1 DESCRIPTION

This producer feature renders producer-neutral
L<DBIx::QuickORM::Projection> records into stable SQL output labels. It is
consumed by Internal and SQLAbstractPlus, but not by the narrow SQLAbstract
producer.

=head1 SYNOPSIS

    package My::SQLBuilder;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::SQLBuilder::Projection';

=head1 PRIVATE METHODS

=over 4

=item $fields = $builder->_qorm_render_projection($projection, $fields)

Render known projection records as trusted physical expressions with stable
ORM-facing aliases. Opaque records retain the corresponding producer-language
field expression.

=item $order = $builder->_qorm_translate_projection_order($source, $order)

Translate and qualify known ordering fields against their physical source
expressions so an output alias cannot capture a different physical column.

=cut

sub _qorm_render_projection {
    my $self = shift;
    my ($projection, $fields) = @_;

    croak 'Projection rendering requires a DBIx::QuickORM::Projection'
        unless blessed($projection)
        && $projection->isa('DBIx::QuickORM::Projection');
    return $fields
        unless ref($fields) eq 'ARRAY';

    my $records = $projection->records;
    croak 'Projection and SELECT field lists have different lengths'
        unless @$records == @$fields;

    my @out;
    for my $idx (0 .. $#$records) {
        my $record = $records->[$idx];
        my $expr   = $record->{expression};
        unless (defined($record->{name})
            && ref($expr) eq 'HASH'
            && blessed($expr->{source})
            && defined($expr->{field}))
        {
            push @out => $fields->[$idx];
            next;
        }

        my $source   = $expr->{source};
        my $physical = $source->field_db_name($expr->{field});
        my $sql;
        if (defined $expr->{qualifier}) {
            $sql = $self->_qorm_quote_identifier($expr->{qualifier}, single => 1) . '.' . $self->_qorm_quote_identifier($physical, single => 1);
        }
        elsif ($source->isa('DBIx::QuickORM::Handle')) {
            $sql = $self->_qorm_quote_identifier($source->source_orm_name, single => 1) . '.' . $self->_qorm_quote_identifier($physical, single => 1);
        }
        else {
            $sql = $self->_qorm_quote_identifier($physical, single => 1);
        }

        my $name = $record->{name};
        if (defined($expr->{qualifier}) || $physical ne $name) {
            $sql .= ' AS ' . $self->_qorm_quote_identifier($name, single => 1);
        }

        push @out => $self->_qorm_trusted_expression($sql);
    }

    return \@out;
}

sub _qorm_translate_projection_order {
    my $self = shift;
    my ($source, $order) = @_;

    my $ref = ref $order;
    return $self->_qorm_projection_order_field($source, $order)
        unless $ref;

    if ($ref eq 'ARRAY') {
        return [map { $self->_qorm_translate_projection_order($source, $_) } @$order];
    }

    if ($ref eq 'HASH') {
        my %out;
        for my $key (keys %$order) {
            my $value = $order->{$key};
            $out{$key} =
                ref($value) eq 'ARRAY'
                ? [map { $self->_qorm_projection_order_field($source, $_) } @$value]
                : $self->_qorm_projection_order_field($source, $value);
        }
        return \%out;
    }

    return $order;
}

=pod

=item $field = $builder->_qorm_projection_order_field($source, $field)

Translate one plain ordering field to a trusted, qualified physical
identifier. Literal producer expressions pass through unchanged.

=back

=cut

sub _qorm_projection_order_field {
    my $self = shift;
    my ($source, $field) = @_;
    return $field if !defined($field) || ref($field) || !$source->has_field($field);

    my $physical = $source->field_db_name($field);
    my ($qualifier, $column, $single_qualifier);

    if ($source->isa('DBIx::QuickORM::Join')) {
        ($qualifier, $column) = split(/\./, $physical, 2);
        $single_qualifier = 1;
    }
    elsif ($source->isa('DBIx::QuickORM::Schema::Table')) {
        $qualifier = $source->source_db_moniker;
        $column    = $physical;
    }
    elsif ($source->isa('DBIx::QuickORM::Handle')) {
        $qualifier        = $source->source_orm_name;
        $column           = $physical;
        $single_qualifier = 1;
    }
    else {
        return $self->_qorm_trusted_expression(
            $self->_qorm_quote_identifier($physical),
        );
    }

    my $sql = $self->_qorm_quote_identifier(
        $qualifier,
        ($single_qualifier ? (single => 1) : ()),
    ) . '.' . $self->_qorm_quote_identifier($column, single => 1);
    return $self->_qorm_trusted_expression($sql);
}

around _qorm_capability_names => sub {
    my $orig = shift;
    my $self = shift;
    return (
        $self->$orig(@_),
        qw/generated_select_projections stable_result_labels/,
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
