package DBIx::QuickORM::Handle;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/confess croak carp/;
use Sub::Util qw/set_subname/;
use List::Util qw/mesh/;
use Scalar::Util qw/blessed refaddr weaken/;
use mro ();
use DBIx::QuickORM::Util qw{clone_plain_data debug literal_write_value stringify_safely valid_raw_primary_key warn_safely};
use DBIx::QuickORM::Plugin::Factory      ();
use DBIx::QuickORM::SQLBuilder::Criteria ();
use DBIx::QuickORM::Role::SQLBuilder     ();
use DBIx::QuickORM::Type::Raw            ();
use DBIx::QuickORM::Projection           ();

use POSIX();
use Scope::Guard();
use Atomic::Pipe();
use Cpanel::JSON::XS();

use DBIx::QuickORM::STH();
use DBIx::QuickORM::STH::Fork();
use DBIx::QuickORM::STH::Aside();
use DBIx::QuickORM::STH::Async();
use DBIx::QuickORM::Row::Async();
use DBIx::QuickORM::Iterator();

sub new;
use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::Handle';
with 'DBIx::QuickORM::Role::Source';
with 'DBIx::QuickORM::Role::RawValueFactory';

# ROW_IDENTITY_CACHE records whether the selected projection contains enough
# compatible identity data to materialize a managed Row. It is unrelated to
# RowIdentity objects or their public comparison tokens.
use Object::HashBase qw{
    +connection
    +source
    +sql_builder
    +sql_builder_cache

    +subquery_alias

    +row

    +qorm_criteria

    +where
    +order_by
    +limit
    +offset
    +fields
    +omit
    +distinct

    +async
    +aside
    +forked

    +auto_refresh

    +data_only

    +target

    +qorm_relationship_scope
    +projection
    +row_source_cache
    +row_identity_cache
    +row_class_cache

    +rows_as
    +iterators_as
    +check_row_source_storage
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Handle - A handle for building and executing queries.

=head1 DESCRIPTION

This object is the equivelent of the L<DBIx::Class::ResultSet> provided by
L<DBIx::Class>. It is not identical, and not intended to be a drop in
replacement.

A handle object allows you to compose queries, and execute them.

Handles are immutable. Two families of builder methods return a B<new> handle
rather than modifying the original:

=over 4

=item Immutators

Always return a new handle whose state copies the original except where the
arguments mutate it. The original is never modified.

=item Immucessors

Return their current value when called without arguments, or a new handle with
the value set when called with an argument.

=back

C<new()>, C<handle()>, and C<clone()> are interchangeable aliases for the
constructor and may be called on the class or an existing instance. See the
constructor argument and flag documentation for the full set of accepted
arguments.

=head1 SYNOPSIS

    use My::Orm qw/orm/;

    # Get a connection to the orm
    my $orm = orm('my_orm');

    # Get a handle on the 'people' table. This does NOT execute a query
    my $people_handle = $orm->handle('people');

    # Do something for all rows in the people table. This DOES execute a query.
    for my $person ($people_handle->all) {
        ...
    }

    # A handle for all people witht he 'smith' surname.
    my $smith_handle = $people_handle->where({surname => 'smith'});

    # print the first names of all people with the 'smith' surname.
    for my $person ($handle->all) {
        print $person->field('first_name') . "\n"
    }

=head1 ATTRIBUTES

=over 4

=item connection

The L<DBIx::QuickORM::Connection> the handle operates through.

=item source

The query source (table, view, join, or literal) implementing
L<DBIx::QuickORM::Role::Source>.

=item sql_builder

=item sql_builder_cache

The L<DBIx::QuickORM::Role::SQLBuilder> implementation, when set directly, and
the cached default builder.

=item row

The row this handle is bound to, if any.

=item qorm_criteria

Internal mandatory equality criteria derived from row identity and other
correctness constraints. Relationship provenance has its own private scope.
Both are separate from the selected SQL builder's condition language.

=item qorm_relationship_scope

Private frozen relationship provenance carried by a Handle returned from
C<follow>. It supplies read criteria and, when safe, raw linking values for a
related insert.

=item where

=item order_by

=item limit

=item offset

=item fields

=item omit

=item distinct

Query-composition state: the selected SQL builder receives C<where>,
C<order_by>, and C<fields> without Handle interpreting their language. Limit,
offset, omitted fields, and the SELECT DISTINCT flag carry QuickORM semantics.

=item async

=item aside

=item forked

Mutually exclusive execution-mode flags.

=item auto_refresh

When true, inserts refresh the full row from the database afterward.

=item data_only

When true, fetches return plain hashrefs instead of blessed row objects.

=item check_row_source_storage

True by default. When a query source materializes Rows owned by another
source, require compatible affinity and concrete SQL-type metadata.

=item target

The pending insert/update/upsert data or target for the next operation.

=back

=head1 PUBLIC METHODS

=over 4

=item $dialect = $h->dialect

Return the L<DBIx::QuickORM::Dialect> object for the connection.

=item $class_or_handle = $h->P(@plugins)

Compose runtime plugin Mixins into a generated Handle subclass. Called on a
class it returns the generated class name. Called on a Handle it returns an
equivalent Handle blessed into that class.

=back

=cut

sub dialect { $_[0]->{+CONNECTION}->dialect }

sub P {
    my $invocant = shift;
    return DBIx::QuickORM::Plugin::Factory->compose($invocant, @_);
}

########################################
# {{{ Initialization and normalization #
########################################

=pod

=head1 PRIVATE METHODS

=over 4

=item $h->init

Validate and normalize attributes after construction. Resolves mutually
exclusive options, derives the WHERE clause from a bound row, and reconciles
C<fields> with C<omit>.

=item $h->_check_row

Validate that a bound row belongs to this handle's connection and source.

=item $omit = $h->_normalize_omit($omit, $pk_fields)

Coerce an C<omit> specification into a hashref and reject attempts to omit
primary key fields. Returns undef when the specification is empty.

=item $omit = $h->_canonical_omit_keys($omit)

Re-key an C<omit> hashref by canonical ORM name. Two spellings of one field
that disagree about whether to omit it croak, naming both spellings.

=item $fields = $h->_reconcile_omitted_fields($fields, $omit, $pk_fields)

Return the effective field list: primary-key fields are re-added, omitted
fields are dropped, and a field named by either spelling is carried once.

=item $name = $h->_canonical_field_name($name)

Return the source's ORM spelling for a field name so either spelling compares
equal. Unknown names pass through, and an alias-free source costs nothing.

=item $data = $h->_canonical_write_data($operation, $input)

Copy write data under canonical ORM field names. Naming one field under both
its ORM and physical database spellings croaks instead of leaving duplicate,
order-dependent assignments for a SQL producer.

=item ($data, $pending_clear) = $h->_canonical_write_data_with_clear($operation, $input)

Canonicalize write data and also return each distinct original, ORM, and
physical spelling so a successful write can clear matching pending Row
assignments.

=item ($source, $changes, $pending_clear) = $h->_canonical_update_data($operation, $input)

Canonicalize an update or touch change set, discard generated fields, and
retain both original and canonical pending spellings for post-write cleanup.

=item $h->_require_writable_source($operation)

Croak when the current source does not support C<$operation>, including a view
on a database flavor with no path for writing to views at all.

=item ($builder, $origin) = $h->_query_sql_builder_selection

Resolve and cache the builder together with whether it was explicit,
advertised by the query language, or the connection default.

=item $builder = $h->_advertised_sql_builder($value)

Return the builder directly advertised by a blessed language value, if any.
The value is not traversed.

=item $builder = $h->_composition_sql_builder($right)

Select the builder for C<and> or C<or>. An explicit handle builder wins;
otherwise conflicting advertised builders croak.

=item $new_h = $h->_with_equality_criteria(\%values, %params)

Return a clone with the supplied equality criteria appended to any existing
mandatory criteria.

=item $new_h = $h->_clone_private(%slots)

Clone the Handle while setting or clearing private storage slots without
exposing them through constructor argument parsing.

=item $criteria = $h->_combined_qorm_criteria(%params)

Combine frozen relationship criteria with other mandatory criteria. The
C<no_relationship_scope> parameter omits the relationship component.

=item $new_h = $h->_with_relationship_scope(%params)

Return a clone carrying frozen relationship criteria, column pairs, source
Row, and raw write values.

=item $h->_check_relationship_scope

Reject a relationship scope moved to another connection or unrelated source.

=item $h->_prepare_result_classes

Resolve and validate the effective Row and Iterator classes, caching the Row
class used by result materialization.

=back

=cut

sub init {
    my $self = shift;

    delete $self->{+SQL_BUILDER_CACHE};
    delete $self->{+PROJECTION};
    delete $self->{+ROW_SOURCE_CACHE};
    delete $self->{+ROW_IDENTITY_CACHE};
    delete $self->{+ROW_CLASS_CACHE};

    $self->{+CHECK_ROW_SOURCE_STORAGE} //= 1;

    croak "async, aside, and forked are exclusive options, only one may be selected" if 1 < grep { $_ } @{$self}{ASYNC(), ASIDE(), FORKED()};

    my $con = $self->connection or confess "'connection' is a required attribute";
    confess "Connection '$con' is not an instance of 'DBIx::QuickORM::Connection'"
        unless blessed($con) && $con->isa('DBIx::QuickORM::Connection');

    my $source = $self->{+SOURCE} or croak "No source provided";
    confess "Source '$source' does not implement the 'DBIx::QuickORM::Role::Source' role"
        unless blessed($source) && $source->DOES('DBIx::QuickORM::Role::Source');

    $self->_check_relationship_scope if $self->{+QORM_RELATIONSHIP_SCOPE};

    if (defined(my $builder = $self->{+SQL_BUILDER})) {
        $self->{+SQL_BUILDER} = $con->_resolve_sql_builder($builder);
    }

    if (my $row = $self->{+ROW}) {
        croak "Invalid row: $row" unless blessed($row) && $row->DOES('DBIx::QuickORM::Role::Row');
        $self->_check_row($row);

        croak "You cannot provide both a 'row' and a 'where'" if $self->{+WHERE};
    }

    my $fields = $self->{+FIELDS};
    unless (defined $fields) {
        $fields = $source->fields_to_fetch;

        # The source memoizes this list and hands the same arrayref to every
        # caller; take a copy so handle-side manipulation (or a caller mutating
        # the array fields() returns) cannot corrupt the shared memo and change
        # what every future default handle for the table fetches.
        $fields = [@$fields] if ref($fields) eq 'ARRAY';
        $self->{+FIELDS} = $fields;
    }

    # A field name is any defined nonempty string, so a column named '0' must be
    # omittable through every input form, including the plain-scalar one.
    if (defined(my $omit = $self->{+OMIT})) {
        croak "Cannot mix 'omit' and a non-arrayref field specification ('$fields')" if ref($fields) ne 'ARRAY';

        # A wildcard fetch list means the columns are not enumerable (e.g. a
        # derived-table/subquery source), so there is nothing to filter and the
        # omit would silently no-op. Say so instead.
        croak "Cannot omit fields on a source whose columns are not enumerable (its fetch list is '*')"
            if @$fields == 1 && ($fields->[0] // '') eq '*';

        my $pk_fields = $source->row_source->primary_key;
        if ($omit = $self->_normalize_omit($omit, $pk_fields)) {
            $self->{+FIELDS} = $self->_reconcile_omitted_fields($fields, $omit, $pk_fields);
            $self->{+OMIT}   = $omit;
        }
        else {
            delete $self->{+OMIT};
        }
    }

    $self->_prepare_result_classes;
    return;
}

sub _prepare_result_classes {
    my $self       = shift;
    my $row_source = $self->_result_row_source;
    if (my $row = $self->{+ROW}) {
        croak "A Handle bound to a " . ref($row) . " Row cannot select a different rows_as class"
            if defined($self->{+ROWS_AS}) && $self->{+ROWS_AS} ne ref($row);
        $self->{+ROW_CLASS_CACHE} = ref($row);
    }
    else {
        $self->{+ROW_CLASS_CACHE} = $self->{+CONNECTION}->_row_class($row_source, $self->{+ROWS_AS});
    }
    $self->{+CONNECTION}->_iterator_class($self->{+ITERATORS_AS})
        if defined $self->{+ITERATORS_AS};
    return;
}

sub _check_row {
    my $self = shift;
    my ($row) = @_;

    my $row_con = $row->connection;
    my $con     = $self->{+CONNECTION};
    croak "The row is bound to a different connection than this handle" unless $row_con == $con;

    my $row_source = $row->source;
    my $source     = $self->{+SOURCE}->row_source;
    return if $row_source == $source;

    if ($row_source->source_orm_name eq $source->source_orm_name) {
        croak "The row and handle use distinct source objects both named '" . $source->source_orm_name . "'";
    }

    croak "The row is from source '" . $row_source->source_orm_name . "', but this handle uses source '" . $source->source_orm_name . "'";
}

# Every source's field_orm_name is the idempotent mapper for its own naming, so
# the source decides what "the same field" means: a table maps a physical column
# name to its ORM name, a join maps a bare field to the qualified alias.field
# spelling its field list uses, and an opaque source maps a name to itself. Only
# the source can answer that, so nothing here assumes table semantics.
sub _canonical_field_name {
    my $self = shift;
    my ($name) = @_;
    return $self->{+SOURCE}->field_orm_name($name);
}

sub _canonical_write_data {
    my $self = shift;
    my ($operation, $input) = @_;

    my (%data, %spelling);
    for my $name (sort keys %$input) {
        my $field = $self->_canonical_field_name($name);
        if (exists $spelling{$field}) {
            my $prior = $spelling{$field};
            croak "$operation() names field '$field' twice, as '$prior' and as '$name'";
        }
        $data{$field}     = $input->{$name};
        $spelling{$field} = $name;
    }

    return \%data;
}

sub _canonical_write_data_with_clear {
    my $self = shift;
    my ($operation, $input) = @_;

    my @pending_clear = keys %$input;
    my $data          = $self->_canonical_write_data($operation, $input);
    push @pending_clear => map { $self->{+SOURCE}->field_db_name($_) } keys %$data;
    my %pending_clear;
    @pending_clear = grep { !$pending_clear{$_}++ } @pending_clear, keys %$data;
    return ($data, \@pending_clear);
}

sub _canonical_update_data {
    my $self = shift;
    my ($operation, $input) = @_;

    croak "No changes for update"                  unless defined($input) || $operation eq 'touch';
    $input = {}                                    unless defined $input;
    croak "Changes must be a hashref (got $input)" unless ref($input) eq 'HASH';
    my $source = $self->{+SOURCE};
    my ($changes, $pending_clear) = $self->_canonical_write_data_with_clear($operation, $input);
    $changes = {map { $_ => $changes->{$_} } grep { !$source->field_is_generated($_) } keys %$changes};
    return ($source, $changes, $pending_clear);
}

sub _normalize_omit {
    my $self = shift;
    my ($omit, $pk_fields) = @_;

    return undef unless defined $omit;

    my $r = ref($omit);

    # An entry that is not a name becomes a key nothing can match: an undefined
    # one an empty string (which Perl warns about), a reference its address. The
    # name checks below see only those stringifications, so screen the entries
    # first, exactly as the append form screens its arguments.
    if ($r eq 'ARRAY') {
        croak "An undefined value is not a valid 'omit' value" if grep { !defined($_) } @$omit;
        my ($ref) = grep { ref($_) } @$omit;
        croak "$ref is not a valid 'omit' value" if defined $ref;
    }

    #<<<
    if    ($r eq 'HASH')  {                                           } # Do nothing
    elsif ($r eq 'ARRAY') { $omit = { map { ($_ => 1) } @$omit }       } # Turn list into hash
    elsif (!$r)           { $omit =    {$omit => 1}                   } # Turn single into hash
    else                  { croak "$omit is not a valid 'omit' value" } # oops
    #>>>

    croak "An empty string is not a valid 'omit' field name" if grep { !length($_) } keys %$omit;

    return undef unless keys %$omit;

    $omit = $self->_canonical_omit_keys($omit);

    $pk_fields //= $self->{+SOURCE}->row_source->primary_key or return $omit;

    for my $field (@$pk_fields) {
        next unless $omit->{$field};
        croak "Cannot omit primary key field '$field'";
    }

    return $omit;
}

sub _canonical_omit_keys {
    my $self = shift;
    my ($omit) = @_;

    # Either column spelling addresses the same field, and the field list this
    # filters may itself carry either spelling, so both sides of the membership
    # test canonicalize before comparing. The hash form honors a falsey value as
    # "do not omit", so two spellings of one field that disagree have no answer
    # that is not hash-order dependent; say so instead of picking one.
    my (%canonical, %spelling);
    for my $name (sort keys %$omit) {
        my $key   = $self->_canonical_field_name($name);
        my $prior = $spelling{$key};
        croak "'omit' names field '$key' twice, as '$prior' and as '$name', with conflicting values"
            if defined($prior) && ($canonical{$key} ? 1 : 0) != ($omit->{$name} ? 1 : 0);

        $canonical{$key} = $omit->{$name};
        $spelling{$key}  = $name;
    }

    return \%canonical;
}

sub _reconcile_omitted_fields {
    my $self = shift;
    my ($fields, $omit, $pk_fields) = @_;

    # Reconciliation re-adds primary-key fields under their canonical ORM names
    # and the omit hash is keyed the same way, while the caller's list may carry
    # either spelling, so a plain entry canonicalizes before both the membership
    # and the omission test. An expression entry is never omittable by name and
    # keeps its raw identity.
    my (@keep, %seen);
    for my $field (@{$pk_fields // []}, @$fields) {
        my $plain = defined($field) && !ref($field);
        my $key   = $plain ? $self->_canonical_field_name($field) : $field;
        next if $seen{$key}++;
        next if $plain && $omit->{$key};
        push @keep => $field;
    }

    return \@keep;
}

sub _require_writable_source {
    my $self = shift;
    my ($operation) = @_;

    my $source = $self->{+SOURCE};
    croak "Cannot use $operation() through a non-writable source" unless $source->is_writable;

    # Whether a specific view accepts writes is the database's decision, so no
    # preflight happens where the engine has any path at all. A flavor with no
    # path fails every time, and saying so before building SQL is clearer than
    # relaying a driver message about an unsupported statement.
    return unless $source->can('is_view') && $source->is_view;
    my $dialect = $self->{+CONNECTION}->dialect or return;
    return if $dialect->supports_writable_views;
    croak "Cannot use $operation() through a view, the '" . $dialect->dialect_name . "' database flavor does not support writing to views";
}

sub _query_sql_builder_selection {
    my $self = shift;
    return ($self->{+SQL_BUILDER}, 'explicit') if $self->{+SQL_BUILDER};

    return @{$self->{+SQL_BUILDER_CACHE}} if $self->{+SQL_BUILDER_CACHE};

    my $advertised = $self->_advertised_query_sql_builder;
    my $selection =
        $advertised
        ? [$advertised, 'advertised']
        : [$self->{+CONNECTION}->default_sql_builder, 'default'];
    $self->{+SQL_BUILDER_CACHE} = $selection;
    return @$selection;
}

sub _advertised_sql_builder {
    my $self = shift;
    my ($value) = @_;

    return undef unless blessed($value) && $value->can('sql_builder');
    my $spec = $value->sql_builder // return undef;
    return $self->{+CONNECTION}->_resolve_sql_builder($spec);
}

sub _advertised_query_sql_builder {
    my $self = shift;

    my $found;
    for my $value (@{$self}{WHERE(), ORDER_BY(), FIELDS()}) {
        my $builder = $self->_advertised_sql_builder($value) or next;
        croak "Handle language values advertise different SQL builders; set sql_builder() explicitly"
            if $found && refaddr($found) != refaddr($builder);
        $found = $builder;
    }
    return $found;
}

sub _composition_sql_builder {
    my $self = shift;
    my ($right) = @_;

    return $self->{+SQL_BUILDER} if $self->{+SQL_BUILDER};

    my $left_builder  = $self->_advertised_query_sql_builder;
    my $right_builder = $self->_advertised_sql_builder($right);
    croak "Cannot compose conditions that advertise different SQL builders; set sql_builder() explicitly"
        if $left_builder
        && $right_builder
        && refaddr($left_builder) != refaddr($right_builder);

    return $right_builder // $left_builder // $self->{+CONNECTION}->default_sql_builder;
}

sub _with_equality_criteria {
    my $self = shift;
    my ($values, %params) = @_;
    my $new      = DBIx::QuickORM::SQLBuilder::Criteria->from_hash($values, %params);
    my $criteria = $self->{+QORM_CRITERIA};
    $new = $criteria->_with_criteria($new) if $criteria;
    return $self->clone(QORM_CRITERIA() => $new);
}

sub _clone_private {
    my $self  = shift;
    my %slots = @_;
    my %clone = %$self;
    for my $slot (keys %slots) {
        defined($slots{$slot})
            ? $clone{$slot} = $slots{$slot}
            : delete $clone{$slot};
    }
    my $out = bless(\%clone, blessed($self));
    $out->init;
    DBIx::QuickORM::Plugin::Factory->run_lifecycle($out, reinit => $self);
    return $out;
}

sub _combined_qorm_criteria {
    my $self   = shift;
    my %params = @_;

    my $scope = $self->{+QORM_RELATIONSHIP_SCOPE};
    my $criteria =
          $scope && !$params{no_relationship_scope}
        ? $scope->{criteria}
        : undef;
    if (my $mandatory = $self->{+QORM_CRITERIA}) {
        $criteria = $criteria ? $criteria->_with_criteria($mandatory) : $mandatory;
    }
    return $criteria;
}

sub _with_relationship_scope {
    my $self   = shift;
    my %params = @_;
    my $row    = $params{row};
    my $link   = $params{link};
    my $pairs  = $params{pairs};

    croak "Relationship scope needs a source row"
        unless blessed($row) && $row->DOES('DBIx::QuickORM::Role::Row');
    croak "Relationship scope needs a link"
        unless blessed($link) && $link->isa('DBIx::QuickORM::Link');
    croak "Relationship scope column pairs must be an arrayref"
        unless ref($pairs) eq 'ARRAY';

    my (@equalities, @frozen);
    for my $pair (@$pairs) {
        croak "Relationship scope column pair must be a hashref"
            unless ref($pair) eq 'HASH';
        my $local  = $pair->{local};
        my $target = $pair->{target};
        croak "Relationship scope columns must be defined plain scalars"
            if !defined($local) || ref($local) || !defined($target) || ref($target);
        push @equalities => {
            field          => $target,
            value          => $pair->{read},
            representation => 'raw',
        };
        push @frozen => {
            local  => $local,
            target => $target,
            (exists($pair->{raw}) ? (raw => $pair->{raw}) : ()),
        };
    }

    my $scope = {
        row        => $row,
        link       => $link,
        connection => $self->{+CONNECTION},
        source     => $self->{+SOURCE},
        criteria   => DBIx::QuickORM::SQLBuilder::Criteria->new(
            equalities => \@equalities,
        ),
        pairs       => \@frozen,
        write_error => $params{write_error},
    };
    return $self->_clone_private(QORM_RELATIONSHIP_SCOPE() => $scope);
}

sub _check_relationship_scope {
    my $self  = shift;
    my $scope = $self->{+QORM_RELATIONSHIP_SCOPE};

    croak "Invalid relationship scope"
        unless ref($scope) eq 'HASH'
        && blessed($scope->{connection})
        && blessed($scope->{source});
    croak "Cannot move a relationship Handle to another connection"
        unless refaddr($scope->{connection}) == refaddr($self->{+CONNECTION});

    my $source = $self->{+SOURCE};
    return if refaddr($scope->{source}) == refaddr($source);
    my $compatible_join =
           blessed($source)
        && $source->isa('DBIx::QuickORM::Join')
        && refaddr($source->primary_source) == refaddr($scope->{source});
    return if $compatible_join;

    croak "Cannot move a relationship Handle to an unrelated source";
}

########################################
# }}} Initialization and normalization #
########################################

###############
# {{{ Joining #
###############

=pod

=head1 PUBLIC METHODS

=over 4

=item $new_h = $h->join(@args)

Create a join handle against the named link. Returns a new handle whose source
is a L<DBIx::QuickORM::Join>; fetch methods then yield
L<DBIx::QuickORM::Join::Row> objects. Like the immutators, C<join> and its
directional shortcuts must be called in non-void context; calling one in void
context croaks.

=item $new_h = $h->left_join(@args)

=item $new_h = $h->right_join(@args)

=item $new_h = $h->inner_join(@args)

=item $new_h = $h->full_join(@args)

=item $new_h = $h->cross_join(@args)

Shortcuts for C<< $h->join(type => $DIRECTION, @args) >>.

C<cross_join> is special: a cross join has no C<ON> clause, so it takes a
table name (or C<< table => $name >>) instead of a link.

=back

=cut

{
    no warnings 'once';
    *join = \&_join;
}
sub left_join  { my $self = shift; $self->_join(@_, type => 'LEFT') }
sub right_join { my $self = shift; $self->_join(@_, type => 'RIGHT') }
sub inner_join { my $self = shift; $self->_join(@_, type => 'INNER') }
sub full_join  { my $self = shift; $self->_join(@_, type => 'FULL') }
sub cross_join { my $self = shift; $self->_join(@_, type => 'CROSS') }

=pod

=head1 PRIVATE METHODS

=over 4

=item $new_h = $h->_join($link, %params)

Implementation behind C<join> and the directional join shortcuts. Resolves the
link against the source and returns a clone whose source is the resulting join.

=back

=cut

sub _join {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;

    # An odd argument count means the first argument is the positional link
    # (or table, for cross joins).
    my ($link, %params);
    if (@_ % 2) { ($link, %params) = @_ }
    else        { %params = @_; $link = delete $params{link} }

    my $source = $self->{+SOURCE};

    # Joins are only implemented over table (or view) sources and already-built
    # joins. A LiteralSource / derived-table source has no resolve_link and its
    # moniker is a bind-ref that would be string-concatenated into broken SQL,
    # so refuse early rather than failing deep in join construction.
    croak "Cannot build a join from a " . (blessed($source) || ref($source) || 'non-object') . " source; joins require table sources"
        unless blessed($source)
        && ($source->isa('DBIx::QuickORM::Join') || $source->isa('DBIx::QuickORM::Schema::Table'));

    if (($params{type} // '') =~ m/^CROSS$/i) {
        # A cross join has no ON clause, so no link is needed; the argument
        # names the table to join.
        $params{table} //= $link if defined $link;
        croak "No table provided to cross_join()" unless defined $params{table};
        $link = undef;
    }
    else {
        croak "No link provided to join()"
            unless defined($link) || defined($params{table}) || defined($params{alias});

        # A 'from:link' prefix splits on the FIRST colon; aliases cannot
        # contain colons but link names might.
        ($params{from}, $link) = ($1, $2) if defined($link) && !ref($link) && $link =~ m/^(.+?)\:(.+)$/;

        $link = $source->resolve_link($link, %params, connection => $self->{+CONNECTION});
    }

    my $join;
    if ($source->isa('DBIx::QuickORM::Join')) {
        $join = $source;
    }
    else {
        require DBIx::QuickORM::Join;
        $join = DBIx::QuickORM::Join->new(
            primary_source => $source,
            schema         => $self->{+CONNECTION}->schema,
        );
    }

    $join = $join->join(%params, ($link ? (link => $link) : ()));

    return $self->clone(SOURCE() => $join, FIELDS() => $join->fields_to_fetch);
}

###############
# }}} Joining #
###############

##################
# {{{ Immutators #
##################

=pod

=head1 PUBLIC METHODS

=head2 CONSTRUCTORS

=over 4

=item $new_h = DBIx::QuickORM::Handle->new(@params)

=item $new_h = $h->clone(@params)

=item $new_h = $h->handle(@params)

C<new()>, C<handle()>, and C<clone()> are all aliases for the same
functionality. They can be used interchangably.

This can be used to duplicate an existing handle, or create a new one. So you
can call any of these on an existing instance, or on the handle class.

=back

=head3 CONSTRUCTOR ARGS

B<Note:> Some of these are mutually exclusive, an exception will be thrown if
you provide conflicting arguments.

B<Note:> Most of these are better documented in the L</"Immutators"> and
L</"Immucessors"> sections.

=over 4

=item Blessed Object that implements L<DBIx::QuickORM::Role::Source>

If a source object is in the args it is treated as the source.

=item Blessed Object that implements L<DBIx::QuickORM::Role::Row>

If a row object is in the args it will be set as the row the handle operates
on. This will also set the WHERE clause, and an exception will be thrown if you
attempt to set both. This will also set the SOURCE to be the rows source, an
exception will be thrown if you provide a source other than the one in the row.

=item Blessed Object that implements L<DBIx::QuickORM::Role::SQLBuilder>

Specify what L<DBIx::QuickORM::Role::SQLBuilder> implementation will be used.
The default is L<DBIx::QuickORM::SQLBuilder::Internal>.

=item Blessed Object that subclasses L<DBIx::QuickORM::Connection>

Sets the connection the handle should use.

=item \%hash - Where Clause

If a hashref is provided it will be used as the WHERE clause. This positional
convenience is most useful with the SQL::Abstract builders; the selected
builder decides what the hash means.

=item \@array - Order by

If an arrayref is provided it will be used as the ORDER_BY.

=item INTEGER - Limit

If a simple integer is provided it will be used as the query LIMIT. This holds
everywhere, including when a table of that name exists: positional parsing
never consults the schema to decide what a digit-only string means. A
construction that consumed a positional integer and still has no source is
ambiguous and throws; spell out C<< source => '2024' >> or
C<< limit => '2024' >> to say which one you meant.

=item $table_name - source

If a string is provided that does not match any other string, it will be
asusmed to be a table name and will be used as the source.

=item \$sql - NOT accepted directly

A scalar reference (literal SQL) is B<not> a valid handle argument and will
throw C<Not sure what to do with 'SCALAR(...)'>. Build the literal source
first and pass the resulting object:

    my $src = $con->source(\$sql);    # a DBIx::QuickORM::LiteralSource
    $con->handle($src)->all;

See L<DBIx::QuickORM::Connection/source> and L<DBIx::QuickORM::LiteralSource>.

=item connection => $CONNECTION

You can specify the connection using the C<connection> key in a key/value pair.

=item source => $SOURCE

You can specify the source using the C<source> key in a key/value pair. The
value may be a source object or a plain table name, which is resolved through
the handle's connection once every argument has been parsed, so it may be
given before or after a row. This is how to address a table whose name is
digit-only, because a positional digit-only string is always a limit.

=item sql_builder => $SQL_BUILDER

You can specify the sql_builder using the C<sql_builder> key in a key/value pair.

=item row => $ROW

You can specify the row using the C<row> key in a key/value pair.

=item where => $WHERE

You can specify the where value using the C<where> key in a key/value pair.
Handle passes the value to the selected builder as opaque producer-language
data.

=item order_by => \@ORDER_BY

You can specify the order_by using the C<order_by> key in a key/value pair.

=item limit => $LIMIT

You can specify the limit using the C<limit> key in a key/value pair.

=item offset => $OFFSET

You can specify the offset using the C<offset> key in a key/value pair. An
offset requires a limit to also be set by query time.

=item fields => \@FIELDS

You can specify the fields using the C<fields> key in a key/value pair.

=item omit => \@FIELDS

You can specify the omit using the C<omit> key in a key/value pair. A single
field name, or a hashref of field names to booleans, works as well. An
undefined name, an empty-string name, or a reference that is not a hashref, is
rejected, the same as for the C<omit> method.

=item distinct => $BOOL

You can use the C<distinct> key and a boolean to toggle C<SELECT DISTINCT> on
and off.

=item async => $BOOL

You can use the 'async' key and a boolean value to toggle async on/off.

=item aside => $BOOL

You can use the 'aside' key and a boolean value to toggle aside on/off.

=item forked => $BOOL

You can use the 'forked' key and a boolean value to toggle forked on/off.

=item auto_refresh => $BOOL

You can use the C<auto_refresh> key and a boolean to turn auto_refresh on and
off.

=item data_only => $BOOL

You can use the C<data_only> key and a boolean to turn data_only on and off.

=item -FLAG => sub { ... }

This can be used to modify the behavior or error messages of the constructor.

=back

=head3 CONSTRUCTOR FLAGS

The following flags are all available to modify constructor behavior.

These are primarily useful for custom methods that modify or extend handle
behavior.

=over 4

=item -allow_override => $BOOL

Defaults to true.

This allows overriding values from the original handle when cloning it:

    my $h1 = DBIx::QuickORM::Handle->new(where => { id => 1 });
    my $h2 = $h1->handle({id => 2});

The above is fine when allow_override is set to true. In most cases this is the
behavior you want.

The following will die and tell you that you tried to set the where clause when
the handle you are cloning already had one set:

    my $h1 = DBIx::QuickORM::Handle->new(where => { id => 1 });
    my $h2 = $h1->handle(-allow_override => 0, {id => 2});

=item -array => sub { my ($new_h, $arrayref) = @_; ...; return $bool }

You can use this flag to provide alternate behavior for when an arrayref is
provided as an argument. Normally it is treated as an ORDER_BY. You can provide
a callback that implements alternate behavior. Your callback will receive the
new handle and the arg as arguments. The sub should return true if the
alternate behavior handled the argument, it should return false to fallback to
the default behavior of treating it as an ORDER_BY.

    -array => sub {
        my ($new_h, $arrayref) = @_;

        $did_alternate_behavior = ...;

        return 1 if $did_alternate_behavior;
        return 0;
    },

=item -bad_override => sub { ($handle, $key, @args) = @_; die "..." }

This allows you to override what happens when someone does a bad override (IE
-allow_override is set to false, and an override was attempted)

=item -hash => sub { my ($new_h, $hashref) = @_; ...; return $bool }

You can use this flag to provide alternate behavior for when an hashref is
provided as an argument. Normally it is treated as an WHERE. You can provide a
callback that implements alternate behavior. Your callback will receive the new
handle and the arg as arguments. The sub should return true if the alternate
behavior handled the argument, it should return false to fallback to the
default behavior of treating it as an WHERE.

    -hash => sub {
        my ($new_h, $hashref) = @_;

        $did_alternate_behavior = ...;

        return 1 if $did_alternate_behavior;
        return 0;
    },

=item -integer

You can use this flag to provide alternate behavior for when an integer is
provided as an argument. Normally it is treated as a LIMIT. You can provide a
callback that implements alternate behavior. Your callback will receive the new
handle and the arg as arguments. The sub should return true if the alternate
behavior handled the argument, it should return false to fallback to the
default behavior of treating it as a LIMIT.

    -integer => sub {
        my ($new_h, $integer) = @_;

        $did_alternate_behavior = ...;

        return 1 if $did_alternate_behavior;
        return 0;
    },

=item -row_and_source => sub { my ($h) = @_; die "..." }

What to do when someone provides both a row, and a source that does not match
the rows source. Normally it throws an exception.

=item -row_and_where => sub { my ($h) = @_; die "..." }

What to do when someone provides both a row, and a WHERE condition. Normally an
exception is thrown.

=item -scalar => sub { my ($h, $arg, $args) = @_; ...; return $bool }

This provides an opportunity to override what is done if a scalar argument is
encountered. Return false to fallback to original behavior.

This is a place to inject custom C<< my_arg => $my_val >> options for the
constructor to process.

=item -unknown_arg => sub { my ($h, $arg) = @_; die ... }

=item -unknown_object => sub { my ($h, $arg) = @_; die ... }

=item -unknown_ref => sub { my ($h, $arg) = @_; die ... }

These allow custom handlers for unknown arguments. The defaults throw
exceptions.

=item -unknown => sub { my ($h, $arg) = @_; die ... }

Umbrella for the three above: sets C<-unknown_object>, C<-unknown_ref>, and
C<-unknown_arg> to the same handler in one call.

=back

=cut

# The complete set of -flag names handle() accepts. A misspelled flag would
# otherwise be stored silently and never consulted, quietly disabling whatever
# protection the caller meant to configure.
my %VALID_HANDLE_FLAG = map { $_ => 1 } qw{
    allow_override bad_override row_and_where row_and_source
    unknown_object unknown_ref unknown_arg unknown
    array hash integer scalar
};
my %PUBLIC_HANDLE_ATTRIBUTE = map { $_ => 1 } qw{
    connection
    source
    sql_builder
    subquery_alias
    row
    qorm_criteria
    where
    order_by
    limit
    offset
    fields
    omit
    distinct
    async
    aside
    forked
    auto_refresh
    data_only
    check_row_source_storage
    target
    rows_as
    iterators_as
};
my %HANDLE_ATTRIBUTE_CACHE;

sub new { my $proto = shift; $proto->handle(@_) }

sub clone { my $self = shift; $self->handle(@_) }

=pod

=head1 PRIVATE METHODS

=over 4

=item $flags = $class->_handle_flags(\%clone)

=item $class->_handle_object_arg(...)

=item $class->_handle_ref_arg(...)

=item $bool = $class->_handle_named_arg(...)

=item $class->_handle_scalar_arg(...)

=item $class->_resolve_named_source(\%clone)

=item $class->_assert_unambiguous_positional_limit(\%clone, \%parsed)

=item $class->_resolve_handle_tables(...)

=item $metadata_class = $class->_handle_attribute_class

=item $attributes = $class->_handle_attributes

Parse constructor arguments and resolve deferred table names for C<handle>.
A named C<source> given as a plain string is resolved through the connection;
a construction that consumed a positional digit-only argument as its limit and
still has no source croaks asking for an explicit spelling. The metadata helper
selects the nearest Object::HashBase-aware class for subclasses which add
methods without declaring new attributes.

=back

=cut

sub _handle_flags {
    my $class = shift;
    my ($clone) = @_;
    my %flags;
    $flags{unknown_object} = sub { croak "Not sure what to do with '$_[1]'" };
    $flags{unknown_ref}    = sub { croak "Not sure what to do with '$_[1]'" };
    $flags{unknown_arg}    = sub { croak "$_[1] is not a recognized handle-attribute or table name" };
    $flags{row_and_where}  = sub { croak "Cannot provide both a 'where' and a 'row'" };
    $flags{row_and_source} = sub { croak "Cannot provide both a 'source' and a 'row'" };
    $flags{bad_override}   = sub {
        my ($self, $key, @args) = @_;
        croak "Handle already has a '$key' set (" . join(', ' => map { defined($_) ? ((blessed($_) && $_->can('display')) ? $_->display : "'$_'") : 'undef' } @args) . ")";
    };
    $flags{allow_override} = 1;
    return \%flags;
}

sub _handle_object_arg {
    my $class = shift;
    my ($clone, $arg, $flags, $set) = @_;
    if ($arg->DOES('DBIx::QuickORM::Role::Source')) {
        $flags->{bad_override}->($clone, SOURCE() => $clone->{+SOURCE}, $arg) if $clone->{+SOURCE} && !$flags->{allow_override};
        if ($set->{+ROW}) {
            $flags->{row_and_source}->($clone) unless $arg->row_source == $clone->{+ROW}->source;
        }
        else {
            $clone->{+SOURCE} = $arg;
        }
        $set->{+SOURCE}++;
        return;
    }

    if ($arg->DOES('DBIx::QuickORM::Role::SQLBuilder')) {
        $flags->{bad_override}->($clone, SQL_BUILDER() => $clone->{+SQL_BUILDER}, $arg)
            if $clone->{+SQL_BUILDER} && !$flags->{allow_override};
        $set->{+SQL_BUILDER}++;
        $clone->{+SQL_BUILDER} = $arg;
        return;
    }

    if ($arg->isa('DBIx::QuickORM::Connection')) {
        $flags->{bad_override}->($clone, CONNECTION() => $clone->{+CONNECTION}, $arg)
            if $clone->{+CONNECTION} && !$flags->{allow_override};
        $set->{+CONNECTION}++;
        $clone->{+CONNECTION} = $arg;
        return;
    }

    if ($arg->DOES('DBIx::QuickORM::Role::Row')) {
        $flags->{bad_override}->($clone, ROW() => $clone->{+ROW}, $arg) if $clone->{+ROW} && !$flags->{allow_override};
        $flags->{row_and_where}->($clone)                               if $set->{+WHERE};
        if ($set->{+SOURCE}) {
            # A source named as a plain string is not resolved into a source
            # object until the whole argument list has been parsed, so it
            # cannot be compared here; init() cross-checks the row against the
            # resolved source, which makes the comparison order-independent.
            $flags->{row_and_source}->($clone)
                if blessed($clone->{+SOURCE}) && !($clone->{+SOURCE}->row_source == $arg->source);
        }
        else {
            $clone->{+SOURCE} = $arg->source;
        }
        $set->{+ROW}++;
        $clone->{+ROW} = $arg;
        delete $clone->{+WHERE};
        return;
    }

    $flags->{unknown_object}->($clone, $arg);
    return;
}

sub _handle_ref_arg {
    my $class = shift;
    my ($clone, $arg, $flags, $set) = @_;

    return $class->_handle_object_arg($clone, $arg, $flags, $set) if blessed($arg);

    my $ref = ref($arg);
    if ($ref eq 'ARRAY') {
        return if $flags->{array} && $flags->{array}->($clone, $arg);
        $flags->{bad_override}->($clone, ORDER_BY() => $clone->{+ORDER_BY}, $arg)
            if $clone->{+ORDER_BY} && !$flags->{allow_override};
        $clone->{+ORDER_BY} = $arg;
        return;
    }

    if ($ref eq 'HASH') {
        return if $flags->{hash} && $flags->{hash}->($clone, $arg);
        $flags->{bad_override}->($clone, WHERE() => $clone->{+WHERE}, $arg)
            if $clone->{+WHERE} && !$flags->{allow_override};
        $flags->{row_and_where}->($clone) if $set->{+ROW};
        $set->{+WHERE}++;
        $clone->{+WHERE} = $arg;
        delete $clone->{+ROW};
        return;
    }

    $flags->{unknown_ref}->($clone, $arg);
    return;
}

sub _handle_named_arg {
    my $class = shift;
    my ($clone, $arg, $args, $flags, $set) = @_;
    my $attributes = $class->_handle_attributes;
    my $key        = $attributes->{lc($arg)} or return 0;
    my $val        = shift @$args;

    $flags->{bad_override}->($clone, $key => $clone->{$key}, $val)
        if defined($clone->{$key}) && !$flags->{allow_override};
    unless (defined $val) {
        delete $set->{$key};
        delete $clone->{$key};
        return 1;
    }

    $set->{$key}++;
    $flags->{row_and_where}->($clone) if $set->{+ROW} && $set->{+WHERE};
    $clone->{$key} = $val;
    if ($key eq WHERE()) {
        $flags->{bad_override}->($clone, ROW() => $clone->{+ROW}, undef) if $clone->{+ROW} && !$flags->{allow_override};
        delete $clone->{+ROW};
    }
    elsif ($key eq ROW()) {
        $flags->{bad_override}->($clone, WHERE() => $clone->{+WHERE}, undef) if $clone->{+WHERE} && !$flags->{allow_override};
        delete $clone->{+WHERE};
    }
    return 1;
}

sub _handle_attribute_class {
    my $class = shift;
    for my $candidate (@{mro::get_linear_isa($class)}) {
        return $candidate
            if ($Object::HashBase::VERSION{$candidate} // 0) >= 0.004;
    }
    croak "'$class' does not inherit Object::HashBase attribute metadata";
}

sub _handle_attributes {
    my $class          = shift;
    my $metadata_class = $class->_handle_attribute_class;
    return $HANDLE_ATTRIBUTE_CACHE{$metadata_class}
        if $HANDLE_ATTRIBUTE_CACHE{$metadata_class};

    my %metadata = map { lc($_) => $_ } Object::HashBase::attr_list($metadata_class);
    croak "'$metadata_class' does not define public Handle attribute '$_'"
        for grep { !exists $metadata{$_} } keys %PUBLIC_HANDLE_ATTRIBUTE;

    my %attributes = map { $_ => $metadata{$_} } keys %PUBLIC_HANDLE_ATTRIBUTE;
    return $HANDLE_ATTRIBUTE_CACHE{$metadata_class} = \%attributes;
}

sub _handle_scalar_arg {
    my $class = shift;
    my ($clone, $arg, $args, $flags, $set, $deferred_tables, $parsed) = @_;

    if ($arg =~ m/^-(.+)$/) {
        my $flag = $1;
        croak "Unknown handle flag '-$flag'" unless $VALID_HANDLE_FLAG{$flag};
        my $val = shift @$args;
        $flags->{$flag} = $val;
        $flags->{$_}    = $val for $flag eq 'unknown' ? qw/unknown_object unknown_ref unknown_arg/ : ();
        return;
    }

    if ($arg =~ m/^\d+$/) {
        return if $flags->{integer} && $flags->{integer}->($clone, $arg);
        $flags->{bad_override}->($clone, LIMIT() => $clone->{+LIMIT}, $arg)
            if defined($clone->{+LIMIT}) && !$flags->{allow_override};
        $clone->{+LIMIT} = $arg;
        push @{$parsed->{positional_limits}} => $arg;
        return;
    }

    return if $flags->{scalar} && $flags->{scalar}->($clone, $arg, $args);
    return if $class->_handle_named_arg($clone, $arg, $args, $flags, $set);
    push @$deferred_tables => $arg;
    return;
}

sub _resolve_named_source {
    my $class = shift;
    my ($clone) = @_;

    my $source = $clone->{+SOURCE};
    return unless defined $source;

    croak 'A scalar reference is not a valid source; build the literal source with $con->source(\$sql) first and pass the resulting object'
        if ref($source) eq 'SCALAR';

    return if ref($source);

    my $con = $clone->{+CONNECTION}
        or croak "Cannot resolve source '$source' without a connection";
    $clone->{+SOURCE} = $con->source($source);
    return;
}

sub _assert_unambiguous_positional_limit {
    my $class = shift;
    my ($clone, $parsed) = @_;

    return if $clone->{+SOURCE};

    my $args = $parsed->{positional_limits} or return;

    my $arg = $args->[0];
    croak "'$arg' is ambiguous in positional form: it could be a table name or a limit. Use source => '$arg' or limit => '$arg' to disambiguate (no source was provided)"
        if @$args == 1;

    my $list = join(', ' => map { "'$_'" } @$args);
    croak "$list are ambiguous in positional form: each could be a table name or a limit. Use source => '$arg' and limit => '$args->[-1]' to disambiguate (no source was provided)";
}

sub _resolve_handle_tables {
    my $class = shift;
    my ($clone, $tables, $flags, $set) = @_;

    for my $arg (@$tables) {
        my $con    = $clone->{+CONNECTION} or croak "Cannot resolve '$arg' as a table name without a connection";
        my $source = $con->source($arg, no_fatal => 1);
        unless ($source) {
            $con->schema->table($arg)
                if $con->schema->table_is_deferred($arg);
            $flags->{unknown_arg}->($clone, $arg);
            next;
        }

        if ($set->{+ROW} && $clone->{+ROW}) {
            $flags->{row_and_source}->($clone) unless $source->row_source == $clone->{+ROW}->source;
        }
        else {
            $flags->{bad_override}->($clone, SOURCE() => $clone->{+SOURCE}, $source)
                if $clone->{+SOURCE} && !$flags->{allow_override};
            $clone->{+SOURCE} = $source;
        }
        $set->{+SOURCE}++;
    }
    return;
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $handle = $class->handle(@args)

=item $handle = $handle->handle(@args)

Construct or clone a handle using the argument forms described above.

=back

=cut

sub handle {
    my $in    = shift;
    my $self  = blessed($in) ? $in            : undef;
    my $class = $self        ? blessed($self) : $in;
    my $clone = {$self ? %$self : ()};
    delete $clone->{+WHERE} if $clone->{+ROW};

    my $flags = $class->_handle_flags($clone);

    my %set;
    my %parsed;
    my @deferred_tables;
    while (@_) {
        my $arg = shift @_;

        croak "Received an undefined argument" unless defined $arg;

        if (ref($arg)) {
            $class->_handle_ref_arg($clone, $arg, $flags, \%set);
            next;
        }
        $class->_handle_scalar_arg($clone, $arg, \@_, $flags, \%set, \@deferred_tables, \%parsed);
    }

    $class->_resolve_named_source($clone);
    $class->_resolve_handle_tables($clone, \@deferred_tables, $flags, \%set);
    $class->_assert_unambiguous_positional_limit($clone, \%parsed);

    my $new = bless($clone, $class);
    $new->init();
    DBIx::QuickORM::Plugin::Factory->run_lifecycle(
        $new,
        $self ? (reinit => $self) : (init => undef),
    );
    return $new;
}

=pod

=head2 Immutators

These always return a new handle instance with a state that copies the original
except where arguments would mutate it. The original handle is never modified.
They must be called in non-void context; calling one in void context croaks
(the new handle is the whole point, so discarding it is always a mistake).

=over 4

=item $new_h = $h->auto_refresh()

=item $new_h = $h->no_auto_refresh()

Toggle C<auto_refresh> on and off.

C<auto_refresh> applies to insert and upsert operations. If true, every source
field is requested after the write regardless of the Handle's projection.
Without C<auto_refresh>, QuickORM obtains the Row identity and publishes only
values proven by exact SQL-assignment provenance or a trusted database
observation. Database-filled, mutated, literal, conflict-only, or otherwise
unproven values remain absent until a later read observes them.

=item $new_h = $h->sync()

Turn off async, aside, and forked flags returning a synchronous handle.

=item $new_h = $h->async()

The newly returned handle will run async operations.

=item $new_h = $h->aside()

The newly returned handle will run aside operations (async, but with a seperate
DB connection)

=item $new_h = $h->forked()

The newly returned handle will run 'forked' operartions. This means the query
is executed in a forked process with a new db connection, the results will be
returned to the parent.

This can be used to emulate async operations on databases that do not support
them, such as L<DBD::SQLite>.

=item $new_h = $h->data_only()

=item $new_h = $h->data_only($bool)

The newly returned handle will return hashrefs instead of blessed row objects.
Pass a boolean to toggle the flag in either direction.

=item $new_h = $h->distinct()

=item $new_h = $h->distinct($bool)

The newly returned handle will use C<SELECT DISTINCT> when fetching rows.
Pass a boolean to toggle the flag in either direction.

=item $new_h = $h->all_fields()

Make sure the handle selects all fields when fetching rows. Normally some
fields may be omitted by default based on if they have an C<omit> flag set.

=item $new_h = $h->and($WHERE)

Create a new handle that has a union of the original WHERE clause and the additional WHERE clause

    SELECT ... WHERE old_where AND new_where

=item $new_h = $h->or($WHERE)

Create a new handle that has a union of the original WHERE clause or the additional WHERE clause

    SELECT ... WHERE old_where OR new_where

=back

=cut

sub auto_refresh {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self if $self->{+AUTO_REFRESH};
    return $self->clone(AUTO_REFRESH() => 1);
}

sub no_auto_refresh {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self                               unless $self->{+AUTO_REFRESH};
    return $self->clone(AUTO_REFRESH() => 0);
}

sub sync {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self                               unless $self->{+FORKED} || $self->{+ASYNC} || $self->{+ASIDE};
    return $self->clone(FORKED() => 0, ASYNC() => 0, ASIDE() => 0);
}

sub async {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self if $self->{+ASYNC};
    return $self->clone(FORKED() => 0, ASYNC() => 1, ASIDE() => 0);
}

sub aside {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self if $self->{+ASIDE};
    return $self->clone(FORKED() => 0, ASYNC() => 0, ASIDE() => 1);
}

sub forked {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self if $self->{+FORKED};
    return $self->clone(FORKED() => 1, ASYNC() => 0, ASIDE() => 0);
}

sub data_only {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;

    if (@_) {
        my ($val) = @_;
        return $self->clone(DATA_ONLY() => $val);
    }

    return $self if $self->{+DATA_ONLY};

    return $self->clone(DATA_ONLY() => 1);
}

sub distinct {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;

    if (@_) {
        my ($val) = @_;
        return $self->clone(DISTINCT() => $val ? 1 : 0);
    }

    return $self if $self->{+DISTINCT};

    return $self->clone(DISTINCT() => 1);
}

sub all_fields {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->clone(FIELDS() => [@{$self->{+SOURCE}->fields_list_all}], OMIT() => undef);
}

# Do these last to avoid conflicts with the operators
{
    no warnings 'once';
    *and = set_subname 'and' => sub {
        my $self = shift;
        croak "Must not be called in void context" unless defined wantarray;
        my ($right) = @_;
        my $builder = $self->_composition_sql_builder($right);
        return $self->clone(
            SQL_BUILDER() => $builder,
            WHERE()       => $builder->qorm_and(
                $self->{+WHERE},
                $right,
            ),
        );
    };

    *or = set_subname 'or' => sub {
        my $self = shift;
        croak "Must not be called in void context" unless defined wantarray;
        my ($right) = @_;
        my $builder = $self->_composition_sql_builder($right);
        return $self->clone(
            SQL_BUILDER() => $builder,
            WHERE()       => $builder->qorm_or(
                $self->{+WHERE},
                $right,
            ),
        );
    };
}

##################
# }}} Immutators #
##################

###################
# {{{ Immucessors #
###################

=pod

=head2 Immucessors

These are methods that return their value if called without arguments, but
return a clone of the handle with the new value set when provided with an
argument. They must be called in non-void context; calling one in void context
croaks.

=over 4

=item $sql_builder = $h->sql_builder()

=item $new_h = $h->sql_builder($sql_builder)

Can be used to get the selected connection-owned SQL Builder, or create a
clone with a new builder class or instance. Short class names are resolved
under C<DBIx::QuickORM::SQLBuilder>; prefix an external class with C<+>.

=item $bool = $h->check_row_source_storage()

=item $new_h = $h->check_row_source_storage($bool)

Read the cross-source Row storage check, or return an immutable successor with
it set. The check defaults on. Setting it false skips affinity and concrete
SQL-type presence and compatibility checks when a query source materializes a
different source's Row. Field mapping and QuickORM Type identity remain
mandatory.

This is a whole-Handle, materialization-only escape hatch. It does not convert
values, rewrite SQL comparisons, or suppress bind-time storage lookups. Disable
it only when the query representation is known to be safe for the Row source's
Type; cast or transform in SQL, or use a Type which accepts both
representations, when conversion is necessary.

=item $connection = $h->connection()

=item $new_h = $h->connection($connection)

Can be used to get the connection of a handle, or to create a clone of the
handle that uses a new connection.

=item $source = $h->source()

=item $new_h = $h->source($source)

Can be used to get the source of a handle, or to create a clone of the
handle that uses a new source.

=item $row = $h->row()

=item $new_h = $h->row($row)

Can be used to get the row bound to a handle, or to create a clone of the
handle that uses a new row.

=item $class = $h->rows_as()

=item $new_h = $h->rows_as($class)

Get the effective public Row class, or create an immutable successor which
uses one exact Row class. Passing C<undef> clears an explicit choice and
restores the source/configured default. A Handle already bound to a Row cannot
select a different class from that Row's facade class.

=item $class = $h->iterators_as()

=item $new_h = $h->iterators_as($class)

Get the effective Iterator class, or create an immutable successor which uses
one exact class implementing L<DBIx::QuickORM::Role::Iterator>. Passing
C<undef> restores the configured default.

=item $fields = $h->fields()

=item $new_h = $h->fields(\@fields)

=item $new_h = $h->fields(@names)

Can be used to get the fields of a handle, or to create a clone of the
handle that uses the new fields.

An arrayref (or a builder expression object) replaces the field list. Bare
names are appended to the current effective list instead, and appending a plain
name the list already carries is a no-op: the name keeps its original position
and is selected once.

The selected SQL builder owns the field-expression language. With the default
Internal builder, a plain string is a database column and is quoted as an
identifier; a scalar reference is literal SQL. LiteralSQL instead treats field
values as trusted SQL fragments.

An unbound query returning Row objects must select every primary-key field.
C<data_only> queries may select an intentionally partial field list because
they do not construct or cache Rows. A Handle bound to an existing Row may
fetch a partial field list using that Row's established identity.

B<Changed in 0.000026:> plain-string fields are now quoted. Previously a bare
string was emitted verbatim and could carry raw SQL (and SQL injection); it is
now treated as one quoted column name.

=item $omit = $h->omit()

=item $new_h = $h->omit(\@omit)

=item $new_h = $h->omit(@names_or_hashrefs)

Can be used to get the omitted fields of a handle, or to create a clone of the
handle that uses the new omitted fields. An arrayref replaces the omitted set;
bare names and hashrefs merge into it, under either column spelling. An
undefined name, an empty-string name, or a reference that is not a hashref, is
rejected.

A hashref value of false means "do not omit" for the field list the resulting
handle is built with. The last instruction for a field wins, so naming a field
in a later call omits it; a false value in a later call does not restore a field
that has already left the list. The hash this returns is therefore the
instructions the handle carries, not its effective field list.

=item $limit = $h->limit()

=item $new_h = $h->limit($limit)

Can be used to get the limit of a handle, or to create a clone of the
handle that uses the new limit.

=item $offset = $h->offset()

=item $new_h = $h->offset($offset)

Can be used to get the offset of a handle, or to create a clone of the
handle that uses the new offset. An offset is only valid in combination with a
limit; executing a query with an offset but no limit throws an exception.

=item $where = $h->where()

=item $new_h = $h->where($where)

Can be used to get the where condition of a handle, or to create a clone of the
handle that uses the new where condition.

Handle does not inspect the value's language. The selected SQL builder parses,
renders, or rejects it. Mandatory row and relationship criteria remain
separate and are conjoined outside this condition.

=item $target = $h->target()

=item $new_h = $h->target($target)

Get the pending operation target, or create a clone with a new target set.

=item $order_by = $h->order_by()

=item $new_h = $h->order_by(\@order_by)

Can be used to get the order_by of a handle, or to create a clone of the
handle that uses the new order_by.

The selected SQL builder owns the ordering language. With the default Internal
builder, each plain string is a database column (optionally C<alias.column>)
and is quoted as an identifier. Use SQL::Abstract's hash form
(C<< {-desc => 'name'} >>) or a scalar-reference literal for an explicit
expression. LiteralSQL treats ordering values as trusted SQL fragments.

B<Changed in 0.000026:> plain-string entries are now quoted. Previously a bare
string was emitted verbatim, so C<'name DESC'> or C<'COUNT(*)'> ran as raw SQL
-- which also allowed SQL injection (CVE-2026-13766). Such a bare string is now
treated as one (nonexistent) quoted column.

=back

=cut

sub check_row_source_storage {
    my $self = shift;
    croak "Must not be called in void context"        unless defined wantarray;
    return $self->{+CHECK_ROW_SOURCE_STORAGE} ? 1 : 0 unless @_;
    return $self->clone(CHECK_ROW_SOURCE_STORAGE() => $_[0] ? 1 : 0);
}

sub sql_builder {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;

    return $self->clone(SQL_BUILDER() => $_[0]) if @_;

    my ($builder) = $self->_query_sql_builder_selection;
    return $builder;
}

sub connection {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+CONNECTION}                unless @_;
    return $self->clone(CONNECTION() => $_[0]);
}

sub source {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+SOURCE}                    unless @_;
    return $self->clone(SOURCE() => $_[0]);
}

sub row {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+ROW}                       unless @_;
    return $self->clone(ROW() => $_[0], WHERE() => undef);
}

sub rows_as {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;

    if (@_) {
        my $class = $_[0];
        return $self->clone(ROWS_AS() => $class);
    }

    return ref($self->{+ROW}) if $self->{+ROW};
    return $self->{+ROW_CLASS_CACHE}
        if exists $self->{+ROW_CLASS_CACHE};
    my ($row_source) = $self->_row_materialization;
    return $self->{+ROW_CLASS_CACHE} =
        $self->{+CONNECTION}->_row_class($row_source, $self->{+ROWS_AS});
}

sub iterators_as {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;

    if (@_) {
        my $class = $_[0];
        return $self->clone(ITERATORS_AS() => $class);
    }

    return $self->{+CONNECTION}->_iterator_class($self->{+ITERATORS_AS});
}

sub fields {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+FIELDS}                    unless @_;

    return $self->clone(FIELDS() => $_[0])
        if @_ == 1
        && (ref($_[0]) eq 'ARRAY'
        || blessed($_[0]) && $_[0]->can('sql_builder'));

    # Appending is idempotent: a plain name the effective list already carries
    # keeps its original position instead of becoming a duplicate output. Either
    # column spelling addresses the same field, so membership compares the
    # canonical ORM name rather than the raw string.
    my @fields = @{$self->{+FIELDS} // $self->{+SOURCE}->fields_to_fetch};
    my %seen   = map { ($self->_canonical_field_name($_) => 1) } grep { defined($_) && !ref($_) } @fields;

    for my $field (@_) {
        my $plain = defined($field) && !ref($field);
        next if $plain && $seen{$self->_canonical_field_name($field)}++;
        push @fields => $field;
    }

    return $self->clone(FIELDS() => \@fields);
}

sub omit {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+OMIT}                      unless @_;

    return $self->clone(OMIT() => $_[0]) if @_ == 1 && ref($_[0]) eq 'ARRAY';

    # The hash form honors a falsey value as "do not omit", so accumulating
    # carries the current values through instead of reducing them to their keys.
    # Construction canonicalized the keys it stored, so an appended name
    # canonicalizes too: either spelling addresses the same entry, and only one
    # hash argument naming both spellings can contradict itself.
    my $cur  = $self->{+OMIT};
    my %omit = ref($cur) eq 'HASH' ? %$cur : (map { ($self->_canonical_field_name($_) => 1) } @{$cur // []});
    for my $arg (@_) {
        croak "An undefined value is not a valid 'omit' value" unless defined $arg;

        if (ref($arg) eq 'HASH') {
            my $canonical = $self->_canonical_omit_keys($arg);
            $omit{$_} = $canonical->{$_} for keys %$canonical;
            next;
        }

        croak "$arg is not a valid 'omit' value" if ref($arg);

        $omit{$self->_canonical_field_name($arg)} = 1;
    }

    return $self->clone(OMIT() => \%omit);
}

sub limit {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+LIMIT}                     unless @_;
    return $self->clone(LIMIT() => $_[0]);
}

sub offset {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+OFFSET}                    unless @_;
    return $self->clone(OFFSET() => $_[0]);
}

sub where {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+WHERE}                     unless @_;
    return $self->clone(WHERE() => $_[0], ROW() => undef);
}

sub target {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+TARGET}                    unless @_;
    return $self->clone(TARGET() => $_[0]);
}

