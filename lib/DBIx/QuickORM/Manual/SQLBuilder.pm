package DBIx::QuickORM::Manual::SQLBuilder;
use strict;
use warnings;

our $VERSION = '0.000029';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Manual::SQLBuilder - SQL producers and their query languages.

=head1 DESCRIPTION

A SQL builder is both a SQL producer and the owner of a query language.
L<DBIx::QuickORM::Handle> carries C<where>, C<order_by>, and expression values
without interpreting their language. The selected builder validates those
values, renders SQL, and describes the binds needed to execute it.

QuickORM separately supplies facts which must be true regardless of the
selected language. Row identity and relationship keys are carried as
L<DBIx::QuickORM::SQLBuilder::Criteria> and must be combined with the user's
condition using an outermost C<AND>. This prevents an opaque user expression
from weakening an identity constraint.

The base contract is deliberately partial. A custom builder can implement
only reads, only one source shape, or any other coherent subset. Unsupported
operations croak at the producer boundary.

=head1 SYNOPSIS

    use DBIx::QuickORM::SQLBuilder::LiteralSQL;

    my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
    my @rows = $connection->handle('events')
        ->sql_builder($literal)
        ->where(['kind = ? AND created_at > ?', $kind, $cutoff])
        ->order_by('created_at DESC')
        ->all;

=head1 SELECTING A BUILDER

The builder for one Handle is selected in this order:

=over 4

=item 1. An explicit C<< $handle->sql_builder($builder) >>, where C<$builder>
is a class name or instance.

=item 2. A top-level blessed language value whose C<sql_builder> method
advertises a builder.

=item 3. C<< $connection->default_sql_builder >>.

=back

Only top-level language values advertise builders; QuickORM does not walk
arbitrary user structures. Builder-owned structured literal expressions are
also recognized directly in structural insert and update maps. If values
advertise different builders, selection croaks. Setting an explicit builder
must agree with every structured literal expression. The same rule applies
when C<and> or C<or> composes two conditions.

Short class names are resolved under C<DBIx::QuickORM::SQLBuilder>. A name
already under that prefix is unchanged, and a leading C<+> selects an external
fully qualified class. The connection constructs and caches one instance of
each class it uses. A builder instance configured as an ORM default is a
prototype: each connection recursively copies its unblessed hash, array,
scalar-reference, and reference state before adoption. Blessed objects and
other opaque references remain shared, so a custom producer must treat those
prototype members as immutable or isolate them in its connection-copy hook.

The connection default is
L<DBIx::QuickORM::SQLBuilder::Internal>.

=head1 SHIPPED BUILDERS

=head2 Internal

L<DBIx::QuickORM::SQLBuilder::Internal> is the maintained in-tree builder. It
preserves SQL::Abstract 2.000001 core query structures, includes structural
full-statement support, and implements QuickORM's stable source, count,
upsert, literal-write, and JSON extensions. Its dialect-bound operations fail
before returning SQL when the active database lacks the required capability.

Internal is a practical replacement for SQLAbstractPlus when an application
uses ordinary SQL::Abstract structures:

    default_sql_builder 'Internal';

It is the default for new connections. Select SQLAbstractPlus explicitly when
an application must retain that external engine while migrating.

External SQL::Abstract plugins and legacy subclass-hook rewiring do not carry
over. Applications that need an upstream SQL::Abstract object or deliberately
avoid QuickORM extensions should select SQLAbstract instead.

=head2 SQLAbstractPlus

L<DBIx::QuickORM::SQLBuilder::SQLAbstractPlus> accepts the established
L<SQL::Abstract> condition and ordering language, plus QuickORM's stable
extensions. It supports table CRUD, pagination, distinct
selection, literal write values, joins, literal sources, compatible derived
Handles, count, and upsert.

=head2 SQLAbstract

L<DBIx::QuickORM::SQLBuilder::SQLAbstract> is the intentionally narrow
SQL::Abstract integration. It accepts SQL::Abstract's native condition and
ordering structures for ordinary table or view CRUD. It does not adopt
QuickORM's structural-source, count, upsert, pagination, distinct-selection,
or literal-write extensions.

The narrow builder is separate so that future native SQL::Abstract features
can be adopted without changing the meaning of an existing SQLAbstractPlus
query.

=head2 LiteralSQL

L<DBIx::QuickORM::SQLBuilder::LiteralSQL> treats query-language values as
trusted SQL fragments. It does not parse, rewrite, or attempt to understand
their SQL. QuickORM still generates and quotes identifiers for its own
mandatory criteria and structural write data.

