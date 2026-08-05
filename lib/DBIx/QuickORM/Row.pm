package DBIx::QuickORM::Row;
use strict;
use warnings;

use Carp qw/confess croak/;
use Storable qw/dclone/;
use Scalar::Util qw/blessed reftype/;
use DBIx::QuickORM::Util qw/literal_write_value/;
use DBIx::QuickORM::Plugin::Factory ();
use DBIx::QuickORM::Type::Raw();

our $VERSION = '0.000029';

use DBIx::QuickORM::RowState qw{
    STORED
    PENDING_RAW
    PENDING_INFLATED
    PENDING_LITERAL
    DESYNC
    INFLATED
};

use Object::HashBase qw{
    +identity_cell
};

use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::Row';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Row - A single row of data backed by a source and connection.

=head1 DESCRIPTION

The concrete row class. It consumes L<DBIx::QuickORM::Role::Row>, which
supplies the higher-level operations (insert / save, primary-key helpers,
touch, link traversal); this class supplies the low-level state and field
accessors that role builds on.

Managed Rows are public facades over canonical RowIdentity cells whose mutable
state belongs to the active transaction scope. Different facade classes may
share one cell and RowState. Stored database-format values remain separate
from typed Perl values and unsaved proposals. C<DESYNC> flags fields whose
stored value changed underneath a pending edit.

=head1 SYNOPSIS

    my $name = $row->field('name');
    $row->field(name => 'New Name');
    $row->save;

    my $raw  = $row->raw_field('name');
    my $all  = $row->fields;

=head1 ATTRIBUTES

=over 4

=item identity_cell

Private L<DBIx::QuickORM::RowIdentity> shared by every facade for the same
live row lineage.

=back

=head1 PUBLIC METHODS

=over 4

=item $bool = $row->track_desync

=item $source = $row->source

=item $conn = $row->connection

=item $token = $row->row_identity

Return the opaque token shared by all facades over the same canonical Row
identity cell. Compare tokens by reference identity.

=item $class = DBIx::QuickORM::Row->P(@plugins)

=item $next = $row->P(@plugins)

Compose a generated Row subclass, or create another facade over the same
identity cell using that subclass.

=item $stored = $row->stored_data

=item $pending = $row->pending_raw_data

=item $cache = $row->pending_inflated_data

=item $literals = $row->pending_literal_data

=item $desynced = $row->desynced_data

=item $data = $row->pending_data

=item $data = $row->data

=item $detached = $row->snapshot

Return an immutable detached snapshot using the same public facade class as
the invoking Row. Calling C<snapshot> on an already detached Row returns that
same object.

=item $bool = $row->is_invalid

=item $bool = $row->is_valid

=item $bool = $row->in_storage

=item $bool = $row->is_stored

=item $bool = $row->is_desynced

=item $bool = $row->has_pending

State predicates and safe by-value inspection methods.

=back

=cut

sub track_desync { 1 }

sub source     { $_[0]->{+IDENTITY_CELL}->source }
sub connection { $_[0]->{+IDENTITY_CELL}->connection }

sub row_identity { $_[0]->{+IDENTITY_CELL}->token }

sub P {
    my $invocant = shift;
    return DBIx::QuickORM::Plugin::Factory->compose($invocant, @_);
}

sub stored_data           { my $data = $_[0]->_state_data->{+STORED};           return $_[0]->_public_map($data) }
sub pending_raw_data      { my $data = $_[0]->_state_data->{+PENDING_RAW};      return $_[0]->_public_map($data) }
sub pending_inflated_data { my $data = $_[0]->_state_data->{+PENDING_INFLATED}; return $_[0]->_public_map($data) }
sub pending_literal_data  { my $data = $_[0]->_state_data->{+PENDING_LITERAL};  return $_[0]->_public_map($data) }
sub desynced_data         { my $data = $_[0]->_state_data->{+DESYNC};           return $_[0]->_public_map($data) }
sub pending_data          { $_[0]->pending_fields }
sub data                  { $_[0]->fields }

sub snapshot {
    my $self = shift;
    return $self if $self->_detached;
    return $self->connection->_snapshot_row($self);
}

