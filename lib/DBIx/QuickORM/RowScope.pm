package DBIx::QuickORM::RowScope;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Hash::Util::FieldHash qw/fieldhash/;
use Scalar::Util qw/blessed refaddr weaken/;

use DBIx::QuickORM::IdentityMap;
use DBIx::QuickORM::RowIdentity ();
use DBIx::QuickORM::RowState;
use DBIx::QuickORM::Util qw/valid_raw_primary_key/;

use Object::HashBase qw{
    +connection
    +parent
    +id
    +kind
    +epoch
    +dedup
    +cache
    +internal
    +status
    +identity_map
    +rows
    +row_operations
    +effects
    +rollback_only
    +work_started
    +savepoint
    <loaded_sources
    +invalidations
    +invalidated_sources
    +invalidated_keys
    +invalidated_all
};

fieldhash my %ROW_STATES;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::RowScope - Row identity and state at one transaction level.

=head1 DESCRIPTION

A RowScope owns one level of a connection's RowIdentity cells and mutable
RowState. The connection strongly owns the active scope stack; parent links,
lineage indexes, and identity entries are weak. Full state remains alive only
while its identity cell does.

Child state is independent. Before database success, C<prepare_merge> validates
and captures an exact merge plan. After success, C<finish_commit> applies the
plan to the parent. Rollback and unknown outcomes discard the child without
changing parent state.

=head1 SYNOPSIS

    my $scope = DBIx::QuickORM::RowScope->new(
        connection => $connection,
        id         => 1,
        kind       => 'base',
        epoch      => 1,
        dedup      => 1,
        cache      => 1,
    );

=head1 ATTRIBUTES

=over 4

=item connection

Weak reference to the owning L<DBIx::QuickORM::Connection>.

=item parent

Weak reference to the active parent scope. The base scope has no parent.

=item id

Positive scope identifier, unique within the connection.

=item kind

C<base>, C<root>, C<savepoint>, or C<joined>.

=item epoch

Connection epoch to which the scope belongs.

=item dedup

Whether database identities resolve to one live RowIdentity cell.

=item cache

Whether adequate current-scope state may avoid a database query.

=item internal

True for an ORM-created atomic operation boundary.

=item status

C<active>, C<committed>, C<rolled_back>, or C<unknown>.

=item identity_map

Scope-local L<DBIx::QuickORM::IdentityMap>.

=item rows

Weak lineage-to-RowIdentity index used to enumerate live scoped state.

=item row_operations

Counter used to amortize dead-lineage cleanup.

=item effects

Compact identity operations to apply after successful child close.

=item rollback_only

Reason the scope can no longer commit.

=item work_started

True after database work occurs inside the scope.

=item savepoint

Database savepoint name for a real savepoint scope.

=item loaded_sources

Connection-local schema sources introduced by this scope, keyed by ORM name
with C<explicit> or C<traversal> completion policy.

=item invalidations

Ordered source, identity, and global invalidations to publish on commit.

=item invalidated_sources

Scope-local index of wholly invalidated sources.

=item invalidated_keys

Scope-local index of invalidated primary-key identities.

=item invalidated_all

True when this scope invalidates every managed identity.

=back

=head1 PUBLIC METHODS

=over 4

=item $scope->init

Validates identity, policy, kind, and parent invariants and weakens cycle-prone
references.

=cut

