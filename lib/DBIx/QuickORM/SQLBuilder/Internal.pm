package DBIx::QuickORM::SQLBuilder::Internal;
use strict;
use warnings;

our $VERSION = '0.000029';

use parent 'DBIx::QuickORM::SQLBuilder::Internal::Adapter';
use Carp qw/croak/;
use Exporter 'import';
use Role::Tiny::With qw/with/;

our @EXPORT_OK = qw/is_plain_value is_literal_value is_undef_value/;
*is_plain_value   = \&DBIx::QuickORM::SQLBuilder::Internal::Engine::is_plain_value;
*is_literal_value = \&DBIx::QuickORM::SQLBuilder::Internal::Engine::is_literal_value;
*is_undef_value   = \&DBIx::QuickORM::SQLBuilder::Internal::Engine::is_undef_value;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::Internal - Maintained SQL::Abstract-compatible builder

=head1 DESCRIPTION

The in-tree SQL builder combines SQL::Abstract 2 core-compatible expressions
with maintained full-statement structures and QuickORM's stable producer
extensions. It supports both the ordinary SQL::Abstract methods and the
C<qorm_*> operation contract used by Handles.

The engine is derived from SQL::Abstract 2.000001. Core SQL::Abstract query,
expression, quoting, and bind behavior is retained. External SQL::Abstract
plugins, lazy statement parts, DBIx::Class-private behavior, and legacy
SQL::Abstract 1.x subclass-hook rewiring are not supported.

=head1 SYNOPSIS

    use DBIx::QuickORM::SQLBuilder::Internal;

    my $builder = DBIx::QuickORM::SQLBuilder::Internal->new;
    my ($sql, @bind) = $builder->select(
        'person',
        [qw/id name/],
        {active => 1},
        {-asc => 'name'},
    );

    my @rows = $connection->handle('person')
        ->sql_builder('Internal')
        ->where({active => 1})
        ->all;

=head1 ATTRIBUTES

=over 4

=item dialect

The connection dialect when this builder is connection-owned.

=back

=head1 ORIGIN AND COMPATIBILITY

Internal is a maintained in-tree fork of SQL::Abstract 2.000001 core plus its
ExtraClauses full-statement implementation. Its SQL::Abstract core compatibility
preserves the documented construction, condition, ordering, quoting, CRUD,
value, and bind-order interfaces. The original project and contributors are
credited under L</SOURCE>.

The compatibility promise excludes arbitrary SQL::Abstract plugins, lazy
statement parts, undocumented object layout, DBIx::Class-private helpers, and
SQL::Abstract 1.x subclass-hook rewiring. Internal owns its additional
QuickORM and JSON language, while the separate SQLAbstract builder remains the
strict upstream-backed choice.

=head1 EXPORTS

=over 4

=item is_plain_value

=item is_literal_value

=item is_undef_value

The SQL::Abstract-compatible value classifiers, available on request.

=back

=head1 PUBLIC METHODS

=over 4

=item $builder = $class->new(%args)

Construct an Internal builder. SQL::Abstract's documented core options are
accepted. Direct calls use SQL::Abstract's normal flat bind list by default;
the C<qorm_*> methods produce QuickORM's structured bind metadata.

=item $builder->select(...)

=item $builder->insert(...)

=item $builder->update(...)

=item $builder->delete(...)

=item $builder->where(...)

Use the SQL::Abstract 2-compatible direct-engine interface.

C<insert> additionally accepts PostgreSQL/SQLite-style C<on_conflict> options
when the bound dialect supports them. C<undef> means C<DO NOTHING>; an
arrayref contains a target field or field list followed by an update hash;
scalar-reference and bound-literal forms provide trusted conflict SQL.

=item $envelope = $builder->qorm_select(%params)

=item $envelope = $builder->qorm_insert(%params)

=item $envelope = $builder->qorm_update(%params)

=item $envelope = $builder->qorm_delete(%params)

=item $envelope = $builder->qorm_where(%params)

Use the QuickORM producer interface. Structural sources, pagination, distinct
selection, count, literal writes, and dialect-assisted upsert are supported.

=item $expr = $builder->literal(sql => $sql, binds => \@binds)

Construct a producer-owned trusted SQL value for structural writes. See
L<DBIx::QuickORM::Manual::SQLBuilder/STRUCTURED WRITE EXPRESSIONS>.

=item C<< {-json => $perl_value} >>

=item C<< {-json_extract => [$document, \@path]} >>

=item C<< {-json_extract_text => [$document, \@path]} >>

=item C<< {-json_path_exists => [$document, \@path]} >>

=item C<< {-json_contains => [$document, $perl_value]} >>

Internal's semantic JSON nodes bind canonical JSON and render structured path
operations through the connection dialect. Containment is available only when
the dialect reports compatible semantics. See
L<DBIx::QuickORM::Manual::SQLBuilder/INTERNAL JSON LANGUAGE>.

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