# A real boolean, based on state validity rather than the truthiness of the
# invalidation reason (which may legitimately be 0 or '').
sub is_invalid { my $state = $_[0]->_state(no_fatal => 1); $state && $state->valid ? 0 : 1 }
sub is_valid   { $_[0]->is_invalid                                                 ? 0 : 1 }

sub in_storage  { my $state = $_[0]->_state(no_fatal => 1); $state && $state->has_stored ? 1 : 0 }
sub is_stored   { $_[0]->in_storage }
sub is_desynced { my $state = $_[0]->_state_data(no_fatal => 1); $state && $state->{+DESYNC} ? 1 : 0 }

sub has_pending { my $state = $_[0]->_state(no_fatal => 1); $state ? $state->has_pending : 0 }

sub init {
    my $self = shift;
    return $self->_validate_facade;
}

sub _validate_facade {
    my $self = shift;
    my $cell = $self->{+IDENTITY_CELL};
    confess "No 'identity_cell' provided"
        unless blessed($cell) && $cell->isa('DBIx::QuickORM::RowIdentity');
    return;
}

=pod

=over 4

=item $new = $row->clone(%overrides)

Return a new, unstored row carrying this row's data minus its primary-key
fields, deep-cloned, with any C<%overrides> applied on top.

=back

=cut

sub clone {
    my $self      = shift;
    my %overrides = @_;

    # Copy the raw field view. Staging it explicitly as raw avoids both a
    # second deflation and cloning lazy inflated values that contain coderefs.
    my $data = {%{$self->raw_fields}};

    # Remove primary key fields
    delete $data->{$_} for $self->primary_key_field_list;

    my $pending_literal = $self->pending_literal_data // {};
    my %literal_fields  = map { $_ => 1 } grep { exists $pending_literal->{$_} } keys %$data;

    # Use dclone in case an untyped raw value is a reference we do not want shared.
    $data = dclone($data);

    my %literals = map { $_ => delete $data->{$_} } keys %literal_fields;

    return $self->connection->_row_clone(
        source    => $self->source,
        row_class => ref($self),
        raw       => $data,
        literals  => \%literals,
        overrides => \%overrides,
    );
}

#####################
# {{{ Sanity Checks #
#####################

=pod

=over 4

=item $row = $row->check_sync

Croak if the row is out of sync (a refresh changed stored values underneath
pending changes) and the class tracks desync (C<track_desync> is true, the
default for this class), or if the row's state predates the current
transaction stack; otherwise return the row. Use C<discard> or
C<force_sync> to resolve a desynced row.

=back

=cut

sub check_sync {
    croak <<"    EOT" if $_[0]->_state_data->{+DESYNC} && $_[0]->track_desync;

This row is out of sync, this means it was refreshed while it had pending
changes and the data retrieved from the database does not match what was in
place when the pending changes were set.

To fix such conditions you need to either use row->discard() to clear the
pending changes, or you need to call ->force_sync() to clear the desync flags
allowing you to save the row despite the discrepency.

In addition it would be a good idea to call ->refresh() to have the most up to
date data.

    EOT

    return $_[0]->_check_stale;
}

#####################
# }}} Sanity Checks #
#####################

############################
# {{{ Manipulation Methods #
############################

=pod

=over 4

=item $row = $row->force_sync

Clear the desync flags so the row can be saved despite a detected
discrepancy.

=item $row = $row->refresh

Re-fetch the row from the database (requires a stored row with a primary
key). If the row no longer exists in the database it is invalidated and
this croaks.

=item $row = $row->invalidate($reason)

Forget this row's current cached identity and state. The invalidation follows
the current transaction: commit promotes it and rollback discards it.

=item $row = $row->discard

Drop pending changes and clear desync flags.

=item $row = $row->update(\%changes)

=item $row = $row->update(%changes)

Apply changes to the pending data and save the row. Croaks when a change
names a field the row does not have, or one owned by the database (a
generated column).

Values use the same classification as C<field>. A SQL-literal-shaped value is
ambiguous here; stage it with C<literal_field> and call C<save>. A hash passed
directly to L<DBIx::QuickORM::Handle/update> still accepts SQL literal shapes;
the direct Handle write interface is intentionally separate pending a unified
provenance API.