sub order_by {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+ORDER_BY}                  unless @_;
    return $self->clone(ORDER_BY() => @_ > 1 ? [@_] : $_[0]);
}

###################
# }}} Immucessors #
###################

##########################
# {{{ Subquery source     #
##########################

=pod

=head2 Subquery source

Any handle can be used as the B<source> of another query: pass it to
C<< $con->handle(...) >> and the consuming SQL builder renders it as a derived
table, C<< ( <inner query> ) AS <alias> >>. Its binds are threaded into the
outer statement ahead of the outer WHERE with their DBI metadata intact, and
its real (non-computed) columns keep their semantic types, affinities, and
concrete SQL declarations, so values fetched through the outer query inflate
the same way they would from the inner source.

    my $recent = $con->handle('events')->where({ts => {'>' => $cutoff}});

    $con->handle($recent)->where({kind => 'click'})->all;
    # SELECT * FROM ( SELECT ... FROM events WHERE ts > ? ) AS subquery
    #   WHERE kind = ?

The derived table is aliased C<subquery> by default; use C<subquery_alias($alias)>
to choose a different name (required if two subqueries share one statement).
The inner Handle must select the exact same connection-owned producer instance
as the consuming builder. Cross-producer and cross-connection delegation are
not supported.
Computed or literal output columns (e.g. C<COUNT(*)>) carry no metadata, so they
come back untyped. When every inner output is an ordinary known field, the
derived table exposes its exact ordered output names, preserves their type,
affinity, and concrete SQL declaration, and rejects outer references to
unselected names. An opaque expression makes the complete shape
non-enumerable; such a source accepts any outer field name and answers its
type, affinity, and concrete SQL declaration by asking the inner source about
that name, so a name the inner source knows keeps that column's metadata while
one it does not know comes back untyped. A computed output whose label reuses
an inner column's name therefore inherits that column's metadata, which will
not describe the expression: label computed outputs with names no inner column
carries.

