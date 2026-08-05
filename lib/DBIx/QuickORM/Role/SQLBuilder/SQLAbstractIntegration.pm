package DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/literal_write_value/;
use DBIx::QuickORM::SQLBuilder::Criteria;
use DBIx::QuickORM::SQLBuilder::CriterionBind;
use DBIx::QuickORM::SQLBuilder::EmbeddedBind;
use Role::Tiny;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration - QuickORM integration for SQL::Abstract-compatible engines.

=head1 DESCRIPTION

Private engine-neutral integration used by the public
L<DBIx::QuickORM::SQLBuilder::SQLAbstract> and
L<DBIx::QuickORM::SQLBuilder::SQLAbstractPlus> builders and the Internal SQL
builder. It translates ORM metadata into SQL::Abstract 2-compatible calls and
normalizes their statement and bind results. Consumers provide an engine-call
shim that temporarily requests columns-shaped binds without changing the
engine's public constructor defaults. This role does not define which public
capabilities a consumer adopts.

For each of C<insert>, C<update>, C<select>, C<delete>, and C<where> it
provides a C<qorm_*> method that resolves supported source structure, builds
the statement via the corresponding C<SQL::Abstract> method, and normalizes
the bind list into per-field bind specs. Public builders add reusable QuickORM
features explicitly through producer roles.

=head1 SYNOPSIS

    use DBIx::QuickORM::SQLBuilder::SQLAbstract;

    my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;

    my $sql = $builder->qorm_select(
        source => $source,
        fields => $fields,
        where  => \%where,
    );

    my ($statement, $bind) = @{$sql}{qw/statement bind/};

=cut

=pod

=head1 PUBLIC METHODS

=over 4

=item $sql = $builder->qorm_insert(source => $source, ...)

=item $sql = $builder->qorm_update(source => $source, ...)

=item $sql = $builder->qorm_select(source => $source, ...)

=item $sql = $builder->qorm_delete(source => $source, ...)

=item $sql = $builder->qorm_where(source => $source, ...)

=item $cond = $builder->qorm_and($left, $right)

=item $cond = $builder->qorm_or($left, $right)

Build a statement of the named kind for the given source. Each returns a
hashref with C<statement>, C<bind> (an arrayref of per-field bind specs), and
C<source>. A C<limit> param appends a C<LIMIT ?> clause, and an C<offset>
param extends it to C<LIMIT ? OFFSET ?> (an offset without a limit croaks,
since not every dialect allows a bare OFFSET). A true C<distinct> param turns
a C<SELECT> into C<SELECT DISTINCT>.

=item $criteria = $builder->qorm_analyze_guard($source, $condition)

Return plain equality facts that are necessarily true when a supported
SQL::Abstract condition matches. Direct hash equalities and equalities inside
C<-and> are recognized. Disjunctions, comparisons, literals, and other
uncertain constructs contribute no facts.

=back

=cut

sub qorm_insert {
    my $self = shift;
    return $self->_qorm_build_operation(insert => @_);
}

sub qorm_update {
    my $self = shift;
    return $self->_qorm_build_operation(update => @_);
}

sub qorm_select {
    my $self = shift;
    return $self->_qorm_build_operation(select => @_);
}

sub qorm_delete {
    my $self = shift;
    return $self->_qorm_build_operation(delete => @_);
}

sub qorm_where {
    my $self = shift;
    return $self->_qorm_build_operation(where => @_);
}

sub qorm_and {
    my $self = shift;
    my ($a, $b) = @_;
    return +{'-and' => [$a, $b]};
}

sub qorm_or {
    my $self = shift;
    my ($a, $b) = @_;
    return +{'-or' => [$a, $b]};
}

