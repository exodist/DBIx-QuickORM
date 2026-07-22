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

=item 1. An explicit C<< $handle->sql_builder($builder) >>.

=item 2. A top-level blessed language value whose C<sql_builder> method
advertises a builder.

=item 3. C<< $connection->default_sql_builder >>.

=back

Only top-level language values advertise builders; QuickORM does not walk
arbitrary user structures. If several top-level values advertise different
builders, selection croaks. Setting an explicit builder resolves the conflict.
The same rule applies when C<and> or C<or> composes two conditions.

Short class names are resolved under C<DBIx::QuickORM::SQLBuilder>. A name
already under that prefix is unchanged, and a leading C<+> selects an external
fully qualified class. The connection constructs and caches one instance of
each class it uses. A builder instance configured as an ORM default is a
prototype: each connection recursively copies its unblessed hash, array,
scalar-reference, and reference state before adoption. Blessed objects and
other opaque references remain shared, so a custom producer must treat those
prototype members as immutable or isolate them in its connection-copy hook.

The connection default is
L<DBIx::QuickORM::SQLBuilder::SQLAbstractPlus>.

=head1 SHIPPED BUILDERS

=head2 SQLAbstractPlus

L<DBIx::QuickORM::SQLBuilder::SQLAbstractPlus> accepts the established
L<SQL::Abstract> condition and ordering language, plus QuickORM's stable
extensions. It is the default and supports table CRUD, pagination, distinct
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
C<fields>, C<limit>, C<offset>, and C<distinct>. Write operations also receive
structural C<insert>, C<update>, or C<returning> data as applicable. A producer
should reject any input it cannot implement.

C<qorm_and> and C<qorm_or> compose two values in the producer's own language.
C<qorm_where> renders a standalone condition when the producer supports that
operation. Builders are query-stateless but connection-owned: each connection
caches one instance of a selected class, and that instance retains the
connection's current dialect. Reconnect rebinds retained builders before they
are used again.

=head2 Capabilities

C<qorm_capabilities> returns a fresh hashref of descriptive true capability
names. C<qorm_supports($name)> checks one name. Capabilities are useful for
introspection and diagnostics, but Handle does not preflight them before
calling an operation. The method call and its result remain authoritative.

The three shipped builders report an exact, tested capability set. Extension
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
plain scalar. C<bind> is an arrayref of hashrefs, each with a positive integer
C<param>. C<bind_args>, when present, is an arrayref.

QuickORM currently uses C<type =E<gt> 'field'> for values which need the
source field's type and affinity, C<'raw'> for already-deflated values, and
C<'untyped'> for values with no field semantics. Pagination binds use
C<'limit'> and C<'offset'>. Extension keys are preserved at both envelope and
bind level.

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

Handle binds values in C<param> order using the structured metadata.

=head2 Result names

C<qorm_row_to_orm($source, \%row)> maps fetched database names to ORM field
names. Unknown result names pass through. A collision croaks rather than
silently dropping a value. A custom producer can override this method when it
has a different result-shaping or driver-specific naming contract.

=head2 CAS guard analysis

C<qorm_analyze_guard($source, $condition)> may return mandatory equality facts
which the condition necessarily implies. QuickORM uses these facts only for
CAS diagnostics and state synchronization; the original condition is always
sent to the producer unchanged.

The SQL::Abstract builders conservatively recognize direct equality and
C<-and> structures. They omit operator, disjunction, and otherwise uncertain
facts. LiteralSQL returns no analysis because parsing trusted SQL is outside
its contract.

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

=back

L<DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions> composes all four.
These roles do not define an opaque condition or expression language. Their
consumer supplies the operation, identifier-quoting, trusted-expression,
dialect, envelope, and capability hooks named in each role's C<requires>
declaration. A custom producer can consume individual roles or implement
equivalent behavior itself.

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
