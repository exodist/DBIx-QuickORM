package DBIx::QuickORM::Role::SQLBuilder::Upsert;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use List::Util qw/max/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/literal_write_value/;
use Role::Tiny;

requires qw{
    qorm_envelope
    qorm_insert
    qorm_assert_no_criteria
    _qorm_capability_names
    _qorm_keyword
    _qorm_quote_identifier
    _qorm_require_dialect
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::Upsert - Dialect-assisted structural upserts.

=head1 DESCRIPTION

This producer feature extends a structural insert envelope with the active
dialect's conflict clause. Non-key fields become the conflict update set,
using the same ordinary and literal write-value contract as the insert.
Consumers provide insert, criteria, dialect, envelope, keyword, identifier,
and capability hooks through the base producer contract and their language
adapter.

=head1 SYNOPSIS

    package My::Builder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder::Upsert';

    package main;
    my $builder = My::Builder->new;

=head1 PUBLIC METHODS

=over 4

=item $envelope = $builder->qorm_upsert(source => $source, insert => \%data, conflict_update => \%changes, ...)

=item $envelope = $builder->qorm_upsert(source => $source, update => \%data, conflict_update => \%changes, ...)

Build an upsert keyed by the source primary key. When the insert contains only
key fields and C<conflict_update> supplies no non-key fields, the dialect
supplies a no-op assignment so RETURNING can still produce a row. The legacy
C<update> spelling is an alias for the insert payload. C<conflict_update> adds
or overrides assignments only in the conflict-update arm; primary-key fields
are excluded after that overlay. C<group_by> and C<having> are rejected at
operation entry.

=back

=cut

sub qorm_upsert {
    my $self   = shift;
    my %params = @_;

    croak "upsert() with a 'group_by' clause is not currently supported" if defined $params{group_by};
    croak "upsert() with a 'having' clause is not currently supported"   if defined $params{having};

    my $data                = delete $params{insert} // delete $params{update};
    my $returning           = delete $params{returning};
    my $has_conflict_update = exists $params{conflict_update};
    my $conflict_update     = delete $params{conflict_update};
    croak "upsert requires an insert hashref" unless ref($data) eq 'HASH';
    croak "upsert conflict_update must be a hashref"
        if $has_conflict_update && ref($conflict_update) ne 'HASH';
    my $source  = $params{source} or croak "No source provided";
    my $dialect = $self->_qorm_require_dialect('upsert');

    my $pk = $source->primary_key;
    croak "upsert cannot be used on a table without a primary key"
        unless $pk && @$pk;
    $self->qorm_assert_no_criteria(\%params);

    return $self->_qorm_structural_upsert(
        %params,
        insert      => $data,
        returning   => $returning,
        primary_key => $pk,
        ($has_conflict_update ? (conflict_update => $conflict_update) : ()),
        )
        if $dialect->supports_on_conflict
        && $self->can('_qorm_structural_upsert');

    my $envelope = $self->qorm_insert(%params, insert => $data);

    my $changes = {%$data};
    $changes->{$_} = $conflict_update->{$_} for $has_conflict_update ? keys %$conflict_update : ();
    delete $changes->{$_} for @$pk;

    my @bind       = @{$envelope->{bind}};
    my $next_param = (max(map { $_->{param} } @bind) // 0) + 1;

    my $pk_db    = [map { $source->field_db_name($_) } @$pk];
    my $conflict = $dialect->upsert_statement($pk_db);
    my @assignments;
    for my $field (sort keys %$changes) {
        my ($assignment, @assignment_bind) = $self->_qorm_upsert_assignment(
            $field,
            $changes->{$field},
            $source,
            \$next_param,
        );
        push @assignments => $assignment;
        push @bind        => @assignment_bind;
    }

    unless (@assignments) {
        my $column = $self->_qorm_quote_identifier($pk_db->[0], single => 1);
        push @assignments => $dialect->upsert_noop_assignment($column);
    }

    my $returning_sql = $self->_qorm_upsert_returning($source, $returning);
    $envelope->{statement} = join(
        ' ' => grep { length } $envelope->{statement},
        $conflict,
        join(', ' => @assignments),
        $returning_sql,
    );
    $envelope->{bind} = \@bind;
    return $self->qorm_envelope($envelope);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item ($sql, @bind) = $builder->_qorm_upsert_assignment($field, $value, $source, \$next_param)

Render one conflict-update assignment and advance the caller's bind position.

=item $sql = $builder->_qorm_upsert_returning($source, \@fields)

Render a structural RETURNING clause after the conflict update clause. A single
field name may be given in place of a one-element list, and only undef or an
empty list renders nothing (a falsey name such as C<'0'> is a field).

=back

=cut

sub _qorm_upsert_assignment {
    my $self = shift;
    my ($field, $value, $source, $next_param) = @_;

    my $db_field = $source->field_db_name($field);
    my $column   = $self->_qorm_quote_identifier($db_field, single => 1);

    if (blessed($value) && $value->isa('DBIx::QuickORM::SQLBuilder::LiteralExpression')) {
        croak ref($self) . ' does not support structured literal expressions'
            unless $self->DOES('DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions');
        my ($sql, $binds) = $self->_qorm_literal_parts($value, $source);
        my @bind;
        for my $bind (@$binds) {
            push @bind => {%$bind, param => $$next_param};
            $$next_param += 1;
        }
        return ("$column = $sql", @bind);
    }

    unless (literal_write_value($value)) {
        my $bind = {
            field            => $db_field,
            value            => $value,
            type             => 'field',
            param            => $$next_param,
            write_assignment => 1,
        };
        $$next_param += 1;
        return ("$column = ?", $bind);
    }

    return ("$column = $$value") if ref($value) eq 'SCALAR';

    my ($sql, @values) = @$value;
    my @bind = map {
        my $bind = {
            field => $db_field,
            value => $_,
            type  => 'field',
            param => $$next_param,
        };
        $$next_param += 1;
        $bind;
    } @values;
    return ("$column = $$sql", @bind);
}

sub _qorm_upsert_returning {
    my $self = shift;
    my ($source, $returning) = @_;
    return ''                 unless defined($returning);
    $returning = [$returning] unless ref($returning);
    croak 'upsert returning fields must be an arrayref'
        unless ref($returning) eq 'ARRAY';
    return '' unless @$returning;

    my @fields = map {
        $self->_qorm_quote_identifier(
            $source->field_db_name($_),
            single => 1,
        )
    } @$returning;
    return $self->_qorm_keyword('returning') . ' ' . join(', ' => @fields);
}

around _qorm_capability_names => sub {
    my $orig = shift;
    my $self = shift;
    return ($self->$orig(@_), 'upsert');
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