sub insert {
    my $self = shift;
    my ($table, $data, $options) = @_;

    if (ref($table) eq 'HASH' && exists($table->{on_conflict})) {
        my %copy = %$table;
        $copy{on_conflict} = $self->_normalize_on_conflict($copy{on_conflict});
        return $self->SUPER::insert(\%copy);
    }

    return $self->SUPER::insert($table, $data, $options)
        unless $options && exists($options->{on_conflict});
    my %copy = %$options;
    $copy{on_conflict} = $self->_normalize_on_conflict($copy{on_conflict});
    return $self->SUPER::insert($table, $data, \%copy);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item @names = $builder->_qorm_capability_names

Report Internal's complete semantic capability set.

=cut

sub _qorm_capability_names {
    my $self = shift;
    return qw{
        select insert update delete where condition_composition
        mandatory_criteria guard_analysis sqlabstract_native sqlabstract_plus
        internal_sql_builder single_table_sources pagination distinct literal_writes
    };
}

=pod

=item $quoted = $builder->_qorm_quote_identifier($name, %params)

Quote an identifier for QuickORM structural extensions.

=item @result = $builder->_qorm_render_select_statement($from, \%params, @args)

Render QuickORM's DISTINCT parameter as a native Internal statement clause.
The shared integration appends pagination after normalizing engine binds.

=item $envelope = $builder->_qorm_structural_upsert(%params)

Render conflict target, update assignments, and returning fields through the
Internal statement structure.

=item @args = $builder->_insert_args(\%params, $source)

Attach a normalized structural conflict node to the Internal insert arguments.

=item $node = $builder->_normalize_on_conflict($value)

Validate and normalize one direct-engine conflict option without modifying the
caller-owned options hash.

=back

=cut

sub _qorm_render_select_statement {
    my $self = shift;
    my ($from, $params, $fields, $where, $order_by) = @_;

    my %select = (
        from     => $from,
        select   => $fields,
        where    => $where,
        order_by => $order_by,
        distinct => $params->{distinct} ? 1 : undef,
    );

    return $self->_qorm_engine_call(select => \%select);
}

sub _qorm_structural_upsert {
    my $self   = shift;
    my %params = @_;

    my $data            = delete $params{insert};
    my $returning       = delete $params{returning};
    my $pk              = delete $params{primary_key};
    my $conflict_update = delete $params{conflict_update};
    my $changes         = {%$data};
    $changes->{$_} = $conflict_update->{$_} for $conflict_update ? keys %$conflict_update : ();
    delete $changes->{$_} for @$pk;

    unless (keys %$changes) {
        my $field  = $pk->[0];
        my $quoted = $self->_qorm_quote_identifier(
            $params{source}->field_db_name($field),
            single => 1,
        );
        $changes->{$field} = \$quoted;
    }

    $returning = [$returning] if defined($returning) && !ref($returning);
    return $self->qorm_insert(
        %params,
        insert            => $data,
        returning         => $returning,
        _qorm_on_conflict => [$pk, $changes],
    );
}

sub _insert_args {
    my $self = shift;
    my ($params, $source) = @_;
    my $conflict = delete $params->{_qorm_on_conflict};

    my @args = DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration::_insert_args(
        $self,
        $params,
        $source,
    );
    return @args unless $conflict;

    my ($target, $set) = @$conflict;
    $target = [map { $source->field_db_name($_) } @$target];
    $set    = $self->_translate_data($source, $set);
    $set    = $self->_format_insert_and_update_data($set, $source);

    my $options = @args > 1 ? pop @args : {};
    $options = {%$options, on_conflict => [$target, $set]};
    return (@args, $options);
}

sub _normalize_on_conflict {
    my $self = shift;
    my ($value) = @_;

    my $dialect = $self->_qorm_require_dialect('on_conflict');
    croak "Dialect '" . $dialect->dialect_name . "' does not support on_conflict"
        unless $dialect->supports_on_conflict;

    return {do_nothing => 1} unless defined $value;
    return {literal    => $value}
        if DBIx::QuickORM::SQLBuilder::Internal::Engine::is_literal_value($value);
    croak 'on_conflict value must be undef, literal SQL, or [$target, \%set]'
        unless ref($value) eq 'ARRAY' && @$value == 2 && ref($value->[1]) eq 'HASH';

    my ($target, $set) = @$value;
    $target = [$target] unless ref($target) eq 'ARRAY';
    croak 'on_conflict target must contain at least one field' unless @$target;
    return {target => [@$target], set => {%$set}};
}

with qw{
    DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions
    DBIx::QuickORM::Role::SQLBuilder::Projection
    DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions
    DBIx::QuickORM::Role::SQLBuilder::InternalJSON
};

1;

__END__

=head1 SOURCE

The source code repository for DBIx::QuickORM can be found at
L<https://github.com/exodist/DBIx-QuickORM>.

SQL::Abstract upstream is available at
L<https://metacpan.org/dist/SQL-Abstract>.

=head1 MAINTAINERS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 AUTHORS

=over 4

=item Nathan Wiger and SQL::Abstract contributors

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 COPYRIGHT

SQL::Abstract portions are Copyright (c) 2001-2007 Nathan Wiger and are used
under the same terms as Perl itself.

QuickORM modifications are Copyright Chad Granum
E<lt>exodist7@gmail.comE<gt>.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

See L<https://dev.perl.org/licenses/>

=cut