A fragment can use these forms:

    'status = 1'                         # SQL, no binds
    \'status = 1'                        # SQL, no binds
    ['status = ?', $status]              # compact scalar fragment
    {
        sql   => 'status = ? AND at > ?',
        binds => [$status, $cutoff],
    }

The compact array form is accepted only where one scalar fragment is
expected, such as C<where>. Use the explicit hash form in every fragment
position when binds are needed.

A bind value may be a plain value or a structured specification:

    use DBI qw/SQL_TIMESTAMP/;

    {
        field          => 'created_at',
        value          => $cutoff,
        representation => 'ordinary',
        bind_args      => [SQL_TIMESTAMP],
    }

C<representation> is C<ordinary> or C<raw>. An ordinary bind with C<field>
uses that field's type and affinity; an ordinary bind without a field is
untyped. C<bind_args> are passed after the value to C<bind_param>.

LiteralSQL supports the same structural source, count, upsert, pagination,
distinct-selection, and literal-write extensions as SQLAbstractPlus. It does
not infer facts from opaque SQL for CAS diagnostics.

=head1 STRUCTURED WRITE EXPRESSIONS

Internal, SQLAbstractPlus, and LiteralSQL can construct an unambiguous trusted
SQL value for a structural insert or update:

    my $handle  = $connection->handle('documents');
    my $builder = $handle->sql_builder;
    my $expr = $builder->literal(
        sql   => 'coalesce(?, payload)',
        binds => [
            {
                field          => 'payload',
                value          => $replacement,
                representation => 'ordinary',
            },
        ],
    );

    $handle->where({id => $id})->update({payload => $expr});
    $row->literal_field(payload => $expr);
    $row->save;

C<sql> is a trusted plain string or scalar reference. Each bind is a plain
untyped value or a hash with C<value>, optional C<field>, C<representation>
(C<ordinary> or C<raw>), and optional C<bind_args>. SQL text is opaque:
QuickORM does not parse it or translate identifiers written inside it.

The expression is immutable and belongs to the exact connection-owned builder
which created it. A different explicitly selected builder or another
connection rejects it. Reconnect keeps it usable because the connection
rebinds the same builder instance. The pure SQLAbstract builder deliberately
does not implement this extension.

=head1 INTERNAL JSON LANGUAGE

Internal has a semantic JSON value and portable structured-path operations:

    $handle->insert({
        id      => 1,
        payload => {-json => {active => 1}},
    });

    my $where = {
        -json_path_exists => [payload => ['customer', 'name']],
    };

    my $json = {
        -json_extract => [payload => ['orders', {index => 0}]],
    };

    my $text = {
        -json_extract_text => [payload => ['customer', 'name']],
    };

C<-json> accepts any Perl JSON value and binds its canonical encoding without
requiring Mojo values or APIs. The path nodes take a document field or
expression and a path array. C<< {index => 0} >> explicitly selects an array
index and C<< {key => '0'} >> explicitly selects an object key, including a
digit-only key. For convenience, digit-only plain scalars remain indexes and
other plain scalars remain object keys. Extraction as JSON preserves a present
JSON null, while C<-json_extract_text> returns the database's scalar/text view.
C<-json_path_exists> distinguishes a present JSON null from a missing path.

Containment uses this form:

    {-json_contains => [payload => {active => 1}]}

PostgreSQL JSONB, MySQL, and MariaDB support it with their documented native
semantics. SQLite croaks because it has no equivalent containment operation;
DuckDB containment remains disabled until equivalent semantics are established.
Other path operations render through the active dialect or croak before SQL is
returned. The structured-literal API remains the escape hatch for
database-specific JSON construction and mutation.

=head1 THE PRODUCER CONTRACT

A builder consumes L<DBIx::QuickORM::Role::SQLBuilder>. The role supplies
default C<qorm_*> methods that croak with a stable unsupported-operation
message. It does not require a universal set of operations or supply a
constructor; the concrete builder class owns its construction policy.

The operation entry points are:

=over 4

=item qorm_select

=item qorm_insert

=item qorm_update

=item qorm_delete

=item qorm_where

=item qorm_and

=item qorm_or

=item qorm_count

=item qorm_upsert

=back

Each statement operation receives named semantic inputs. Common inputs are
C<source>, opaque C<where> and C<order_by> values, mandatory C<criteria>,
C<fields>, C<limit>, C<offset>, and C<distinct>. Write operations
also receive structural C<insert>, C<update>, or C<returning> data as
applicable. C<qorm_upsert> additionally receives C<conflict_update> when the
conflict arm must assign values the insert arm does not, such as
C<perl_on_update> hook results; a producer that ignores it silently drops those
assignments. A producer should reject any input it cannot implement.