A subquery source is read-only: C<insert>, C<upsert>, C<update>, C<delete>, and
C<cas> through a handle whose source is another handle all croak. C<omit> is
available when the inner output names are fully enumerable; it croaks for an
opaque output shape where omission would otherwise silently do nothing. Query
and refine the source, but do not write through it.

To refine an existing handle B<without> wrapping it in a subquery, call refining
methods on the handle directly (e.g. C<< $recent->where(...) >>), which return a
refined clone.

=over 4

=item $alias = $h->subquery_alias()

=item $new_h = $h->subquery_alias($alias)

With no argument, returns the derived-table alias set on this handle (C<undef>
if none was set, in which case the source renders with the default alias
C<subquery>). With an argument, returns a clone whose derived-table alias is
C<$alias>. Naming the table is the only thing this does — a handle is usable as
a source with or without it:

    my $recent = $con->handle('events')
        ->where({ts => {'>' => $cutoff}})
        ->subquery_alias('recent');

    $con->handle($recent)->where({kind => 'click'})->all;
    # SELECT * FROM ( SELECT ... FROM events WHERE ts > ? ) AS recent
    #   WHERE kind = ?

=back

=cut

sub subquery_alias {
    my $self = shift;
    croak "Must not be called in void context" unless defined wantarray;
    return $self->{+SUBQUERY_ALIAS}            unless @_;
    return $self->clone(SUBQUERY_ALIAS() => $_[0]);
}

# {{{ Role::Source interface (handle as a derived-table source)

sub source_orm_name { my $self = shift; return $self->{+SUBQUERY_ALIAS} // 'subquery' }

# A derived table is read-only; writes through it must croak cleanly.
sub is_writable { 0 }

sub primary_key { my $self = shift; return undef }

sub row_class {
    my $self = shift;
    croak "row_class() is source metadata; use rows_as() to select the class returned by this Handle"
        if @_;
    return undef;
}
sub source_has_aliases { my $self = shift; return 0 }
sub field_is_generated { my $self = shift; return 0 }
sub fields_to_fetch    { my $self = shift; return $self->_derived_projection_fields }
sub fields_list_all    { my $self = shift; return $self->_derived_projection_fields }
sub fields_to_omit     { my $self = shift; return undef }

# The derived table exposes the inner statement's emitted column names, so the
# name accessors are identity. An enumerable inner projection is authoritative
# for the rest of the metadata; a non-enumerable one cannot answer at all, so
# every probe below delegates to the inner source instead.
sub field_db_name  { my $self = shift; my ($field) = @_; return $field }
sub field_orm_name { my $self = shift; my ($field) = @_; return $field }

sub has_field {
    my $self       = shift;
    my ($field)    = @_;
    my $projection = $self->_select_projection;
    return 1 unless $projection->is_complete;
    return $projection->has_output($field);
}

sub field_type {
    my $self       = shift;
    my ($field)    = @_;
    my $projection = $self->_select_projection;

    unless ($projection->is_complete) {
        my $source = $self->{+SOURCE};
        return undef unless $source->has_field($field);
        return $source->field_type($field);
    }

    return $projection->type($field);
}

sub field_affinity {
    my $self = shift;
    my ($field, $dialect) = @_;
    my $projection = $self->_select_projection;

    unless ($projection->is_complete) {
        my $source = $self->{+SOURCE};
        return 'string' unless $source->has_field($field);
        return $source->field_affinity($field, $dialect);
    }

    my $affinity = $projection->affinity($field);
    return defined($affinity) ? $affinity : 'string';
}

sub field_sql_type {
    my $self       = shift;
    my ($field)    = @_;
    my $projection = $self->_select_projection;

    unless ($projection->is_complete) {
        my $source = $self->{+SOURCE};
        return undef unless $source->has_field($field);
        return $source->field_sql_type($field);
    }

    return $projection->sql_type($field);
}

# }}} Role::Source interface

##########################
# }}} Subquery source     #
##########################

=pod

=head1 PRIVATE METHODS TO DESCRIBE SELECT PROJECTIONS

=over 4

=item $projection = $h->_select_projection

Return the immutable Projection owned by this Handle's selected field list.

=item ($row_source, $identity_complete) = $h->_row_materialization

Resolve and validate the effective Row source. A distinct Row source requires
a compatible Projection. Complete projections carry identity only when they
include every primary-key field or the Handle is bound to an established Row;
opaque projections force detached materialization.

=item $h->_assert_row_source_compatibility($projection, $query_source, $row_source)

Validate field mapping, semantic Type identity, and (unless disabled) storage
metadata for a complete Projection whose Row source differs from its query
source.

=item $h->_assert_select_row_materialization

Reject an unbound Row-returning SELECT whose complete Projection omits an
effective Row-source primary-key field. Data-only and non-SELECT operations do
not use this assertion.

=item $row_source = $h->_result_row_source

Resolve and validate the source object which fetched Rows use.

=item $bool = $h->_row_types_compatible($left, $right)

Conservatively compare two Projection type values.

=item $projection = $h->_projection($fields, $dialect)

Describe a selection from this Handle when it is used as a derived source.
Known inner outputs retain their metadata and use the derived output name as
their physical expression.

=item $fields = $h->_derived_projection_fields

Return the inner projection's exact names when enumerable, otherwise C<['*']>.

=back

=cut

sub _select_projection {
    my $self = shift;
    return $self->{+PROJECTION} //= $self->{+SOURCE}->_projection(
        $self->fields,
        $self->{+CONNECTION}->dialect,
    );
}

