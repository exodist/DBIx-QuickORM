package DBIx::QuickORM::SQLBuilder::LiteralSQL;
use strict;
use warnings;

our $VERSION = '0.000029';

use parent 'DBIx::QuickORM::SQLBuilder::Base';
use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/literal_write_value/;
use DBIx::QuickORM::Role::SQLBuilder ();

sub new;

use Object::HashBase qw{
    <quote_char
    <name_sep
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::LiteralSQL - Trusted SQL-fragment query language.

=head1 DESCRIPTION

This builder treats values in producer-language positions as trusted SQL
fragments. It concatenates those fragments with SQL generated from structural
QuickORM facts. It does not parse caller SQL, translate names written inside
it, infer placeholder types, or protect against SQL injection in trusted text.

A plain string or scalar reference is a bindless fragment. In a scalar
position such as C<where>, C<< [$sql, @binds] >> is shorthand for a bound
fragment. The unambiguous form works in every position:

    {
        sql   => 'status = ? AND created_at > ?',
        binds => [$status, {field => 'created_at', value => $cutoff}],
    }

Plain binds are untyped. A structured bind may contain C<field>, C<value>,
C<representation> (C<ordinary> or C<raw>), and C<bind_args>. Input bind
structures are copied before they become part of an execution envelope.

=head1 SYNOPSIS

    use DBIx::QuickORM::SQLBuilder::LiteralSQL;

    my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
    my @rows = $connection->handle('events')
        ->sql_builder($literal)
        ->where(['kind = ? AND created_at > ?', $kind, $cutoff])
        ->order_by('created_at DESC')
        ->all;

=head1 ATTRIBUTES

=over 4

=item quote_char

The active driver's identifier quote character.

=item name_sep

The separator between components of a qualified identifier.

=item dialect

The connection dialect when this builder is connection-owned.

=back

=head1 PUBLIC METHODS

=over 4

=item $builder = DBIx::QuickORM::SQLBuilder::LiteralSQL->new(%params)

Construct a builder. C<quote_char> defaults to a double quote and C<name_sep>
defaults to a period; connections supply the active driver's identifier quote
character.

=item $expr = $builder->literal(sql => $sql, binds => \@binds)

Construct a producer-owned trusted SQL value for structural writes. See
L<DBIx::QuickORM::Manual::SQLBuilder/STRUCTURED WRITE EXPRESSIONS>.

=cut

sub new {
    my $class   = shift;
    my %params  = @_;
    my @unknown = grep { $_ ne 'quote_char' && $_ ne 'name_sep' && $_ ne 'dialect' } keys %params;
    croak 'Unknown LiteralSQL constructor parameter(s): ' . join(', ' => sort @unknown)
        if @unknown;

    my %explicit = %params;
    $params{quote_char} //= '"';
    $params{name_sep}   //= '.';
    croak 'LiteralSQL quote_char must be a non-empty plain scalar'
        if ref($params{quote_char}) || !length($params{quote_char});
    croak 'LiteralSQL name_sep must be a non-empty plain scalar'
        if ref($params{name_sep}) || !length($params{name_sep});

    my $self = bless(
        {
            QUOTE_CHAR()                                => $params{quote_char},
            NAME_SEP()                                  => $params{name_sep},
            DBIx::QuickORM::Role::SQLBuilder::DIALECT() => $params{dialect},
        },
        $class,
    );
    $self->_qorm_record_explicit_quoting(\%explicit);
    $self->_qorm_dialect_rebound(undef, $params{dialect}) if $params{dialect};
    return $self;
}

=pod

=item $sql = $builder->qorm_select(%params)

Build a SELECT. Fields, conditions, and ordering are trusted fragments.
Pagination and distinct selection are rendered mechanically. Grouping clauses
are not part of this producer contract and are rejected.

=cut

sub qorm_select {
    my $self   = shift;
    my %params = @_;
    my $source = delete $params{source} or croak 'No source provided';

    # Aggregate support may replace this SELECT-only guard; non-SELECT
    # operations must continue rejecting grouping clauses.
    croak "select() with a 'group_by' clause is not supported" if defined $params{group_by};
    croak "select() with a 'having' clause is not supported"   if defined $params{having};

    my ($fields, $field_bind) = $self->_select_fields($source, $params{fields});
    croak "'fields' is required" unless length $fields;
    my ($from, $source_bind) = $self->_source($source, \%params);
    my ($where, $where_bind) = $self->_optional_fragment($params{where}, scalar => $source);
    ($where, $where_bind) = $self->_apply_criteria($source, $params{criteria}, $where, $where_bind);
    my ($order, $order_bind) = $self->_optional_fragment_list($params{order_by}, order_by => $source);

    croak "Cannot use 'offset' without a 'limit'"
        if defined($params{offset}) && !defined($params{limit});

    my $statement = 'SELECT ' . ($params{distinct} ? 'DISTINCT ' : '') . "$fields FROM $from";
    $statement .= " WHERE $where"    if length $where;
    $statement .= " ORDER BY $order" if length $order;

    my @tail;
    if (defined $params{limit}) {
        $statement .= ' LIMIT ?';
        push @tail => {value => $params{limit}, type => 'limit'};
        if (defined $params{offset}) {
            $statement .= ' OFFSET ?';
            push @tail => {value => $params{offset}, type => 'offset'};
        }
    }

    return $self->_envelope($statement, $source, $field_bind, $source_bind, $where_bind, $order_bind, \@tail);
}

=pod

=item $sql = $builder->qorm_insert(%params)

=item $sql = $builder->qorm_update(%params)

=item $sql = $builder->qorm_delete(%params)

Build ordinary table writes. Write maps and returning fields are structural
QuickORM data, so their identifiers are translated through the source and
quoted. Intentional write literals retain the normal QuickORM scalar-reference
and literal-with-binds forms.

=cut

sub qorm_insert {
    my $self   = shift;
    my %params = @_;
    my $source = delete $params{source} or croak 'No source provided';
    my $data   = $params{insert} // croak "'insert' is required";
    croak "'insert' must be a hashref"      unless ref($data) eq 'HASH';
    croak 'Refusing to insert an empty row' unless keys %$data;

    $self->qorm_assert_no_criteria(\%params);
    $self->_reject_write_refinements(insert => \%params);
    my ($from, $source_bind) = $self->_source($source, \%params, writable => 1);
    croak 'LiteralSQL cannot bind values in a writable source' if @$source_bind;

    my (@columns, @values, @bind);
    for my $field (sort keys %$data) {
        push @columns => $self->_quote_field($source, $field);
        my ($value_sql, $value_bind) = $self->_write_value($source, $field, $data->{$field});
        push @values => $value_sql;
        push @bind   => @$value_bind;
    }

    my $statement = 'INSERT INTO ' . $from . ' (' . join(', ' => @columns) . ') VALUES (' . join(', ' => @values) . ')';
    $statement .= $self->_returning($source, $params{returning});
    return $self->_envelope($statement, $source, \@bind);
}

sub qorm_update {
    my $self   = shift;
    my %params = @_;
    my $source = delete $params{source} or croak 'No source provided';
    my $data   = $params{update} // croak "'update' is required";
    croak "'update' must be a hashref"         unless ref($data) eq 'HASH';
    croak 'Refusing to update with no changes' unless keys %$data;

    $self->_reject_write_refinements(update => \%params);
    my ($from, $source_bind) = $self->_source($source, \%params, writable => 1);
    croak 'LiteralSQL cannot bind values in a writable source' if @$source_bind;

    my (@set, @bind);
    for my $field (sort keys %$data) {
        my ($value_sql, $value_bind) = $self->_write_value($source, $field, $data->{$field});
        push @set  => $self->_quote_field($source, $field) . " = $value_sql";
        push @bind => @$value_bind;
    }

    my ($where, $where_bind) = $self->_optional_fragment($params{where}, scalar => $source);
    ($where, $where_bind) = $self->_apply_criteria($source, $params{criteria}, $where, $where_bind);
    my $statement = 'UPDATE ' . $from . ' SET ' . join(', ' => @set);
    $statement .= " WHERE $where" if length $where;
    $statement .= $self->_returning($source, $params{returning});
    return $self->_envelope($statement, $source, \@bind, $where_bind);
}

sub qorm_delete {
    my $self   = shift;
    my %params = @_;
    my $source = delete $params{source} or croak 'No source provided';

    $self->_reject_write_refinements(delete => \%params);
    my ($from, $source_bind) = $self->_source($source, \%params, writable => 1);
    croak 'LiteralSQL cannot bind values in a writable source' if @$source_bind;
    my ($where, $where_bind) = $self->_optional_fragment($params{where}, scalar => $source);
    ($where, $where_bind) = $self->_apply_criteria($source, $params{criteria}, $where, $where_bind);

    my $statement = "DELETE FROM $from";
    $statement .= " WHERE $where" if length $where;
    $statement .= $self->_returning($source, $params{returning});
    return $self->_envelope($statement, $source, $where_bind);
}

=pod

=item $sql = $builder->qorm_where(%params)

Render a condition and optional ordering as a standalone SQL suffix. Clauses
a bare condition cannot express -- C<limit>, C<offset>, C<group_by>, C<having>,
and C<distinct> -- are rejected rather than dropped.

=item $condition = $builder->qorm_and($left, $right)

=item $condition = $builder->qorm_or($left, $right)

Compose two trusted conditions, parenthesizing each side and retaining bind
order. The returned explicit fragment may be passed back to C<where>.

=cut

sub qorm_where {
    my $self   = shift;
    my %params = @_;
    my $source = delete $params{source} or croak 'No source provided';
    croak "where() with a 'limit' clause is not supported"    if defined $params{limit};
    croak "where() with an 'offset' clause is not supported"  if defined $params{offset};
    croak "where() with a 'group_by' clause is not supported" if defined $params{group_by};
    croak "where() with a 'having' clause is not supported"   if defined $params{having};
    croak "where() with distinct set is not supported"        if $params{distinct};
    my ($where, $where_bind) = $self->_optional_fragment($params{where}, scalar => $source);
    ($where, $where_bind) = $self->_apply_criteria($source, $params{criteria}, $where, $where_bind);
    my ($order, $order_bind) = $self->_optional_fragment_list($params{order_by}, order_by => $source);
    my $statement = length($where) ? " WHERE $where" : '';
    $statement .= " ORDER BY $order" if length $order;
    return $self->_envelope($statement, $source, $where_bind, $order_bind);
}

sub qorm_and {
    my $self = shift;
    my ($left, $right) = @_;
    return $self->_compose('AND', $left, $right);
}

sub qorm_or {
    my $self = shift;
    my ($left, $right) = @_;
    return $self->_compose('OR', $left, $right);
}

=pod

=back

=head1 PRIVATE METHODS

=over 4

=item @names = $builder->_qorm_capability_names

Report LiteralSQL's trusted-fragment and adopted QuickORM extension
capabilities.

=cut

sub _qorm_capability_names {
    my $self = shift;
    return qw{
        select insert update delete where condition_composition literal_sql
        mandatory_criteria single_table_sources pagination distinct literal_writes
    };
}

=pod

=item ($sql, $binds) = $builder->_fragment($value, $position, $source)

=item ($sql, $binds) = $builder->_fragment_list($value, $position, $source)

Normalize scalar and list fragment positions without parsing SQL.

=item ($sql, $binds) = $builder->_optional_fragment($value, $position, $source)

=item ($sql, $binds) = $builder->_optional_fragment_list($value, $position, $source)

Return an empty fragment and bind list for an undefined optional value;
otherwise delegate to the corresponding required-fragment normalizer.

=cut

sub _fragment {
    my $self = shift;
    my ($value, $position, $source) = @_;

    croak "LiteralSQL $position fragment is undefined" unless defined $value;

    my ($sql, $binds);
    my $ref = ref($value);
    if (!$ref) {
        ($sql, $binds) = ($value, []);
    }
    elsif ($ref eq 'SCALAR') {
        ($sql, $binds) = ($$value, []);
    }
    elsif ($ref eq 'ARRAY') {
        croak "LiteralSQL compact bound fragments are only accepted in scalar positions"
            unless $position eq 'scalar';
        my ($text, @values) = @$value;
        croak 'LiteralSQL compact fragment needs SQL as its first element'
            if !defined($text) || (ref($text) && ref($text) ne 'SCALAR');
        $sql   = ref($text) ? $$text : $text;
        $binds = [map { $self->_bind_spec($_, $source) } @values];
    }
    elsif ($ref eq 'HASH') {
        $self->_assert_known_keys('LiteralSQL fragment', $value, qw/sql binds/);
        croak "LiteralSQL fragment hash needs a defined plain scalar 'sql'"
            unless exists($value->{sql}) && defined($value->{sql}) && !ref($value->{sql});
        my $values = $value->{binds} // [];
        croak "LiteralSQL fragment 'binds' must be an arrayref" unless ref($values) eq 'ARRAY';
        $sql   = $value->{sql};
        $binds = [map { $self->_bind_spec($_, $source) } @$values];
    }
    else {
        croak "LiteralSQL does not accept a $ref value as a $position fragment";
    }

    return ($sql, $binds);
}

sub _fragment_list {
    my $self = shift;
    my ($value, $position, $source) = @_;
    croak "LiteralSQL $position is required" unless defined $value;

    my @values = ref($value) eq 'ARRAY' ? @$value : ($value);
    my (@sql, @bind);
    for my $item (@values) {
        my ($text, $binds) = $self->_fragment($item, $position, $source);
        push @sql  => $text;
        push @bind => @$binds;
    }
    return (join(', ' => @sql), \@bind);
}

sub _optional_fragment {
    my $self = shift;
    my ($value, $position, $source) = @_;
    return ('', []) unless defined $value;
    return $self->_fragment($value, $position, $source);
}

sub _optional_fragment_list {
    my $self = shift;
    my ($value, $position, $source) = @_;
    return ('', []) unless defined $value;
    return $self->_fragment_list($value, $position, $source);
}

=pod

=item $spec = $builder->_bind_spec($value, $source)

Copy and normalize one plain or structured bind value.

=cut

sub _bind_spec {
    my $self = shift;
    my ($value, $source) = @_;

    return {value => $value, type => 'untyped'} unless ref($value) eq 'HASH';
    $self->_assert_known_keys('LiteralSQL structured bind', $value, qw/value field representation bind_args/);
    croak "LiteralSQL structured bind needs a 'value' key" unless exists $value->{value};

    my $representation = $value->{representation} // 'ordinary';
    croak "LiteralSQL bind representation must be 'ordinary' or 'raw'"
        unless $representation eq 'ordinary' || $representation eq 'raw';
    croak "LiteralSQL bind 'field' must be a plain scalar"
        if exists($value->{field}) && ref($value->{field});
    croak "LiteralSQL bind 'bind_args' must be an arrayref"
        if exists($value->{bind_args}) && ref($value->{bind_args}) ne 'ARRAY';

    my $field = $value->{field};
    my $type  = $representation eq 'raw' ? 'raw' : defined($field) ? 'field' : 'untyped';
    return {
        value => $value->{value},
        type  => $type,
        (defined($field)             ? (field     => $source ? $source->field_db_name($field) : $field) : ()),
        (exists($value->{bind_args}) ? (bind_args => [@{$value->{bind_args}}])                          : ()),
    };
}

=pod

=item $copy = $builder->_bind_input($spec)

Convert an internal normalized bind spec back to the public structured-bind
vocabulary used by composed fragments.

=item $builder->_assert_known_keys($kind, \%value, @known)

Croak when a structured LiteralSQL input contains an unknown key.

=cut

sub _bind_input {
    my $self = shift;
    my ($spec) = @_;

    my $type = $spec->{type};
    croak 'LiteralSQL cannot compose a bind without a type' unless defined $type;
    croak "LiteralSQL cannot compose an unknown '$type' bind type"
        unless grep { $type eq $_ } qw/raw field untyped/;

    return {
        value => $spec->{value},
        ($type eq 'raw'             ? (representation => 'raw')                   : ()),
        (defined($spec->{field})    ? (field          => $spec->{field})          : ()),
        (exists($spec->{bind_args}) ? (bind_args      => [@{$spec->{bind_args}}]) : ()),
    };
}

sub _assert_known_keys {
    my $self = shift;
    my ($kind, $value, @known) = @_;

    my %known   = map       { $_ => 1 } @known;
    my @unknown = sort grep { !$known{$_} } keys %$value;
    croak "$kind has unknown " . (@unknown == 1 ? 'key' : 'keys') . ': ' . join(', ' => map { "'$_'" } @unknown)
        if @unknown;
    return;
}

=pod

=item ($sql, $binds) = $builder->_apply_criteria($source, $criteria, $where, $where_binds)

Render mandatory equality criteria with generated quoted identifiers and
combine them outside the trusted user condition.

=cut

sub _apply_criteria {
    my $self = shift;
    my ($source, $criteria, $where, $where_bind) = @_;
    return ($where, $where_bind) unless $criteria;
    croak "Invalid mandatory criteria value '$criteria'"
        unless blessed($criteria) && $criteria->isa('DBIx::QuickORM::SQLBuilder::Criteria');

    my (@sql, @bind);
    for my $equality (@{$criteria->_equalities}) {
        my $field = $self->_quote_field($source, $equality->{field});
        if (!defined $equality->{value}) {
            push @sql => "$field IS NULL";
            next;
        }

        push @sql => "$field = ?";
        push @bind => {
            field => $source->field_db_name($equality->{field}),
            value => $equality->{value},
            type  => $equality->{representation} eq 'raw' ? 'raw' : 'field',
            ($equality->{bind_args} ? (bind_args => [@{$equality->{bind_args}}]) : ()),
        };
    }

    return ($where, $where_bind) unless @sql;
    my $mandatory = join(' AND ' => map { "( $_ )" } @sql);
    return ($mandatory,                      \@bind) unless length $where;
    return ("( $mandatory ) AND ( $where )", [@bind, @$where_bind]);
}

=pod

=item ($from, $binds) = $builder->_source($source, \%params, %options)

Render a table/view or adopted structural source. Writable operations require
an ordinary table or view.

=item ($sql, $binds) = $builder->_select_fields($source, $fields)

Render trusted field fragments, first converting recognized Join fields into
quoted structural output expressions.

=item $quoted = $builder->_quote_identifier($name)

Quote each component of a generated identifier.

=item $quoted = $builder->_qorm_quote_identifier($name)

Adapt LiteralSQL identifier quoting for structural-source feature roles.

=item $builder->_qorm_apply_identifier_quoting(%params)

Store dialect-derived quoting in LiteralSQL's declared attributes.

=item $expression = $builder->_qorm_trusted_expression($sql)

Wrap producer-generated trusted SQL in LiteralSQL's bindless fragment form.

=item $keyword = $builder->_qorm_keyword($keyword)

Return the producer's uppercase structural keyword spelling.

=item $quoted = $builder->_quote_field($source, $field)

Translate and quote one source field, preserving Join qualification while
treating dotted physical table columns as single identifiers.

=cut

sub _source {
    my $self = shift;
    my ($source, $params, %options) = @_;

    croak 'LiteralSQL source must implement DBIx::QuickORM::Role::Source'
        unless blessed($source) && $source->DOES('DBIx::QuickORM::Role::Source');

    if ($source->isa('DBIx::QuickORM::Schema::Table')) {
        return ($self->_quote_identifier($source->source_db_moniker), []);
    }

    croak 'LiteralSQL writes require a table or view source' if $options{writable};
    return ($self->_qorm_render_join_source($source), [])
        if $source->isa('DBIx::QuickORM::Join');
    return ($self->_qorm_render_literal_source($source), [])
        if $source->isa('DBIx::QuickORM::LiteralSource');
    return $self->_qorm_render_derived_source($source)
        if $source->isa('DBIx::QuickORM::Handle');
    croak 'LiteralSQL does not support source ' . ref($source);
}

sub _select_fields {
    my $self = shift;
    my ($source, $fields) = @_;

    $fields = $self->_qorm_render_join_fields($source, $fields)
        if blessed($source) && $source->isa('DBIx::QuickORM::Join');
    if (   ref($fields) eq 'ARRAY'
        && blessed($source)
        && $source->isa('DBIx::QuickORM::Schema::Table'))
    {
        my @rendered;
        for my $field (@$fields) {
            if (!ref($field) && $source->has_field($field)) {
                my $quoted = $self->_quote_field($source, $field);
                push @rendered => \$quoted;
            }
            else {
                push @rendered => $field;
            }
        }
        $fields = \@rendered;
    }

    return $self->_fragment_list($fields, fields => $source);
}

sub _quote_identifier {
    my $self = shift;
    my ($name, %params) = @_;
    croak 'Cannot quote an undefined identifier' unless defined $name;

    my $quote = $self->{+QUOTE_CHAR};
    my $sep   = $self->{+NAME_SEP};
    my @parts = $params{single} ? ($name) : split(/\Q$sep\E/, $name, -1);
    return join($sep => map { my $part = $_; $part =~ s/\Q$quote\E/$quote$quote/g; "$quote$part$quote" } @parts);
}

sub _qorm_quote_identifier {
    my $self = shift;
    return $self->_quote_identifier(@_);
}

sub _qorm_apply_identifier_quoting {
    my $self   = shift;
    my %params = @_;
    $self->{+QUOTE_CHAR} = $params{quote_char} if exists $params{quote_char};
    $self->{+NAME_SEP}   = $params{name_sep}   if exists $params{name_sep};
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
    return uc($keyword);
}

sub _quote_field {
    my $self = shift;
    my ($source, $field) = @_;
    my $single = !$source->isa('DBIx::QuickORM::Join');
    return $self->_quote_identifier($source->field_db_name($field), single => $single);
}

=pod

=item ($sql, $binds) = $builder->_write_value($source, $field, $value)

Render one structural write value and its binds.

=item $sql = $builder->_returning($source, \@fields)

Render structural returning fields. A single field name may be given in place
of a one-element list, and only undef or an empty list renders nothing (a
falsey name such as C<'0'> is a field); anything else croaks.

=item $builder->_reject_write_refinements($operation, \%params)

Reject query-only and grouping clauses on a write operation.

=item $fragment = $builder->_compose($operator, $left, $right)

Compose two scalar fragments and retain public structured-bind vocabulary.

=cut

sub _write_value {
    my $self = shift;
    my ($source, $field, $value) = @_;

    return $self->_qorm_literal_parts($value, $source)
        if blessed($value)
        && $value->isa('DBIx::QuickORM::SQLBuilder::LiteralExpression');

    return (
        '?',
        [{
            field            => $source->field_db_name($field),
            value            => $value,
            type             => 'field',
            write_assignment => 1,
        }],
    ) unless literal_write_value($value);
    return ($$value, []) if ref($value) eq 'SCALAR';

    my ($sql, @values) = @$value;
    return ($$sql, [map { +{field => $source->field_db_name($field), value => $_, type => 'field'} } @values]);
}

sub _returning {
    my $self = shift;
    my ($source, $returning) = @_;
    return ''                 unless defined($returning);
    $returning = [$returning] unless ref($returning);
    croak 'returning fields must be an arrayref'
        unless ref($returning) eq 'ARRAY';
    return '' unless @$returning;
    return ' RETURNING ' . join(', ' => map { $self->_quote_field($source, $_) } @$returning);
}

sub _reject_write_refinements {
    my $self = shift;
    my ($operation, $params) = @_;
    croak "$operation() with a 'limit' clause is not supported"     if defined $params->{limit};
    croak "$operation() with an 'offset' clause is not supported"   if defined $params->{offset};
    croak "$operation() with an 'order_by' clause is not supported" if defined $params->{order_by};
    croak "$operation() with a 'group_by' clause is not supported"  if defined $params->{group_by};
    croak "$operation() with a 'having' clause is not supported"    if defined $params->{having};
    croak "$operation() with distinct set is not supported"         if $params->{distinct};
    return;
}

sub _compose {
    my $self = shift;
    my ($operator, $left, $right) = @_;
    my ($left_sql, $left_bind)    = $self->_fragment($left, scalar => undef);
    my ($right_sql, $right_bind)  = $self->_fragment($right, scalar => undef);
    return {
        sql   => "( $left_sql ) $operator ( $right_sql )",
        binds => [map { $self->_bind_input($_) } @$left_bind, @$right_bind],
    };
}

=pod

=item $envelope = $builder->_envelope($statement, $source, @bind_lists)

Assign placeholder positions in SQL order and return a producer-owned
execution envelope, validating it when debug is enabled.

=back

=cut

sub _envelope {
    my $self = shift;
    my ($statement, $source, @lists) = @_;
    my $param = 1;
    my @bind  = map { +{%$_, param => $param++} } map { @$_ } @lists;
    return $self->qorm_envelope(
        {statement => $statement, bind => \@bind, source => $source},
    );
}

use Role::Tiny::With qw/with/;
with qw{
    DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions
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