sub qorm_analyze_guard {
    my $self = shift;
    my ($source, $condition) = @_;

    my %facts;
    $self->_collect_guard_equalities($source, $condition, \%facts);
    return DBIx::QuickORM::SQLBuilder::Criteria->new(
        equalities => [
            map {
                +{
                    field          => $_,
                    value          => $facts{$_},
                    representation => 'ordinary',
                }
            } sort keys %facts
        ],
    );
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $envelope = $builder->_qorm_build_operation($operation, %params)

Translate, dispatch, and normalize one SQL::Abstract-compatible operation.

=item $from = $builder->_qorm_operation_source($operation, $source, \%params)

Resolve a structural source expression, except for standalone C<where>.

=item $bind = $builder->_qorm_normalize_engine_binds(\@engine_binds)

=item $spec = $builder->_qorm_normalize_engine_bind($field, $value, $param)

Convert columns-shaped engine binds into QuickORM bind specifications.

=item $builder->_qorm_append_pagination(\$statement, \@bind, \%params)

Append portable placeholder pagination for engines without a native select
hook.

=item $where = $builder->_qorm_mark_guard_equalities($source, $where, \%facts)

Return a fresh condition in which each exact, necessarily-true CAS equality
bind carries guard-observation provenance. The rendered SQL is unchanged.

=cut

sub _qorm_build_operation {
    my $self               = shift;
    my $operation          = shift;
    my %params             = @_;
    my $source             = delete $params{source} or croak 'No source provided';
    my $guard_observations = delete $params{_qorm_guard_observations};

    my $offset_without_limit = defined($params{offset}) && !defined($params{limit});
    croak "Cannot use 'offset' without a 'limit'"
        if $operation ne 'where' && $offset_without_limit;

    my $mark_guards = $operation eq 'update';
    $mark_guards &&= blessed($source);
    $mark_guards &&= ref($guard_observations) eq 'HASH';
    $mark_guards &&= keys %$guard_observations if $mark_guards;
    $params{where} = $self->_qorm_mark_guard_equalities($source, $params{where}, $guard_observations) if $mark_guards;
    $self->_translate_params($source, \%params)                                                       if blessed($source);
    $operation eq 'insert'
        ? $self->qorm_assert_no_criteria(\%params)
        : $self->_apply_criteria($source, \%params);
    $self->_prepare_structural_fields($source, \%params)
        if $operation eq 'select';

    my $arg_method = "_${operation}_args";
    my @args       = $self->$arg_method(\%params, $source);
    my $from       = $self->_qorm_operation_source($operation, $source, \%params);
    my ($statement, @engine_bind) =
          $operation eq 'select' && $self->can('_qorm_render_select_statement') ? $self->_qorm_render_select_statement($from, \%params, @args)
        : $operation eq 'where'                                                 ? $self->_qorm_engine_call($operation, @args)
        :                                                                         $self->_qorm_engine_call($operation, $from, @args);

    my $bind = $self->_qorm_normalize_engine_binds(\@engine_bind);
    $self->_qorm_append_pagination(\$statement, $bind, \%params)
        if $operation eq 'select';
    return $self->qorm_envelope(
        {statement => $statement, bind => $bind, source => $source},
    );
}

sub _qorm_operation_source {
    my $self = shift;
    my ($operation, $source, $params) = @_;
    return undef if $operation eq 'where';
    return $source unless blessed($source);

    croak "'$source' does not implement the 'DBIx::QuickORM::Role::Source' role"
        unless $source->DOES('DBIx::QuickORM::Role::Source');
    return $self->_source_expression($source, $params);
}

sub _qorm_normalize_engine_binds {
    my $self          = shift;
    my ($engine_bind) = @_;
    my $param         = 1;
    return [
        map {
            my ($field, $value) = @$_;
            $self->_qorm_normalize_engine_bind($field, $value, $param++);
        } @$engine_bind
    ];
}

sub _qorm_normalize_engine_bind {
    my $self = shift;
    my ($field, $value, $param) = @_;

    if (blessed($value) && $value->isa('DBIx::QuickORM::SQLBuilder::EmbeddedBind')) {
        return {%{$value->spec}, param => $param};
    }
    if (blessed($value) && $value->isa('DBIx::QuickORM::SQLBuilder::CriterionBind')) {
        my $bind_args = $value->bind_args;
        return {
            param => $param,
            value => $value->value,
            type  => $value->representation eq 'raw' ? 'raw' : 'field',
            field => $field,
            ($bind_args                ? (bind_args         => $bind_args) : ()),
            ($value->guard_observation ? (guard_observation => 1)          : ()),
        };
    }
    if (blessed($value) && $value->isa('DBIx::QuickORM::SQLBuilder::Internal::SemanticBind')) {
        return {%{$value->qorm_bind_spec($field)}, param => $param};
    }
    return {param => $param, value => $value, type => 'field', field => $field};
}

sub _qorm_append_pagination {
    my $self = shift;
    my ($statement, $bind, $params) = @_;
    return unless defined(my $limit = $params->{limit});

    my $param = @$bind + 1;
    $$statement .= ' LIMIT ?';
    push @$bind => {param => $param++, value => $limit, type => 'limit'};
    if (defined(my $offset = $params->{offset})) {
        $$statement .= ' OFFSET ?';
        push @$bind => {param => $param, value => $offset, type => 'offset'};
    }
    return;
}

sub _qorm_mark_guard_equalities {
    my $self = shift;
    my ($source, $condition, $facts) = @_;
    return $condition unless ref($condition) eq 'HASH';

    my %out;
    for my $field (keys %$condition) {
        my $value = $condition->{$field};
        if ($field eq '-and') {
            $out{$field} =
                ref($value) eq 'ARRAY'
                ? [map { $self->_qorm_mark_guard_equalities($source, $_, $facts) } @$value]
                : $self->_qorm_mark_guard_equalities($source, $value, $facts);
            next;
        }

        unless (substr($field, 0, 1) eq '-' || !$source->has_field($field)) {
            my $guard_value = $value;
            if (ref($guard_value) eq 'HASH') {
                my @keys = keys %$guard_value;
                $guard_value =
                      @keys == 1 && ($keys[0] eq '=' || $keys[0] eq '-eq' || $keys[0] eq '-value')
                    ? $guard_value->{$keys[0]}
                    : $guard_value;
            }

            my $name        = $source->field_orm_name($field);
            my $fact        = $facts->{$name};
            my $expected    = ref($fact) eq 'HASH' ? $fact->{value} : undef;
            my $same_null   = !defined($guard_value) && !defined($expected);
            my $same_scalar = defined($guard_value)  && defined($expected) && $guard_value eq $expected;
            my $matches     = !ref($guard_value)     && ref($fact) eq 'HASH';
            $matches &&= $same_null || $same_scalar;
            if ($matches) {
                $out{$field} = defined($guard_value)
                    ? {
                    '-value' => DBIx::QuickORM::SQLBuilder::CriterionBind->new(
                        value             => $guard_value,
                        representation    => 'ordinary',
                        guard_observation => 1,
                    ),
                    }
                    : undef;
                next;
            }
        }

        $out{$field} = $value;
    }

    return \%out;
}

=pod

=item @args = $builder->_insert_args(\%params)

=item @args = $builder->_update_args(\%params)

=item @args = $builder->_select_args(\%params)

=item @args = $builder->_delete_args(\%params)

=item @args = $builder->_where_args(\%params)

Translate the ORM parameter hash into the positional argument list the
corresponding C<SQL::Abstract> method expects. Insert, update, and delete
reject unsupported C<limit> / C<offset> / C<order_by> / C<group_by> /
C<having> / C<distinct> clauses; C<select> rejects C<group_by> and C<having>;
C<where> rejects C<limit>, C<offset>, C<group_by>, C<having>, and C<distinct>.

=item $builder->_reject_unsupported_clauses($verb, \%params, @clauses)

Croak (naming C<$verb>) for each of the named clauses that is present in
C<%params>. Shared by the C<_*_args> helpers so the messages stay identical.

=cut

# Clause name => [ human description, whether presence is tested with defined() ].
my %UNSUPPORTED_CLAUSE = (
    limit    => ["a 'limit' clause",     1],
    offset   => ["an 'offset' clause",   1],
    order_by => ["an 'order_by' clause", 0],
    group_by => ["a 'group_by' clause",  1],
    having   => ["a 'having' clause",    1],
    distinct => ["'distinct' set",       0],
);

sub _reject_unsupported_clauses {
    my $self = shift;
    my ($verb, $params, @clauses) = @_;

    for my $clause (@clauses) {
        my $spec    = $UNSUPPORTED_CLAUSE{$clause} or croak "Unknown clause '$clause'";
        my $present = $spec->[1] ? defined($params->{$clause}) : $params->{$clause};
        croak "$verb() with $spec->[0] is not currently supported" if $present;
    }
    return;
}

sub _insert_args {
    my $self = shift;
    my ($params, $source) = @_;

    $self->_reject_unsupported_clauses(insert => $params, qw/limit offset order_by group_by having distinct/);

    my $values    = $params->{insert} // croak "'insert' is required";
    my $returning = $params->{returning};

    $values = $self->_format_insert_and_update_data($values, $source);

    return ($values, defined($returning) ? {returning => $returning} : ());
}

sub _delete_args {
    my $self = shift;
    my ($params) = @_;

    $self->_reject_unsupported_clauses(delete => $params, qw/limit offset order_by group_by having distinct/);

    my $where     = $params->{where};
    my $returning = $params->{returning};

    return ($where, defined($returning) ? {returning => $returning} : ());
}

sub _update_args {
    my $self = shift;
    my ($params, $source) = @_;

    $self->_reject_unsupported_clauses(update => $params, qw/limit offset order_by group_by having distinct/);

    my $values    = $params->{update} or croak "'update' is required";
    my $returning = $params->{returning};

    $values = $self->_format_insert_and_update_data($values, $source);

    return ($values, $params->{where}, defined($returning) ? {returning => $returning} : ());
}

sub _select_args {
    my $self = shift;
    my ($params) = @_;

    # Aggregate support may replace this SELECT-only guard; non-SELECT
    # operations must continue rejecting grouping clauses.
    $self->_reject_unsupported_clauses(select => $params, qw/group_by having/);

    my $fields = $params->{fields};
    croak "'fields' is required" unless defined($fields) && length($fields);
    my $where = $params->{where};
    my $order = $params->{order_by};

    return ($fields, $where, $order);
}

sub _where_args {
    my $self = shift;
    my ($params) = @_;

    $self->_reject_unsupported_clauses(where => $params, qw/limit offset group_by having distinct/);

    my $where = $params->{where};
    my $order = $params->{order_by};

    return ($where, $order);
}

=pod

=item $formatted = $builder->_format_insert_and_update_data(\%data)

Wrap each data value in a C<< { -value => ... } >> so C<SQL::Abstract> binds it
rather than interpreting a hashref or arrayref value as an operator expression.
Intentional SQL literals are the exception: a scalar ref (C<\'NOW()'>) is emitted
verbatim, and an arrayref whose first element is a scalar ref (C<[\'col + ?', $n]>)
becomes a literal-with-bind expression whose bind values keep the column's
affinity.

=item $quoted = $builder->_qorm_quote_identifier($name, %params)

Quote an identifier for structural QuickORM extensions. C<single> treats the
complete name as one identifier instead of splitting it at name separators.

=item $builder->_qorm_apply_identifier_quoting(%params)

Store dialect-derived quoting in the SQL::Abstract engine layout.

=item $expression = $builder->_qorm_trusted_expression($sql)

Wrap producer-generated trusted SQL in SQL::Abstract's literal form.

=item $keyword = $builder->_qorm_keyword($keyword)

Apply the engine's configured SQL keyword case.

=back

=cut

sub _format_insert_and_update_data {
    my $self = shift;
    my ($data, $source) = @_;

    my %out;
    for my $field (keys %$data) {
        my $v = $data->{$field};

        if (blessed($v) && $v->isa('DBIx::QuickORM::SQLBuilder::LiteralExpression')) {
            croak ref($self) . ' does not support structured literal expressions'
                unless $self->DOES('DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions');
            my ($sql, $binds) = $self->_qorm_literal_parts($v, $source);
            $out{$field} = \[
                $sql,
                map {
                    my %spec = %$_;
                    [$field => DBIx::QuickORM::SQLBuilder::EmbeddedBind->new(\%spec)]
                } @$binds,
            ];
            next;
        }

        unless (literal_write_value($v)) {
            $out{$field} = {
                '-value' => DBIx::QuickORM::SQLBuilder::EmbeddedBind->new({
                    field            => $field,
                    value            => $v,
                    type             => 'field',
                    write_assignment => 1,
                }),
            };
            next;
        }

        # A bare scalar ref is literal SQL; SQL::Abstract emits it verbatim.
        if (ref($v) eq 'SCALAR') {
            $out{$field} = $v;
            next;
        }

        # [\'sql ?', @binds] -> SQL::Abstract's \[ $sql, [col => bind], ... ]
        # literal-with-bind form. With bindtype 'columns' each bind must be a
        # [column, value] pair, so tag every bind with this field so affinity
        # and deflation still apply.
        my ($sql, @binds) = @$v;
        $out{$field} = \[$$sql, map { [$field => $_] } @binds];
    }

    return \%out;
}

sub _qorm_quote_identifier {
    my $self = shift;
    my ($name, %params) = @_;
    local $self->{quote_char} = $self->{quote_char} // '"';
    local $self->{name_sep}   = $self->{name_sep}   // '.';
    local $self->{name_sep}   = undef if $params{single};
    return $self->_quote($name);
}

sub _qorm_apply_identifier_quoting {
    my $self   = shift;
    my %params = @_;
    $self->{quote_char} = $params{quote_char} if exists $params{quote_char};
    $self->{name_sep}   = $params{name_sep}   if exists $params{name_sep};
    return;
}

sub _qorm_trusted_expression {
    my $self = shift;
    my ($sql) = @_;
    return \$sql;
}

sub _qorm_keyword {
    my $self = shift;
    my ($keyword) = @_;
    return $self->_sqlcase($keyword);
}

=pod

=head1 PRIVATE METHODS

These render structural sources and translate caller-facing ORM column names
into database column names. They build fresh structures and never mutate the
caller's data. Literal SQL (scalar refs and array-of-literal refs) is left
untouched, and unknown names pass through unchanged.

=over 4

=item $expression = $builder->_source_expression($source, \%params)

Return a SQL::Abstract source expression. Tables remain identifiers; joins and
literal sources become builder-rendered literal fragments. Derived handles use
the reusable derived-source feature and retain their structured bind metadata.

=item $builder->_prepare_structural_fields($source, \%params)

Render an adopted Projection when present. Otherwise render legacy Join select
fields and their result aliases from structural qualified field names.

=cut

sub _source_expression {
    my $self = shift;
    my ($source, $params) = @_;

    return $source->source_db_moniker
        if $source->isa('DBIx::QuickORM::Schema::Table');

    if ($source->isa('DBIx::QuickORM::Join')) {
        croak ref($self) . ' does not support join sources'
            unless $self->DOES('DBIx::QuickORM::Role::SQLBuilder::StructuralSources');
        my $sql = $self->_qorm_render_join_source($source);
        return \$sql;
    }

    if ($source->isa('DBIx::QuickORM::LiteralSource')) {
        croak ref($self) . ' does not support literal sources'
            unless $self->DOES('DBIx::QuickORM::Role::SQLBuilder::StructuralSources');
        my $sql = $self->_qorm_render_literal_source($source);
        return \$sql;
    }

    if ($source->isa('DBIx::QuickORM::Handle')) {
        croak ref($self) . ' does not support derived Handle sources'
            unless $self->DOES('DBIx::QuickORM::Role::SQLBuilder::DerivedSources');
        my ($sql, $bind) = $self->_qorm_render_derived_source($source);
        my @pairs = map { [$_->{field} // '', DBIx::QuickORM::SQLBuilder::EmbeddedBind->new($_)] } @$bind;
        return \[$sql, @pairs];
    }

    croak ref($self) . " does not support source " . ref($source);
}

sub _prepare_structural_fields {
    my $self = shift;
    my ($source, $params) = @_;

    if (   $params->{projection}
        && $self->DOES('DBIx::QuickORM::Role::SQLBuilder::Projection'))
    {
        $params->{fields} = $self->_qorm_render_projection(
            $params->{projection},
            $params->{fields},
        );
        return;
    }

    return unless $source->isa('DBIx::QuickORM::Join');
    croak ref($self) . ' does not support join sources'
        unless $self->DOES('DBIx::QuickORM::Role::SQLBuilder::StructuralSources');
    $params->{fields} = $self->_qorm_render_join_fields($source, $params->{fields});
    return;
}

=pod

=item $builder->_translate_params($source, \%params)

Rewrite the C<insert>, C<update>, C<where>, C<fields>, C<returning>, and
C<order_by> params in place (each replaced with a freshly built structure)
from ORM names to database names for the given source. A projection-aware
SELECT translates recognized ordering fields to qualified physical
expressions even when the source has no renamed columns.

=cut

sub _translate_params {
    my $self = shift;
    my ($source, $params) = @_;

    my $aliases = $source->source_has_aliases;

    if ($aliases) {
        $params->{insert}    = $self->_translate_data($source, $params->{insert})      if $params->{insert};
        $params->{update}    = $self->_translate_data($source, $params->{update})      if $params->{update};
        $params->{fields}    = $self->_translate_fields($source, $params->{fields})    if $params->{fields};
        $params->{returning} = $self->_translate_fields($source, $params->{returning}) if defined $params->{returning};
        $params->{where}     = $self->_translate_where($source, $params->{where})      if defined $params->{where};
    }

    if (defined $params->{order_by}) {
        $params->{order_by} =
              $params->{projection} && $self->DOES('DBIx::QuickORM::Role::SQLBuilder::Projection') ? $self->_qorm_translate_projection_order($source, $params->{order_by})
            : $aliases                                                                             ? $self->_translate_order($source, $params->{order_by})
            :                                                                                        $params->{order_by};
    }

    return;
}

=pod

=item $builder->_apply_criteria($source, \%params)

Convert mandatory equality criteria to SQL::Abstract conditions and combine
them with the opaque user condition as an outermost conjunction. Criterion
bind markers preserve raw/ordinary provenance and DBI arguments until bind
normalization.

=cut

sub _apply_criteria {
    my $self = shift;
    my ($source, $params) = @_;

    my $criteria = delete $params->{criteria} or return;
    croak "Invalid mandatory criteria value '$criteria'"
        unless blessed($criteria) && $criteria->isa('DBIx::QuickORM::SQLBuilder::Criteria');
    croak 'Mandatory criteria require a source object with field-name metadata'
        unless blessed($source) && $source->can('field_db_name');

    my @conditions;
    for my $equality (@{$criteria->_equalities}) {
        my $field = $source->field_db_name($equality->{field});
        my $value = $equality->{value};
        push @conditions => {
            $field => defined($value)
            ? {
                '-value' => DBIx::QuickORM::SQLBuilder::CriterionBind->new(
                    value          => $value,
                    representation => $equality->{representation},
                    bind_args      => $equality->{bind_args},
                ),
                }
            : undef,
        };
    }

    return unless @conditions;
    my $mandatory = @conditions == 1 ? $conditions[0] : {'-and' => \@conditions};
    $params->{where} =
        defined($params->{where})
        ? {'-and' => [$mandatory, $params->{where}]}
        : $mandatory;
    return;
}

=pod

=item $builder->_collect_guard_equalities($source, $condition, \%facts)

Conservatively collect direct, necessarily true SQL::Abstract equalities.

=cut

sub _collect_guard_equalities {
    my $self = shift;
    my ($source, $condition, $facts) = @_;
    return unless ref($condition) eq 'HASH';

    for my $field (keys %$condition) {
        if ($field eq '-and') {
            my $nodes = $condition->{$field};
            $self->_collect_guard_equalities($source, $_, $facts)
                for ref($nodes) eq 'ARRAY' ? @$nodes : ($nodes);
            next;
        }

        next if substr($field, 0, 1) eq '-';
        next unless $source->has_field($field);

        my $value = $condition->{$field};
        if (ref($value) eq 'HASH') {
            my @keys = keys %$value;
            next unless @keys == 1 && ($keys[0] eq '=' || $keys[0] eq '-eq' || $keys[0] eq '-value');
            $value = $value->{$keys[0]};
        }
        next if ref($value);

        my $name = $source->field_orm_name($field);
        $facts->{$name} = $value;
    }
    return;
}

=pod

=item $db_name = $builder->_field_to_db($source, $name)

Translate a single field name to its database name, leaving references (literal
SQL) untouched.

=cut

sub _field_to_db {
    my $self = shift;
    my ($source, $name) = @_;
    return $name if ref $name;
    return $source->field_db_name($name);
}

=pod

=item $hash = $builder->_translate_data($source, \%data)

Return a new data hashref with its keys translated to database names.

=cut

sub _translate_data {
    my $self = shift;
    my ($source, $data) = @_;
    return $data unless ref($data) eq 'HASH';
    return {map { $source->field_db_name($_) => $data->{$_} } keys %$data};
}

=pod

=item $fields = $builder->_translate_fields($source, \@fields)

Return a new field-list arrayref with each plain-scalar field translated to its
database name.

=cut

sub _translate_fields {
    my $self = shift;
    my ($source, $fields) = @_;
    return $fields unless ref($fields) eq 'ARRAY';
    return [
        map {
            my $field = $_;
            if (   ref($field) eq 'HASH'
                && keys(%$field) == 1
                && $self->DOES('DBIx::QuickORM::Role::SQLBuilder::InternalJSON'))
            {
                my ($operator, $value)      = %$field;
                my ($handled,  $translated) = $self->_qorm_translate_field_expression(
                    $source,
                    $operator,
                    $value,
                );
                $handled ? {$operator => $translated} : $field;
            }
            else {
                $self->_field_to_db($source, $field);
            }
        } @$fields
    ];
}

=pod

=item $where = $builder->_translate_where($source, $where)

Recursively walk a C<SQL::Abstract> where-structure, returning a new structure
with field-name hash keys translated to database names. A hash key is treated
as a field when the source recognizes it; logic operators (C<-and>, C<-or>,
C<-not>, ...) are recursed into. Operator-expression values under a field key
(e.g. C<< { '>' => 5 } >>) and value arrayrefs are left as-is.

=cut

sub _translate_where {
    my $self = shift;
    my ($source, $where) = @_;

    my $ref = ref $where;

    if ($ref eq 'HASH') {
        my %out;
        for my $key (keys %$where) {
            my $val = $where->{$key};
            if ($key =~ m/^-/) {
                if ($self->DOES('DBIx::QuickORM::Role::SQLBuilder::InternalJSON')) {
                    my ($handled, $translated) = $self->_qorm_translate_where_operator(
                        $source,
                        $key,
                        $val,
                    );
                    if ($handled) {
                        $out{$key} = $translated;
                        next;
                    }
                }
                $out{$key} = ref($val) ? $self->_translate_where($source, $val) : $self->_field_to_db($source, $val);
            }
            else {
                $out{$self->_field_to_db($source, $key)} = $self->_translate_value($source, $val);
            }
        }
        return \%out;
    }

    if ($ref eq 'ARRAY') {
        # An arrayref is either a list of OR-ed conditions (refs) or a flat
        # field => value pair list; walk pairwise so a bare field name is
        # translated and its following value passed through untranslated, while
        # a -op token or a nested condition is not treated as a field name.
        my @in = @$where;
        my @out;
        while (@in) {
            my $el = shift @in;
            if (ref $el) {
                push @out => $self->_translate_where($source, $el);
            }
            elsif ($el =~ m/^-/) {
                push @out => $el;
            }
            else {
                push @out => $self->_field_to_db($source, $el);
                push @out => $self->_translate_value($source, shift(@in)) if @in;
            }
        }
        return \@out;
    }

    return $where;
}

=pod

=item $value = $builder->_translate_value($source, $value)

Translate field references inside one SQL::Abstract value expression while
leaving ordinary values and literal SQL untouched.

=cut

sub _translate_value {
    my $self = shift;
    my ($source, $val) = @_;

    # A field value that is an -ident expression names another column, not data,
    # so its identifier must be translated to the database name too.
    if (ref($val) eq 'HASH' && exists $val->{'-ident'} && !ref($val->{'-ident'})) {
        return {%$val, '-ident' => $self->_field_to_db($source, $val->{'-ident'})};
    }

    return $val;
}

=pod

=item $order = $builder->_translate_order($source, $order_by)

Return a new C<order_by> structure with column names translated to database
names. Handles a bare column, an arrayref of columns, and the
C<< { -asc => ... } >> / C<< { -desc => ... } >> hash forms (where the column
lives in the value). Literal SQL refs are left untouched.

=back

=cut

sub _translate_order {
    my $self = shift;
    my ($source, $order) = @_;

    my $ref = ref $order;

    return $self->_field_to_db($source, $order) unless $ref;

    if ($ref eq 'ARRAY') {
        return [map { $self->_translate_order($source, $_) } @$order];
    }

    if ($ref eq 'HASH') {
        my %out;
        for my $key (keys %$order) {
            my $val = $order->{$key};
            if (ref($val) eq 'ARRAY') {
                $out{$key} = [map { $self->_field_to_db($source, $_) } @$val];
            }
            else {
                $out{$key} = $self->_field_to_db($source, $val);
            }
        }
        return \%out;
    }

    return $order;
}

requires '_qorm_engine_call';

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