sub _row_materialization {
    my $self = shift;
    return @{$self}{ROW_SOURCE_CACHE(), ROW_IDENTITY_CACHE()}
        if exists $self->{+ROW_IDENTITY_CACHE};

    my $query_source = $self->{+SOURCE};
    my $row_source   = $self->_result_row_source;

    my $projection = $self->_select_projection;
    unless ($projection->is_complete) {
        $self->{+ROW_SOURCE_CACHE}   = $row_source;
        $self->{+ROW_IDENTITY_CACHE} = 0;
        return ($row_source, 0);
    }

    my $identity_complete = 1;
    unless ($self->{+ROW}) {
        $identity_complete &&= $projection->has_output($_)
            for @{$row_source->primary_key // []};
    }

    if ($row_source == $query_source) {
        $self->{+ROW_SOURCE_CACHE}   = $row_source;
        $self->{+ROW_IDENTITY_CACHE} = $identity_complete;
        return ($row_source, $identity_complete);
    }

    $self->_assert_row_source_compatibility($projection, $query_source, $row_source);

    $self->{+ROW_SOURCE_CACHE}   = $row_source;
    $self->{+ROW_IDENTITY_CACHE} = $identity_complete;
    return ($row_source, $identity_complete);
}

sub _assert_row_source_compatibility {
    my $self = shift;
    my ($projection, $query_source, $row_source) = @_;

    my $dialect      = $self->{+CONNECTION}->dialect;
    my $storage_hint = "; call check_row_source_storage(0) only when the query representation is known to be safe for the Row source's Type";
    for my $name (@{$projection->names}) {
        croak "Query source '" . $query_source->source_orm_name . "' projects '$name', which is not a field on Row source '" . $row_source->source_orm_name . "'"
            unless $row_source->has_field($name)
            && $row_source->field_orm_name($name) eq $name;

        my $record = $projection->output($name);
        croak "Query source '" . $query_source->source_orm_name . "' does not provide type metadata for projected Row field '$name'"
            unless exists $record->{type};
        my $row_type = $row_source->field_type($name);
        croak "Query source '" . $query_source->source_orm_name . "' projects incompatible type metadata for Row field '$name'"
            unless $self->_row_types_compatible($record->{type}, $row_type);

        next unless $self->{+CHECK_ROW_SOURCE_STORAGE};

        croak "Query source '" . $query_source->source_orm_name . "' does not provide affinity metadata for projected Row field '$name'$storage_hint"
            unless exists $record->{affinity};
        my ($row_affinity, $affinity_ok, $affinity_err);
        {
            local $@;
            $affinity_ok = eval {
                $row_affinity = $row_source->field_affinity($name, $dialect);
                1;
            };
            $affinity_err = $@;
        }
        croak "Row source '" . $row_source->source_orm_name . "' does not provide usable affinity metadata for Row field '$name'$storage_hint\nUnderlying metadata error: " . stringify_safely($affinity_err)
            unless $affinity_ok;
        croak "Query source '" . $query_source->source_orm_name . "' projects incompatible affinity metadata for Row field '$name'$storage_hint"
            unless defined($record->{affinity})
            && defined($row_affinity)
            && $record->{affinity} eq $row_affinity;

        croak "Query source '" . $query_source->source_orm_name . "' does not provide SQL-type metadata for projected Row field '$name'$storage_hint"
            unless exists $record->{sql_type};
        my $query_sql_type = $record->{sql_type};
        my ($row_sql_type, $sql_type_ok, $sql_type_err);
        {
            local $@;
            $sql_type_ok = eval {
                $row_sql_type = $row_source->field_sql_type($name);
                1;
            };
            $sql_type_err = $@;
        }
        croak "Row source '" . $row_source->source_orm_name . "' does not provide usable SQL-type metadata for Row field '$name'$storage_hint\nUnderlying metadata error: " . stringify_safely($sql_type_err)
            unless $sql_type_ok;
        croak "Query source '" . $query_source->source_orm_name . "' projects incompatible SQL-type metadata for Row field '$name'$storage_hint"
            if defined($query_sql_type)
            && defined($row_sql_type)
            && $query_sql_type ne $row_sql_type;
    }
    return;
}

sub _assert_select_row_materialization {
    my $self = shift;
    return if $self->{+DATA_ONLY} || $self->{+ROW};

    my ($row_source) = $self->_row_materialization;
    my $projection = $self->_select_projection;
    return unless $projection->is_complete;

    my $query_source = $self->{+SOURCE};
    for my $field (@{$row_source->primary_key // []}) {
        croak "Query source '" . $query_source->source_orm_name . "' explicitly omits primary-key field '$field' required by Row source '" . $row_source->source_orm_name . "'"
            unless $projection->has_output($field);
    }
    return;
}

sub _result_row_source {
    my $self         = shift;
    my $query_source = $self->{+SOURCE};
    my $row_source   = $query_source->row_source;

    croak "Query source '" . $query_source->source_orm_name . "' returned an invalid row_source"
        unless blessed($row_source) && $row_source->DOES('DBIx::QuickORM::Role::Source');
    return $row_source;
}

sub _row_types_compatible {
    my $self = shift;
    my ($left, $right) = @_;

    return 1 if !defined($left) && !defined($right);
    return 0               unless defined($left) && defined($right);
    return $left eq $right unless ref($left) || ref($right);
    return 0               unless blessed($left) && blessed($right);
    return refaddr($left) == refaddr($right);
}

sub _projection {
    my $self = shift;
    my ($fields) = @_;
    return DBIx::QuickORM::Projection->opaque($fields)
        unless ref($fields) eq 'ARRAY';

    my $inner = $self->_select_projection;
    my (@records, $complete);
    $complete = 1;

    for my $field (@$fields) {
        my $record =
            defined($field) && !ref($field)
            ? $inner->output($field)
            : undef;
        unless ($record) {
            croak "Derived source '" . $self->source_orm_name . "' has no output field '$field'"
                if defined($field) && !ref($field) && $inner->is_complete;
            push @records => {expression => $field};
            $complete = 0;
            next;
        }

        push @records => {
            %$record,
            name       => $field,
            expression => {
                source => $self,
                field  => $field,
            },
        };
    }

    return DBIx::QuickORM::Projection->new(
        records  => \@records,
        complete => $complete,
    );
}

sub _derived_projection_fields {
    my $self       = shift;
    my $projection = $self->_select_projection;
    return ['*'] unless $projection->is_complete;
    return $projection->names;
}

#######################
# {{{ State Accessors #
#######################

=pod

=head2 State Accessors

=over 4

=item $bool = $h->is_sync

True if the handle is synchronous.

=item $bool = $h->is_async

True if the handle is async.

=item $bool = $h->is_aside

True if the handle uses 'aside' operations (async but on a seperate db
connection).

=item $bool = $h->is_forked

True if the handle uses 'forked' operations, (queries run in a child process on
a second connection).

=item $bool = $h->is_data_only

True if the handle returns plain data hashrefs instead of Row objects.

=item $bool = $h->is_distinct

True if the handle requests C<SELECT DISTINCT>.

=back

=cut

sub is_sync      { !($_[0]->{+FORKED} || $_[0]->{+ASYNC} || $_[0]->{+ASIDE}) }
sub is_async     { $_[0]->{+ASYNC} }
sub is_aside     { $_[0]->{+ASIDE} }
sub is_forked    { $_[0]->{+FORKED} }
sub is_data_only { $_[0]->{+DATA_ONLY} ? 1 : 0 }
sub is_distinct  { $_[0]->{+DISTINCT}  ? 1 : 0 }

#######################
# }}} State Accessors #
#######################

####################
# {{{ STH BUILDERS #
####################

=pod

=head1 PRIVATE METHODS

=over 4

=item $pk_fields = $h->_has_pk

Return the source's primary key field list if it has one, otherwise C<undef>
so a caller may dereference the result with either C<||> or C<//>.

=item $sth = $h->_make_sth($sql, %params)

Dispatch to the sync, async/aside, or forked statement builder based on the
handle's execution mode.

=item ($sth, $res) = $h->_execute($dbh, $sql, @prepare_args)

Prepare, bind, and execute a statement. Type deflation and binding remain
outside the classified prepare and execute boundaries. Synchronous results and
errors complete their query event here.

=item ($sth, $res, $observation) = $h->_execute_deferred($dbh, $sql, @prepare_args)

Start a driver-async query event, leaving successful completion to the async
statement handle.

=item ($sth, $res) = $h->_execute_dbi($dbh, $sql, @prepare_args)

The unobserved DBI implementation shared by synchronous, deferred, and forked
execution.

=item $result = $h->_fetch_dbi($dbh, $sth, $sql, $method, @args)

Invoke one DBI result-reading method in a classified fetch boundary.

=item %metadata = $h->_db_error_context($sql)

Extract scalar statement and source context without retaining the source.

=item $sth = $h->_do_binds($sth, $sql)

Bind parameters, applying type deflation and binary-data quoting per the
dialect.

=item ($param, $value, @bind_args) = $h->_prepare_bind_item($item, $source)

Prepare one structured bind for DBI. Type deflation is cached in the reserved
C<sent_value> bookkeeping field so code that needs to inspect the exact value
and the later DBI bind share one result.

=item ($values, $unknown) = $h->_write_observations($sql, $source, \@fields, $relayed)

Return the exact database-format plain-write observations and the requested
fields for which the producer supplied no complete assignment provenance.

=item $fields = $h->_write_assignment_fields_from_binds($sql, $source)

Return the ORM field names whose bind specifications claim complete plain
write assignments, without requiring execution bookkeeping.

=item $h->_assert_plain_primary_key_provenance($operation, $sql, $source, \%changes, \@pk_fields, $database_observed)

Reject a plain primary-key write which cannot supply its exact database-format
identity through assignment provenance or a trusted database observation.

=item $values = $h->_sent_values_from_binds($sql, $source)

Return complete plain write assignments keyed by ORM field name. Repeated
assignments must agree on the exact database-format scalar value; a differing
or referential repetition is unobserved because a conditional statement may
execute either assignment. Predicate and expression binds may carry field
metadata for deflation, but are not write assignments.

=item $values = $h->_sent_guard_values_from_binds($sql, $source)

Return the exact database-format value sent for each explicitly marked CAS
guard observation, keyed by its ORM field name.

=item $sth = $h->_make_sync_sth($sql, %params)

=item $sth = $h->_make_async_sth($sql, %params)

=item $sth = $h->_make_forked_sth($sql, %params)

Build a statement handle for the corresponding execution mode.

=item ($identity_cell, $raw_primary_key) = $h->_row_identity_snapshot($operation)

Capture the bound Row identity and exact primary-key tuple used to build a
statement. C<$operation> customizes the caller-facing diagnostic and defaults
to C<query>.

=item $h->_require_row_bound_primary_key($operation)

Reject a read through a Row-bound Handle whose source has no primary key, which
would have no derivable criteria at all. C<$operation> selects between the read
and C<count> wordings.

=item $h->_cleanup_deferred_construction_failure($dbh, $sth, $observation, $sql, $error, $label)

Drain and finish a deferred statement, then complete its query observation,
after execution succeeded but construction of its public asynchronous handle
failed.

=back

=cut

sub _has_pk {
    my $self      = shift;
    my $pk_fields = $self->{+SOURCE}->row_source->primary_key;
    my $has_pk    = $pk_fields && @$pk_fields;

    # undef, not 0: callers dereference this with @{...}, and a defined false
    # value makes '// []' a symbolic reference instead of an empty list.
    return $has_pk ? $pk_fields : undef;
}

# A handle bound to a row whose table has no primary key has no derivable WHERE
# clause, so a read would silently scan the whole table (and return the wrong
# row). The write side already guards this; guard reads too.
sub _require_row_bound_primary_key {
    my $self = shift;
    my ($operation) = @_;
    return unless $self->{+ROW};
    return if $self->_has_pk;

    croak(
        ($operation // '') eq 'count'
        ? 'Cannot count through a row-bound handle when its table has no primary key'
        : 'Cannot read a row bound to a handle when its table has no primary key'
    );
}

sub _row_identity_snapshot {
    my $self = shift;
    my ($operation) = @_;
    $operation //= 'query';
    my $row    = $self->{+ROW}  or return;
    my $fields = $self->_has_pk or return;
    croak "Row-bound $operation requires a managed Row with an established primary-key identity"
        if $row->_detached;

    my $values      = $row->primary_key_hashref;
    my $primary_key = [@{$values}{@$fields}];
    croak "Row-bound $operation requires an established primary-key identity"
        unless valid_raw_primary_key($primary_key);
    return ($row->_identity_cell, $primary_key);
}

sub _make_sth {
    my $self = shift;
    my ($sql, %params) = @_;

    croak "'on_ready' or 'no_rows' is required" unless $params{on_ready} || $params{no_rows};

    my $connection = $self->{+CONNECTION};
    $connection->pid_and_async_check;
    $connection->_assert_transaction_alignment;
    my $scope = $connection->_row_scope_for_query($self);
    $connection->_mark_row_scope_work($scope) unless $self->is_aside || $self->is_forked;
    $params{row_scope} = $scope;
    $params{row_epoch} = $scope->epoch;
    if (exists($params{row_source}) || exists($params{row_identity})) {
        confess "'row_source' and 'row_identity' must be provided together"
            unless exists($params{row_source}) && exists($params{row_identity});
    }
    elsif ($params{no_rows} || $self->{+DATA_ONLY}) {
        $params{row_source}   = $self->_result_row_source;
        $params{row_identity} = 0;
    }
    else {
        ($params{row_source}, $params{row_identity}) = $self->_row_materialization;
    }
    return $self->_make_async_sth($sql, %params)  if $self->{+ASYNC} || $self->{+ASIDE};
    return $self->_make_forked_sth($sql, %params) if $self->{+FORKED};
    return $self->_make_sync_sth($sql, %params);
}

sub _execute {
    my $self = shift;
    my ($dbh, $sql, @prepare_args) = @_;

    my $connection  = $self->{+CONNECTION};
    my $observation = $connection->_begin_query_event;
    return $self->_execute_dbi($dbh, $sql, @prepare_args)
        unless $observation;

    my ($sth, $result);
    my $ok;
    my $error;
    {
        local $@;
        $ok = eval {
            ($sth, $result) = $self->_execute_dbi($dbh, $sql, @prepare_args);
            1;
        };
        $error = $@;
    }
    $connection->_finish_query_event(
        $observation,
        sql    => $sql,
        source => $sql->{+SOURCE},
        error  => $ok ? undef : $error,
    );
    die $error unless $ok;
    return ($sth, $result);
}

sub _execute_deferred {
    my $self = shift;
    my ($dbh, $sql, @prepare_args) = @_;

    my $connection  = $self->{+CONNECTION};
    my $observation = $connection->_begin_query_event;
    return ($self->_execute_dbi($dbh, $sql, @prepare_args), undef)
        unless $observation;

    my ($sth, $result);
    my $ok;
    my $error;
    {
        local $@;
        $ok = eval {
            ($sth, $result) = $self->_execute_dbi($dbh, $sql, @prepare_args);
            1;
        };
        $error = $@;
    }
    unless ($ok) {
        $connection->_finish_query_event(
            $observation,
            sql    => $sql,
            source => $sql->{+SOURCE},
            error  => $error,
        );
        die $error;
    }
    $connection->_pause_query_event($observation);
    return ($sth, $result, $observation);
}

sub _cleanup_deferred_construction_failure {
    my $self = shift;
    my ($dbh, $sth, $observation, $sql, $error, $label) = @_;

    if ($sth) {
        my @cleanup_errors;
        my @driver_warnings;
        {
            local $SIG{__WARN__} = sub { push @driver_warnings => @_ };
            local $@;
            my $ok = eval {
                $self->dialect->async_result(
                    dbh => $dbh,
                    sth => $sth,
                );
                1;
            };
            my $result_error = $@;
            push @cleanup_errors => $result_error unless $ok;
        }
        {
            local $SIG{__WARN__} = sub { push @driver_warnings => @_ };
            local $@;
            my $ok           = eval { $sth->finish; 1 };
            my $finish_error = $@;
            push @cleanup_errors => $finish_error unless $ok;
        }
        my %seen_warning;
        for my $warning (@driver_warnings) {
            $warning =~ s/\s+\z//;
            next unless length($warning) && !$seen_warning{$warning}++;
            push @cleanup_errors => "database driver warning: $warning";
        }
        warn_safely("Failed to clean up $label statement after construction failure: " . join('; ' => map { stringify_safely($_) } @cleanup_errors))
            if @cleanup_errors;
    }

    $self->{+CONNECTION}->_finish_query_event(
        $observation,
        sql    => $sql,
        source => $sql->{+SOURCE},
        error  => $error,
    );
    return;
}

sub _execute_dbi {
    my $self = shift;
    my ($dbh, $sql, @prepare_args) = @_;

    my $dialect = $self->dialect;
    my %context = $self->_db_error_context($sql);
    my $sth     = $dialect->_dbi_call(
        target    => $dbh,
        dbh       => $dbh,
        method    => 'prepare',
        args      => [$sql->{statement}, @prepare_args],
        operation => 'prepare',
        %context,
    );

    $self->_do_binds($sth, $sql);

    my $res = $dialect->_dbi_call(
        target    => $sth,
        sth       => $sth,
        dbh       => $dbh,
        method    => 'execute',
        operation => 'execute',
        %context,
    );

    return ($sth, $res);
}

sub _fetch_dbi {
    my $self = shift;
    my ($dbh, $sth, $sql, $method, @args) = @_;

    return $self->dialect->_dbi_call(
        target    => $sth,
        sth       => $sth,
        dbh       => $dbh,
        method    => $method,
        args      => \@args,
        operation => 'fetch',
        $self->_db_error_context($sql),
    );
}

sub _db_error_context {
    my $self = shift;
    my ($sql) = @_;

    my $structured = ref($sql) eq 'HASH';
    my $source     = $structured ? ($sql->{+SOURCE} // $self->{+SOURCE}) : $self->{+SOURCE};
    my $source_name =
        blessed($source) && $source->can('source_orm_name')
        ? $source->source_orm_name
        : undef;
    my $connection             = $self->{+CONNECTION};
    my $managed_primary        = !$self->is_aside && !$self->is_forked && $connection->current_txn;
    my $transaction_connection = $managed_primary ? $connection : undef;

    return (
        statement              => $structured ? $sql->{statement} : undef,
        source_name            => $source_name,
        transaction_connection => $transaction_connection,
    );
}

sub _do_binds {
    my $self = shift;
    my ($sth, $sql) = @_;

    my $source = $sql->{+SOURCE};
    for my $item (@{$sql->{bind}}) {
        $sth->bind_param($self->_prepare_bind_item($item, $source));
    }

    return $sth;
}

sub _prepare_bind_item {
    my $self = shift;
    my ($item, $source) = @_;

    my ($field, $val, $param, $type) = @{$item}{qw/field value param type/};
    my $bind_source = $item->{qorm_source} // $source;
    my $dialect     = $self->dialect;
    my $quote_bin   = $dialect->quote_binary_data;
    my @args        = @{$item->{bind_args} // []};

    if (($type // '') eq 'field') {
        my $affinity = $bind_source->field_affinity($field, $dialect);
        unless (exists $item->{sent_value}) {
            my %conflate_args = (
                affinity => $affinity,
                field    => $field,
                dialect  => $dialect,
                source   => $bind_source,
                sql_type => $bind_source->field_sql_type($field),
                value    => $val,
            );

            {
                local $DBIx::QuickORM::Util::CONFLATE_SQL_TYPE_RESOLUTION = {
                    source   => $bind_source,
                    field    => $field,
                    resolved => 1,
                    sql_type => $conflate_args{sql_type},
                };
                if (blessed($val) && $val->DOES('DBIx::QuickORM::Role::Type')) {
                    $val = $val->qorm_deflate(%conflate_args);
                }
                elsif (my $field_type = $bind_source->field_type($field)) {
                    $val = $field_type->qorm_deflate(%conflate_args);
                }
            }

            $item->{sent_value} = $val;
        }
        $val  = $item->{sent_value};
        @args = ($quote_bin) if !@args && $quote_bin && $affinity eq 'binary';
    }
    elsif (($type // '') eq 'raw' && defined $field) {
        my $affinity =
               $bind_source
            && $bind_source->can('has_field')
            && $bind_source->has_field($field)
            ? $bind_source->field_affinity($field, $dialect)
            : 'string';
        $item->{sent_value} = $val unless exists $item->{sent_value};
        $val                = $item->{sent_value};
        @args               = ($quote_bin) if !@args && $quote_bin && $affinity eq 'binary';
    }

    return ($param, $val, @args);
}

sub _write_observations {
    my $self = shift;
    my ($sql, $source, $fields, $relayed) = @_;

    my %wanted  = map { $_ => 1 } @$fields;
    my $values  = ref($relayed) eq 'HASH' ? $relayed : $self->_sent_values_from_binds($sql, $source);
    my %known   = map  { $_ => $values->{$_} } grep { $wanted{$_} } keys %$values;
    my @unknown = grep { !exists $known{$_} } @$fields;

    return (\%known, \@unknown);
}

sub _write_assignment_fields_from_binds {
    my $self = shift;
    my ($sql, $source) = @_;

    my $can_translate = $source && $source->can('field_orm_name');
    my %fields;
    for my $item (@{$sql->{bind} // []}) {
        my $type = $item->{type} // '';
        next unless $item->{write_assignment};
        next unless $type eq 'field' || $type eq 'raw';

        my $field = $item->{field};
        next unless defined $field;
        my $name = $can_translate ? $source->field_orm_name($field) : $field;
        $fields{$name} = 1;
    }

    return \%fields;
}

sub _assert_plain_primary_key_provenance {
    my $self = shift;
    my ($operation, $sql, $source, $changes, $pk_fields, $database_observed) = @_;
    return if $database_observed;

    my %is_pk = map { $_ => 1 } @$pk_fields;
    for my $item (@{$sql->{bind} // []}) {
        my $type = $item->{type} // '';
        next unless $item->{write_assignment};
        next unless $type eq 'field' || $type eq 'raw';
        my $field = $item->{field};
        next unless defined $field;
        my $name = $source->field_orm_name($field);
        next unless $is_pk{$name};
        $self->_prepare_bind_item($item, $source);
    }

    my $observed = $self->_sent_values_from_binds($sql, $source);
    my @unproven = grep { exists($changes->{$_}) && !literal_write_value($changes->{$_}) && !exists($observed->{$_}) } @$pk_fields;
    return unless @unproven;

    croak "Cannot $operation() plain primary-key value(s) lacking complete SQL-builder assignment provenance for " . join(', ' => map { "'$_'" } @unproven);
}

sub _sent_values_from_binds {
    my $self = shift;
    my ($sql, $source) = @_;

    my $can_translate = $source && $source->can('field_orm_name');
    my (%values, %ambiguous);

    for my $item (sort { $a->{param} <=> $b->{param} } @{$sql->{bind} // []}) {
        my $type = $item->{type} // '';
        next unless $item->{write_assignment};
        next unless $type eq 'field' || $type eq 'raw';
        next unless exists $item->{sent_value};

        my $field = $item->{field};
        next unless defined $field;

        my $name = $can_translate ? $source->field_orm_name($field) : $field;

        next if $ambiguous{$name};
        unless (exists $values{$name}) {
            $values{$name} = $item->{sent_value};
            next;
        }

        my $prior = $values{$name};
        my $value = $item->{sent_value};
        my $same  = !defined($prior) && !defined($value);
        $same ||= defined($prior) && defined($value) && !ref($prior) && !ref($value) && $prior eq $value;
        next if $same;

        delete $values{$name};
        $ambiguous{$name} = 1;
    }

    return \%values;
}

sub _sent_guard_values_from_binds {
    my $self = shift;
    my ($sql, $source) = @_;

    my $can_translate = $source && $source->can('field_orm_name');
    my %values;

    for my $item (sort { $a->{param} <=> $b->{param} } @{$sql->{bind} // []}) {
        my $type = $item->{type} // '';
        next unless $item->{guard_observation};
        next unless $type eq 'field' || $type eq 'raw';
        next unless exists $item->{sent_value};

        my $field = $item->{field};
        next unless defined $field;

        my $name = $can_translate ? $source->field_orm_name($field) : $field;
        next if exists $values{$name};
        $values{$name} = $item->{sent_value};
    }

    return \%values;
}

sub _make_sync_sth {
    my $self = shift;
    my ($sql, %params) = @_;

    my $con = $self->{+CONNECTION};
    my $dbh = $con->dbh;
    my ($sth, $res) = $self->_execute($dbh, $sql);

    return DBIx::QuickORM::STH->new(
        %params,
        connection => $con,
        source     => $sql->{+SOURCE},
        dbh        => $dbh,
        sth        => $sth,
        sql        => $sql,
        result     => $res,
    );
}

sub _make_async_sth {
    my $self = shift;
    my ($sql, %params) = @_;

    my $dialect = $self->dialect;
    croak "Dialect '" . $dialect->dialect_name . "' does not support async" unless $dialect->async_supported;
    my $con = $self->{+CONNECTION};

    my ($dbh, $class, $meth, $sth, $result, $observation);
    if ($self->{+ASIDE}) {
        $meth  = 'add_aside';
        $dbh   = $con->_establish_private_dbh('aside');
        $class = 'DBIx::QuickORM::STH::Aside';

        my ($out, $ok, $error);
        {
            local $@;
            $ok = eval {
                ($sth, $result, $observation) = $self->_execute_deferred($dbh, $sql, {$dialect->async_prepare_args});
                $out = $class->new(
                    %params,
                    connection        => $con,
                    source            => $sql->{+SOURCE},
                    dbh               => $dbh,
                    sth               => $sth,
                    sql               => $sql,
                    query_observation => $observation,
                );
                $con->$meth($out);
                1;
            };
            $error = $@;
        }
        unless ($ok) {
            $self->_cleanup_deferred_construction_failure($dbh, $sth, $observation, $sql, $error, 'aside');
            $con->_release_private_dbh($dbh, 'aside', $$);
            die $error;
        }
        return $out;
    }

    $meth  = 'set_async';
    $dbh   = $con->dbh;
    $class = 'DBIx::QuickORM::STH::Async';
    ($sth, $result, $observation) = $self->_execute_deferred($dbh, $sql, {$dialect->async_prepare_args});

    my ($out, $ok, $error);
    {
        local $@;
        $ok = eval {
            $out = $class->new(
                %params,
                connection        => $con,
                source            => $sql->{+SOURCE},
                dbh               => $dbh,
                sth               => $sth,
                sql               => $sql,
                query_observation => $observation,
            );

            $con->$meth($out);
            1;
        };
        $error = $@;
    }
    unless ($ok) {
        $self->_cleanup_deferred_construction_failure($dbh, $sth, $observation, $sql, $error, 'async');
        die $error;
    }
    return $out;
}

sub _make_forked_sth {
    my $self = shift;
    my ($sql, %params) = @_;

    my $relay_sent_values = delete $params{relay_sent_values};

    # The child protocol closes over $sql and finalizes via terminal frames, so
    # a forked handle uses neither the sql nor no_rows keys the read paths pass.
    delete $params{no_rows};

    my $con = $self->{+CONNECTION};

    # Rows are zstd-compressed before crossing the pipe: more rows fit before
    # the pipe buffer fills, and less is written to the wire.
    my ($rh, $wh) = Atomic::Pipe->pair(compression => 'zstd');
    my $pid = fork // die "Could not fork: $!";

    if ($pid) {    # Parent
        undef $wh;    # Drop the writer end so the reader sees EOF when the child exits.

        my $fork = DBIx::QuickORM::STH::Fork->new(
            %params,
            connection        => $con,
            source            => $sql->{+SOURCE},
            pid               => $pid,
            pipe              => $rh,
            query_observation => $con->_has_query_hooks ? {} : undef,
        );

        $con->add_fork($fork);

        return $fork;
    }

    return $self->_run_forked_child($sql, \%params, $relay_sent_values, $rh, $wh);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $h->_run_forked_child($sql, \%params, $relay_sent_values, $read_pipe, $write_pipe)

Runs the child-side query protocol and exits the child process.

=item $h->_perform_forked_child_query($sql, \%params, $relay_sent_values, \%state)

Run the child query and write its result, row, and done frames.

=item $h->_release_forked_child_handles(\%state)

Finish the child statement and release its private database handle.

=item $frame = $h->_fork_error_frame($error)

Build the terminal child-error frame. Native database exceptions include a
versioned scalar transport record; every other error is safely stringified to
readable text so an unstringifiable failure can still be reported.

=back

=cut

sub _run_forked_child {
    my $self = shift;
    my ($sql, $params, $relay_sent_values, $rh, $wh) = @_;

    my $guard = Scope::Guard->new(sub {
        my @caller = caller;
        print STDERR "Escaped Scope in forked query at $caller[1] line $caller[2].\n";
        POSIX::_exit(255);
    });
    undef $rh;

    my $state = {
        json => Cpanel::JSON::XS->new->utf8(1)->convert_blessed(1)->allow_nonref(1),
        wh   => $wh,
    };
    my $ok;
    my $err;
    {
        local $@;
        $ok = eval {
            $self->_perform_forked_child_query($sql, $params, $relay_sent_values, $state);
            1;
        };
        $err = $@;
    }

    $self->_release_forked_child_handles($state);

    unless ($ok) {
        local $@;
        my $sent = eval {
            $wh->write_message(
                $state->{json}->encode(
                    $self->_fork_error_frame(
                        $err,
                        $state->{query_sent} ? undef : $state->{query_metadata},
                    ),
                ),
            );
            1;
        };
        my $send_error = $@;
        warn_safely('Could not send forked query error to the parent: ' . stringify_safely($send_error)) unless $sent;
        undef $wh;
        $guard->dismiss();
        POSIX::_exit(1);
    }

    undef $wh;
    $guard->dismiss();
    POSIX::_exit(0);
}

sub _perform_forked_child_query {
    my $self = shift;
    my ($sql, $params, $relay_sent_values, $state) = @_;

    my $connection = $self->{+CONNECTION};
    my $dbh        = $state->{dbh} = $connection->_establish_private_dbh('fork');

    my $observation = $connection->_begin_query_event;
    my ($sth, $res);
    my $execute_ok;
    my $execute_error;
    {
        local $@;
        $execute_ok = eval {
            ($sth, $res) = $self->_execute_dbi($dbh, $sql);
            1;
        };
        $execute_error = $@;
    }
    $state->{sth}            = $sth;
    $state->{query_metadata} = $connection->_query_event_metadata(
        $observation,
        $sql,
    );
    die $execute_error unless $execute_ok;

    my $result = {result => $res};
    $result->{query} = $state->{query_metadata}
        if $state->{query_metadata};
    if ($relay_sent_values) {
        my $sent = $self->_sent_values_from_binds($sql, $sql->{+SOURCE});
        $result->{sent_values} = $sent if keys %$sent;
    }
    $state->{wh}->write_message($state->{json}->encode($result));
    $state->{query_sent} = 1;

    if (my $on_ready = $params->{on_ready}) {
        if (my $fetch = $on_ready->($dbh, $sth, $res, $sql)) {
            while (my $row = $fetch->()) {
                $state->{wh}->write_message($state->{json}->encode({row => $row}));
            }
        }
    }

    $state->{wh}->write_message($state->{json}->encode({done => 1}));
    return;
}

sub _release_forked_child_handles {
    my $self = shift;
    my ($state) = @_;

    if (my $sth = $state->{sth}) {
        my $finished;
        my $finish_error;
        {
            local $@;
            $finished     = eval { $sth->finish; 1 };
            $finish_error = $@;
        }
        warn_safely('Failed to finish a fork-child statement during cleanup: ' . stringify_safely($finish_error))
            unless $finished;
    }

    $self->{+CONNECTION}->_release_private_dbh($state->{dbh}, 'fork', $$)
        if $state->{dbh};
    return;
}

sub _fork_error_frame {
    my $self = shift;
    my ($error, $query_metadata) = @_;

    my $frame = {error => stringify_safely($error)};
    $frame->{query}             = $query_metadata if $query_metadata;
    $frame->{qorm_db_exception} = $error->_fork_record
        if blessed($error) && $error->isa('DBIx::QuickORM::Exception::DB');

    return $frame;
}

####################
# }}} STH BUILDERS #
####################

###########################
# {{{ Transaction Related #
###########################

=pod

=head1 PRIVATE METHODS

=over 4

=item $result = $h->_internal_txn($cb)

Run a dependent multi-statement operation in a full internal transaction
scope.

=back

=cut

sub _internal_txn {
    my $self = shift;
    my ($cb) = @_;
    my $out;
    $self->{+CONNECTION}->txn(action => sub { $out = $cb->() }, internal => 1);
    return $out;
}

###########################
# }}} Transaction Related #
###########################

########################
# {{{ Results Fetchers #
########################

=pod

=head1 PUBLIC METHODS

=head2 Results Fetchers

=over 4

=item $row = $h->by_id($id)

=item $row = $h->by_id(\@id_vals)

=item $row = $h->by_id({field => $val})

Fetch a row by ID. If the row is already in cache no database query is needed.
Any existing condition or bound row is replaced. In the hash form, primary-key
entries become mandatory identity criteria and extra entries remain in the
selected producer's condition language; their presence bypasses the row cache.

=item $h->by_ids(@ids)

A convenience method for fetching several rows by ID. See C<by_id()> above for
ID formats. Each lookup has the same replacement semantics as C<by_id>.

=item $row = $h->vivify(\%ROW_DATA)

Get a row object to work with for the provided data. If a row matching the
data's primary key is already loaded, that existing row is returned as-is;
otherwise a new row is created with the provided data. The Row will NOT be
inserted into the database unless you call C<< $row->insert >> or
C<< $row->save >>.

New-row values are classified like C<< $row->field(name => $value) >>. If a
typed value is ambiguous, first call C<< $h->vivify({}) >>, then use the row's
C<raw_field> or C<inflated_field> setter to state its representation.

This does not query the database and does not guarantee the row exists there.
On a hit the provided data is not applied to the existing row (existing values
win); a warning is emitted if that would silently drop differing data. To
change a loaded row, fetch it and call C<< $row->update >>; to ensure a row
exists in the database, use C<find_or_insert> or C<update_or_insert>.

=back

=cut

sub by_id {
    my $id   = pop;
    my $self = shift;
    $self = $self->_clone_private(QORM_RELATIONSHIP_SCOPE() => undef)
        if defined $self->{+QORM_RELATIONSHIP_SCOPE};
    $self = $self->handle(@_);

    $self = $self->_clone_private(
        WHERE()                   => undef,
        ROW()                     => undef,
        QORM_CRITERIA()           => undef,
        QORM_RELATIONSHIP_SCOPE() => undef,
        )
        if defined($self->{+WHERE})
        || defined($self->{+ROW})
        || defined($self->{+QORM_CRITERIA})
        || defined($self->{+QORM_RELATIONSHIP_SCOPE});

    my $source    = $self->{+SOURCE};
    my $pk_fields = $self->_has_pk or croak "Cannot call by_id() on a source that has no primary key";

    my $where;
    my $cacheable = 1;
    my $ref       = ref($id);
    if ($ref eq 'HASH') {
        croak "Missing primary key field '$_' in by_id() hash"
            for grep { !exists $id->{$_} } @$pk_fields;
        my %extra = %$id;
        $id    = [map { delete $extra{$_} } @$pk_fields];
        $where = +{mesh($pk_fields, $id)};
        if (keys %extra) {
            $self      = $self->where(\%extra);
            $cacheable = 0;
        }
    }
    elsif ($ref eq 'ARRAY') {
        croak "Incorrect primary key field count in by_id(): expected " . scalar(@$pk_fields) . ", got " . scalar(@$id)
            unless @$id == @$pk_fields;
        $where = +{mesh($pk_fields, $id)};
    }
    elsif (!$ref) {
        croak "Scalar by_id() can only be used with a single-column primary key" unless @$pk_fields == 1;
        $id    = [$id];
        $where = +{mesh($pk_fields, $id)};
    }

    croak "Unrecognized primary key format: $id" unless ref($id) eq 'ARRAY';
    croak "Undefined primary key value in by_id()" if grep { !defined } @$id;

    $self->{+CONNECTION}->pid_check;

    my $row =
          $cacheable
        ? $self->{+CONNECTION}->_row_cache_lookup($source, $id, $self->rows_as)
        : undef;
    return $row->raw_fields if $row && $self->{+DATA_ONLY};
    $row //= $self->_with_equality_criteria($where)->one();
    return $row;
}

sub by_ids {
    my $self = shift;
    return [map { $self->by_id($_) } @_];
}

sub vivify {
    croak "Not enough arguments to vivify()" if @_ < 2;
    my $data = pop or croak "You must provide a data hashref as the final argument to vivify()";
    croak "last argument to vivify() must be a hashref, got '$data'" unless ref($data) eq 'HASH';

    my $self = shift;
    croak "Cannot vivify through a relationship Handle; vivify from a fresh source Handle or call insert() on the relationship Handle"
        if $self->{+QORM_RELATIONSHIP_SCOPE};
    $self = $self->handle(@_);

    $self->{+CONNECTION}->pid_check;

    my $row = $self->{+CONNECTION}->_row_vivify(
        source    => $self->{+SOURCE},
        fetched   => $data,
        row_class => $self->rows_as,
    );
    return $row;
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $args = $h->sql_builder_request

Return a fresh producer request for selecting this Handle. Reusable
same-producer derived-source roles use this public boundary.

=back

=cut

sub sql_builder_request {
    my $self = shift;

    # Embedding a Row-bound Handle builds the same identity criteria a direct
    # read builds, so it preflights the same managed-identity contract, with the
    # same diagnostics, before any SQL exists.
    $self->_require_row_bound_primary_key;
    my (undef, $row_primary_key) = $self->_row_identity_snapshot;

    return {
        %{
            $self->_builder_args(
                $row_primary_key
                ? (row_primary_key => $row_primary_key)
                : (),
            )
        },
        projection => $self->_select_projection,
    };
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $args = $h->_builder_args(%params)

Collect the source, where, mandatory criteria, limit, offset, ordering,
distinct flag, and fields into the argument hashref passed to the SQL builder.
C<no_row_identity> omits criteria derived from a bound row for insert-shaped
operations while retaining independently accumulated mandatory criteria.

=item $sql = $h->_build_sql($operation, %params)

Delegate one operation to the selected builder, then apply the central
debug-only validation boundary to its exact execution envelope.

=item ($sql, $builder) = $h->_build_sql_with_builder($operation, %params)

Build an envelope and also return the producer which built it.

=item $sql = $h->_build_sql_with_selected_builder($builder, $operation, %params)

Build an envelope with a producer already selected for the operation,
validating it when the producer's connection has debug enabled.

=item $builder = $h->_operation_sql_builder(\%params)

Select the producer for an operation. A structured literal expression may
select its owning producer when the Handle otherwise uses its connection's
default. Explicit or language-value producer conflicts croak.

=item $h2 = $h->_row_or_hashref($meth, @args)

Normalize a trailing row object or hashref (or key/value pairs) into a clone
via the named setter, returning the handle unchanged when no args are given.

=back

=cut

sub _builder_args {
    my $self            = shift;
    my %params          = @_;
    my $row_primary_key = delete $params{row_primary_key};

    my $criteria = $self->_combined_qorm_criteria(%params);
    if (!$params{no_row_identity} && (my $row = $self->{+ROW})) {
        my $pk_fields = $self->_has_pk;
        if ($pk_fields) {
            my $values;
            if ($row_primary_key) {
                confess "Row identity snapshot has the wrong number of primary-key values"
                    unless @$row_primary_key == @$pk_fields;
                @{$values}{@$pk_fields} = @$row_primary_key;
            }
            else {
                $values = $row->primary_key_hashref;
            }
            my $identity = DBIx::QuickORM::SQLBuilder::Criteria->from_hash(
                $values,
                fields         => $pk_fields,
                representation => 'raw',
            );
            $criteria =
                  $criteria
                ? $criteria->_with_criteria($identity)
                : $identity;
        }
    }

    return {
        source   => $self->{+SOURCE},
        where    => $self->{+WHERE},
        criteria => $criteria,
        limit    => $self->{+LIMIT},
        offset   => $self->{+OFFSET},
        order_by => $self->{+ORDER_BY},
        distinct => $self->{+DISTINCT},
        fields   => $self->fields,
    };
}

sub _build_sql {
    my $self = shift;
    my ($sql) = $self->_build_sql_with_builder(@_);
    return $sql;
}

sub _build_sql_with_builder {
    my $self = shift;
    my ($operation, %params) = @_;

    my $builder = $self->_operation_sql_builder(\%params);
    my $sql     = $self->_build_sql_with_selected_builder($builder, $operation, %params);
    return ($sql, $builder);
}

sub _build_sql_with_selected_builder {
    my $self = shift;
    my ($builder, $operation, %params) = @_;

    my $method = "qorm_$operation";
    my $sql    = $builder->$method(%params);
    return DBIx::QuickORM::Role::SQLBuilder::_qorm_execution_envelope($builder, $sql);
}

sub _operation_sql_builder {
    my $self = shift;
    my ($params) = @_;

    my $expression_builder;
    for my $key (qw/insert update conflict_update/) {
        my $data = $params->{$key};
        next unless ref($data) eq 'HASH';
        for my $value (values %$data) {
            next
                unless blessed($value)
                && $value->isa('DBIx::QuickORM::SQLBuilder::LiteralExpression');
            my $builder = $self->_advertised_sql_builder($value);
            croak 'Structured literal expressions advertise different SQL builders'
                if $expression_builder
                && refaddr($expression_builder) != refaddr($builder);
            $expression_builder = $builder;
        }
    }

    my ($builder, $origin) = $self->_query_sql_builder_selection;
    return $builder
        unless $expression_builder
        && refaddr($expression_builder) != refaddr($builder);
    croak 'Structured literal expression belongs to a different explicitly selected SQL builder'
        if $origin eq 'explicit';
    croak 'Structured literal expression conflicts with the Handle query language SQL builder'
        if $origin eq 'advertised';

    return $expression_builder;
}

sub _row_or_hashref {
    my $self = shift;
    my $meth = shift;

    return $self unless @_;

    if (@_ == 1) {
        my $item = shift @_;

        if (my $r = ref($item)) {
            return $self->row($item)   if blessed($item) && $item->DOES('DBIx::QuickORM::Role::Row');
            return $self->$meth($item) if $r eq 'HASH';
        }

        croak "'$item' is not a row or hashref";
    }

    return $self->$meth({@_});
}

=pod

=head1 PUBLIC METHODS

=head2 Results Fetchers

=over 4

=item $row = $h->upsert(\%ROW_DATA)

=item $row = $h->upsert_and_refresh(\%ROW_DATA)

These will either insert or update the row depending on if it already exists in
the database.

The selected SQL builder must implement semantic upsert. The pure
C<SQLAbstract> builder does not and croaks; C<Internal>, C<SQLAbstractPlus>,
and C<LiteralSQL> implement it.

Depending on SQL dialect  it will usually result in a sql statement like one of these:

    INSERT INTO example (id, name) VALUES (?, ?) ON CONFLICT(id) DO UPDATE SET name = ? RETURNING id
    INSERT INTO example (id, name) VALUES (?, ?) ON DUPLICATE KEY UPDATE name = ? RETURNING id
    INSERT INTO example (id, name) VALUES (?, ?) ON DUPLICATE KEY UPDATE name = ?

Keys in C<%ROW_DATA> that name a database-generated column (stored or virtual
C<GENERATED>) are silently dropped from both the C<INSERT> column list and the
conflict C<UPDATE SET> clause. The database computes the value and will reject
an explicit write, so passing one is treated as a no-op rather than an error.
The generated column is still readable on the returned row.

Write-data keys use canonical ORM field names. A physical database spelling is
accepted and canonicalized before defaults or update-hook precedence are
evaluated; naming one field under both spellings is an error.

A Column carrying C<perl_on_update> contributes its generated value only to
the conflict C<UPDATE SET> arm. It never enters the insert column list. An
explicit caller field suppresses that hook in both arms, while a value supplied
only by C<perl_default> remains insert-only and does not suppress it. Hooks run
before the database reveals which arm wins, so an insert-winning upsert may
discard their values. Hook-generated literals select the refresh/readback path;
otherwise an unobserved conflict-only field is cleared from cached stored
state because the executed arm is unknown. A same-field pending proposal is
preserved: portable completion cannot identify the arm, and pending user
intent takes precedence over guessing that the conflict assignment ran.

A literal SQL primary-key value is accepted only when this exact upsert path
can observe the computed key through trusted C<RETURNING> and publish the Row
under that identity. Other paths croak before executing SQL.

Database triggers and other server-side machinery must not rewrite a primary
key after the write unless this exact path receives the final key through a
trusted observation. QuickORM does not issue a defensive identity lookup; an
unsupported rewrite can leave the returned Row associated with the old key
until a later refresh discovers that identity is gone and invalidates it.

=item $row = $h->insert(\%ROW_DATA)

Insert the data into the database and return a proper row object for it.

When C<$h> came from C<< $source_row->follow($link) >>, a safe insert fills
the target link columns from the frozen relationship. It rejects stale,
pending, generated, caller-supplied, or otherwise ambiguous link values.
Relationship-scoped upsert is not supported. For an ordinary insert, start
from a fresh source Handle: C<where> state and unrelated mandatory criteria
cannot constrain an INSERT and therefore croak instead of being discarded.

Keys in C<%ROW_DATA> that name a database-generated column are silently dropped
from the C<INSERT> column list (see C<upsert> above for rationale). The
generated column is still readable on the returned row.

Physical database field spellings are canonicalized as described for
C<upsert>; do not supply both spellings for one field.

A literal SQL primary-key value is accepted only when this exact insert path
can observe the computed key through trusted C<RETURNING> and publish the Row
under that identity. Other paths croak before executing SQL.

Database triggers and other server-side machinery must not rewrite a primary
key after the write unless this exact path receives the final key through a
trusted observation. QuickORM does not add an identity-confirmation query for
this unsupported schema behavior.

A write QuickORM would otherwise complete with a refresh — a trigger-handled
write, or one carrying a literal SQL value — needs an identity to read back
through. Through a source with no primary key it completes as an ordinary
insert and returns a detached row instead. A refresh the caller asked for
directly still croaks through such a source, whether through
C<insert_and_refresh>, C<upsert_and_refresh>, or a Handle carrying
C<auto_refresh>.

=item $row = $h->insert_and_refresh(\%ROW_DATA)

Insert the data into the database and return a proper row object. The row will
be refreshed to contain the actual stored data, including data modified by
triggers. If the database supports and trusts 'returning on insert' then that
will be used. Otherwise a synchronous handle wraps the insert and fetch in one
managed internal transaction. An async, aside, or forked handle refreshes when
its row is materialized, after the insert completes, so those two statements do
not share a transaction.

Generated-column keys in C<%ROW_DATA> are dropped per C<insert>; the refreshed
row's view of the generated column reflects the database-computed value.

=item $row = $h->find_or_insert(\%ROW_DATA)

Return the matching Row, or insert and return one from the same data when no
row matches. The method accepts exactly one hashref. Every supplied ordinary
value is an exact typed equality, not public query-expression grammar; a
hashref or arrayref may therefore be ordinary typed column data. Literal SQL
values, keys naming database-generated columns, and undefined identity values
are rejected because lookup and insert cannot give them the same meaning.
Physical database field names are canonicalized to their ORM names; naming one
field under both spellings is an error.

The values are deflated once and their database representations are frozen
before lookup, so a mutable typed value cannot change between lookup and
insertion. The lookup and possible insert run in one mandatory managed
transaction. An existing caller transaction gets the dialect's normal nested
managed boundary: a savepoint where supported, a joined logical child where
required, or rejection before SQL when nesting is unsupported. Argument and
value-shape errors are rejected before that boundary opens or any query runs.

This method is synchronous and always returns a Row. It rejects async, aside,
forked, and C<data_only> Handles before lookup; call C<sync> first to convert an
execution-mode Handle. A unique constraint remains the final authority when
another database session wins the race between the lookup and insert. The
losing insert throws its database error; this method does not retry it.

=back

=cut

sub upsert {
    my $self = shift->_row_or_hashref(TARGET() => @_);
    my %supplied;
    my $data            = $self->_prepare_insert_data(1, \%supplied);
    my $conflict_update = $self->_prepare_upsert_conflict_update(\%supplied);
    my $row             = $self->{+AUTO_REFRESH} || $self->_needs_implicit_refresh($data, $conflict_update)
        ? $self->_insert_and_refresh(
        upsert                   => 1,
        refresh_all              => $self->{+AUTO_REFRESH} ? 1 : 0,
        prepared_data            => $data,
        prepared_supplied        => \%supplied,
        prepared_conflict_update => $conflict_update,
        )
        : $self->_insert(
        upsert                   => 1,
        prepared_data            => $data,
        prepared_supplied        => \%supplied,
        prepared_conflict_update => $conflict_update,
        );
    return $row;
}

sub upsert_and_refresh {
    my $self = shift->_row_or_hashref(TARGET() => @_);
    my $row  = $self->_insert_and_refresh(upsert => 1, refresh_all => 1);
    return $row;
}

sub insert {
    my $self = shift->_row_or_hashref(TARGET() => @_);
    my $data = $self->_prepare_insert_data();
    my $row  = $self->{+AUTO_REFRESH} || $self->_needs_implicit_refresh($data)
        ? $self->_insert_and_refresh(
        refresh_all   => $self->{+AUTO_REFRESH} ? 1 : 0,
        prepared_data => $data,
        )
        : $self->_insert(prepared_data => $data);
    return $row;
}

sub insert_and_refresh {
    my $self = shift->_row_or_hashref(TARGET() => @_);
    my $row  = $self->_insert_and_refresh(refresh_all => 1);
    return $row;
}

sub find_or_insert {
    my $self = shift;
    croak "find_or_insert() requires exactly one row-data hashref"
        unless @_ == 1 && ref($_[0]) eq 'HASH';
    my $input = $_[0];

    croak "find_or_insert() requires a synchronous Handle; call sync() first"
        unless $self->is_sync;
    croak "find_or_insert() cannot be used with data_only; it always returns a Row"
        if $self->is_data_only;
    croak "find_or_insert() cannot be used with a Row-bound Handle; construct a fresh source Handle"
        if $self->{+ROW};

    my $data = $self->_canonical_find_or_insert_data($input);
    $self->_assert_insert_handle_state(undef, $data);

    my ($criteria_data, $insert_data) = $self->_prepare_find_or_insert_data($data);
    my $lookup = $self->_with_equality_criteria($criteria_data, representation => 'raw');
    return $self->_internal_txn(sub { $lookup->one // $self->insert($insert_data) });
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $bool = $h->_write_has_literal(\%prepared_data, ...)

True when the data this handle is about to insert/upsert contains a literal SQL
write value (a scalar ref or C<[\'sql ?', @binds]>) and the source has a primary
key. Such writes route through the refresh path so the database-computed value
replaces the literal in the row's cached state. The prepared payload lets
generated defaults participate in this routing without invoking them a second
time.

=item $data = $h->_canonical_find_or_insert_data($input)

Copy exact row data under canonical ORM field names before insert-state
validation. Reject duplicate ORM/database spellings, literal SQL,
database-generated fields, and undefined identity values before query or
transaction work.

=item ($criteria_data, $insert_data) = $h->_prepare_find_or_insert_data($data)

Freeze canonical exact row data in its database representation. Return plain
raw values for mandatory criteria and per-value raw wrappers for insertion,
preserving C<IS NULL> lookup rendering without a second field-type deflation
on insert.

=item $bool = $h->_write_is_trigger_handled($operation)

True when the dialect performs a write through this source with an C<INSTEAD OF>
trigger, so neither the affected-row count nor a C<RETURNING> clause describes
what was stored.

=item $bool = $h->_needs_implicit_refresh(@data)

True when a write QuickORM decided to complete with a refresh can actually
perform one. A trigger-handled or literal write cannot describe its own stored
row, but a source with no primary key has no lookup to refresh through, so such
a write completes as an ordinary insert with a detached result.

=item $row = $h->_insert_and_refresh(%params)

Insert and then refresh the row, using 'returning on insert' when available or
a fetch (wrapped in a transaction for sync handles) otherwise. An untrusted
C<RETURNING> path takes the fetch path so it stays atomic and reads stored data.

=item $h->_assert_observable_literal_primary_key($operation, \%data, \@pk_fields, $observable)

Reject a database-computed primary-key assignment before SQL unless this exact
write path can observe the computed key and relocate managed Row identity.

=item $row = $h->_insert(%params)

Build and execute the insert (or upsert) statement and construct the resulting
row, applying per-column defaults and returning-clause handling.

=back

=cut

sub _write_has_literal {
    my $self = shift;
    my @data = @_;

    # Routing a literal write through the refresh path only makes sense when the
    # row can be recovered afterward, which needs a primary key.
    return 0 unless $self->_has_pk;

    for my $data (@data) {
        next unless ref($data) eq 'HASH';
        return 1 if grep { literal_write_value($_) } values %$data;
    }
    return 0;
}

sub _canonical_find_or_insert_data {
    my $self = shift;
    my ($input) = @_;

    my $source = $self->{+SOURCE};
    my $copy   = clone_plain_data($input);
    my %data   = %{$self->_canonical_write_data('find_or_insert', $copy)};

    my @generated = sort grep { $source->field_is_generated($_) } keys %data;
    croak "find_or_insert() cannot use database-generated field(s): " . join(', ' => map { "'$_'" } @generated)
        if @generated;

    my @literal = sort grep { literal_write_value($data{$_}) } keys %data;
    croak "find_or_insert() cannot use literal SQL value(s) for field(s): " . join(', ' => map { "'$_'" } @literal)
        if @literal;

    # Only a Table has columns to ask. Any other source cannot be written
    # through at all, and _assert_insert_handle_state says so with the
    # project's own diagnostic.
    my @undefined_identity;
    if ($source->can('column')) {
        for my $field (keys %data) {
            next if defined $data{$field};
            my $column = $source->column($field) or next;
            push @undefined_identity => $field if $column->identity;
        }
    }
    @undefined_identity = sort @undefined_identity;
    croak "find_or_insert() cannot use undefined identity field(s): " . join(', ' => map { "'$_'" } @undefined_identity)
        if @undefined_identity;

    return \%data;
}

sub _prepare_find_or_insert_data {
    my $self = shift;
    my ($data) = @_;

    my $source = $self->{+SOURCE};
    my (%criteria_data, %insert_data);
    for my $field (keys %$data) {
        my $bind = {
            field => $field,
            type  => 'field',
            value => $data->{$field},
        };
        $self->_prepare_bind_item($bind, $source);
        my $value = clone_plain_data($bind->{sent_value});

        # DBI stringifies blessed bind values at execution time. Do that now so
        # a lookup hook cannot mutate the object before the later insertion.
        $value                 = "$value" if blessed($value);
        $criteria_data{$field} = $value;
        $insert_data{$field}   = $self->RAW($value);
    }

    return (\%criteria_data, \%insert_data);
}

sub _write_is_trigger_handled {
    my $self        = shift;
    my ($operation) = @_;
    my $dialect     = $self->dialect or return 0;
    return $dialect->source_write_is_trigger_handled($self->{+SOURCE}, $operation) ? 1 : 0;
}

sub _needs_implicit_refresh {
    my $self = shift;
    my (@data) = @_;

    return 0 unless $self->_write_is_trigger_handled('insert') || $self->_write_has_literal(@data);

    # Nothing here needs a key to write, only to read back. A primary-key-free
    # source returns a detached snapshot instead, which is what an explicit
    # refresh through one rejects.
    return $self->_has_pk ? 1 : 0;
}

sub _insert_and_refresh {
    my $self        = shift;
    my %params      = @_;
    my $refresh_all = delete $params{refresh_all};

    croak "Cannot refresh a row without a primary key" unless $self->_has_pk;

    my $refresh_fields = $refresh_all ? [@{$self->{+SOURCE}->fields_list_all}] : undef;
    my $write_handle   = $refresh_fields
        ? $self->_clone_private(
        FIELDS() => $refresh_fields,
        OMIT()   => undef,
        )
        : $self;

    # A write whose RETURNING data cannot describe the final stored row takes
    # the write-then-fetch path even on a RETURNING dialect. This also keeps the
    # two synchronous statements in one transaction.
    my $dialect = $self->dialect;
    return $write_handle->handle(AUTO_REFRESH() => 1)->_insert(%params)
        if $dialect->supports_returning_insert
        && $dialect->returning_reflects_write($self->{+SOURCE}, 'insert');

    if ($self->is_sync) {
        return $write_handle->_internal_txn(
            sub {
                my $row = $write_handle->_insert(%params);
                $refresh_fields ? $row->_refresh($refresh_fields) : $row->refresh;
                return $row;
            },
        );
    }

    my $row = $write_handle->_insert(%params);
    $row->{auto_refresh}   = 1;
    $row->{refresh_fields} = $refresh_fields if $refresh_fields;
    return $row;
}

sub _assert_observable_literal_primary_key {
    my $self = shift;
    my ($operation, $data, $pk_fields, $observable) = @_;

    return unless $pk_fields && ref($data) eq 'HASH';

    my @computed = grep { exists($data->{$_}) && literal_write_value($data->{$_}) } @$pk_fields;
    return unless @computed;
    return if $observable;

    croak "Cannot $operation() with database-computed primary-key value(s) for " . join(', ' => map { "'$_'" } @computed) . ': this write path cannot observe the computed key and relocate Row identity';
}

sub _source_fills_on_insert_columns {
    my $self   = shift;
    my $source = $self->{+SOURCE};
    return () unless $source->can('columns');
    return grep { $_->can('fills_on_insert') && $_->fills_on_insert } $source->columns;
}

sub _source_perl_on_update_columns {
    my $self   = shift;
    my $source = $self->{+SOURCE};
    return () unless $source->can('columns');
    return grep { $_->can('perl_on_update') && defined($_->perl_on_update) } $source->columns;
}

sub _source_mutates_on_write {
    my $self   = shift;
    my $source = $self->{+SOURCE};
    return 0 unless $source->can('mutates_on_write');
    return $source->mutates_on_write ? 1 : 0;
}

sub _non_primary_field_names {
    my $self   = shift;
    my $source = $self->{+SOURCE};
    return () unless $source->can('columns');

    my %is_pk = map { $_ => 1 } @{$self->_has_pk || []};
    return map { $_->name } grep { !$is_pk{$_->name} } $source->columns;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $data = $h->_prepare_insert_data($upsert, \%supplied)

=item $changes = $h->_prepare_upsert_conflict_update(\%supplied)

=item $changes = $h->_apply_perl_on_update_hooks(\%changes, \%supplied)

=item ($present, $value) = $h->_write_generator_result($generator, $label)

=item $data = $h->_relationship_insert_data($input)

=item @fields = $h->_insert_stored_clear(...)

=item @parts = $h->_prepare_insert_sql($data, $upsert, $conflict_update)

=item $callback = $h->_insert_fetcher(...)

=item $callback = $h->_insert_fork_finisher(...)

Prepare insert input, Perl write-generator results, SQL, cache invalidation,
and statement result handling. A write generator is called in list context;
zero results skip its field, one result supplies it, and multiple results
croak.

=item $link_data = $h->_assert_insert_handle_state($upsert, $input)

Reject source, query, and relationship state that cannot be applied
consistently to an insert. Return the frozen relationship values to add to the
insert payload, or an empty hashref for an ordinary source Handle.

=item $h->_require_supplied_identity($data, $has_pk, $upsert)

Croak before SQL when a trigger-handled write would need the database to report
a primary key it cannot report -- a missing key field, or one whose value is
literal SQL the database computes -- naming the fields the caller must supply as
plain values.

=back

=cut

sub _relationship_insert_data {
    my $self    = shift;
    my ($input) = @_;
    my $scope   = $self->{+QORM_RELATIONSHIP_SCOPE} or return {};
    my $row     = $scope->{row};
    my $link    = $scope->{link};

    my $link_name = $link->key;
    croak "Cannot insert through '$link_name': $scope->{write_error}"
        if $scope->{write_error};
    croak "Cannot insert through '$link_name': the source row is no longer in storage"
        unless $row->in_storage;

    my $state           = $row->_state;
    my $pending_raw     = $state->pending_raw_data     // {};
    my $pending_literal = $state->pending_literal_data // {};
    my $stored          = $state->stored_data          // {};
    my %out;
    for my $pair (@{$scope->{pairs}}) {
        my $local  = $pair->{local};
        my $target = $pair->{target};
        croak "Cannot insert through '$link_name': target link field '$target' is database-generated"
            if $self->{+SOURCE}->field_is_generated($target);
        croak "Cannot insert through '$link_name': field '$target' already exists in provided row data"
            if exists $input->{$target};
        croak "Cannot insert through '$link_name': source link field '$local' now has a pending value"
            if exists($pending_raw->{$local}) || exists($pending_literal->{$local});
        croak "Cannot insert through '$link_name': its frozen source value for '$local' is unavailable"
            unless exists $pair->{raw};

        my $snapshot = {$local => $pair->{raw}};
        croak "Cannot insert through '$link_name': source link field '$local' changed after follow()"
            unless $state->compare_field($local, $snapshot, $stored);
        my $raw = $pair->{raw};
        $out{$target} = defined($raw) ? $self->RAW($raw) : undef;
    }

    return \%out;
}

sub _assert_insert_handle_state {
    my $self = shift;
    my ($upsert, $input) = @_;

    my $relationship = $self->{+QORM_RELATIONSHIP_SCOPE};
    croak "Cannot upsert through a relationship Handle; use insert() for a new related row"
        if $upsert && $relationship;
    croak "Cannot " . ($upsert ? 'upsert' : 'insert') . " using a Handle with an ordinary where condition; construct a fresh source Handle"
        if defined $self->{+WHERE};
    my $criteria = $self->{+QORM_CRITERIA};
    croak "Cannot " . ($upsert ? 'upsert' : 'insert') . " using a Handle with unrelated mandatory criteria; construct a fresh source Handle"
        if $criteria && !$criteria->is_empty;
    $self->_require_writable_source($upsert ? 'upsert' : 'insert');
    croak "Cannot insert rows using a handle with data_only set"   if $self->{+DATA_ONLY};
    croak "Cannot insert rows using a handle with a limit set"     if defined $self->{+LIMIT};
    croak "Cannot insert rows using a handle with an offset set"   if defined $self->{+OFFSET};
    croak "Cannot insert rows using a handle with an order_by set" if defined $self->{+ORDER_BY};
    croak "Cannot insert rows using a handle with distinct set"    if $self->{+DISTINCT};
    return $relationship ? $self->_relationship_insert_data($input) : {};
}

sub _write_generator_result {
    my $self = shift;
    my ($generator, $label) = @_;

    croak "$label must be a coderef" unless ref($generator) eq 'CODE';
    my @results = $generator->();
    croak "$label returned more than one value" if @results > 1;
    return unless @results;
    return (1, $results[0]);
}

sub _prepare_insert_data {
    my $self = shift;
    my ($upsert, $supplied) = @_;
    my $relationship = $self->{+QORM_RELATIONSHIP_SCOPE};
    $self->_assert_insert_handle_state($upsert) unless $relationship;

    my $data;
    if (defined(my $in = $self->{+TARGET})) {
        $data = $in if ref($in) eq 'HASH';
        croak "Not sure how to insert '$in'" unless $data;
    }

    if (my $row = $self->{+ROW}) {
        croak "Cannot provide both a row and data to insert()"                              if $data;
        croak "Cannot " . ($upsert ? 'upsert' : 'insert') . " a row that is already stored" if $row->in_storage;
        croak "Row has no pending data to insert" unless $row->has_pending || $relationship;
        $data = $row->_pending_write_data // {};
    }

    $data = {} if !$data && $relationship;
    croak "No data provided to insert" unless $data;
    $data      = $self->_canonical_write_data($upsert ? 'upsert' : 'insert', $data);
    %$supplied = map { $_ => 1 } keys %$data if $supplied;

    my $source    = $self->{+SOURCE};
    my $link_data = $relationship ? $self->_assert_insert_handle_state($upsert, $data) : {};
    $data->{$_} = $link_data->{$_} for keys %$link_data;

    for my $col ($source->columns) {
        my $def = $col->perl_default;
        next unless defined $def;

        my $name = $col->name;
        next if exists $data->{$name};

        my ($present, $value) = $self->_write_generator_result($def, "perl_default for column '$name'");
        $data->{$name} = $value if $present;
    }

    delete $data->{$_} for grep { $source->field_is_generated($_) } keys %$data;
    croak "Refusing to insert an empty row" unless keys %$data;
    return $data;
}

sub _apply_perl_on_update_hooks {
    my $self = shift;
    my ($changes, $supplied) = @_;
    $supplied //= $changes;

    for my $column ($self->_source_perl_on_update_columns) {
        my $name = $column->name;
        next if exists $supplied->{$name};

        my ($present, $value) = $self->_write_generator_result(
            $column->perl_on_update,
            "perl_on_update for column '$name'",
        );
        $changes->{$name} = $value if $present;
    }

    return $changes;
}

sub _prepare_upsert_conflict_update {
    my $self       = shift;
    my ($supplied) = @_;
    my $changes    = {};
    return $self->_apply_perl_on_update_hooks($changes, $supplied);
}

sub _insert_stored_clear {
    my $self = shift;
    my ($data, $has_pk, $ret_trusted, $returning, $conflict_update) = @_;

    my %observed = map { $_ => 1 } @{$ret_trusted ? ($returning // []) : []};
    my %is_pk    = map { $_ => 1 } @{$has_pk || []};
    my %clear;

    if ($self->_source_mutates_on_write) {
        $clear{$_} = 1 for grep { !$observed{$_} } $self->_non_primary_field_names;
    }
    $clear{$_->name} = 1
        for grep { !$is_pk{$_->name} && !exists($data->{$_->name}) && !$observed{$_->name} } $self->_source_fills_on_insert_columns;
    $clear{$_} = 1
        for grep { !$is_pk{$_} && !$observed{$_} && literal_write_value($data->{$_}) } keys %$data;
    $clear{$_} = 1
        for grep { !$is_pk{$_} && !$observed{$_} && !exists($data->{$_}) } keys %{$conflict_update // {}};

    return sort keys %clear;
}

sub _prepare_insert_sql {
    my $self = shift;
    my ($data, $upsert, $conflict_update) = @_;
    my $source       = $self->{+SOURCE};
    my $dialect      = $self->dialect;
    my $builder_args = $self->_builder_args(
        no_row_identity       => 1,
        no_relationship_scope => 1,
    );
    my $fields = $builder_args->{fields};

    my $has_pk  = $self->_has_pk;
    my $has_ret = $dialect->supports_returning_insert;
    if ($has_pk && @$has_pk > 1 && !$has_ret) {
        croak "Database-Auto-Generated compound primary keys are not supported for databases that do not support 'returning on insert' functionality"
            if grep { !defined $data->{$_} } @$has_pk;
    }

    $builder_args->{insert}          = $data;
    $builder_args->{conflict_update} = $conflict_update
        if $upsert && $conflict_update && keys %$conflict_update;
    my $ret_trusted     = $dialect->returning_reflects_write($source, 'insert');
    my $trigger_handled = $self->_write_is_trigger_handled('insert');
    $self->_require_supplied_identity($data, $has_pk, $upsert) if $trigger_handled;
    $self->_assert_observable_literal_primary_key(
        ($upsert ? 'upsert' : 'insert'),
        $data,
        $has_pk,
        ($has_ret && $ret_trusted && !$trigger_handled),
    );

    if ($has_ret && $has_pk && !$trigger_handled) {
        my %seen;
        $builder_args->{returning} = [
            grep { !$seen{$_}++ } @$has_pk,
            ($ret_trusted && $self->{+AUTO_REFRESH} ? (@$fields, keys %$data, keys %{$conflict_update // {}}) : ()),
        ];
    }

    my $operation = $upsert ? 'upsert' : 'insert';
    my ($sql, $builder) = $self->_build_sql_with_builder($operation, %$builder_args);
    my $assignments       = $self->_write_assignment_fields_from_binds($sql, $source);
    my %is_pk             = map  { $_ => 1 } @{$has_pk                    || []};
    my %returned          = map  { $_ => 1 } @{$builder_args->{returning} || []};
    my @unproven          = grep { !literal_write_value($data->{$_}) && !$assignments->{$_} } keys %$data;
    my @plain_pk          = grep { defined($data->{$_})              && !literal_write_value($data->{$_}) } @{$has_pk || []};
    my $database_observed = $ret_trusted && @plain_pk && !grep { !$returned{$_} } @plain_pk;
    $self->_assert_plain_primary_key_provenance($operation, $sql, $source, $data, \@plain_pk, $database_observed);

    my %stored_clear = map { $_ => 1 } $self->_insert_stored_clear($data, $has_pk, $ret_trusted, $builder_args->{returning}, $conflict_update);
    $stored_clear{$_} = 1 for grep { !$is_pk{$_} && !($ret_trusted && $returned{$_}) } @unproven;
    my @stored_clear = sort keys %stored_clear;
    return ($sql, $builder, $builder_args, $has_pk, $ret_trusted, \@stored_clear);
}

sub _require_supplied_identity {
    my $self = shift;
    my ($data, $has_pk, $upsert) = @_;

    return unless $has_pk;

    # The write must supply a key the refresh that completes it can use. A
    # literal-SQL value is computed by the database, which is exactly what a
    # trigger-handled write cannot report back, so it is as unusable as a
    # missing one.
    my @missing = grep { !defined($data->{$_}) || literal_write_value($data->{$_}) } @$has_pk;
    return unless @missing;

    my $operation = $upsert ? 'upsert' : 'insert';
    croak "Cannot $operation() through a view without a complete primary key: this database writes a view through an INSTEAD OF trigger, and cannot report a key it generated or computed. Provide plain values for " . join(', ' => map { "'$_'" } @missing) . ", or write through the table the view selects from";
}

sub _insert_fetcher {
    my $self = shift;
    my ($data, $builder, $builder_args, $source, $has_pk, $stored_clear) = @_;
    return sub {
        my ($dbh, $sth, $res, $sql) = @_;
        my $fetched = {};
        my ($observed, $unknown) = $self->_write_observations($sql, $source, [keys %$data]);
        my $row_data;

        if ($builder_args->{returning}) {
            my $db_row = $self->_fetch_dbi($dbh, $sth, $sql, 'fetchrow_hashref');
            $fetched  = $builder->qorm_row_to_orm($self->{+SOURCE}, $db_row);
            $row_data = {%$observed, %$fetched};
        }
        elsif ($has_pk) {
            $row_data = {%$observed};
            $row_data->{$has_pk->[0]} = $self->_fetch_dbi(
                $dbh,
                $dbh,
                $sql,
                'last_insert_id',
                undef,
                undef,
                $self->{+SOURCE}->source_db_moniker,
            ) unless defined $row_data->{$has_pk->[0]};
        }
        else {
            $row_data = {%$observed};
        }

        my %is_pk = map { $_ => 1 } @{$has_pk || []};
        my %clear = map { $_ => 1 } @$stored_clear;
        $clear{$_}     = 1 for grep { !$is_pk{$_} && !exists($fetched->{$_}) } @$unknown;
        @$stored_clear = sort keys %clear;

        delete @{$row_data}{grep { literal_write_value($row_data->{$_}) } keys %$row_data};
        my $sent = 0;
        return sub { $sent++ ? () : $row_data };
    };
}

sub _insert_fork_finisher {
    my $self = shift;
    my ($sql, $data, $source, $has_pk, $returning, $stored_clear) = @_;

    my %is_pk    = map { $_ => 1 } @{$has_pk || []};
    my %returned = map { $_ => 1 } @{$returning // []};
    return sub {
        my ($relayed) = @_;
        my (undef, $unknown) = $self->_write_observations($sql, $source, [keys %$data], $relayed);
        my %clear = map { $_ => 1 } @$stored_clear;
        $clear{$_}     = 1 for grep { !$is_pk{$_} && !$returned{$_} } @$unknown;
        @$stored_clear = sort keys %clear;
        return;
    };
}

sub _insert {
    my $self            = shift;
    my %params          = @_;
    my $upsert          = delete $params{upsert};
    my $data            = delete $params{prepared_data};
    my $supplied        = delete $params{prepared_supplied};
    my $conflict_update = delete $params{prepared_conflict_update};
    unless (defined $data) {
        $supplied = {};
        $data     = $self->_prepare_insert_data($upsert, $supplied);
    }
    my $pending_clear;
    ($data, $pending_clear) = $self->_canonical_write_data_with_clear($upsert ? 'upsert' : 'insert', $data);
    $conflict_update = $self->_prepare_upsert_conflict_update($supplied)
        if $upsert && !defined $conflict_update;
    my ($sql, $builder, $builder_args, $has_pk, $ret_trusted, $stored_clear) = $self->_prepare_insert_sql($data, $upsert, $conflict_update);
    my $source = $self->{+SOURCE};
    my @row_state_args =
        $self->{+ROW}
        ? (clear_pending => 1)
        : (pending_clear => $pending_clear);
    my @fork_completion = $self->is_forked
        ? (
        on_finish => $self->_insert_fork_finisher(
            $sql,
            $data,
            $source,
            $has_pk,
            $builder_args->{returning},
            $stored_clear,
        ),
        relay_sent_values => 1,
        )
        : ();
    my $sth = $self->_make_sth(
        $sql,
        only_one     => 1,
        on_ready     => $self->_insert_fetcher($data, $builder, $builder_args, $source, $has_pk, $stored_clear),
        row_source   => $source->row_source,
        row_identity => $has_pk ? 1 : 0,
        @fork_completion,
    );

    if ($sth->DOES('DBIx::QuickORM::Role::Async')) {
        return DBIx::QuickORM::Row::Async->new(
            async      => $sth,
            row_class  => $self->_async_row_class($sth),
            row_method => '_row_insert',
            row_args   => [row => $self->{+ROW}, @row_state_args, stored_clear => $stored_clear],
        );
    }

    my $row = $self->{+CONNECTION}->_row_insert(
        scope     => $sth->row_scope,
        source    => $source,
        fetched   => $sth->next,
        row       => $self->{+ROW},
        row_class => $self->rows_as,
        @row_state_args,
        stored_clear => $stored_clear,
    );

    return $row;
}

=pod

=head1 PUBLIC METHODS

=head2 Results Fetchers

=over 4

=item $h->delete

=item $h->delete($row)

=item $h->delete($where)

If no arguments are provided the handle will delete all applicable rows.

If a row is provided it will be deleted

If a where clause is provided then all rows it would find will be deleted.

If a row or where condition are provided they will override any that are
already associated with the handle.

=item $h->update(\%CHANGES)

Apply the changes (field names and new values) to all rows matching the where condition.

Keys in C<%CHANGES> that name a database-generated column are silently dropped
before SQL generation. If filtering leaves no fields to write, C<update>
croaks with "Changes may not be empty".

A physical database field spelling is canonicalized to its ORM name before
generated-field filtering or hook precedence. Naming one field under both
spellings croaks before a hook runs or SQL is built.

A Column C<perl_on_update> generator adds its value unless C<%CHANGES>
already contains that field, including with C<undef>. It runs in list context:
no values skip the field, one supplies it including C<undef> for SQL NULL, and
multiple values croak before SQL. Plain results use the ordinary Type pipeline;
recognized literal results use the literal pipeline described below. Hooks
augment a real caller or pending change; C<update({})> remains an error.

A literal SQL change value (a scalar ref like C<\'NOW()'>) is computed by the
database. When updating a specific row its value is read back so the row's cached
state reflects it. A cached bulk update does not eagerly fetch the result; it
clears the computed field from affected Row objects so later access reads the
database. A Table marked C<mutates_on_write> applies that lazy-readback rule to
all of its non-primary-key fields after any update without a trusted database
observation. A primary-key literal is accepted only by a synchronous Row-bound
update with trusted C<RETURNING>, which observes the computed key and relocates
the Row identity. Bulk, deferred, or untrusted paths reject one before SQL.

=item $h->touch

Run an update whose initial change set is empty, allowing eligible
C<perl_on_update> generators to supply the values to write. A Row-bound Handle
also includes that Row's pending changes. C<touch> accepts no arguments and
croaks before SQL when pending data and hooks together produce no writable
values. It otherwise has the same source, Row-state, cache, transaction,
literal-readback, and execution-mode behavior as C<update>.

=item $h->update($row_obj)

Write pending changes to the row.

=item $result = $h->cas($input, \%changes)

Compare-and-set: update a single row only while a set of guard values still
match, so concurrent writers cannot clobber each other without noticing. The
update runs as one statement (C<UPDATE ... SET ... WHERE primary_key AND
guard>) and never throws when the guard simply fails to match; it returns a
L<DBIx::QuickORM::CAS::Result> whose boolean is true only when a row was
updated.

The handle must already carry either a row or a where clause, and C<$input>
supplies the other half:

=over 4

=item handle has a row

C<$input> is the guard. Pass a where hashref, an arrayref of field names, or a
single field name. Field names are guarded against the values currently stored
on the row, so the update only lands if those fields have not changed since the
row was read.

=item handle has a where clause

C<$input> is the row to update. The handle's where clause is the guard.

=back

C<\%changes> is the field/value pairs to write, and should include a new value
for at least one of the guard columns (CAS cannot work unless you set a new,
reliably unique, guard value every time the row changes). Database-generated
columns are dropped from it; if nothing is left, C<cas> croaks. If no guard
column is given a value that differs from the one being guarded against --
whether because the guard is omitted from the changes or set to the value it
already holds -- C<cas> warns, because two concurrent writers could then both
win. On a win the row object is updated in place; on a loss it is left
unchanged.

Change keys have the same canonicalization and duplicate-spelling rule as
C<update>. Pending data used by C<touch_cas> is normalized before hook
precedence as well.

For example, a simple incrementing integer is sufficient:

 my $result = $row->cas('version', {version => $row->field('version') + 1});

But on database engines with high resolution timestamps you might use:

 my $result = $row->cas('last_update', {last_update => \'CURRENT_TIMESTAMP()'});

A scalar-ref change value like this is emitted as SQL and computed by the
database; on a win the row is refreshed so its cached C<last_update> reflects the
stored value. C<cas> cannot use C<RETURNING> without losing its affected-row
count contract, so a scalar-ref primary-key change is rejected before SQL.

This is the no-throw path: a failed guard is a normal C<lost> result, but real
database errors still propagate. On an async or aside handle the result comes
back unresolved: poll C<< $result->ready >>, or just use it and any method other
than C<ready> blocks until the database answers.

Some database engines, and MySQL or MariaDB with the found-rows client flag
turned off, report the number of rows changed rather than matched. On those, a
win that sets a column to the value it already holds makes no net change and is
reported as a loss.

Eligible C<perl_on_update> generators add values to the CAS C<SET> clause but
never to its guard. They run before the statement, so they also run when the
guard ultimately loses; their side effects are not evidence of a win. An
explicit change suppresses the corresponding hook, and an accidentally empty
caller change set still croaks before hooks are considered.

=item $result = $h->touch_cas($input)

Run compare-and-set with pending Row data and eligible C<perl_on_update>
values as the assignments. On a Row-bound Handle, C<$input> is the ordinary
guard; on a where-bound Handle, it is the Row whose pending state supplies the
initial assignments. C<touch_cas> accepts exactly that one argument and croaks
before SQL if pending data and hooks together produce no writable assignment.
Hooks run before the guard outcome is known, exactly as for C<cas>.

=back

=cut

=pod

=head1 PRIVATE METHODS

=over 4

=item $callback = $h->_delete_finisher(...)

=item $sth = $h->_delete_cached_sth(...)

Build and execute cache-aware delete result handling.

=back

=cut

sub _delete_finisher {
    my $self = shift;
    my ($con, $row_scope, $source, $row, $rows, $has_ret) = @_;
    my $done = 0;
    return sub {
        return if $done++;
        my ($dbh, $sth, $res, $sql) = @_;

        if ($$rows) {
            $con->_row_delete(scope => $$row_scope, source => $source, fetched => $_) for @{$$rows};
            return;
        }
        if ($row) {
            $con->_row_delete(scope => $$row_scope, source => $source, row => $row);
            return;
        }
        if ($has_ret) {
            while (my $r = $self->_fetch_dbi($dbh, $sth, $sql, 'fetchrow_hashref')) {
                $con->_row_delete(scope => $$row_scope, source => $source, fetched => $r);
            }
            return;
        }
        confess "This error should be unreachable, please report it along with this dump:\n==== start ====\n" . debug($self) . "\n==== stop ====\n";
    };
}

sub _delete_cached_sth {
    my $self = shift;
    my ($sql, $finish, $row_scope, $rows, $row, $has_ret, $sync, $builder_args, $has_pk) = @_;

    my $sth;
    if ($has_ret || $row) {
        croak "Cannot do a forked delete without a specific row to delete"
            if $self->is_forked && !$row;
        $sth = $self->_make_sth(
            $sql,
            (($self->is_forked && $row) ? (on_finish => $finish) : (on_ready => $finish)),
            no_rows => 1,
        );
    }
    else {
        croak "Cannot maintain the row cache for a bulk delete without a specific row on a non-synchronous handle: the deleted rows must be identified, and on a database without 'returning on delete' that needs a synchronous SELECT-then-DELETE in an internal transaction, which an async, aside, or forked handle cannot run. Bind the handle to a specific row, or use a synchronous handle." unless $sync;
        $self->_internal_txn(
            sub {
                $$row_scope = $self->{+CONNECTION}->_current_row_scope;
                weaken($$row_scope);
                $self->{+CONNECTION}->_mark_row_scope_work($$row_scope);
                my $row_sql = $self->_build_sql(select => %$builder_args, fields => $has_pk);
                my ($row_sth, $row_res) = $self->_execute($self->{+CONNECTION}->dbh, $row_sql);
                $$rows = $self->_fetch_dbi($self->{+CONNECTION}->dbh, $row_sth, $row_sql, 'fetchall_arrayref', {});
                $sth   = $self->_make_sth($sql, on_ready => $finish, no_rows => 1);
                $finish->($sth->dbh, $sth->sth, undef, $sth->sql);
            },
        );
    }
    return $sth;
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $h->delete(...)

Delete the bound or selected rows and publish the confirmed result to the
statement's Row scope.

=back

=cut

sub delete {
    my $self = shift->_row_or_hashref(WHERE() => @_);

    # Process/async guards run before the identity preflight so identical
    # misuse yields identical diagnostics across update() and delete().
    my $con = $self->{+CONNECTION};
    $con->pid_and_async_check;

    $self->_require_writable_source('delete');
    croak "Cannot delete rows using a handle with data_only set" if $self->{+DATA_ONLY};
    croak "Cannot delete a row bound to a handle when its table has no primary key (no WHERE clause can be derived)"
        if $self->{+ROW} && !$self->_has_pk;
    $self->_row_identity_snapshot('delete') if $self->{+ROW};
    my $row_scope = $con->_row_scope_for_query($self);
    weaken($row_scope);

    my $sync         = $self->is_sync;
    my $source       = $self->{+SOURCE};
    my $row          = $self->{+ROW};
    my $has_pk       = $self->_has_pk;
    my $builder_args = $self->_builder_args;
    my $do_cache     = $has_pk && $con->_row_does_cache;
    my $has_ret      = $self->dialect->supports_returning_delete;
    $builder_args->{returning} = $has_pk if $do_cache && $has_ret;
    my $sql = $self->_build_sql(delete => %$builder_args);

    unless ($do_cache) {
        my $finish =
            $row
            ? sub { $con->_row_delete(scope => $row_scope, source => $source, row => $row); return }
            : undef;
        my $sth = $self->_make_sth(
            $sql,
            ($finish ? ($self->is_forked ? (on_finish => $finish) : (on_ready => $finish)) : ()),
            no_rows => 1,
        );
        $sth->set_done if $sync;
        return $sync ? () : $sth;
    }

    my $rows;
    my $finish = $self->_delete_finisher($con, \$row_scope, $source, $row, \$rows, $has_ret);
    my $sth    = $self->_delete_cached_sth($sql, $finish, \$row_scope, \$rows, $row, $has_ret, $sync, $builder_args, $has_pk);

    return $sth unless $sync;
    $finish->($sth->dbh, $sth->sth, undef, $sth->sql);
    return undef;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $context = $h->_update_context(%params)

=item @fields = $h->_write_stored_clear($pk_fields, @literal_fields)

=item $h->_assert_update_handle_state($operation)

=item $callback = $h->_update_row_handler($context)

=item $result = $h->_update_without_cache($context, $callback)

=item $callback = $h->_update_finisher($context, $row_callback, \$rows)

=item $sth = $h->_update_cached_sth($context, $callback, \$rows)

Prepare and execute update variants while keeping Row observations aligned
with the statement's scope.

=back

=cut

sub _write_stored_clear {
    my $self = shift;
    my ($pk_fields, @literal_fields) = @_;
    my %is_pk = map { $_ => 1 } @{$pk_fields || []};
    my %clear;
    my @mutating = $self->_source_mutates_on_write ? $self->_non_primary_field_names : ();

    $clear{$_} = 1 for @mutating;
    $clear{$_} = 1 for grep { !$is_pk{$_} } @literal_fields;

    return sort keys %clear;
}

sub _assert_update_handle_state {
    my $self = shift;
    my ($operation) = @_;

    $self->_require_writable_source($operation);
    croak "$operation() with data_only set is not currently supported"        if $self->{+DATA_ONLY};
    croak "$operation() with a 'limit' clause is not currently supported"     if defined $self->{+LIMIT};
    croak "$operation() with an 'offset' clause is not currently supported"   if defined $self->{+OFFSET};
    croak "$operation() with an 'order_by' clause is not currently supported" if $self->{+ORDER_BY};
    croak "$operation() with distinct set is not currently supported"         if $self->{+DISTINCT};
    croak "Cannot $operation a row bound to a handle when its table has no primary key (no WHERE clause can be derived)"
        if $self->{+ROW} && !$self->_has_pk;
    $self->_row_identity_snapshot($operation) if $self->{+ROW};
    return;
}

sub _update_context {
    my $self   = shift;
    my %params = @_;
    my $intent = $params{intent};
    confess "Unknown private update intent" unless defined($intent) && ($intent eq 'update' || $intent eq 'touch');

    my $changes = $params{changes};
    my $con     = $self->{+CONNECTION};
    $con->pid_and_async_check;
    my $row_scope = $con->_row_scope_for_query($self);
    weaken($row_scope);

    $self->_assert_update_handle_state($intent);

    my $row = $self->{+ROW};
    if ($changes && $row) {
        croak "Attempt to update row with pending changes and additional changes"
            if keys(%$changes) && $row->has_pending;
    }
    elsif ($row) {
        $changes = $row->_pending_write_data;
    }

    my ($source, $pending_clear);
    ($source, $changes, $pending_clear) = $self->_canonical_update_data($intent, $changes);
    croak "Changes may not be empty" unless keys(%$changes) || $intent eq 'touch';
    $self->_apply_perl_on_update_hooks($changes);
    croak "$intent() produced no writable values" unless keys %$changes;
    ($changes, $pending_clear) = $self->_canonical_write_data_with_clear($intent, $changes);
    my $sync              = $self->is_sync;
    my $dialect           = $self->dialect;
    my $pk_fields         = $self->_has_pk;
    my $builder_args      = $self->_builder_args;
    my $do_cache          = $pk_fields && @$pk_fields && $con->_row_does_cache;
    my @changed_pk_fields = $pk_fields         ? (grep { exists $changes->{$_} } @$pk_fields) : ();
    my $changes_pk_fields = @changed_pk_fields ? 1                                            : 0;
    my @literal_fields    = grep { literal_write_value($changes->{$_}) } keys %$changes;
    my @stored_clear      = $self->_write_stored_clear($pk_fields, @literal_fields);
    my @readback_fields   = @literal_fields;
    my $db_returning      = @readback_fields && $row && $sync && $pk_fields && @$pk_fields && $dialect->supports_returning_update && $dialect->returning_reflects_write($source, 'update');

    $self->_assert_observable_literal_primary_key($intent, $changes, $pk_fields, $db_returning);

    if ($db_returning) {
        my %seen;
        $builder_args->{returning} = [grep { !$seen{$_}++ } @$pk_fields, @readback_fields];
    }

    my ($sql, $builder) = $self->_build_sql_with_builder(update => %$builder_args, update => $changes);
    my %literal = map  { $_ => 1 } @literal_fields;
    my @plain   = grep { !$literal{$_} } keys %$changes;
    $self->_assert_plain_primary_key_provenance($intent, $sql, $source, $changes, \@changed_pk_fields, $db_returning);
    my $ctx = {
        builder_args      => $builder_args,
        builder           => $builder,
        changes           => $changes,
        changes_pk_fields => $changes_pk_fields,
        con               => $con,
        db_returning      => $db_returning,
        do_cache          => $do_cache,
        literal_fields    => \@literal_fields,
        pending_clear     => $pending_clear,
        pk_fields         => $pk_fields,
        plain             => \@plain,
        row               => $row,
        row_scope         => $row_scope,
        source            => $source,
        sql               => $sql,
        sync              => $sync,
        stored_clear      => \@stored_clear,
    };
    weaken($ctx->{row_scope});
    return $ctx;
}

sub _update_row_handler {
    my $self = shift;
    my ($ctx) = @_;

    return sub {
        my ($row, $db_row, $relayed) = @_;
        my ($old_pk, $new_pk, $fetched);
        if (blessed($row)) {
            $old_pk  = $ctx->{changes_pk_fields} ? [$row->primary_key_value_list] : undef;
            $fetched = {%{$row->stored_data}};
        }
        else {
            $old_pk  = $ctx->{changes_pk_fields} ? [map { $row->{$_} } @{$ctx->{pk_fields}}] : undef;
            $fetched = {%$row};
        }

        my ($observed, $unknown) = $self->_write_observations($ctx->{sql}, $ctx->{source}, $ctx->{plain}, $relayed);
        $fetched->{$_} = $observed->{$_} for keys %$observed;
        my $got = $db_row ? $ctx->{builder}->qorm_row_to_orm($ctx->{source}, $db_row) : {};

        if ($ctx->{db_returning}) {
            $fetched->{$_} = $got->{$_} for grep { exists $got->{$_} } @{$ctx->{pk_fields}};
        }

        if (@{$ctx->{literal_fields}}) {
            delete @{$fetched}{@{$ctx->{literal_fields}}};
            $fetched->{$_} = $got->{$_} for grep { exists $got->{$_} } @{$ctx->{literal_fields}};
        }

        my %clear = map { $_ => 1 } @{$ctx->{stored_clear}}, @$unknown;
        my @stored_clear;
        if (keys %clear) {
            for my $field (sort keys %clear) {
                if (exists $got->{$field}) { $fetched->{$field} = $got->{$field} }
                else                       { delete $fetched->{$field}; push @stored_clear => $field }
            }
        }

        $new_pk = $ctx->{changes_pk_fields} ? [map { $fetched->{$_} } @{$ctx->{pk_fields}}] : undef;
        $ctx->{con}->_row_update(
            scope           => $ctx->{row_scope},
            old_primary_key => $old_pk,
            new_primary_key => $new_pk,
            fetched         => $fetched,
            pending_clear   => $ctx->{pending_clear},
            source          => $ctx->{source},
            (blessed($row) ? (row          => $row)           : ()),
            (@stored_clear ? (stored_clear => \@stored_clear) : ()),
        );
    };
}

sub _update_without_cache {
    my $self = shift;
    my ($ctx, $handle_row) = @_;
    my $row = $ctx->{row};

    if ($row && $self->is_forked) {
        return $self->_make_sth(
            $ctx->{sql},
            on_finish         => sub { $handle_row->($row, undef, $_[0]) },
            relay_sent_values => 1,
            no_rows           => 1,
        );
    }

    if ($row && !$ctx->{sync}) {
        return $self->_make_sth(
            $ctx->{sql},
            on_ready => sub { $handle_row->($row); return },
            no_rows  => 1,
        );
    }

    my $sth = $self->_make_sth($ctx->{sql}, no_rows => 1);
    if ($row) {
        my $db_row =
              $ctx->{db_returning}
            ? $self->_fetch_dbi($sth->dbh, $sth->sth, $sth->sql, 'fetchrow_hashref')
            : undef;
        $handle_row->($row, $db_row);
        $row->refresh if @{$ctx->{literal_fields}} && $ctx->{sync} && !$ctx->{db_returning};
    }
    return $sth unless $ctx->{sync};
    return;
}

sub _update_finisher {
    my $self = shift;
    my ($ctx, $handle_row, $rows) = @_;
    my $done = 0;
    return sub {
        return if $done++;
        my ($dbh, $sth, $relayed, $sql) = @_;
        if ($$rows) {
            $handle_row->($_, undef, $relayed) for @{$$rows};
            return;
        }
        if ($ctx->{row}) {
            my $db_row =
                  $ctx->{db_returning}
                ? $self->_fetch_dbi($dbh, $sth, $sql, 'fetchrow_hashref')
                : undef;
            $handle_row->($ctx->{row}, $db_row, $relayed);
            return;
        }
        confess "This error should be unreachable, please report it along with this dump:\n==== start ====\n" . debug($self) . "\n==== stop ====\n";
    };
}

sub _update_cached_sth {
    my $self = shift;
    my ($ctx, $finish, $rows) = @_;

    my $sth;
    if ($ctx->{row}) {
        if ($self->is_forked) {
            $sth = $self->_make_sth(
                $ctx->{sql},
                on_finish         => sub { $finish->(undef, undef, $_[0]) },
                relay_sent_values => 1,
                no_rows           => 1,
            );
        }
        else {
            $sth = $self->_make_sth($ctx->{sql}, on_ready => $finish, no_rows => 1);
        }
    }
    else {
        croak "Cannot maintain the row cache for a bulk update without a specific row on a non-synchronous handle: the updated rows must be identified with a synchronous SELECT-then-UPDATE in an internal transaction, which an async, aside, or forked handle cannot run. Bind the handle to a specific row, or use a synchronous handle." unless $ctx->{sync};
        $self->_internal_txn(
            sub {
                $ctx->{row_scope} = $ctx->{con}->_current_row_scope;
                weaken($ctx->{row_scope});
                $ctx->{con}->_mark_row_scope_work($ctx->{row_scope});
                my $row_sql = $self->_build_sql(select => %{$ctx->{builder_args}}, fields => $ctx->{pk_fields});
                my ($row_sth, $row_res) = $self->_execute($self->{+CONNECTION}->dbh, $row_sql);
                my $db_rows = $self->_fetch_dbi($self->{+CONNECTION}->dbh, $row_sth, $row_sql, 'fetchall_arrayref', {});
                $$rows = [map { $ctx->{builder}->qorm_row_to_orm($ctx->{source}, $_) } @$db_rows];
                $sth   = $self->_make_sth($ctx->{sql}, on_ready => $finish, no_rows => 1);
                $finish->($sth->dbh, $sth->sth, undef, $sth->sql);
            },
        );
    }
    return $sth;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $result = $h->_update(%params)

Execute the shared update pipeline for an ordinary update or explicit touch.
The private C<intent> parameter controls only empty-input validation and never
enters the change data or SQL producer.

=back

=cut

sub _update {
    my $self       = shift;
    my %params     = @_;
    my $ctx        = $self->_update_context(%params);
    my $handle_row = $self->_update_row_handler($ctx);
    my $execute    = sub {
        return $self->_update_without_cache($ctx, $handle_row) unless $ctx->{do_cache};

        my $rows;
        my $finish = $self->_update_finisher($ctx, $handle_row, \$rows);
        my $sth    = $self->_update_cached_sth($ctx, $finish, \$rows);
        return $sth unless $ctx->{sync};
        $finish->($sth->dbh, $sth->sth, undef, $sth->sql);
        $ctx->{row}->refresh if $ctx->{row} && @{$ctx->{literal_fields}} && !$ctx->{db_returning};
        return undef;
    };

    if ($ctx->{row} && $ctx->{sync} && @{$ctx->{literal_fields}} && !$ctx->{db_returning}) {
        return $self->_internal_txn(
            sub {
                $ctx->{row_scope} = $ctx->{con}->_current_row_scope;
                weaken($ctx->{row_scope});
                return $execute->();
            },
        );
    }

    return $execute->();
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $h->update(...)

=item $h->touch

Update or touch the bound or selected rows and publish confirmed values to the
statement's Row scope.

=back

=cut

sub update {
    my $changes;
    my $self = shift->_row_or_hashref(sub { $changes = pop; $_[0] }, @_);
    return $self->_update(intent => 'update', changes => $changes);
}

sub touch {
    my $self = shift;
    croak "touch() does not accept arguments" if @_;
    return $self->_update(intent => 'touch');
}

=pod

=head1 PRIVATE METHODS

=over 4

=item ($changes, $pending_clear) = $h->_cas_changes($intent, $row, $source, $changes, $cas_state)

Select ordinary caller assignments or touch-pending assignments, apply update
hooks with the appropriate precedence, and enforce the intent's empty-change
contract. Touch intent also returns every original and canonical pending-field
spelling to clear after a win.

=item $result = $h->_cas(%params)

Execute the shared compare-and-set pipeline for an ordinary CAS or explicit
pending/hook-driven CAS touch. The private C<intent> never enters assignment
data or producer inputs.

=back

=cut

sub _cas_changes {
    my $self = shift;
    my ($intent, $row, $source, $changes, $cas_state) = @_;

    my (%clean, %supplied);
    my $pending_clear;
    if ($intent eq 'cas') {
        ($changes, $pending_clear) = $self->_canonical_write_data_with_clear($intent, $changes);
        %clean    = map { $_ => $changes->{$_} } grep { !$source->field_is_generated($_) } keys %$changes;
        %supplied = map { $_ => 1 } keys %clean;
        my %pending_fields;
        for my $pending_data ($cas_state->pending_raw_data, $cas_state->pending_literal_data) {
            $pending_fields{$_} = 1 for keys %{$pending_data // {}};
        }
        my $canonical_pending = $self->_canonical_write_data($intent, \%pending_fields);
        $supplied{$_} = 1 for keys %$canonical_pending;
        croak "cas() changes may not be empty" unless keys %clean;
    }
    else {
        my $pending = $row->_pending_write_data($cas_state);
        ($pending, $pending_clear) = $self->_canonical_write_data_with_clear($intent, $pending);
        %clean    = map { $_ => $pending->{$_} } grep { !$source->field_is_generated($_) } keys %$pending;
        %supplied = map { $_ => 1 } keys %clean;
    }

    $self->_apply_perl_on_update_hooks(\%clean, \%supplied);
    croak "$intent() produced no writable assignments" unless keys %clean;
    return (\%clean, $pending_clear);
}

sub _cas {
    my $self   = shift;
    my %params = @_;
    my $intent = $params{intent};
    confess "Unknown private CAS intent"
        unless defined($intent) && ($intent eq 'cas' || $intent eq 'touch_cas');

    my $input   = $params{input};
    my $changes = $params{changes};

    my $con = $self->{+CONNECTION};
    $con->pid_and_async_check;

    $self->_require_writable_source($intent);

    croak "cas() requires a changes hashref"
        if $intent eq 'cas' && ref($changes) ne 'HASH';
    croak "$intent() is not supported with data_only set"                  if $self->{+DATA_ONLY};
    croak "$intent() is not supported with forked handles"                 if $self->is_forked;
    croak "$intent() with a 'limit' clause is not currently supported"     if defined $self->{+LIMIT};
    croak "$intent() with an 'offset' clause is not currently supported"   if defined $self->{+OFFSET};
    croak "$intent() with an 'order_by' clause is not currently supported" if $self->{+ORDER_BY};
    croak "$intent() with distinct set is not currently supported"         if $self->{+DISTINCT};

    my $source    = $self->{+SOURCE};
    my $pk_fields = $self->_has_pk or croak "$intent() requires a source with a primary key";

    my ($row, $guard_where, $raw_fields) = $self->_cas_inputs($input, $intent);
    my $cas_state = $row->_cas_state;
    my ($clean, $pending_clear) = $self->_cas_changes($intent, $row, $source, $changes, $cas_state);
    $self->_assert_observable_literal_primary_key($intent, $clean, $pk_fields, 0);

    my %sql_params = (
        source => $source,
        where  => $guard_where,
        update => $clean,
    );
    my $builder = $self->_operation_sql_builder(\%sql_params);
    my ($criteria, $where, $guard_facts) = $self->_cas_conditions($builder, $row, $guard_where, $raw_fields);
    my @guard_fields = sort keys %$guard_facts;

    my $sql = $self->_cas_build_sql($builder, \%sql_params, $criteria, $where, $guard_facts);
    $self->_assert_plain_primary_key_provenance($intent, $sql, $source, $clean, $pk_fields, 0);

    # CAS only protects against a concurrent writer if at least one guard column
    # is given a value that differs from the one being guarded against; setting a
    # guard to the value it already has lets the same update win for two writers
    # at once, just as omitting the guard from the changes does.
    carp "$intent() changes do not advance any guard column (@guard_fields); concurrent writers could both succeed because the guard value does not change"
        if @guard_fields && !$self->_cas_guard_advances($row, $clean, $guard_facts, $sql);

    $self->_cas_warn_found_rows;

    my $sth      = $self->_make_sth($sql, no_rows => 1);
    my $resolver = $self->_cas_resolver($row, $clean, $pk_fields, \@guard_fields, $guard_facts, $sth, $pending_clear);

    require DBIx::QuickORM::CAS::Result;
    my $result = DBIx::QuickORM::CAS::Result->new(
        sth      => $sth,
        resolver => $resolver,
        row      => $row,
        changes  => $clean,
    );

    # Resolve synchronous results now so the row update lands before cas()
    # returns; async results resolve lazily on first use.
    $result->_resolve if $self->is_sync;

    return $result;
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $result = $h->cas($input, \%changes)

=item $result = $h->touch_cas($input)

Run ordinary or pending/hook-driven compare-and-set through the shared CAS
engine.

=back

=cut

sub cas {
    my $self = shift;
    my ($input, $changes) = @_;
    return $self->_cas(intent => 'cas', input => $input, changes => $changes);
}

sub touch_cas {
    my $self = shift;
    croak "touch_cas() requires exactly one guard or Row input" unless @_ == 1;
    return $self->_cas(intent => 'touch_cas', input => $_[0]);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $result = $h->_cas_for_row(%params)

Bind a row only for one C<cas> call. Unlike a general row-bound handle, this
does not materialize current-scope state while deriving an ordinary write
where clause, so CAS may use its sanctioned closest stored ancestor.

=item $sql = $h->_cas_build_sql($builder, \%params, $criteria, $where, \%guard_facts)

Add mandatory identity criteria and maintained-producer guard provenance, then
build the CAS update envelope.

=item ($row, $guard_where, $raw_fields) = $h->_cas_inputs($input, $operation)

Resolve a C<cas> call's row, hashref guard, and raw-field guard from the
handle's row-or-where state and the supplied input.

=item ($criteria, $where, $facts) = $h->_cas_conditions($builder, $row, $guard_where, $raw_fields)

Build producer-independent raw equality criteria for row identity and
field-list guards. An opaque producer-language guard remains in C<$where>.
C<$facts> contains only equality values known from a field-list guard or
proven by the selected producer.

=item $bool = $h->_cas_guard_advances($row, \%changes, \%facts, $sql)

Return true when the changes give at least one guard column a value that differs
from the one being guarded against, comparing with the field's type/affinity
comparator after bind deflation. A computed SQL value counts as advancing. Used
to decide whether C<cas> should warn that its guard never changes.

=item $val = $h->_cas_raw_stored_guard($row, $field)

Return a field-list guard's stored raw value, croaking if the row has not
fetched that field.

=item $resolver = $h->_cas_resolver($row, \%changes, $pk_fields, $guard_fields, $guard_facts, $sth, $pending_clear)

Return a coderef that reads the affected-row count from a finished statement
handle, applying the row update on a win and croaking if more than one row
matched.

=item $h->_cas_sync_row($row, \%changes, $pk_fields, $sql, $scope, $guard_facts, $pending_clear)

Apply a winning compare-and-set's database-format changes to the row object and
the cache. Non-primary-key values that the write cannot trust are cleared for
lazy re-fetch. An untouched guard equality is retained when the winning WHERE
proved its exact database-format value. An ordinary guard from a custom
producer without exact bind provenance is cleared instead of being synthesized
by another Type invocation.

=item $h->_cas_warn_found_rows

Warn if the connection reports the affected-row count unreliably (the
found-rows client flag is off), which can turn a no-net-change win into a loss.

=back

=cut

sub _cas_build_sql {
    my $self = shift;
    my ($builder, $params, $criteria, $where, $guard_facts) = @_;

    my %sql_params = (%$params, criteria => $criteria, where => $where);
    my %ordinary   = map { $_ => $guard_facts->{$_} }
        grep { $guard_facts->{$_}->{representation} eq 'ordinary' } keys %$guard_facts;
    $sql_params{_qorm_guard_observations} = \%ordinary
        if keys(%ordinary) && $builder->can('_qorm_mark_guard_equalities');
    return $self->_build_sql_with_selected_builder($builder, 'update', %sql_params);
}

sub _cas_for_row {
    my $self   = shift;
    my %params = @_;
    my $row    = $params{row};
    $self->_check_row($row);
    croak "CAS row is from a different source than this handle"
        unless $row->source == $self->{+SOURCE}->row_source;
    croak "The internal CAS handle must not already carry a row or where clause"
        if $self->{+ROW} || $self->{+WHERE};
    local $self->{+ROW} = $row;
    return $self->_cas(%params);
}

sub _cas_inputs {
    my $self = shift;
    my ($input, $operation) = @_;
    $operation //= 'cas';
    if (my $row = $self->{+ROW}) {
        my $ref = ref $input;
        return ($row, $input, undef)    if $ref eq 'HASH';
        return ($row, undef,  $input)   if $ref eq 'ARRAY';
        return ($row, undef,  [$input]) if !$ref && defined $input;
        croak "$operation() on a row handle needs a where hashref, a field-name arrayref, or a field name";
    }

    if (my $where = $self->{+WHERE}) {
        croak "$operation() on a where handle needs a row object"
            unless blessed($input) && $input->DOES('DBIx::QuickORM::Role::Row');
        $self->_check_row($input);
        return ($input, $where, undef);
    }

    croak "$operation() needs a handle with a row or a where clause";
}

sub _cas_conditions {
    my $self = shift;
    my ($builder, $row, $guard_where, $raw_fields) = @_;

    my $source     = $self->{+SOURCE}->row_source;
    my $stored     = $row->_cas_state->stored_data;
    my $pk_fields  = $source->primary_key // [];
    my %is_pk      = map { $_ => 1 } @$pk_fields;
    my $mandatory  = $self->_combined_qorm_criteria;
    my @equalities = $mandatory ? @{$mandatory->_equalities} : ();
    push @equalities => map {
        +{
            field          => $_,
            value          => $stored->{$_},
            representation => 'raw',
        }
    } @$pk_fields;

    my %facts;
    if ($raw_fields) {
        for my $field (@$raw_fields) {
            croak "cas() guard field '$field' is not a field on this source"
                unless $source->has_field($field);
            next if $is_pk{$field};

            my $value = $self->_cas_raw_stored_guard($row, $field);
            my $fact  = {
                field          => $field,
                value          => $value,
                representation => 'raw',
            };
            push @equalities => $fact;
            $facts{$field} = {%$fact};
        }
    }
    elsif (defined $guard_where) {
        my $known = $builder->qorm_analyze_guard(
            $source,
            $guard_where,
        );
        if (defined $known) {
            croak "SQL builder returned invalid CAS guard analysis '$known'"
                unless blessed($known) && $known->isa('DBIx::QuickORM::SQLBuilder::Criteria');
            for my $fact (@{$known->equalities}) {
                my $field = $fact->{field};
                next if $is_pk{$field};
                croak "SQL builder reported CAS guard field '$field' that is not a field on this source"
                    unless $source->has_field($field);
                $facts{$field} = {%$fact};
            }
        }
    }

    my $criteria = DBIx::QuickORM::SQLBuilder::Criteria->new(equalities => \@equalities);
    return ($criteria, $guard_where, \%facts);
}

sub _cas_guard_advances {
    my $self = shift;
    my ($row, $changes, $facts, $sql) = @_;

    my $data = $row->_cas_state;
    $self->_prepare_bind_item($_, $sql->{+SOURCE}) for @{$sql->{bind}};
    my $sent       = $self->_sent_values_from_binds($sql, $self->{+SOURCE});
    my $guard_sent = $self->_sent_guard_values_from_binds($sql, $self->{+SOURCE});

    for my $field (keys %$facts) {
        next unless exists $changes->{$field};

        # A computed value is resolved by the database, so it cannot be proven
        # equal to the guard value. Assume it advances.
        my $new = $changes->{$field};
        return 1 if literal_write_value($new);

        my $fact       = $facts->{$field};
        my $exact_null = $fact->{representation} eq 'ordinary' && !defined($fact->{value});
        next if $fact->{representation} ne 'raw' && !$exact_null && !exists($guard_sent->{$field});
        next unless exists $sent->{$field};
        my $old = $fact->{representation} eq 'raw' || $exact_null ? $fact->{value} : $guard_sent->{$field};
        $new = $sent->{$field};
        return 1 unless $data->compare_field($field, {$field => $old}, {$field => $new});
    }

    return 0;
}

sub _cas_raw_stored_guard {
    my $self = shift;
    my ($row, $field) = @_;

    my $stored = $row->_cas_state->stored_data;
    croak "cas() guard field '$field' was not fetched for this row"
        unless $stored && exists $stored->{$field};

    return $stored->{$field};
}

sub _cas_resolver {
    my $self = shift;
    my ($row, $changes, $pk_fields, $guard_fields, $guard_facts, $sth, $pending_clear) = @_;

    # ready() finalizes a no-row aside statement and clears its wrapper's DBI
    # handles. Retain the exact execution state before callers can poll it so a
    # later count()/won()/state resolution still inspects that statement.
    my $scope         = $sth->row_scope;
    my $dbh           = $sth->dbh;
    my $dbi_sth       = $sth->sth;
    my $execution_sql = $sth->sql;

    return sub {
        my ($sth) = @_;
        $self->{+CONNECTION}->_assert_row_scope($scope, $scope ? $scope->epoch : undef);

        # Drivers disagree on where the affected-row count lives. Most report it
        # from execute (0E0 meaning zero); DuckDB always returns 0E0 there but
        # reports the real count via rows(); DBD::Pg returns -1 from rows() on a
        # zero-row update. The true count is the larger of the two sources: a win
        # shows up as 1 in exactly one of them, a loss as 0. -1 from both means
        # the driver could not tell us.
        my $exec = $sth->result;
        my $rows = $self->_fetch_dbi($dbh, $dbi_sth, $execution_sql, 'rows');

        my $count = -1;
        for my $val ((defined($exec) ? 0 + $exec : -1), (defined($rows) ? 0 + $rows : -1)) {
            $count = $val if $val > $count;
        }
        croak "cas() matched more than one row; the guard does not identify a single row" if $count > 1;

        if ($count == 1) {
            $self->_cas_sync_row($row, $changes, $pk_fields, $execution_sql, $scope, $guard_facts, $pending_clear);
        }
        elsif ($count == 0) {
            # Some trigger paths can store rows while the statement reports
            # zero, so that count is not a confirmed loss.
            my $count_untrustworthy = $self->_write_is_trigger_handled('update');
            $count_untrustworthy ||= !$self->dialect->source_affected_count_trustworthy($self->{+SOURCE}, 'update');
            return -1 if $count_untrustworthy;

            $self->{+CONNECTION}->_row_cas_lost(
                scope  => $scope,
                row    => $row,
                fields => $guard_fields,
            );
        }

        return $count;
    };
}

sub _cas_sync_row {
    my $self = shift;
    my ($row, $changes, $pk_fields, $sql, $scope, $guard_facts, $pending_clear) = @_;
    $self->{+CONNECTION}->_assert_row_scope($scope, $scope ? $scope->epoch : undef);

    # Literal SQL write values are computed by the database. cas() recovers them
    # with a refresh, not RETURNING: RETURNING moves the affected-row count into
    # the result set, which would break cas()'s win/loss detection.
    my @literal = grep { literal_write_value($changes->{$_}) } keys %$changes;

    my $observed   = $row->_cas_state->stored_data;
    my $guard_sent = $self->_sent_guard_values_from_binds($sql, $self->{+SOURCE});
    my $changes_pk = grep { exists $changes->{$_} } @$pk_fields;
    my $fetched    = {map { $_ => $observed->{$_} } grep { exists $observed->{$_} } @$pk_fields};
    my @unknown_guards;
    for my $field (keys %$guard_facts) {
        my $fact = $guard_facts->{$field};
        if ($fact->{representation} eq 'raw' || !defined($fact->{value})) {
            $fetched->{$field} = $fact->{value};
        }
        elsif (exists $guard_sent->{$field}) {
            $fetched->{$field} = $guard_sent->{$field};
        }
        else {
            push @unknown_guards => $field;
        }
    }
    my %literal = map  { $_ => 1 } @literal;
    my @plain   = grep { !$literal{$_} } keys %$changes;
    my ($write_observed, $unknown_writes) = $self->_write_observations($sql, $self->{+SOURCE}, \@plain);
    $fetched->{$_} = $write_observed->{$_} for keys %$write_observed;

    delete @{$fetched}{@literal} if @literal;

    my %stored_clear = map { $_ => 1 } $self->_write_stored_clear($pk_fields, @literal);
    $stored_clear{$_} = 1 for grep { !exists $changes->{$_} } @unknown_guards;
    $stored_clear{$_} = 1 for @$unknown_writes;
    my @stored_clear = sort keys %stored_clear;
    for my $field (@stored_clear) {
        delete $fetched->{$field};
    }

    my $old_pk = $changes_pk ? [map { $observed->{$_} } @$pk_fields] : undef;
    my $new_pk = $changes_pk ? [map { $fetched->{$_} } @$pk_fields]  : undef;

    $self->{+CONNECTION}->_row_update(
        scope           => $scope,
        old_primary_key => $old_pk,
        new_primary_key => $new_pk,
        fetched         => $fetched,
        pending_clear   => $pending_clear // [keys %$changes],
        source          => $self->{+SOURCE},
        row             => $row,
        (@stored_clear ? (stored_clear => \@stored_clear) : ()),
    );

    $row->refresh if @literal;

    return;
}

sub _cas_warn_found_rows {
    my $self = shift;
    my $con  = $self->{+CONNECTION};

    return if $con->cas_count_reliable;

    carp "This connection reports rows changed rather than rows matched (found-rows is off); cas() may report a loss for an update that changes no values";
    return;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $sth = $h->_do_select(%params)

Build and execute a SELECT-shaped producer operation, returning a statement
handle whose C<on_ready> yields one fetched hashref per call. C<operation>
defaults to C<select>; C<builder_args> adds semantic producer parameters.

=item $row = $h->_row_from_sth($sth, \%fetched)

Materialize one fetched result using the statement's explicit Row source,
identity-completeness fact, and birth RowScope.

=item $class = $h->_async_row_class($sth)

Resolve the exact Row class an asynchronous statement will materialize.

=back

=cut

sub _do_select {
    my $self       = shift;
    my %params     = @_;
    my $operation  = delete($params{operation})    // 'select';
    my $extra_args = delete($params{builder_args}) // {};
    croak '_do_select builder_args must be a hashref'
        unless ref($extra_args) eq 'HASH';

    $self->_require_row_bound_primary_key($operation);

    my $con = $self->{+CONNECTION};
    $con->pid_and_async_check;

    my ($row_identity_cell, $row_primary_key) = $self->_row_identity_snapshot;
    my $source       = $self->{+SOURCE};
    my $builder_args = {
        %{
            $self->_builder_args(
                $row_primary_key
                ? (row_primary_key => $row_primary_key)
                : (),
            )
        },
        %$extra_args,
    };
    if ($operation eq 'select') {
        $self->_assert_select_row_materialization;
        $builder_args->{projection} = $self->_select_projection;
        if ($row_identity_cell) {
            $params{row_identity_cell} = $row_identity_cell;
            $params{row_primary_key}   = $row_primary_key;
        }
    }
    else {
        $params{row_source}   = $self->_result_row_source;
        $params{row_identity} = 0;
    }

    my ($sql, $builder) = $self->_build_sql_with_builder(
        $operation,
        %$builder_args,
    );
    return $self->_make_sth(
        $sql,
        on_ready => sub {
            my ($dbh, $sth, $res, $ready_sql) = @_;
            return sub {
                my $fetched = $self->_fetch_dbi($dbh, $sth, $ready_sql, 'fetchrow_hashref') or return undef;
                return $builder->qorm_row_to_orm($source, $fetched);
            };
        },
        %params,
    );
}

sub _row_from_sth {
    my $self = shift;
    my ($sth, $fetched) = @_;

    return $self->{+CONNECTION}->_row_select(
        scope     => $sth->row_scope,
        source    => $sth->row_source,
        detached  => $sth->row_identity ? 0 : 1,
        fetched   => $fetched,
        row       => $self->{+ROW},
        row_class => $self->rows_as,
        (
            $sth->row_identity_cell
            ? (
                row_identity_cell => $sth->row_identity_cell,
                row_primary_key   => $sth->row_primary_key,
                )
            : ()
        ),
    );
}

sub _async_row_class {
    my $self = shift;
    my ($sth) = @_;
    return ref($self->{+ROW}) if $self->{+ROW};
    return $self->rows_as;
}

=pod

=head1 PUBLIC METHODS

=head2 Results Fetchers

=over 4

=item $row = $h->one()

Return a row matching the conditions on the handle, if any. Will return undef
if there are no matching rows. Will throw an exception if the query returns
more than 1 row.

In data_only mode this will return the hashref of the returned row.

=item $row = $h->first()

Similar to one() above, but will not die if more than 1 row matches the query.

In data_only mode this will return the hashref of the returned row.

=item @rows = $h->all

Return all matching rows.

This cannot be used in async mode, use iterator() instead as it provides
mechanisms to check if the async query is ready.

In data_only mode this will return a list of hashrefs instead of blessed row
objects.

=item my $iter = $h->iterator

Returns an L<DBIx::QuickORM::Iterator> object that can be used to iterate over all rows.

    my $iter = $h->iterator;
    while (my $row = $iter->next) {
        ...;
    }

If used in data_only mode then the rows will be hashrefs instead of blessed
objects.

In Async mode the iterator will heve a C<< $iter->ready() >> method you can use
to check if the query is ready. For sync queries C<ready()> will always return
true.

=item $number = $h->count

Get the number of rows that the query would return.

The selected SQL builder must implement semantic counting. The pure
C<SQLAbstract> builder does not and croaks.

When the handle queries a join, or has the distinct flag set, this counts
C<COUNT(DISTINCT pk)> over the (primary) source's primary key so that
one-to-many joins do not inflate the count.

=item $h->iterate(sub { my $row = shift; ... })

Run the callback for each row found.

In data_only mode this will provide hashrefs instead of blessed row objects.

=back

=cut

sub one {
    my $self = shift->_row_or_hashref(WHERE() => @_);

    croak "Cannot return 'data_only' for one() with async/aside/forked" if $self->{+DATA_ONLY} && !$self->is_sync;

    my $sth = $self->_do_select(only_one => 1);

    if ($sth->DOES('DBIx::QuickORM::Role::Async')) {
        my $row = DBIx::QuickORM::Row::Async->new(
            async      => $sth,
            row_class  => $self->_async_row_class($sth),
            row_method => '_row_select',
            row_args   => [row => $self->{+ROW}],
        );
        return $row;
    }

    my $fetched = $sth->next or return undef;

    return $fetched if $self->{+DATA_ONLY};

    my $row = $self->_row_from_sth($sth, $fetched);
    return $row;
}

sub first {
    my $self = shift->_row_or_hashref(WHERE() => @_);

    croak "Cannot return 'data_only' for first() with async/aside/forked" if $self->{+DATA_ONLY} && !$self->is_sync;

    my $sth = $self->_do_select();

    if ($sth->DOES('DBIx::QuickORM::Role::Async')) {
        my $row = DBIx::QuickORM::Row::Async->new(
            async      => $sth,
            row_class  => $self->_async_row_class($sth),
            row_method => '_row_select',
            row_args   => [row => $self->{+ROW}],
        );
        return $row;
    }

    my $fetched = $sth->next or return undef;

    return $fetched if $self->{+DATA_ONLY};

    my $row = $self->_row_from_sth($sth, $fetched);
    return $row;
}

sub all {
    my $self = shift->_row_or_hashref(WHERE() => @_);

    croak "all() cannot be used asynchronously, use iterator() to get an async iterator instead"
        unless $self->is_sync;

    my $sth = $self->_do_select();

    if ($self->{+DATA_ONLY}) {
        my $builder = $self->sql_builder;
        my $rows    = $self->_fetch_dbi($sth->dbh, $sth->sth, $sth->sql, 'fetchall_arrayref', {});
        return map { $builder->qorm_row_to_orm($self->{+SOURCE}, $_) } @$rows;
    }

    my @out;
    while (my $fetched = $sth->next) {
        my $row = $self->_row_from_sth($sth, $fetched);
        push @out => $row;
    }

    return @out;
}

sub iterator {
    my $self = shift->_row_or_hashref(WHERE() => @_);

    my $sth = $self->_do_select();

    if ($self->{+DATA_ONLY}) {
        return $self->iterators_as->from_generator(
            generator => sub { $sth->next },
            ready     => sub { $sth->ready },
        );
    }

    return $self->iterators_as->from_generator(
        generator => sub {
            my $fetched = $sth->next or return;

            return $self->_row_from_sth($sth, $fetched);
        },
        ready => sub { $sth->ready },
    );
}

sub count {
    my $self = shift->_row_or_hashref(WHERE() => @_);
    croak "count() cannot be used on an async handle" unless $self->is_sync;
    my $sth = $self->_do_select(
        operation    => 'count',
        builder_args => {count_identity => $self->_count_identity},
    );
    my $row         = $sth->next or return undef;
    my $result_name = $sth->sql->{result_name} // croak 'SQL builder count envelope has no result_name';
    return $row->{$result_name};
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $identity = $h->_count_identity

Return the semantic primary-source identity used for distinct counting when
the source is a join or the handle has the distinct flag. Ordinary counts
return C<undef>. The selected producer renders the aggregate.

=back

=cut

sub _count_identity {
    my $self = shift;

    my $source = $self->{+SOURCE};
    my ($pk_source, $qualifier);
    if ($source->isa('DBIx::QuickORM::Join')) {
        my $as = $source->order->[0];
        $pk_source = $source->components->{$as}->{table};
        $qualifier = $as;
    }
    elsif ($self->{+DISTINCT}) {
        $pk_source = $source;
    }
    else {
        return undef;
    }

    return {
        source => $pk_source,
        fields => $pk_source->primary_key,
        (defined($qualifier) ? (qualifier => $qualifier) : ()),
    };
}

sub iterate {
    my $cb = pop;
    croak "The final argument to iterate must be a coderef, got '" . ($cb // '<UNDEF>') . "'" unless $cb && ref($cb) eq 'CODE';
    my $self = shift->_row_or_hashref(WHERE() => @_);
    croak "iterate() cannot be used on an async handle" unless $self->is_sync;

    my $sth = $self->_do_select();
    while (my $fetched = $sth->next) {
        if ($self->{+DATA_ONLY}) {
            $cb->($fetched);
        }
        else {
            my $row = $self->_row_from_sth($sth, $fetched);
            $cb->($row);
        }
    }

    return;
}

=pod

=head1 PRIVATE METHODS FOR RUNTIME MIXIN SELECTION

=over 4

=item $factory = $h->_qorm_plugin_factory

Return the runtime Mixin factory owned by this Handle's Connection.

=back

=cut

sub _qorm_plugin_factory { $_[0]->{+CONNECTION}->_qorm_plugin_factory }

########################
# }}} Results Fetchers #
########################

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