sub init {
    my $self = shift;

    my $connection = $self->{+CONNECTION};
    croak "'connection' must be a DBIx::QuickORM::Connection instance"
        unless blessed($connection) && $connection->isa('DBIx::QuickORM::Connection');
    croak "'id' must be a positive integer"
        unless defined($self->{+ID}) && !ref($self->{+ID}) && $self->{+ID} =~ m{^[1-9][0-9]*$};
    croak "'epoch' must be a positive integer"
        unless defined($self->{+EPOCH}) && !ref($self->{+EPOCH}) && $self->{+EPOCH} =~ m{^[1-9][0-9]*$};

    my %valid_kind = map { $_ => 1 } qw/base root savepoint joined/;
    croak "Unknown row-scope kind '$self->{+KIND}'" unless $valid_kind{$self->{+KIND} // ''};

    $self->{+DEDUP}    = $self->{+DEDUP}    ? 1 : 0;
    $self->{+CACHE}    = $self->{+CACHE}    ? 1 : 0;
    $self->{+INTERNAL} = $self->{+INTERNAL} ? 1 : 0;
    croak "Row caching requires deduplication" if $self->{+CACHE} && !$self->{+DEDUP};

    my $parent = $self->{+PARENT};
    croak "The base RowScope cannot have a parent" if $self->{+KIND} eq 'base' && $parent;
    croak "A non-base RowScope requires a parent"  if $self->{+KIND} ne 'base' && !$parent;
    $self->_validate_parent($parent)               if $parent;

    $self->{+STATUS}              = 'active';
    $self->{+IDENTITY_MAP}        = DBIx::QuickORM::IdentityMap->new(epoch => $self->{+EPOCH});
    $self->{+ROWS}                = {};
    $self->{+ROW_OPERATIONS}      = 0;
    $self->{+EFFECTS}             = [];
    $self->{+LOADED_SOURCES}      = {};
    $self->{+INVALIDATIONS}       = [];
    $self->{+INVALIDATED_SOURCES} = {};
    $self->{+INVALIDATED_KEYS}    = {};
    weaken($self->{+CONNECTION});
    weaken($self->{+PARENT}) if $parent;
    return;
}

=pod

=item $bool = $scope->active

=item $bool = $scope->closed

=item $connection = $scope->connection

=item $parent = $scope->parent

=item $id = $scope->id

=item $kind = $scope->kind

=item $epoch = $scope->epoch

=item $bool = $scope->dedup

=item $bool = $scope->cache

=item $bool = $scope->internal

=item $status = $scope->status

=item $reason = $scope->rollback_only

=item $bool = $scope->work_started

=item $name = $scope->savepoint

=item $scope->assert_active

Report or require an active scope.

=cut

sub active        { $_[0]->{+STATUS} eq 'active' ? 1 : 0 }
sub closed        { $_[0]->active                ? 0 : 1 }
sub connection    { $_[0]->{+CONNECTION} }
sub parent        { $_[0]->{+PARENT} }
sub id            { $_[0]->{+ID} }
sub kind          { $_[0]->{+KIND} }
sub epoch         { $_[0]->{+EPOCH} }
sub dedup         { $_[0]->{+DEDUP} }
sub cache         { $_[0]->{+CACHE} }
sub internal      { $_[0]->{+INTERNAL} }
sub status        { $_[0]->{+STATUS} }
sub rollback_only { $_[0]->{+ROLLBACK_ONLY} }
sub work_started  { $_[0]->{+WORK_STARTED} ? 1 : 0 }
sub savepoint     { $_[0]->{+SAVEPOINT} }

sub assert_active {
    my $self = shift;
    croak "RowScope $self->{+ID} is $self->{+STATUS}" unless $self->active;
    croak "RowScope $self->{+ID} is rollback-only: $self->{+ROLLBACK_ONLY}" if defined $self->{+ROLLBACK_ONLY};
    return $self;
}

=pod

=item $scope->mark_work_started

=item $scope->doom($reason)

Record database work or make the scope rollback-only.

=cut

sub mark_work_started { $_[0]->{+WORK_STARTED} = 1; return $_[0] }

sub doom {
    my $self = shift;
    my ($reason) = @_;
    $reason //= 'transaction cannot commit';
    $self->{+ROLLBACK_ONLY} //= $reason;
    return $self;
}

=pod

=item $bool = $scope->is_ancestor_of($other)

True when this scope appears in the other's parent chain.

=cut

sub is_ancestor_of {
    my $self = shift;
    my ($other) = @_;
    return 0 unless blessed($other) && $other->isa(__PACKAGE__);

    for (my $scope = $other->{+PARENT}; $scope; $scope = $scope->{+PARENT}) {
        return 1 if $scope == $self;
    }
    return 0;
}

=pod

=item $row = $scope->lookup_identity($source, \@raw_primary_key)

Searches this scope and active ancestors. A local tombstone stops the search.
Returns nothing when deduplication is disabled.

=cut

sub lookup_identity {
    my $self = shift;
    my ($source, $primary_key) = @_;
    return undef unless $self->{+DEDUP};

    for (my $scope = $self; $scope; $scope = $scope->{+PARENT}) {
        my $status = $scope->{+IDENTITY_MAP}->entry_status($source, $primary_key);
        return undef                                                  if $status eq 'tombstone';
        return $scope->{+IDENTITY_MAP}->lookup($source, $primary_key) if $status eq 'live';
        # A lookup removes the collected weak slot before ancestry continues.
        $scope->{+IDENTITY_MAP}->lookup($source, $primary_key) if $status eq 'dead';
        return undef                                           if $scope->_invalidates_identity($source, $primary_key);
    }
    return undef;
}

=pod

=item $row = $scope->register_identity($source, \@raw_primary_key, $row)

Installs a scope-local weak identity and records a compact parent effect. With
deduplication disabled it returns the row without indexing it.

=cut

sub register_identity {
    my $self = shift;
    my ($source, $primary_key, $row) = @_;
    $row = $self->_identity_cell($row);
    $self->assert_active;
    return $row unless $self->{+DEDUP};

    my $map = $self->{+IDENTITY_MAP};
    return $row
        if $map->entry_status($source, $primary_key) eq 'live'
        && $map->lookup($source, $primary_key) == $row;

    $map->install($source, $primary_key, $row, revive => 1);
    $self->_record_effect('install', $source, $primary_key, undef, $row) if $self->{+PARENT};
    return $row;
}

=pod

=item $scope->tombstone_identity($source, \@raw_primary_key, $row)

Hides an identity in this scope and records the parent effect.

=cut

sub tombstone_identity {
    my $self = shift;
    my ($source, $primary_key, $row) = @_;
    $row = $self->_identity_cell($row) if $row;
    $self->assert_active;
    return 1 unless $self->{+DEDUP};

    return 1 if $self->{+IDENTITY_MAP}->entry_status($source, $primary_key) eq 'tombstone';

    my $done = $self->_hide_identity($source, $primary_key, $row);
    $self->_record_effect('tombstone', $source, $primary_key, undef, $row) if $done && $self->{+PARENT};
    return $done;
}

=pod

=item $row = $scope->move_identity($source, \@old_key, \@new_key, $row)

Moves a scope-local identity and records one compact rekey effect.

=cut

sub move_identity {
    my $self = shift;
    my ($source, $old_primary_key, $new_primary_key, $row) = @_;
    $row = $self->_identity_cell($row);
    $self->assert_active;
    return $row unless $self->{+DEDUP};

    my $map = $self->{+IDENTITY_MAP};
    if ($self->{+PARENT}) {
        $map->_move_deferred($source, $old_primary_key, $new_primary_key, $row);
    }
    else {
        $map->move($source, $old_primary_key, $new_primary_key, $row);
        my $old_key = $map->identity_key($source, $old_primary_key);
        my $new_key = $map->identity_key($source, $new_primary_key);
        $map->remove($source, $old_primary_key, $row) if $old_key ne $new_key;
    }
    $self->_record_effect('move', $source, $old_primary_key, $new_primary_key, $row) if $self->{+PARENT};
    return $row;
}

=pod

=item $state = $scope->install_state($cell, $lineage, $state)

Associates state with an identity cell and lineage. The scope retains the cell
weakly; the cell's collection releases the state automatically.

=cut

sub install_state {
    my $self = shift;
    my ($row, $lineage, $state) = @_;
    $row = $self->_identity_cell($row);
    $self->assert_active;
    croak "A scalar lineage identifier is required" unless defined($lineage) && !ref($lineage);
    croak "State must be a DBIx::QuickORM::RowState"
        unless blessed($state) && $state->isa('DBIx::QuickORM::RowState');
    croak "State belongs to another connection" unless $state->connection == $self->{+CONNECTION};

    my $current = $self->{+ROWS}->{$lineage};
    croak "Lineage '$lineage' belongs to another live Row identity cell"
        if $current && $current != $row;

    $ROW_STATES{$row}->{$self->{+ID}} = $state;
    $self->{+ROWS}->{$lineage} = $row;
    weaken($self->{+ROWS}->{$lineage});
    $self->_row_tick;
    return $state;
}

=pod

=item $state = $scope->state_for($row)

=item $state = $scope->state_for_lineage($lineage)

Return live state already materialized in this scope.

=cut

sub state_for {
    my $self = shift;
    my ($candidate) = @_;
    return undef unless $self->active;
    my $cell = $self->_identity_cell($candidate);
    return $ROW_STATES{$cell} ? $ROW_STATES{$cell}->{$self->{+ID}} : undef;
}

sub state_for_lineage {
    my $self      = shift;
    my ($lineage) = @_;
    my $row       = $self->{+ROWS}->{$lineage} or return undef;
    return $self->state_for($row);
}

=pod

=item $state = $scope->visible_state_for($row)

Return state materialized in this scope or its nearest visible ancestor.
An invalidation in an intervening scope hides ancestor state.

=cut

sub visible_state_for {
    my $self = shift;
    my ($row) = @_;
    $row = $self->_identity_cell($row);

    my $state = $self->state_for($row);
    return $state if $state;

    for (my $ancestor = $self->{+PARENT}; $ancestor; $ancestor = $ancestor->{+PARENT}) {
        $state = $ancestor->state_for($row) or next;
        for (my $barrier = $self; $barrier && $barrier != $ancestor; $barrier = $barrier->{+PARENT}) {
            return undef if $barrier->_invalidates_state($state);
        }
        return $state;
    }
    return undef;
}

=pod

=item $state = $scope->recoverable_state_for($row)

Return valid state suitable for re-querying a Row in this scope. Current
invalid state is a barrier. When this scope has no state, the nearest valid
ancestor may supply the established identity even when a nearer ancestor has
an invalid observation.

=cut

sub recoverable_state_for {
    my $self = shift;
    my ($row) = @_;

    my $state = $self->state_for($row);
    return $state->valid ? $state : undef if $state;
    return $self->closest_ancestor_state($row, valid => 1);
}

=pod

=item $state = $scope->inherit_state($row, $lineage)

Copies parent state into this child with fresh typed caches. Returns nothing
when the parent has not materialized the lineage.

=cut

sub inherit_state {
    my $self = shift;
    my ($row, $lineage) = @_;
    $row = $self->_identity_cell($row);
    $self->assert_active;
    my $parent = $self->{+PARENT} or croak "The base RowScope cannot inherit state";
    my $state;
    for (my $scope = $parent; $scope && $scope->{+KIND} ne 'base'; $scope = $scope->{+PARENT}) {
        $state = $scope->state_for($row);
        next         unless $state;
        return undef unless $state->valid;

        for (my $barrier = $self; $barrier && $barrier != $scope; $barrier = $barrier->{+PARENT}) {
            return undef if $barrier->_invalidates_state($state);
        }
        last;
    }
    return undef unless $state;
    return $self->install_state($row, $lineage, $state->clone_for_child);
}

=pod

=item $state = $scope->closest_ancestor_state($row, valid => $bool)

Returns the nearest materialized state below this scope. C<valid> skips
invalidated states.

=cut

sub closest_ancestor_state {
    my $self = shift;
    my ($row, %params) = @_;
    $row = $self->_identity_cell($row);
    for (my $scope = $self->{+PARENT}; $scope; $scope = $scope->{+PARENT}) {
        my $state = $scope->state_for($row);
        next          if $state && $params{valid} && !$state->valid;
        return $state if $state;
    }
    return undef;
}

=pod

=item $scope->invalidate_source($source, $reason)

=item $scope->invalidate_key($source, \@raw_primary_key, $reason, $row)

=item $scope->invalidate_all($reason)

=item $scope->retire_source($source, $reason)

Invalidate cached state at source, key, or scope-wide granularity. Child
invalidations shadow ancestors and reach the parent only after commit.
C<retire_source> is structural instead: it invalidates local retained Rows
and purges identity state without recording a scoped effect.

=cut

sub invalidate_source {
    my $self = shift;
    my ($source, $reason) = @_;
    $self->assert_active;
    $reason //= 'source cache invalidated';

    $self->{+INVALIDATED_SOURCES}->{refaddr($source)} = $source;
    $self->_invalidate_local_rows($reason, sub { $_[0]->source == $source });
    $self->_record_invalidation({kind => 'source', source => $source, reason => $reason});
    return;
}

sub invalidate_key {
    my $self = shift;
    my ($source, $primary_key, $reason, $row) = @_;
    $row = $self->_identity_cell($row) if $row;
    $self->assert_active;
    $reason //= 'row cache invalidated';

    if ($self->{+PARENT}) {
        my $key = $self->{+IDENTITY_MAP}->identity_key($source, $primary_key);
        $self->{+INVALIDATED_KEYS}->{$key} = 1;
    }

    my $effect = {kind => 'key', source => $source, primary_key => $primary_key};
    $self->_invalidate_local_rows(
        $reason,
        sub {
            my $state     = shift;
            my $state_key = $self->_state_primary_key($state) or return 0;
            return $self->_invalidation_matches($effect, $state->source, $state_key);
        },
    );

    $row //= $self->{+IDENTITY_MAP}->lookup($source, $primary_key);
    my $state = $row ? $self->state_for($row) : undef;
    $state->invalidate($reason) if $state;
    $self->tombstone_identity($source, $primary_key, $row);
    $self->_record_invalidation({kind => 'key', source => $source, primary_key => [@$primary_key], reason => $reason});
    return;
}

sub invalidate_all {
    my $self = shift;
    my ($reason) = @_;
    $self->assert_active;
    $reason //= 'row cache cleared';

    $self->{+INVALIDATED_ALL} = 1;
    $self->_invalidate_local_rows($reason, sub { 1 });
    $self->_record_invalidation({kind => 'all', reason => $reason});
    return;
}

sub retire_source {
    my $self = shift;
    my ($source, $reason) = @_;
    return unless $self->active;
    $reason //= 'source metadata retired';

    # Structural retirement must finish even when this scope is rollback-only.
    # Do not use tombstone_identity(), whose ordinary transaction mutation
    # contract rejects rollback-only scopes; purge_source() below removes every
    # identity entry for the retired source in one non-scoped operation.
    for my $row (values %{$self->{+ROWS}}) {
        next unless $row;
        my $state = $self->state_for($row) or next;
        next unless $state->source == $source;
        $state->invalidate($reason);
    }

    $self->{+IDENTITY_MAP}->purge_source($source);
    delete $self->{+INVALIDATED_SOURCES}->{refaddr($source)};
    @{$self->{+EFFECTS}}       = grep { !$_->{source} || $_->{source} != $source } @{$self->{+EFFECTS}};
    @{$self->{+INVALIDATIONS}} = grep { !$_->{source} || $_->{source} != $source } @{$self->{+INVALIDATIONS}};
    return;
}

=pod

=item $plan = $scope->prepare_merge

Validates and captures the complete state and identity plan for a successful
child close. It does not alter either scope.

=cut

sub prepare_merge {
    my $self = shift;
    $self->assert_active;
    my $parent = $self->{+PARENT} or croak "The base RowScope cannot merge";
    $parent->assert_active;

    my @states;
    for my $lineage (keys %{$self->{+ROWS}}) {
        my $row        = $self->{+ROWS}->{$lineage} or next;
        my $state      = $self->state_for($row)     or next;
        my $parent_row = $parent->{+ROWS}->{$lineage};
        croak "Parent lineage '$lineage' belongs to another live Row identity cell"
            if $parent_row && $parent_row != $row;
        my $parent_state = $parent->state_for($row);
        croak "Child state source differs from its parent state"
            if $parent_state && (!$parent_state->source || !$state->source || $parent_state->source != $state->source);
        croak "Child state connection differs from its parent state"
            if $parent_state && (!$parent_state->connection || !$state->connection || $parent_state->connection != $state->connection);
        my $target = $parent_state // DBIx::QuickORM::RowState->new(
            connection => $self->{+CONNECTION},
            source     => $state->source,
        );
        push @states => {
            lineage     => $lineage,
            row         => $row,
            target      => $target,
            install     => $parent_state ? 0 : 1,
            replacement => $target->prepare_replacement($state),
        };
    }

    my @effects       = map { $self->_copy_effect($_) } @{$self->{+EFFECTS}};
    my @invalidations = map { $self->_copy_invalidation($_) } @{$self->{+INVALIDATIONS}};
    my $identity      = $self->_prepare_identity_plan($parent, \@effects, \@invalidations);
    return {
        scope_id      => $self->{+ID},
        parent        => $parent,
        states        => \@states,
        effects       => \@effects,
        invalidations => \@invalidations,
        identity      => $identity,
    };
}

