package DBIx::QuickORM::Connection::Rows;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/carp croak/;
use Scalar::Util qw/blessed weaken/;
use Storable qw/dclone/;

use DBIx::QuickORM::Plugin::Factory ();
use DBIx::QuickORM::RowIdentity;
use DBIx::QuickORM::RowState qw/STORED/;
use DBIx::QuickORM::Util qw/load_class_for_method valid_raw_primary_key/;

use Object::HashBase qw{
    +connection
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Connection::Rows - Internal Row identity and facade materialization.

=head1 DESCRIPTION

This connection-owned helper resolves canonical managed RowIdentity cells,
constructs public facades and detached snapshots, and applies database
observations to the RowState owned by a RowScope. Identity, caching, and
transaction state remain in RowScope; this class owns no second cache or state
stack.

=head1 SYNOPSIS

    my $rows = DBIx::QuickORM::Connection::Rows->new(
        connection => $connection,
    );

    my $row = $rows->select(
        scope   => $scope,
        source  => $source,
        fetched => \%raw,
    );

=head1 ATTRIBUTES

=over 4

=item connection

Weak reference to the owning L<DBIx::QuickORM::Connection>.

=back

=head1 PUBLIC METHODS

=over 4

=item $rows->init

Validates and weakens the connection reference.

=cut

sub init {
    my $self       = shift;
    my $connection = $self->{+CONNECTION};
    croak "'connection' must be a DBIx::QuickORM::Connection instance"
        unless blessed($connection) && $connection->isa('DBIx::QuickORM::Connection');
    weaken($self->{+CONNECTION});
    return;
}

=pod

=item $bool = $rows->does_cache

Returns the immutable cache policy of the current RowScope.

=cut

sub does_cache {
    my $self = shift;
    return $self->{+CONNECTION}->_current_row_scope->cache;
}

=pod

=item $row = $rows->cache_lookup($source, \@raw_primary_key, $scope)

Returns a facade of the requested class over an adequate cached identity
without issuing SQL. Root-transaction state must already be materialized;
savepoint and joined scopes may inherit safe ancestor state lazily.

=cut

sub cache_lookup {
    my $self = shift;
    my ($source, $primary_key, $scope, $row_class) = @_;
    $scope //= $self->{+CONNECTION}->_current_row_scope;
    return undef unless $scope->cache;

    my $cell  = $scope->lookup_identity($source, $primary_key) or return undef;
    my $state = $scope->state_for($cell);
    return $self->_new_facade($row_class // $self->_row_class($source), $cell)
        if $state && $state->valid && $state->has_stored;
    return undef unless $scope->parent;
    return undef if $scope->kind eq 'root';
    $state = $scope->inherit_state($cell, $cell->lineage);
    return $self->_new_facade($row_class // $self->_row_class($source), $cell)
        if $state && $state->valid && $state->has_stored;
    return undef;
}

=pod

=item $row = $rows->vivify(%params)

Constructs an identity-less managed operation row, stages supplied values, and
deduplicates it if those values produce a complete raw primary key.

=cut

sub vivify {
    my $self   = shift;
    my %params = @_;
    my ($scope, $source, $fetched, $row) = $self->_normalize(\%params, fetched => 1);

    if ($row) {
        $self->_warn_vivify_discard($source, $fetched, $row);
        return $row;
    }

    my $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
    my $new   = $self->_new_managed($scope, $source, $state, $params{row_class}, 0);
    $new->_stage_fields($fetched, 'auto') if keys %$fetched;

    my $primary_key = $self->_primary_key_from_data($source, $new->raw_fields);
    unless ($primary_key) {
        DBIx::QuickORM::Plugin::Factory->run_lifecycle($new, init => undef);
        return $new;
    }

    if (my $cell = $scope->lookup_identity($source, $primary_key)) {
        my $existing = $self->_new_facade(ref($new), $cell);
        $self->_warn_vivify_discard($source, $fetched, $existing);
        return $existing;
    }

    DBIx::QuickORM::Plugin::Factory->run_lifecycle($new, init => undef);
    $scope->register_identity($source, $primary_key, $new->_identity_cell);
    return $new;
}

=pod

=item $row = $rows->clone_row(%params)

Construct an identity-less managed Row from copied raw, literal, and override
values. Mixin initialization runs only after every copied value is staged.

=cut

sub clone_row {
    my $self   = shift;
    my %params = @_;
    my ($scope, $source) = $self->_normalize(\%params, fetched => 1);
    my $raw       = $params{raw}       // {};
    my $literals  = $params{literals}  // {};
    my $overrides = $params{overrides} // {};

    croak "'raw' must be a hashref"       unless ref($raw) eq 'HASH';
    croak "'literals' must be a hashref"  unless ref($literals) eq 'HASH';
    croak "'overrides' must be a hashref" unless ref($overrides) eq 'HASH';

    my $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
    my $row   = $self->_new_managed($scope, $source, $state, $params{row_class}, 0);
    $row->_stage_fields($raw,       'raw')     if keys %$raw;
    $row->_stage_fields($literals,  'literal') if keys %$literals;
    $row->_stage_fields($overrides, 'auto')    if keys %$overrides;
    DBIx::QuickORM::Plugin::Factory->run_lifecycle($row, init => undef);
    return $row;
}

=pod

=item $row = $rows->select(%params)

Materializes fetched raw data into the query's RowScope. A complete primary
key produces a managed identity cell and public facade; other table results
are immutable detached snapshots. When the query is bound to an established
Row, its canonical primary key completes a known partial projection without
retaining unrelated fields omitted by that projection.

=cut

sub select {
    my $self   = shift;
    my %params = @_;
    my ($scope, $source, $fetched, $row) = $self->_normalize(\%params);

    my $row_class = $params{row_class} // $self->_row_class($source);
    return $self->_new_detached($source, $fetched, row_class => $row_class)
        if $params{detached};

    if ($source->isa('DBIx::QuickORM::Join')) {
        my $joined = bless(
            {
                connection => $self->{+CONNECTION},
                source     => $source,
                fetched    => $fetched,
                scope      => $scope,
            },
            $row_class,
        );
        $joined->init;
        DBIx::QuickORM::Plugin::Factory->run_lifecycle($joined, init => undef);
        return $joined;
    }

    my ($cell, $primary_key, $run_lifecycle);
    if ($row) {
        my $snapshot_cell = $params{row_identity_cell};
        my $snapshot_key  = $params{row_primary_key};
        croak "'row_identity_cell' and 'row_primary_key' must be provided together"
            if defined($snapshot_cell) != defined($snapshot_key);

        $cell = $row->_identity_cell;
        croak "Row-bound query identity no longer matches its bound Row"
            if $snapshot_cell && $snapshot_cell != $cell;

        my $row_scope = $self->{+CONNECTION}->_current_row_scope;
        my $basis =
              $snapshot_cell
            ? $row_scope->visible_state_for($cell)
            : $row_scope->recoverable_state_for($cell);
        $basis = undef if $basis && !$basis->valid;
        unless ($basis) {
            croak "Row-bound query requires a managed Row with an established primary-key identity"
                if $row->_detached;
            croak "Row-bound query identity became invalid before its result was materialized"
                if $snapshot_cell;
            croak "Row-bound query requires an established primary-key identity";
        }
        $primary_key = $self->_primary_key_from_state($source, $basis)
            or croak "Row-bound query identity no longer has a complete primary key";

        if ($snapshot_key) {
            croak "Row-bound query identity changed before its result was materialized"
                if $self->_keys_differ($snapshot_key, $primary_key);
            $primary_key = $snapshot_key;
        }

        my $fields = $source->primary_key;
        $fetched = {%$fetched};
        for my $idx (0 .. $#$fields) {
            my $field = $fields->[$idx];
            if (exists $fetched->{$field}) {
                croak "Row-bound query returned a different primary-key value for '$field'"
                    if !defined($fetched->{$field})
                    || ref($fetched->{$field})
                    || $fetched->{$field} ne $primary_key->[$idx];
                next;
            }
            $fetched->{$field} = $primary_key->[$idx];
        }
    }
    else {
        $primary_key = $self->_primary_key_from_data($source, $fetched);
        return $self->_new_detached($source, $fetched, row_class => $row_class)
            unless $primary_key;
        $cell = $scope->lookup_identity($source, $primary_key);
    }

    unless ($cell) {
        my $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
        $row           = $self->_new_managed($scope, $source, $state, $row_class, 0);
        $cell          = $row->_identity_cell;
        $run_lifecycle = 1;
    }

    my $state = $scope->state_for($cell);
    $state //= $self->_state_for_observation($scope, $cell, $source);
    $state->observe(stored => $fetched, replace => 1);
    $scope->register_identity($source, $primary_key, $cell);
    DBIx::QuickORM::Plugin::Factory->run_lifecycle($row, init => undef)
        if $run_lifecycle;
    return $row // $self->_new_facade($row_class, $cell);
}

=pod

=item $row = $rows->insert(%params)

=item $row = $rows->update(%params)

Apply confirmed write observations, clear superseded pending proposals, forget
distrusted stored fields, and maintain current-scope identity.

=cut

sub insert {
    my $self = shift;
    return $self->_write_observation('insert', @_);
}

sub update {
    my $self = shift;
    return $self->_write_observation('update', @_);
}

=pod

=item $row = $rows->delete(%params)

Marks a managed row absent and tombstones its current identity.

=cut

sub delete {
    my $self   = shift;
    my %params = @_;
    my ($scope, $source, $fetched, $row) = $self->_normalize(\%params, fetched => 1);
    my $primary_key = $params{old_primary_key};
    $primary_key //= $self->_primary_key_from_data($source, $fetched)                 if $fetched;
    $primary_key //= $self->_primary_key_from_state($source, $scope->state_for($row)) if $row;

    my $run_lifecycle;
    if (!$row && $primary_key) {
        my $cell = $scope->lookup_identity($source, $primary_key);
        $row = $self->_new_facade(
            $params{row_class} // $self->_row_class($source),
            $cell,
            0,
        ) if $cell;
        $run_lifecycle = 1 if $row;
    }
    return undef unless $row;

    my $state = $scope->state_for($row) // $self->_state_for_observation($scope, $row->_identity_cell, $source, preserve_stored => 1);
    my ($lifecycle_ok, $lifecycle_error) = (1, undef);
    if ($run_lifecycle) {
        $lifecycle_ok = eval {
            DBIx::QuickORM::Plugin::Factory->run_lifecycle($row, init => undef);
            1;
        };
        $lifecycle_error = $@;
    }
    $state->invalidate('row was deleted');
    $scope->tombstone_identity($source, $primary_key, $row) if $primary_key;
    die $lifecycle_error unless $lifecycle_ok;
    return $row;
}

=pod

=item $rows->invalidate(%params)

Invalidates current-scope state for a row or complete identity.

=cut

sub invalidate {
    my $self   = shift;
    my %params = @_;
    my ($scope, $source, $fetched, $row) = $self->_normalize(\%params, fetched => 1);
    my $primary_key = $params{old_primary_key} // $params{new_primary_key};
    $primary_key //= $self->_primary_key_from_data($source, $fetched) if keys %$fetched;
    my $cell = $row ? $row->_identity_cell : undef;
    $cell //= $scope->lookup_identity($source, $primary_key) if $primary_key;
    return unless $cell || $primary_key;

    my $reason = $params{reason};
    unless (defined $reason) {
        my @caller = caller;
        $reason = "$caller[1] line $caller[2]";
    }

    if ($cell) {
        my $state = $scope->state_for($cell);
        my $basis = $state && $state->valid ? $state : $scope->closest_ancestor_state($cell, valid => 1);
        $primary_key //= $self->_primary_key_from_state($source, $basis);
        unless ($state) {
            $state //= DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
            $scope->install_state($cell, $cell->lineage, $state)
                unless $scope->state_for($cell);
        }
        $state->invalidate($reason) unless $primary_key;
    }
    $scope->invalidate_key($source, $primary_key, $reason, $cell) if $primary_key;
    return;
}

=pod

=item $state = $rows->state_for(row => $row, scope => $scope, no_fatal => $bool)

Resolves current state. Savepoint/joined scopes inherit safe ancestor state;
a root scope queries the database on first use.

=cut

sub state_for {
    my $self   = shift;
    my %params = @_;
    my $row    = $params{row} or croak "Missing required parameter 'row'";
    return $row->_state if $row->_detached;

    croak "The operation's RowScope is no longer available"
        if exists($params{scope}) && !defined($params{scope});
    my $scope = exists($params{scope}) ? $params{scope} : $self->{+CONNECTION}->_current_row_scope;
    my $state = $scope->state_for($row);
    return $state if $state;

    $self->{+CONNECTION}->_assert_transaction_alignment;
    $self->{+CONNECTION}->_assert_row_scope($scope, $scope->epoch);

    if ($scope->kind eq 'savepoint' || $scope->kind eq 'joined') {
        $state = $scope->inherit_state($row, $row->_lineage);
        return $state if $state;
        return $self->_query_scope_state($scope, $row, %params);
    }
    elsif ($scope->kind eq 'root') {
        return $self->_query_scope_state($scope, $row, %params);
    }

    return undef if $params{no_fatal};
    croak "This row has no state in the current connection epoch";
}

sub cas_state_for {
    my $self   = shift;
    my %params = @_;
    my $row    = $params{row} or croak "Missing required parameter 'row'";
    croak "The operation's RowScope is no longer available"
        if exists($params{scope}) && !defined($params{scope});
    my $scope = exists($params{scope}) ? $params{scope} : $self->{+CONNECTION}->_current_row_scope;
    my $state = $scope->state_for($row) // $scope->closest_ancestor_state($row);
    croak "CAS requires an already-materialized stored observation"
        unless $state && $state->valid && $state->has_stored;
    return $state;
}

sub cas_lost {
    my $self   = shift;
    my %params = @_;
    my $row    = $params{row} or croak "Missing required parameter 'row'";
    my $fields = $params{fields} // [];
    croak "The operation's RowScope is no longer available"
        if exists($params{scope}) && !defined($params{scope});
    my $scope = exists($params{scope}) ? $params{scope} : $self->{+CONNECTION}->_current_row_scope;
    $self->{+CONNECTION}->_assert_transaction_alignment;
    $self->{+CONNECTION}->_assert_row_scope($scope, $scope->epoch);
    my $state = $scope->state_for($row);

    unless ($state) {
        my $ancestor = $scope->closest_ancestor_state($row);
        croak "CAS loss requires an ancestor stored observation"
            unless $ancestor && $ancestor->valid && $ancestor->has_stored;
        $state = $ancestor->clone_for_child;
        my $stored  = $state->stored_data // {};
        my %primary = map { $_ => $stored->{$_} }
            grep { exists $stored->{$_} } @{$row->source->primary_key // []};
        $state->observe(stored => \%primary, replace => 1);
        $scope->install_state($row, $row->_lineage, $state);
    }

    my %primary = map { $_ => 1 } @{$row->source->primary_key // []};
    $state->clear_stored(grep { !$primary{$_} } @$fields);
    return;
}

=pod

=item $detached = $rows->snapshot($row)

Returns an immutable detached copy of the row's current raw data.

=back

=cut

sub snapshot {
    my $self = shift;
    my ($row) = @_;
    return $row if $row->_detached;
    croak "Cannot snapshot a row with pending SQL literal fields"
        if keys %{$row->pending_literal_data // {}};
    return $self->_new_detached(
        $row->source,
        {%{$row->raw_fields}},
        copy      => 1,
        row_class => ref($row),
    );
}

=pod

=head1 PRIVATE METHODS

=over 4

=item ($scope, $source, $fetched, $row) = $rows->_normalize(\%params, %options)

Validates common operation parameters and restores ORM field names.

=cut

sub _normalize {
    my $self = shift;
    my ($params, %options) = @_;
    croak "The operation's RowScope is no longer available"
        if exists($params->{scope}) && !defined($params->{scope});
    my $scope = exists($params->{scope}) ? $params->{scope} : $self->{+CONNECTION}->_current_row_scope;
    $self->{+CONNECTION}->_assert_transaction_alignment;
    $self->{+CONNECTION}->_assert_row_scope($scope, $scope->epoch);

    my $source = $params->{source} or croak "'source' is a required parameter";
    croak "'$source' is not a valid query source" unless $source->DOES('DBIx::QuickORM::Role::Source');
    $source = $source->row_source;
    croak "'$source' is not a valid Row source"
        unless blessed($source) && $source->DOES('DBIx::QuickORM::Role::Source');

    my $fetched = $params->{fetched};
    croak "'fetched' is a required parameter" unless $fetched || $options{fetched};
    croak "'$fetched' is not a valid fetched data set" if $fetched && ref($fetched) ne 'HASH';
    $fetched //= {};
    $fetched = {map { $source->field_orm_name($_) => $fetched->{$_} } keys %$fetched}
        if keys(%$fetched) && $source->source_has_aliases;

    my $row = $params->{row};
    if ($row) {
        croak "'$row' is not a valid row"    unless $row->isa('DBIx::QuickORM::Row');
        croak "Row has incorrect source"     unless $row->source == $source;
        croak "Row has incorrect connection" unless $row->connection == $self->{+CONNECTION};
    }

    return ($scope, $source, $fetched, $row);
}

=pod

=item $row = $rows->_new_managed($scope, $source, $state, $exact_class, $run_lifecycle)

=item $row = $rows->_new_detached($source, \%raw, copy => $bool)

Construct the source's configured Row subclass in managed or detached form.
Ordinary query results already have exclusive data and do not need copying;
C<copy> deep-copies data used to snapshot another row. Internal construction
paths may disable immediate Mixin lifecycle dispatch, finish installing the
state that makes the facade usable, and then run C<init> exactly once.

=cut

sub _new_managed {
    my $self = shift;
    my ($scope, $source, $state, $exact_class, $run_lifecycle) = @_;
    $run_lifecycle //= 1;
    my $connection = $self->{+CONNECTION};
    my $row_class  = $self->_row_class($source, $exact_class);
    my $lineage    = $connection->_next_lineage;
    my $cell       = DBIx::QuickORM::RowIdentity->new(
        connection => $connection,
        source     => $source,
        lineage    => $lineage,
        epoch      => $scope->epoch,
    );
    $scope->install_state($cell, $lineage, $state);
    return $self->_new_facade($row_class, $cell, $run_lifecycle);
}

sub _new_detached {
    my $self = shift;
    my ($source, $fetched, %params) = @_;
    my $connection = $self->{+CONNECTION};
    my $row_class  = $self->_row_class($source, $params{row_class});
    my $state      = DBIx::QuickORM::RowState->new(connection => $connection, source => $source);

    if ($params{copy}) {
        local $@;
        my $copy;
        my $ok  = eval { $copy = dclone($fetched); 1 };
        my $err = $@;
        croak "Could not copy detached row data: $err" unless $ok;
        $fetched = $copy;
    }

    $state->observe(stored => $fetched, replace => 1);
    my $cell = DBIx::QuickORM::RowIdentity->new(
        connection     => $connection,
        source         => $source,
        detached_state => $state,
    );
    return $self->_new_facade($row_class, $cell);
}

=pod

=item $class = $rows->_row_class($source, $exact_class)

Loads the configured Row subclass.

=item $row = $rows->_new_facade($row_class, $identity, $run_lifecycle)

Bless and initialize one Row facade over a canonical identity.

=item $row = $rows->_recompose($row, $row_class)

Build a new facade class over the same canonical identity and run its
recomposition callbacks.

=cut

sub _row_class {
    my $self = shift;
    my ($source, $exact) = @_;
    my $connection = $self->{+CONNECTION};
    my $join       = $source->isa('DBIx::QuickORM::Join');
    my $base       = $exact // $source->row_class // ($join ? 'DBIx::QuickORM::Join::Row' : $connection->schema->row_class) // 'DBIx::QuickORM::Row';
    my $class =
          $exact
        ? $base
        : $connection->_qorm_plugin_factory->configured_class(
        $join ? 'JoinRow' : 'Row',
        $base,
        );
    my $loaded = load_class_for_method($class, 'new');
    my $error  = $@;
    croak "Could not load selected row class '$class': $error"
        unless $loaded;

    my ($native, $role) =
        $join
        ? ('DBIx::QuickORM::Join::Row', 'DBIx::QuickORM::Role::JoinRow')
        : ('DBIx::QuickORM::Row', 'DBIx::QuickORM::Role::Row');
    croak "Selected row class '$class' must subclass $native"
        unless $class->isa($native);
    croak "Selected row class '$class' must implement $role"
        unless $class->DOES($role);
    return $class;
}

sub _new_facade {
    my $self = shift;
    my ($row_class, $cell, $run_lifecycle) = @_;
    $run_lifecycle //= 1;
    my $row = bless({identity_cell => $cell}, $row_class);
    $row->_validate_facade;
    $row->init;
    DBIx::QuickORM::Plugin::Factory->run_lifecycle($row, init => undef)
        if $run_lifecycle;
    return $row;
}

sub _recompose {
    my $self = shift;
    my ($row, $row_class) = @_;
    $self->_row_class($row->source, $row_class);
    my $next = bless({%$row}, $row_class);
    $next->_validate_facade;
    DBIx::QuickORM::Plugin::Factory->run_lifecycle($next, recompose => $row);
    return $next;
}

=pod

=item $state = $rows->_state_for_observation($scope, $cell, $source, %params)

Builds state for an explicit query observation without performing another
query. C<preserve_stored> retains the complete valid ancestor observation
instead of only its pending proposal when no current-scope state exists.

=cut

sub _state_for_observation {
    my $self = shift;
    my ($scope, $cell, $source, %params) = @_;
    my $state;
    $state = $scope->inherit_state($cell, $cell->lineage)
        if $scope->kind eq 'savepoint' || $scope->kind eq 'joined';
    unless ($state) {
        my $ancestor = $scope->closest_ancestor_state($cell, valid => 1);
        $state =
              $params{preserve_stored}
            ? $ancestor->clone_for_child
            : $ancestor->clone_proposal_for_child
            if $ancestor;
    }
    $state //= DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
    $scope->install_state($cell, $cell->lineage, $state)
        unless $scope->state_for($cell);
    return $state;
}

=pod

=item $state = $rows->_query_scope_state($scope, $row, %params)

Queries the row by the nearest ancestor's complete primary key.

=cut

sub _query_scope_state {
    my $self = shift;
    my ($scope, $row, %params) = @_;
    my $source      = $row->source;
    my $ancestor    = $scope->closest_ancestor_state($row, valid => 1);
    my $primary_key = $self->_primary_key_from_state($source, $ancestor);
    if (!$primary_key && $ancestor && $ancestor->has_pending) {
        my $state = $ancestor->clone_proposal_for_child;
        $scope->install_state($row, $row->_lineage, $state);
        return $state;
    }
    return undef if !$primary_key && $params{no_fatal};
    croak "This row has no complete ancestor identity" unless $primary_key;

    my @fields = @{$source->primary_key};
    my %where;
    @where{@fields} = @$primary_key;

    my $identity_cell = $scope->lookup_identity($source, $primary_key);
    croak $self->_identity_conflict_error($scope, $source, $primary_key, $row)
        if $identity_cell && $identity_cell != $row->_identity_cell;

    my $fetched = $self->{+CONNECTION}->_new_handle($source)->_with_equality_criteria(
        \%where,
        fields         => \@fields,
        representation => 'raw',
    )->data_only->one;

    unless ($fetched) {
        my $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
        $state->invalidate('row no longer exists in the database');
        $scope->install_state($row, $row->_lineage, $state);
        return undef if $params{no_fatal};
        croak "This row no longer exists in the database";
    }

    return $self->select(scope => $scope, source => $source, fetched => $fetched, row => $row)->_state;
}

=pod

=item $message = $rows->_identity_conflict_error($scope, $source, \@primary_key, $row)

Describes a collision between two live identity cells for one database
identity. When the Row's own cell is the base scope's live cell for that
identity, the collision is the unsupported combination of a base-scoped Row
with a transaction that holds the same database identity separately, so the
message names that situation and both escapes instead of the internal
collision.

=cut

sub _identity_conflict_error {
    my $self = shift;
    my ($scope, $source, $primary_key, $row) = @_;

    my $base  = $self->{+CONNECTION}->_base_row_scope;
    my $outer = $base && $base != $scope ? $base->lookup_identity($source, $primary_key) : undef;
    return "This database identity now belongs to another live Row identity"
        unless $outer && $outer == $row->_identity_cell;

    my $message = "This Row is base-scoped, outside the active transaction, which already holds a different live Row for this database identity";
    $message .= "; read the row inside the transaction, or collect aside and forked results after the transaction completes";
    return $message;
}

=pod

=item $row = $rows->_write_observation($operation, %params)

Shared insert/update state transition.

=cut

sub _write_observation {
    my $self = shift;
    my ($operation, %params) = @_;
    my ($scope, $source, $fetched, $row) = $self->_normalize(\%params);

    my $run_lifecycle;
    if (!$row) {
        my $primary_key = $params{old_primary_key} // $params{new_primary_key};
        $primary_key //= $self->_primary_key_from_data($source, $fetched);
        if ($primary_key) {
            my $cell = $scope->lookup_identity($source, $primary_key);
            $row = $self->_new_facade(
                $params{row_class} // $self->_row_class($source),
                $cell,
                0,
            ) if $cell;
            $run_lifecycle = 1 if $row;
        }
    }

    unless ($row) {
        my $primary_key = $self->_primary_key_from_data($source, $fetched);
        unless ($primary_key) {
            my $detached = {%$fetched};
            delete @{$detached}{@{$params{stored_clear}}} if $params{stored_clear};
            return $self->_new_detached(
                $source,
                $detached,
                row_class => $params{row_class},
            );
        }
        my $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
        $row           = $self->_new_managed($scope, $source, $state, $params{row_class}, 0);
        $run_lifecycle = 1;
    }

    my $cell            = $row->_identity_cell;
    my $state           = $scope->state_for($cell) // $self->_state_for_observation($scope, $cell, $source);
    my $old_primary_key = $params{old_primary_key} // $self->_primary_key_from_state($source, $state);
    $state->observe(stored => $fetched);
    if ($params{clear_pending}) {
        $state->clear_pending;
    }
    elsif ($params{pending_clear}) {
        $state->clear_pending(@{$params{pending_clear}});
    }
    $state->clear_stored(@{$params{stored_clear}}) if $params{stored_clear};
    my $new_primary_key = $params{new_primary_key} // $self->_primary_key_from_state($source, $state);

    if ($old_primary_key && $new_primary_key && $self->_keys_differ($old_primary_key, $new_primary_key)) {
        $scope->move_identity($source, $old_primary_key, $new_primary_key, $row->_identity_cell);
    }
    elsif ($new_primary_key) {
        $scope->register_identity($source, $new_primary_key, $row->_identity_cell);
    }

    DBIx::QuickORM::Plugin::Factory->run_lifecycle($row, init => undef)
        if $run_lifecycle;
    return $row;
}

=pod

=item $pk = $rows->_primary_key_from_data($source, $data)

=item $pk = $rows->_primary_key_from_state($source, $state)

Return a complete defined raw primary-key tuple, or nothing.

=cut

sub _primary_key_from_data {
    my $self = shift;
    my ($source, $data) = @_;
    my $fields = $source->primary_key or return undef;
    return undef unless @$fields;

    my @values;
    for my $field (@$fields) {
        return undef unless exists $data->{$field};
        push @values => $data->{$field};
    }
    return valid_raw_primary_key(\@values) ? \@values : undef;
}

sub _primary_key_from_state {
    my $self = shift;
    my ($source, $state) = @_;
    return undef unless $state && $state->{+STORED};
    return $self->_primary_key_from_data($source, $state->{+STORED});
}

=pod

=item $bool = $rows->_keys_differ($left, $right)

Compares two raw primary-key tuples.

=cut

sub _keys_differ {
    my $self = shift;
    my ($left, $right) = @_;
    return 1 unless @$left == @$right;
    for my $idx (0 .. $#$left) {
        return 1 if $left->[$idx] ne $right->[$idx];
    }
    return 0;
}

=pod

=item $rows->_warn_vivify_discard($source, $fetched, $row)

Warns when deduplication would discard differing non-key input.

=back

=cut

sub _warn_vivify_discard {
    my $self = shift;
    my ($source, $fetched, $row) = @_;
    my %primary = map { $_ => 1 } @{$source->primary_key // []};
    my $state   = $row->_state;
    my $current = $row->raw_fields;

    my @lost;
    for my $field (sort keys %$fetched) {
        next if $primary{$field};
        next unless $source->has_field($field);
        next if $state->compare_field($field, $fetched, $current);
        push @lost => $field;
    }
    return unless @lost;

    carp "vivify() returned an already-loaded row for this primary key; the supplied data for " . join(', ', map { "'$_'" } @lost) . " differs from the loaded row and was not applied. Fetch it and call ->update() to change it.";
    return;
}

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