C<qorm_and> and C<qorm_or> compose values in the producer's own language.
C<qorm_where> renders a standalone condition when the producer supports that
operation. Query construction remains stateless, but the connection owns each
builder it adopts and binds the builder's read-only C<dialect> attribute.
Reconnect replaces that attribute before the builder is used again.

=head2 Capabilities

C<qorm_capabilities> returns a fresh hashref of descriptive true capability
names. C<qorm_supports($name)> checks one name. A builder may read its bound
dialect to report connection-specific support. Capabilities are
useful for introspection and diagnostics, but Handle does not preflight them
before calling an operation. The method call and its result remain
authoritative.

The shipped builders report an exact, tested capability set. Extension
roles add capability names when they are consumed. Custom builders should
override C<_qorm_capability_names> with the semantics they actually support.

=head2 Execution envelopes

Statement operations return a hashref which is normalized through
C<qorm_envelope>:

    {
        statement => 'SELECT * FROM people WHERE id = ?',
        bind      => [
            {
                param => 1,
                field => 'id',
                value => 42,
                type  => 'field',
            },
        ],
        source => $source,
    }

C<statement>, C<bind>, and C<source> are required. C<statement> is a defined
plain scalar. C<bind> is an arrayref of hashrefs, each with a unique positive
integer C<param>. Bind-array order is not semantic; C<param> identifies the DBI
placeholder position. C<bind_args>, when present, is an arrayref.

QuickORM currently uses C<type =E<gt> 'field'> for values which need the
source field's type and affinity, C<'raw'> for already-deflated values, and
C<'untyped'> for values with no field semantics. Pagination binds use
C<'limit'> and C<'offset'>. Extension keys are preserved at both envelope and
bind level. C<< write_assignment => 1 >> marks a bind whose complete plain
value is assigned to its C<field>. Predicate binds and binds embedded in SQL
expressions omit it even when C<field> supplies their Type and affinity.
Repeated marked assignments for one field are a stored observation only when
their exact database-format scalar values agree; differing values or any
referential repetition are unobserved because a conditional statement may
execute either assignment. When a custom producer omits this marker, QuickORM
clears the unproven non-key field for lazy readback instead of treating
application-form input as raw stored data. A supplied or changed primary key
must have assignment provenance or a trusted database-returned identity.
C<< guard_observation => 1 >> marks the exact bind for a necessarily-true CAS
guard equality. QuickORM uses the resulting database-format C<sent_value> to
retain the value proved by a successful compare-and-set. A custom producer
which analyzes a guard but omits this provenance gets conservative behavior:
QuickORM does not synthesize a raw observation by invoking the field Type
again, and an untouched guarded field is cleared for lazy readback. An ordinary
C<undef> equality is an exact SQL C<IS NULL> observation and needs no bind.

A producer must return a fresh, exclusively owned envelope hash, bind array,
and bind-spec hashes for every operation invocation. QuickORM may add
execution bookkeeping to those containers; C<sent_value> is reserved for that
purpose. Reusing a returned container is a producer bug. Values and extension
objects reachable from the containers remain governed by their own contracts.

Normal execution returns and consumes the producer's containers without a
defensive copy or structural validation. When the owning Connection has
C<debug> enabled, C<qorm_envelope> and the non-overridable Handle boundary
validate the structure and return the exact input reference. The public
C<qorm_validate_envelope> method always performs that validation and is useful
for producer tests and conformance tools. It rejects tied containers and
non-plain structural values rather than invoking application magic.

Handle binds values by C<param> using the structured metadata.

=head2 Result names

C<qorm_row_to_orm($source, \%row)> maps fetched database
names to ORM field names. Unknown result names pass through. A collision
croaks rather than silently dropping a value. A custom producer can override
this method when it has a different result-shaping or driver-specific naming
contract.

For a generated SELECT, Handle also supplies an internal immutable Projection
with ordered output metadata. Internal and SQLAbstractPlus render known
physical fields with ORM-facing output aliases and qualify physical ordering
expressions. The mapping at fetch time is intentionally idempotent because a
driver may therefore return either an already stable ORM label or a physical
label. The narrow SQLAbstract producer does not adopt this QuickORM extension,
and LiteralSQL remains opaque unless its caller supplies its own result
contract. INSERT and UPDATE C<RETURNING> are unchanged: they use physical
labels and the fetch-time mapper.

=head2 CAS guard analysis

C<qorm_analyze_guard($source, $condition)> may return
mandatory equality facts which the condition necessarily implies. QuickORM
uses these facts only for CAS diagnostics and state synchronization; the
original condition is always sent to the producer unchanged.

Internal and the SQL::Abstract builders conservatively recognize direct
equality and C<-and> structures. They omit operator, disjunction, and otherwise
uncertain facts. LiteralSQL returns no analysis because parsing trusted SQL is
outside its contract.