Updating a field clears that field's desync flag, so an update is an
explicit overwrite of a conflicting value. If a B<different> field is still
desynced the save will croak; resolving the full conflict (via C<discard>,
C<force_sync>, or updating every desynced field) is required first.

With no arguments, C<update> writes existing pending changes and croaks when
there are none. An explicitly empty hashref is also invalid. Use C<touch> for
an intentional hook-driven update.

=item $row->delete

Delete the row from the database (requires a stored row with a primary
key).

=item $result = $row->cas($input, \%changes)

Compare-and-set this row: write the changes only while a set of guard values
still match, so a concurrent writer cannot overwrite it unnoticed. C<$input> is
the guard: a where hashref, an arrayref of field names, or a single field name
(field names are checked against the row's currently stored values). Returns a
L<DBIx::QuickORM::CAS::Result> that is true only when the row was updated; a
failed guard is a normal C<lost> result, not an exception. C<\%changes> should
set a new value for at least one guard column (C<cas> warns otherwise), for
example:

 my $result = $row->cas('version', {version => $row->field('version') + 1});

See the C<cas> method in L<DBIx::QuickORM::Handle> for the full description.

=item $result = $row->touch_cas($input)

Compare-and-set using this Row's pending values plus eligible update hooks as
the assignments. C<$input> has the same guard forms as C<cas>. Exactly one
guard argument is required; use ordinary C<cas> when supplying an explicit
changes hashref.

A Row class accessor named C<touch_cas> masks this native method. Prefer an
C<autoname> alias for a same-named field or relationship accessor. If the
accessor must keep its name, call the native operation as
C<< $row->DBIx::QuickORM::Row::touch_cas($input) >>.

=back

=cut

sub force_sync {
    my $self = shift;
    $self->_assert_mutable;
    delete $self->_state_data->{+DESYNC};
    return $self;
}

# Fetch new data from the db
sub refresh {
    my $self = shift;
    return $self->_refresh;
}

sub invalidate {
    my $self = shift;
    my ($reason) = @_;
    $self->_assert_mutable;
    $self->connection->_row_invalidate(source => $self->source, row => $self, reason => $reason);
    return $self;
}

# Remove pending changes (and clear desync)
sub discard {
    my $self = shift;
    $self->_assert_mutable;

    $self->_state->clear_pending;

    return $self;
}

sub delete {
    my $self = shift;
    $self->_assert_mutable;
    return $self->_stored_handle->delete;
}

sub cas {
    my $self = shift;
    my ($input, $changes) = @_;
    $self->_assert_mutable;
    $self->check_pk;
    $self->_cas_state;
    return $self->connection->_new_handle($self->source)->_cas_for_row(
        intent  => 'cas',
        row     => $self,
        input   => $input,
        changes => $changes,
    );
}

sub touch_cas {
    my $self = shift;
    croak "touch_cas() requires exactly one guard input" unless @_ == 1;
    $self->_assert_mutable;
    $self->check_pk;
    $self->_cas_state;
    return $self->connection->_new_handle($self->source)->_cas_for_row(
        intent => 'touch_cas',
        row    => $self,
        input  => $_[0],
    );
}

sub update {
    my $self = shift;
    $self->_assert_mutable;

    unless (@_) {
        croak "Changes may not be empty" unless $self->has_pending;
        $self->save;
        return $self;
    }

    my $changes;
    if (@_ == 1) {
        ($changes) = @_;
    }
    else {
        $changes = {@_};
    }

    croak "Changes must be a hashref or key/value list" unless ref($changes) eq 'HASH';
    croak "Changes may not be empty"                    unless keys %$changes;

    $self->check_pk;

    my $source = $self->source;
    my %canonical_fields;
    for my $name (sort keys %$changes) {
        croak "This row does not have a '$name' field" unless $source->has_field($name);
        my $field = $source->field_orm_name($name);
        if (exists $canonical_fields{$field}) {
            croak "update() names field '$field' twice, as '$canonical_fields{$field}' and as '$name'";
        }
        $canonical_fields{$field} = $name;

        croak "Cannot set field '$field': it is a database-generated column"
            if $source->field_is_generated($field);
    }

    $self->_check_stale;

    # Validate desync BEFORE staging so that a croak never leaves
    # the update's changes armed in pending state. The fields being
    # updated are allowed to be desynced (they are about to be
    # overwritten), but any *other* desynced field is an error.
    if ($self->track_desync) {
        if (my $desync = $self->_state_data->{+DESYNC}) {
            my %remaining = %$desync;
            delete $remaining{$_} for keys %canonical_fields;
            croak <<"    EOT" if keys %remaining;

This row is out of sync, this means it was refreshed while it had pending
changes and the data retrieved from the database does not match what was in
place when the pending changes were set.

To fix such conditions you need to either use row->discard() to clear the
pending changes, or you need to call ->force_sync() to clear the desync flags
allowing you to save the row despite the discrepency.

In addition it would be a good idea to call ->refresh() to have the most up to
date data.

    EOT
        }
    }

    $self->_stage_fields($changes, 'auto');

    $self->save();
    return $self;
}

############################
# }}} Manipulation Methods #
############################

#####################
# {{{ Field methods #
#####################

=pod

=over 4

=item $val = $row->field($name)

=item $row->field($name => $value)

=item $val = $row->inflated_field($name)

=item $row->inflated_field($name => $value)

=item $val = $row->raw_field($name)

=item $row->raw_field($name => $raw_value)

=item $literal = $row->literal_field($name)

=item $row->literal_field($name => $sql)

=item $row->literal_field($name => $sql, @binds)

=item $row->literal_field($name => $builder->literal(...))

Get (or, with a value, set) a single field. C<field> classifies a typed input
before staging it and returns the inflated value. C<inflated_field> and
C<raw_field> explicitly state the representation being set. C<literal_field>
marks its plain string or scalar-reference argument as SQL to be emitted by
the database; optional bind values produce the usual C<[\'sql ?', @binds]>
literal form. Builders with the structured-literal extension can instead
provide their immutable literal-expression value, which already contains its
binds. Reading C<literal_field> returns only a currently pending literal.

Blessed typed values are treated as inflated. Other typed values are
classified by the type's C<qorm_value_type> method. If the type cannot tell
whether a value is raw or inflated, C<field> croaks and asks the caller to use
C<raw_field> or C<inflated_field>. Values shaped like SQL literals are also
ambiguous through C<field> and must use C<literal_field> (or an explicit data
accessor when that shape is intended as data). Untyped values are raw.

Setting a field stages the change against the current transaction (when one
is open), so rolling back that transaction or savepoint discards the staged
change.

Setting a field whose column is database-generated (C<GENERATED ALWAYS>,
stored or virtual) croaks: the database owns the value, so the ORM refuses to
stage a write that would be rejected at C<INSERT> / C<UPDATE> time. Reads are
unaffected.

=item $hash = $row->fields

=item $hash = $row->raw_fields

=item $val = $row->stored_field($name)

=item $val = $row->pending_field($name)

=item $val = $row->raw_stored_field($name)

=item $val = $row->raw_pending_field($name)

=item $hash = $row->stored_fields

=item $hash = $row->pending_fields

=item $hash = $row->raw_stored_fields

=item $hash = $row->raw_pending_fields

The various field views: C<fields> merges pending over stored; the
C<stored_*> / C<pending_*> variants read only that view, and the C<raw_*>
variants return deflated values instead of inflated ones.

For a partially-fetched row the hash-returning variants (C<fields>,
C<raw_fields>, C<stored_fields>, etc.) return only the fields already present
in their view. C<field($name)> and C<raw_field($name)> fetch a missing stored
field from the database on demand. The stored-only and pending-only accessors
inspect their current view without fetching.

=item $bool = $row->field_is_desynced($name)

True if the named field is marked out of sync.

=back

=cut

sub field          { my $self = shift; $self->_field(inflated => auto     => @_) }
sub inflated_field { my $self = shift; $self->_field(inflated => inflated => @_) }
sub raw_field      { my $self = shift; $self->_field(raw      => raw      => @_) }

sub literal_field {
    my $self = shift;
    return $self->_field(literal => literal => @_) if @_ == 1;

    croak "Must specify a field name and SQL literal" unless @_ >= 2;
    my ($field, $sql, @binds) = @_;
    if (blessed($sql) && $sql->isa('DBIx::QuickORM::SQLBuilder::LiteralExpression')) {
        croak "A structured SQL literal expression already contains its binds"
            if @binds;
        return $self->_field(literal => literal => $field => $sql);
    }
    croak "SQL literal for field '$field' must be a string or scalar reference"
        unless defined $sql;

    my $ref;
    if (ref $sql) {
        croak "SQL literal for field '$field' must be a string or scalar reference"
            unless (reftype($sql) // '') eq 'SCALAR';
        $ref = $sql;
    }
    else {
        my $text = "$sql";
        $ref = \$text;
    }

    my $literal = @binds ? [$ref, @binds] : $ref;
    return $self->_field(literal => literal => $field => $literal);
}

sub fields     { my $d = $_[0]->_state_data; $_[0]->_fields(field     => $d->{+PENDING_LITERAL}, $d->{+PENDING_RAW}, $d->{+STORED}) }
sub raw_fields { my $d = $_[0]->_state_data; $_[0]->_fields(raw_field => $d->{+PENDING_LITERAL}, $d->{+PENDING_RAW}, $d->{+STORED}) }

sub stored_field {
    my $self = shift;
    my ($field) = @_;
    return $self->_stored_inflated_field($self->_state_data->{+STORED}, $field);
}

sub pending_field {
    my $self    = shift;
    my ($field) = @_;
    my $data    = $self->_state_data;
    return $data->{+PENDING_LITERAL}->{$field} if $data->{+PENDING_LITERAL} && exists $data->{+PENDING_LITERAL}->{$field};
    return $self->_pending_inflated_field($field);
}

sub raw_stored_field {
    my $self = shift;
    my ($field) = @_;
    return $self->_raw_from($self->_state_data->{+STORED}, $field);
}

sub raw_pending_field {
    my $self    = shift;
    my ($field) = @_;
    my $data    = $self->_state_data;
    return $data->{+PENDING_LITERAL}->{$field} if $data->{+PENDING_LITERAL} && exists $data->{+PENDING_LITERAL}->{$field};
    return $self->_raw_from($data->{+PENDING_RAW}, $field);
}

sub stored_fields      { my $d = $_[0]->_state_data; $_[0]->_fields(stored_field      => $d->{+STORED}) }
sub pending_fields     { my $d = $_[0]->_state_data; $_[0]->_fields(pending_field     => $d->{+PENDING_LITERAL}, $d->{+PENDING_RAW}) }
sub raw_stored_fields  { my $d = $_[0]->_state_data; $_[0]->_fields(raw_stored_field  => $d->{+STORED}) }
sub raw_pending_fields { my $d = $_[0]->_state_data; $_[0]->_fields(raw_pending_field => $d->{+PENDING_LITERAL}, $d->{+PENDING_RAW}) }

sub field_is_desynced {
    my $self = shift;
    my ($field) = @_;

    croak "You must specify a field name" unless @_;

    my $desync = $self->_state_data->{+DESYNC} or return 0;
    return $desync->{$field} // 0;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $handle = $row->_stored_handle

Assert the row is mutable and current, has a primary key, and is stored, then
return a handle bound to it. Shared preamble for C<refresh> / C<delete> /
C<cas>.

=item $row = $row->_refresh($fields)

Refresh through the ordinary stored-Row path, optionally replacing the
selection with an internal arrayref of fields. Explicit insert/upsert refresh
uses the complete source field list even when normal reads omit columns.

=item $state = $row->_state(%params)

=item $data = $row->_state_data(%params)

Resolve the current managed state or detached snapshot state.

=item $state = $row->_cas_state

Return the closest materialized stored observation used by compare-and-set.

=item $copy = $row->_public_map($map)

Return a shallow copy for public inspection.

=item $row = $row->_assert_mutable

Reject writes through detached snapshots.

=item $lineage = $row->_lineage

=item $bool = $row->_detached

Return the managed lineage or report whether this is a detached snapshot.

=item $row = $row->_check_stale

Croak when a transaction is open but this row's state predates the current
transaction stack; such a row must be refreshed before changes are staged.

=item $val = $row->_field($view, $setter_kind, $name)

=item $row->_field($view, $setter_kind, $name => $value)

Shared getter/setter behind the single-field accessors. It stages an optional
value with the requested provenance, then resolves pending literal, pending
raw/inflated, and stored raw/inflated data in that order. When an on-demand
fetch finds the row gone from the database, the row is invalidated and this
croaks.

=item $hash = $row->_fields($accessor, @data_hashes)

Build a field-name to value hash from the given data hashes using
C<$accessor>, earlier hashes winning.

=item $row->_stage_fields(\%changes, $kind)

Validate, classify, and atomically stage fields as C<auto>, C<raw>,
C<inflated>, or C<literal>. A staged raw value is always authoritative;
pending inflated values are disposable caches.

=item $kind = $row->_value_kind($field, $value, $requested_kind)

Resolve an automatic assignment to C<raw> or C<inflated>, or return an
explicit requested representation unchanged.

=item $data = $row->_pending_write_data($state)

Return pending values in write form, optionally from an already-selected
RowState. Supplying the state lets CAS preserve its closest-materialized-state
rule without creating a newer transaction frame.

Return pending data in the shape consumed by the SQL layer. Raw values are
wrapped in L<DBIx::QuickORM::Type::Raw> so the SQL bind path does not deflate them a
second time; literal values pass through unchanged.

=item $val = $row->_pending_inflated_field($name)

Return or lazily build the inflated cache entry corresponding to a pending
raw value.

=item $val = $row->_stored_inflated_field($from, $name)

Return the inflated value of C<$name> from stored data, using the RowState's
field-local cache.

=item $val = $row->_raw_from($from, $name)

Return an already-raw value unchanged.

=back

=cut

sub _state {
    my $self   = shift;
    my %params = @_;
    return $self->{+IDENTITY_CELL}->detached_state if $self->_detached;

    my $source = $self->source;
    if ($source->retired_reason) {
        return undef if $params{no_fatal};
        $source->_assert_source_active;
    }

    my $connection = $self->connection;
    return undef if !$connection && $params{no_fatal};
    croak "This row's connection is no longer available" unless $connection;
    my $state = $connection->_row_state(row => $self, %params);
    return undef if !$state && $params{no_fatal};
    croak "This row has no state in the current connection epoch" unless $state;
    return undef if !$state->valid && $params{no_fatal};
    croak "This row is invalid (Reason: " . $state->invalid . ")" unless $state->valid;
    return $state;
}

sub _state_data {
    my $self   = shift;
    my %params = @_;
    return $self->_state(%params);
}

sub _cas_state {
    my $self = shift;
    return $self->connection->_row_cas_state(row => $self);
}

sub _public_map {
    my $self = shift;
    my ($map) = @_;
    return undef unless $map;
    return {%$map};
}

sub _assert_mutable {
    my $self = shift;
    croak "Detached row snapshots are immutable" if $self->_detached;
    return $self;
}

sub _identity_cell { $_[0]->{+IDENTITY_CELL} }
sub _lineage       { $_[0]->{+IDENTITY_CELL}->lineage }
sub _detached      { $_[0]->{+IDENTITY_CELL}->detached }

sub _stored_handle {
    my $self = shift;
    $self->_assert_mutable;
    $self->_check_stale;
    $self->check_pk;
    croak "This row is not in the database yet" unless $self->is_stored;
    return $self->connection->_new_handle($self);
}

sub _refresh {
    my $self = shift;
    my ($fields) = @_;

    my $handle = $self->_stored_handle;
    $handle = $handle->fields($fields) if $fields;
    my $row = $handle->one;
    return $row if $row;

    $self->connection->_row_invalidate(source => $self->source, row => $self, reason => "row no longer exists in the database");
    croak "Cannot refresh: this row no longer exists in the database";
}

sub _check_stale {
    my $self = shift;
    $self->_state;
    return $self;
}

sub _field {
    my $self = shift;
    my $view = shift;
    my $kind = shift;
    croak "Must specify a field name" unless @_;
    my $field = shift;
    croak "Must specify a field name" unless defined $field && length $field;

    croak "This row does not have a '$field' field" unless $self->has_field($field);

    # has_field accepts either spelling, so both must resolve to the same slot.
    # Canonicalizing here rather than after staging keeps a read through a
    # physical database name from missing its own pending value.
    $field = $self->source->field_orm_name($field);

    my $row_data = $self->_state_data;

    if (@_) {
        $self->_assert_mutable;
        croak "Cannot set field '$field': it is a database-generated column"
            if $self->source->field_is_generated($field);

        $self->check_pk if $row_data->{+STORED};    # We can set a field if the row has not been inserted yet, or if it has a pk
        $self->_check_stale;

        croak "Too many values provided for field '$field'" unless @_ == 1;
        $self->_stage_fields({$field => shift}, $kind);
        $row_data = $self->_state_data;
    }

    my $literal = $row_data->{+PENDING_LITERAL};
    return $literal->{$field} if $literal && exists $literal->{$field};
    return undef              if $view eq 'literal';

    my $raw = $row_data->{+PENDING_RAW};
    if ($raw && exists $raw->{$field}) {
        return $raw->{$field} if $view eq 'raw';
        return $self->_pending_inflated_field($field);
    }

    if (my $st = $row_data->{+STORED}) {
        unless (exists $st->{$field}) {
            return undef if $self->_detached;

            my $data = $self->connection->_new_handle($self->source, fields => [$field])->_with_equality_criteria(
                $self->primary_key_hashref,
                fields         => [$self->primary_key_field_list],
                representation => 'raw',
            )->data_only->one;

            unless ($data) {
                $self->connection->_row_invalidate(source => $self->source, row => $self, reason => "row no longer exists in the database");
                croak "Cannot fetch field '$field': this row no longer exists in the database";
            }

            $self->_state->observe(stored => {$field => $data->{$field}});
            $row_data = $self->_state_data;
            $st       = $row_data->{+STORED};
        }

        return $st->{$field} if $view eq 'raw';
        return $self->_stored_inflated_field($st, $field);
    }

    return undef;
}

sub _fields {
    my $self = shift;
    my $meth = shift;

    my %out;
    for my $hr (@_) {
        next unless $hr;

        for my $field (keys %$hr) {
            # An exists check, not //=, so a pending undef (staged NULL) is
            # not masked by a defined stored value.
            next if exists $out{$field};
            $out{$field} = $self->$meth($field);
        }
    }

    return \%out;
}

sub _stage_fields {
    my $self = shift;
    my ($changes, $kind) = @_;

    croak "Changes must be a hashref" unless ref($changes) eq 'HASH';
    croak "Unknown field value representation '$kind'"
        unless $kind eq 'auto' || $kind eq 'raw' || $kind eq 'inflated' || $kind eq 'literal';
    return $self unless keys %$changes;

    my $source = $self->source;
    my (%raw, %inflated, %literal);
    my %spelling;

    for my $name (sort keys %$changes) {
        croak "This row does not have a '$name' field" unless $source->has_field($name);
        my $field = $source->field_orm_name($name);
        if (exists $spelling{$field}) {
            my $prior = $spelling{$field};
            croak "Row setter names field '$field' twice, as '$prior' and as '$name'";
        }
        $spelling{$field} = $name;

        croak "Cannot set field '$field': it is a database-generated column"
            if $source->field_is_generated($field);

        my $value = $changes->{$name};
        my $value_kind =
            !defined($value) && $kind ne 'literal'
            ? 'raw'
            : $self->_value_kind($field, $value, $kind);

        if ($value_kind eq 'literal') {
            croak "Invalid SQL literal for field '$field'" unless literal_write_value($value);
            $literal{$field} = $value;
        }
        elsif ($value_kind eq 'raw') {
            # Pending raw state holds the plain database-form value, never a
            # raw-value wrapper; the write path re-wraps at the Handle
            # boundary.
            $value = $$value if blessed($value) && $value->isa('DBIx::QuickORM::Type::Raw');
            $raw{$field} = $value;
        }
        else {
            $inflated{$field} = $value;
            $raw{$field}      = $self->_deflate_value($field, $value);
        }
    }

    my $state = $self->_state;
    for my $field (keys %raw) {
        if (exists $inflated{$field}) { $state->stage_inflated($field, $raw{$field}, $inflated{$field}) }
        else                          { $state->stage_raw($field, $raw{$field}) }
    }
    $state->stage_literal($_, $literal{$_}) for keys %literal;

    return $self;
}

sub _value_kind {
    my $self = shift;
    my ($field, $value, $kind) = @_;

    return $kind unless $kind eq 'auto';

    if (defined($value) && !blessed($value) && literal_write_value($value)) {
        croak "Cannot tell whether value for field '$field' is data or a SQL literal; use ->literal_field('$field' => \$sql), ->raw_field('$field' => \$value), or ->inflated_field('$field' => \$value) to specify its representation";
    }

    # A raw-value wrapper is already in database form regardless of whether
    # the field has a type. This must precede the untyped shortcut below, or
    # the wrapper object itself would be staged as data on an untyped field
    # and reach the database as a stringified reference.
    return 'raw' if blessed($value) && $value->isa('DBIx::QuickORM::Type::Raw');

    my $type = $self->source->field_type($field) or return 'raw';
    return 'raw' unless defined $value;
    return 'inflated' if blessed $value;

    my $value_kind = $self->_invoke_type_method($type, 'qorm_value_type', $field, $value);
    croak "Cannot tell whether value for typed field '$field' is raw or inflated; use ->raw_field('$field' => \$value) or ->inflated_field('$field' => \$value) to specify its representation"
        unless defined($value_kind) && ($value_kind eq 'raw' || $value_kind eq 'inflated');

    return $value_kind;
}

sub _pending_write_data {
    my $self = shift;
    my ($data) = @_;
    $data //= $self->_state_data;
    my %out = %{$data->{+PENDING_LITERAL} // {}};

    # The idempotent constructor: an already-wrapped value must not gain a
    # second wrapper, which would survive one deflation and reach the
    # database as a stringified reference.
    my $raw = $data->{+PENDING_RAW} // {};
    $out{$_} = DBIx::QuickORM::Type::Raw::raw($raw->{$_}) for keys %$raw;
    return \%out;
}

sub _deflate_value {
    my $self = shift;
    my ($field, $value) = @_;

    return $self->_invoke_type_method($value, 'qorm_deflate', $field, $value)
        if blessed($value) && $value->can('qorm_deflate');

    my $type = $self->source->field_type($field) or return $value;
    return $self->_invoke_type_method($type, 'qorm_deflate', $field, $value);
}

sub _pending_inflated_field {
    my $self = shift;
    my ($field) = @_;

    croak "This row does not have a '$field' field" unless $self->has_field($field);

    my $data     = $self->_state_data;
    my $raw      = $data->{+PENDING_RAW};
    my $inflated = $data->{+PENDING_INFLATED};
    return $inflated->{$field} if $inflated && exists $inflated->{$field};
    return undef unless $raw && exists $raw->{$field};

    my $value = $raw->{$field};
    my $type  = $self->source->field_type($field) or return $value;
    $value = $self->_invoke_type_method($type, 'qorm_inflate', $field, $value);

    $inflated           = $data->{+PENDING_INFLATED} //= {};
    $inflated->{$field} = $value;
    return $value;
}

sub _stored_inflated_field {
    my $self = shift;
    my ($from, $field) = @_;

    croak "This row does not have a '$field' field" unless $self->has_field($field);

    return undef unless $from;
    return undef unless exists $from->{$field};

    my $val = $from->{$field};

    my $type = $self->source->field_type($field) or return $val;
    my $data = $self->_state_data;

    my $inflated = $data->{+INFLATED} //= {};
    return $inflated->{$field} if exists $inflated->{$field};

    my $value = $self->_invoke_type_method($type, 'qorm_inflate', $field, $val);
    $inflated->{$field} = $value;
    return $value;
}

sub _raw_from {
    my $self = shift;
    my ($from, $field) = @_;

    croak "This row does not have a '$field' field" unless $self->has_field($field);

    return undef unless $from;
    return undef unless exists $from->{$field};
    return $from->{$field};
}

#####################
# }}} Field methods #
#####################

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