=pod

=item $scope->finish_commit($plan)

Applies a prepared plan, marks the scope committed, and releases child-owned
state. Call this only after the database boundary succeeds.

=cut

sub finish_commit {
    my $self = shift;
    my ($plan) = @_;
    $self->assert_active;
    croak "The merge plan belongs to another RowScope"
        unless ref($plan) eq 'HASH' && ($plan->{scope_id} // 0) == $self->{+ID};

    my $parent = $plan->{parent};
    $self->_apply_invalidations($parent, $plan->{invalidations});
    $self->_apply_identity_plan($parent, $plan->{identity});

    for my $action (@{$plan->{states}}) {
        my $target = $action->{target};
        $parent->install_state($action->{row}, $action->{lineage}, $target) if $action->{install};
        $target->apply_replacement($action->{replacement});
    }

    if ($parent->{+PARENT}) {
        for my $effect (@{$plan->{effects}}) {
            # Invalidation replay may record the same key first. Keep this
            # ordered identity-specific effect so a later install is not revived.
            $parent->_record_effect(
                $effect->{operation},
                $effect->{source},
                $effect->{old_primary_key},
                $effect->{new_primary_key},
                $effect->{row},
            );
        }
    }

    $parent->mark_work_started if $self->{+WORK_STARTED} && $parent->{+KIND} ne 'base';

    $self->{+STATUS} = 'committed';
    $self->_release;
    return;
}

=pod

=item $scope->finish_rollback

=item $scope->finish_unknown

Close without merging after a confirmed rollback or uncertain database
outcome.

=cut

sub finish_rollback {
    my $self = shift;
    croak "RowScope $self->{+ID} is already $self->{+STATUS}" unless $self->active;
    $self->{+STATUS} = 'rolled_back';
    $self->_release;
    return;
}

sub finish_unknown {
    my $self = shift;
    croak "RowScope $self->{+ID} is already $self->{+STATUS}" unless $self->active;
    $self->{+STATUS} = 'unknown';
    $self->_release;
    return;
}

=pod

=back

=head1 PRIVATE METHODS

=over 4

=item $cell = $scope->_identity_cell($candidate)

Normalize a Row facade or RowIdentity cell to the canonical cell.

=item $scope->_hide_identity($source, \@raw_primary_key, $row)

Hides an ancestor identity in a child scope. A base scope has no ancestor to
hide, so it removes the local identity without retaining a tombstone.

=cut

sub _identity_cell {
    my $self = shift;
    return DBIx::QuickORM::RowIdentity->coerce(@_);
}

sub _hide_identity {
    my $self = shift;
    my ($source, $primary_key, $row) = @_;
    my $map = $self->{+IDENTITY_MAP};

    return $map->tombstone($source, $primary_key, $row) if $self->{+PARENT};
    $map->assert_tombstonable($source, $primary_key, $row);
    return $map->remove($source, $primary_key, $row);
}

=pod

=item $scope->_validate_parent($parent)

Checks connection, epoch, policy, and liveness against the parent.

=cut

sub _validate_parent {
    my $self = shift;
    my ($parent) = @_;
    croak "'parent' must be a DBIx::QuickORM::RowScope"
        unless blessed($parent) && $parent->isa(__PACKAGE__);
    croak "Parent RowScope is not active"                       unless $parent->active;
    croak "Parent RowScope belongs to another connection"       unless $parent->{+CONNECTION} == $self->{+CONNECTION};
    croak "Parent RowScope belongs to another connection epoch" unless $parent->{+EPOCH} == $self->{+EPOCH};
    croak "Child RowScope cannot change dedup policy"           unless $parent->{+DEDUP} == $self->{+DEDUP};
    croak "Child RowScope cannot change cache policy"           unless $parent->{+CACHE} == $self->{+CACHE};
    return;
}

=pod

=item $scope->_record_effect($operation, $source, $old_key, $new_key, $row)

Stores a compact identity effect with a weak RowIdentity reference.

=cut

sub _record_effect {
    my $self = shift;
    my ($operation, $source, $old_primary_key, $new_primary_key, $row) = @_;
    my $effect = {
        operation       => $operation,
        source          => $source,
        old_primary_key => [@$old_primary_key],
        ($new_primary_key ? (new_primary_key => [@$new_primary_key]) : ()),
        ($row             ? (row             => $row)                : ()),
    };
    weaken($effect->{row}) if $effect->{row};
    push @{$self->{+EFFECTS}} => $effect;
    return;
}

=pod

=item $scope->_record_invalidation($effect)

Keeps a compact invalidation effect when this scope has a parent.

=cut

sub _record_invalidation {
    my $self = shift;
    my ($effect) = @_;
    push @{$self->{+INVALIDATIONS}} => $effect if $self->{+PARENT};
    return;
}

=pod

=item $copy = $scope->_copy_invalidation($effect)

Copies one invalidation for merge preflight.

=cut

sub _copy_invalidation {
    my $self = shift;
    my ($effect) = @_;
    return {
        %$effect,
        ($effect->{primary_key} ? (primary_key => [@{$effect->{primary_key}}]) : ()),
    };
}

=pod

=item $bool = $scope->_invalidates_identity($source, \@primary_key)

=item $bool = $scope->_invalidates_state($state)

Report whether a local invalidation shadows the identity or state.

=cut

sub _invalidates_identity {
    my $self = shift;
    my ($source, $primary_key) = @_;
    return 1 if $self->{+INVALIDATED_ALL};
    return 1 if $self->{+INVALIDATED_SOURCES}->{refaddr($source)};
    my $key = $self->{+IDENTITY_MAP}->identity_key($source, $primary_key);
    return $self->{+INVALIDATED_KEYS}->{$key} ? 1 : 0;
}

sub _invalidates_state {
    my $self = shift;
    my ($state) = @_;
    return 1 if $self->{+INVALIDATED_ALL};

    my $source = $state->source;
    return 1 if $self->{+INVALIDATED_SOURCES}->{refaddr($source)};
    my $primary_key = $self->_state_primary_key($state) or return 0;
    return $self->_invalidates_identity($source, $primary_key);
}

=pod

=item $scope->_invalidate_local_rows($reason, $predicate)

Invalidates matching live local states and tombstones their current keys.

=cut

sub _invalidate_local_rows {
    my $self = shift;
    my ($reason, $predicate) = @_;

    for my $row (values %{$self->{+ROWS}}) {
        next unless $row;
        my $state = $self->state_for($row) or next;
        next unless $predicate->($state);
        my $primary_key = $self->_state_primary_key($state);
        $state->invalidate($reason);
        $self->tombstone_identity($state->source, $primary_key, $row) if $primary_key;
    }
    return;
}

sub _state_primary_key {
    my $self    = shift;
    my ($state) = @_;
    my $source  = $state->source;
    my $fields  = $source->primary_key or return undef;
    return undef unless @$fields;
    my $stored = $state->stored_data // {};

    my @primary_key;
    for my $field (@$fields) {
        return undef unless exists $stored->{$field};
        push @primary_key => $stored->{$field};
    }
    return valid_raw_primary_key(\@primary_key) ? \@primary_key : undef;
}

=pod

=item $effect = $scope->_copy_effect($effect)

Copies an identity effect and pins its still-live RowIdentity through merge.

=cut

sub _copy_effect {
    my $self     = shift;
    my ($effect) = @_;
    my $row      = $effect->{row};
    return {
        %$effect,
        old_primary_key => [@{$effect->{old_primary_key}}],
        ($effect->{new_primary_key} ? (new_primary_key => [@{$effect->{new_primary_key}}]) : ()),
        ($row                       ? (row             => $row)                            : ()),
    };
}

=pod

=item $plan = $scope->_prepare_identity_plan($parent, \@effects, \@invalidations)

Builds a deterministic detach, tombstone, and final-install plan. Deferring
collision checks until all vacated keys are detached permits key swaps and
repeated rekeys while still rejecting duplicate final identities.

=cut

sub _prepare_identity_plan {
    my $self = shift;
    my ($parent, $effects, $invalidations) = @_;
    my $map = $parent->{+IDENTITY_MAP};
    my (%vacated, %final_by_row);

    for my $effect (@$effects) {
        my $operation = $effect->{operation};
        my $source    = $effect->{source};
        my $old_key   = $effect->{old_primary_key};
        my $old_id    = $map->identity_key($source, $old_key);
        my $row       = $effect->{row};
        my $row_id    = $row ? refaddr($row) : undef;

        if ($operation eq 'install') {
            $final_by_row{$row_id} = {id => $old_id, source => $source, primary_key => $old_key, row => $row}
                if $row;
        }
        elsif ($operation eq 'tombstone') {
            $vacated{$old_id} = {id => $old_id, source => $source, primary_key => $old_key};
            delete $final_by_row{$row_id} if $row;
        }
        elsif ($operation eq 'move') {
            my $new_key = $effect->{new_primary_key};
            my $new_id  = $map->identity_key($source, $new_key);
            $vacated{$old_id}      = {id => $old_id, source => $source, primary_key => $old_key};
            $final_by_row{$row_id} = {id => $new_id, source => $source, primary_key => $new_key, row => $row}
                if $row;
        }
        else {
            die "Unknown identity effect '$operation'";
        }
    }

    my %claims;
    for my $claim (values %final_by_row) {
        my $current = $claims{$claim->{id}};
        croak "Different live Row identity cells would have the same database identity after commit"
            if $current && $current->{row} != $claim->{row};
        $claims{$claim->{id}} = $claim;
    }

    my @vacated            = map { $vacated{$_} } sort keys %vacated;
    my @claims             = map { $claims{$_} } sort keys %claims;
    my @invalidated_claims = grep {
        my $claim = $_;
        grep { $self->_invalidation_matches($_, $claim->{source}, $claim->{primary_key}) } @$invalidations;
    } @claims;

    my $copy = $map->_copy_for_preflight;
    $copy->remove($_->{source}, $_->{primary_key}) for @vacated;
    $copy->remove($_->{source}, $_->{primary_key}) for @invalidated_claims;
    $copy->tombstone($_->{source}, $_->{primary_key})
        for grep { !$claims{$_->{id}} } @vacated;
    $copy->install($_->{source}, $_->{primary_key}, $_->{row}, revive => 1)
        for @claims;

    return {
        vacated            => \@vacated,
        invalidated_claims => \@invalidated_claims,
        tombstone          => [grep { !$claims{$_->{id}} } @vacated],
        claims             => \@claims,
    };
}

=pod

=item $bool = $scope->_invalidation_matches($effect, $source, \@primary_key)

Matches one compact invalidation against an identity.

=cut

sub _invalidation_matches {
    my $self = shift;
    my ($effect, $source, $primary_key) = @_;
    return 1 if $effect->{kind} eq 'all';
    return 0 unless $effect->{source} == $source;
    return 1 if $effect->{kind} eq 'source';
    return 0 unless $effect->{kind} eq 'key';
    return 0 unless @{$effect->{primary_key}} == @$primary_key;
    for my $idx (0 .. $#$primary_key) {
        return 0 if $effect->{primary_key}->[$idx] ne $primary_key->[$idx];
    }
    return 1;
}

=pod

=item $scope->_apply_invalidations($parent, \@effects)

Applies invalidations to the parent before fresh child state and identities.

=cut

sub _apply_invalidations {
    my $self = shift;
    my ($parent, $effects) = @_;

    for my $effect (@$effects) {
        if ($effect->{kind} eq 'all') {
            $parent->invalidate_all($effect->{reason});
        }
        elsif ($effect->{kind} eq 'source') {
            $parent->invalidate_source($effect->{source}, $effect->{reason});
        }
        elsif ($effect->{kind} eq 'key') {
            $parent->invalidate_key($effect->{source}, $effect->{primary_key}, $effect->{reason});
        }
        else {
            die "Unknown row invalidation '$effect->{kind}'";
        }
    }
    return;
}

=pod

=item $scope->_apply_identity_plan($parent, $plan)

Applies a preflighted identity plan in collision-safe phases.

=cut

sub _apply_identity_plan {
    my $self = shift;
    my ($parent, $plan) = @_;
    my $map = $parent->{+IDENTITY_MAP};

    # Keep this phase order identical to the preflight simulation above.
    $map->remove($_->{source}, $_->{primary_key})                          for @{$plan->{vacated}};
    $map->remove($_->{source}, $_->{primary_key})                          for @{$plan->{invalidated_claims}};
    $parent->_hide_identity($_->{source}, $_->{primary_key})               for @{$plan->{tombstone}};
    $map->install($_->{source}, $_->{primary_key}, $_->{row}, revive => 1) for @{$plan->{claims}};
    return;
}

=pod

=item $scope->_row_tick

Performs a small dead-lineage sweep after every thirty-two installations.

=cut

sub _row_tick {
    my $self = shift;
    $self->{+ROW_OPERATIONS}++;
    return unless $self->{+ROW_OPERATIONS} % 32 == 0;

    my $rows = $self->{+ROWS};
    # Insertions may restart hash iteration; this best-effort pass only removes
    # collected weak slots, so skipped slots are safe to revisit later.
    for (1 .. 64) {
        my ($lineage, $row) = each %$rows;
        last                     unless defined $lineage;
        delete $rows->{$lineage} unless $row;
    }
    return;
}

=pod

=item $scope->_release

Releases all child-owned row state and compact effects.

=cut

sub _release {
    my $self = shift;
    for my $row (values %{$self->{+ROWS}}) {
        next unless $row && $ROW_STATES{$row};
        delete $ROW_STATES{$row}->{$self->{+ID}};
        delete $ROW_STATES{$row} unless keys %{$ROW_STATES{$row}};
    }
    $self->{+ROWS}                = {};
    $self->{+ROW_OPERATIONS}      = 0;
    $self->{+EFFECTS}             = [];
    $self->{+INVALIDATIONS}       = [];
    $self->{+INVALIDATED_SOURCES} = {};
    $self->{+INVALIDATED_KEYS}    = {};
    delete $self->{+INVALIDATED_ALL};
    $self->{+IDENTITY_MAP}->clear;
    return;
}

=pod

=item $summary = $scope->_diagnostic_summary

=item $state = $scope->_diagnostic_state($row)

Private observation used only by the test probe.

=back

=cut

sub _diagnostic_state { $_[0]->state_for($_[1]) }

sub _diagnostic_summary {
    my $self   = shift;
    my $states = 0;
    $states++ for grep { $_ && $self->state_for($_) } values %{$self->{+ROWS}};
    return {
        id               => $self->{+ID},
        kind             => $self->{+KIND},
        epoch            => $self->{+EPOCH},
        status           => $self->{+STATUS},
        states           => $states,
        row_slots        => scalar(keys %{$self->{+ROWS}}),
        effects          => scalar(@{$self->{+EFFECTS}}),
        invalidations    => scalar(@{$self->{+INVALIDATIONS}}),
        invalidated_keys => scalar(keys %{$self->{+INVALIDATED_KEYS}}),
        rollback_only    => $self->{+ROLLBACK_ONLY},
        work_started     => $self->{+WORK_STARTED} ? 1 : 0,
        identity         => $self->{+IDENTITY_MAP}->_diagnostic_summary,
    };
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