=head1 MANDATORY CRITERIA

L<DBIx::QuickORM::SQLBuilder::Criteria> contains immutable equality records.
Each record has C<field>, C<value>, and a C<representation> of C<ordinary> or
C<raw>; it may also carry C<bind_args>.

Criteria are not another public condition language. They are generated by
QuickORM for row primary keys, relationship constraints, cache lookups, and
similar correctness requirements. B<A producer must render every criterion or
croak; silently ignoring criteria can read or modify the wrong rows.> A
producer which does not support criteria can enforce that rule with
C<qorm_assert_no_criteria(\%params)>. A producer which does support them must
quote their identifiers, bind their values, and combine them outside the
opaque condition:

    WHERE (mandatory_a = ? AND mandatory_b = ?)
      AND (the complete user condition)

Combining a criterion inside a user C<OR> would weaken it and is incorrect.
Fields absent from the opaque condition do not change this rule.

=head1 SOURCE VALUES

Sources contain structure and metadata, not universal rendered SQL.

=over 4

=item Table or view

C<source_db_moniker> is a database identifier. A producer quotes it according
to its own rules.

=item Join

L<DBIx::QuickORM::Join> exposes ordered components, aliases, link column
pairs, and join kinds. A producer may render that structure or croak.

=item Literal source

L<DBIx::QuickORM::LiteralSource> exposes trusted SQL, whether it is a complete
statement, and an optional alias. The consuming producer decides how to embed
it and quote the alias.

=item Derived Handle

A Handle used as a source is recursively rendered by the consuming producer.
The inner and outer Handles must select the exact same connection-owned
producer instance. Its binds remain structured in the producer-owned inner
envelope. Cross-producer and cross-connection embedding croaks instead of
silently translating between languages.

=back

Write operations require a writable source and may impose a narrower source
contract than reads.

=head1 REUSABLE EXTENSIONS

QuickORM ships small producer feature roles:

=over 4

=item L<DBIx::QuickORM::Role::SQLBuilder::StructuralSources>

Renders Join and LiteralSource structure.

=item L<DBIx::QuickORM::Role::SQLBuilder::DerivedSources>

Renders compatible Handle sources recursively.

=item L<DBIx::QuickORM::Role::SQLBuilder::Count>

Builds C<COUNT(*)> or a producer-quoted single-column distinct identity count.

=item L<DBIx::QuickORM::Role::SQLBuilder::Upsert>

Adds the active dialect's conflict clause to a structural insert.

=item L<DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions>

Constructs producer-owned trusted expressions with structured binds.

=item L<DBIx::QuickORM::Role::SQLBuilder::InternalJSON>

Defines Internal's semantic JSON value, path, and containment nodes.

=item L<DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration>

Provides the private engine-neutral bridge used by SQL::Abstract-compatible
producers.

=back

L<DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions> composes the four
source, derived-source, count, and upsert roles listed first. These roles do
not define an opaque condition or expression language. Their consumer supplies
the operation, identifier-quoting, trusted-expression, dialect, envelope, and
capability hooks named in each role's C<requires> declaration. A custom
producer can consume individual roles or implement equivalent behavior itself.
The Internal engine's expander, renderer, clause, and statement registries are
private implementation state and are not a plugin surface.

=head1 A PARTIAL CUSTOM BUILDER

This builder intentionally supports one fixed read operation:

    package Local::PingBuilder;
    use strict;
    use warnings;

    use Carp qw/croak/;
    use Object::HashBase;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder';

    sub qorm_select {
        my $self = shift;
        my %params = @_;

        croak 'Local::PingBuilder does not accept conditions'
            if defined($params{where});
        $self->qorm_assert_no_criteria(\%params);

        return $self->qorm_envelope(
            {
                statement => 'SELECT 1 AS alive',
                bind      => [],
                source    => $params{source},
            },
        );
    }

    sub _qorm_capability_names { ('select') }

Every other operation uses the role's default croak. A practical producer
would use C<croak> for caller-facing validation, render mandatory criteria,
translate generated identifiers through the source, and emit structured bind
specifications. It need not accept SQL::Abstract values or any shipped source
extension.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM::Role::SQLBuilder>

=item L<DBIx::QuickORM::SQLBuilder::SQLAbstractPlus>

=item L<DBIx::QuickORM::SQLBuilder::SQLAbstract>

=item L<DBIx::QuickORM::SQLBuilder::LiteralSQL>

=item L<DBIx::QuickORM::SQLBuilder::Internal>

=item L<DBIx::QuickORM::Role::Source>

=back

=cut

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
