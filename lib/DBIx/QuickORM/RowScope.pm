package DBIx::QuickORM::RowScope;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Hash::Util::FieldHash qw/fieldhash/;
use Scalar::Util qw/blessed weaken/;

use DBIx::QuickORM::IdentityMap;
use DBIx::QuickORM::RowState;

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
};

fieldhash my %ROW_STATES;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::RowScope - Row identity and state at one transaction level.

=head1 DESCRIPTION

A RowScope owns one level of a connection's row identity and mutable RowState.
The connection strongly owns the active scope stack; parent links, row
facades, and identity entries are weak. Full state remains alive only while
its facade does.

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

Whether database identities resolve to one live facade.

=item cache

Whether adequate current-scope state may avoid a database query.

=item internal

True for an ORM-created atomic operation boundary.

=item status

C<active>, C<committed>, C<rolled_back>, or C<unknown>.

=item identity_map

Scope-local L<DBIx::QuickORM::IdentityMap>.

=item rows

Weak lineage-to-facade index used to enumerate live scoped state.

=item row_operations

Counter used to amortize dead-lineage cleanup.

=item effects

Compact identity operations to apply after successful child close.

=item rollback_only

Reason the scope can no longer commit.

=item work_started

True after database work occurs inside the scope.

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

    $self->{+STATUS}         = 'active';
    $self->{+IDENTITY_MAP}   = DBIx::QuickORM::IdentityMap->new(epoch => $self->{+EPOCH});
    $self->{+ROWS}           = {};
    $self->{+ROW_OPERATIONS} = 0;
    $self->{+EFFECTS}        = [];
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

=item $scope->assert_active

Report or require an active scope.

=cut

sub active     { $_[0]->{+STATUS} eq 'active' ? 1 : 0 }
sub closed     { $_[0]->active                ? 0 : 1 }
sub connection { $_[0]->{+CONNECTION} }
sub parent     { $_[0]->{+PARENT} }
sub id         { $_[0]->{+ID} }
sub kind       { $_[0]->{+KIND} }
sub epoch      { $_[0]->{+EPOCH} }
sub dedup      { $_[0]->{+DEDUP} }
sub cache      { $_[0]->{+CACHE} }
sub internal   { $_[0]->{+INTERNAL} }
sub status     { $_[0]->{+STATUS} }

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
        $scope->{+IDENTITY_MAP}->lookup($source, $primary_key)        if $status eq 'dead';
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
    $self->assert_active;
    return $row unless $self->{+DEDUP};

    $self->{+IDENTITY_MAP}->install($source, $primary_key, $row, revive => 1);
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
    $self->assert_active;
    return 1 unless $self->{+DEDUP};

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

=item $state = $scope->install_state($row, $lineage, $state)

Associates state with a facade and lineage. The scope retains the facade
weakly; the facade's collection releases the state automatically.

=cut

sub install_state {
    my $self = shift;
    my ($row, $lineage, $state) = @_;
    $self->assert_active;
    croak "A blessed row facade is required"        unless blessed($row);
    croak "A scalar lineage identifier is required" unless defined($lineage) && !ref($lineage);
    croak "State must be a DBIx::QuickORM::RowState"
        unless blessed($state) && $state->isa('DBIx::QuickORM::RowState');
    croak "State belongs to another connection" unless $state->connection == $self->{+CONNECTION};

    my $current = $self->{+ROWS}->{$lineage};
    croak "Lineage '$lineage' belongs to another live facade" if $current && $current != $row;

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

sub state_for { $_[0]->active && $ROW_STATES{$_[1]} ? $ROW_STATES{$_[1]}->{$_[0]->{+ID}} : undef }

sub state_for_lineage {
    my $self      = shift;
    my ($lineage) = @_;
    my $row       = $self->{+ROWS}->{$lineage} or return undef;
    return $self->state_for($row);
}

=pod

=item $state = $scope->inherit_state($row, $lineage)

Copies parent state into this child with fresh typed caches. Returns nothing
when the parent has not materialized the lineage.

=cut

sub inherit_state {
    my $self = shift;
    my ($row, $lineage) = @_;
    $self->assert_active;
    my $parent = $self->{+PARENT} or croak "The base RowScope cannot inherit state";
    my $state;
    for (my $scope = $parent; $scope; $scope = $scope->{+PARENT}) {
        $state = $scope->state_for($row);
        last if $state;
    }
    return undef unless $state;
    return $self->install_state($row, $lineage, $state->clone_for_child);
}

=pod

=item $state = $scope->closest_ancestor_state($row)

Returns the nearest materialized state below this scope.

=cut

sub closest_ancestor_state {
    my $self = shift;
    my ($row) = @_;
    for (my $scope = $self->{+PARENT}; $scope; $scope = $scope->{+PARENT}) {
        my $state = $scope->state_for($row);
        return $state if $state;
    }
    return undef;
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
        my $row   = $self->{+ROWS}->{$lineage} or next;
        my $state = $self->state_for($row)     or next;
        croak "Cannot merge invalid row state for lineage '$lineage'" unless $state->valid;
        my $parent_row = $parent->{+ROWS}->{$lineage};
        croak "Parent lineage '$lineage' belongs to another live facade"
            if $parent_row && $parent_row != $row;
        my $parent_state = $parent->state_for($row);
        croak "Child state source differs from its parent state"
            if $parent_state && $parent_state->source != $state->source;
        croak "Child state connection differs from its parent state"
            if $parent_state && $parent_state->connection != $state->connection;
        push @states => {lineage => $lineage, row => $row, state => $state, parent_state => $parent_state};
    }

    my $identity_copy = $parent->{+IDENTITY_MAP}->_copy_for_preflight;
    my @effects       = map { $self->_preflight_effect($identity_copy, $_) } @{$self->{+EFFECTS}};
    return {
        scope_id => $self->{+ID},
        parent   => $parent,
        states   => \@states,
        effects  => \@effects,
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
    for my $action (@{$plan->{states}}) {
        my $target = $action->{parent_state};
        unless ($target) {
            $target = DBIx::QuickORM::RowState->new(
                connection => $self->{+CONNECTION},
                source     => $action->{state}->source,
            );
            $parent->install_state($action->{row}, $action->{lineage}, $target);
        }
        $target->replace_from($action->{state});
    }

    $self->_apply_effect($parent, $_) for @{$plan->{effects}};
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

=item $scope->_hide_identity($source, \@raw_primary_key, $row)

Hides an ancestor identity in a child scope. A base scope has no ancestor to
hide, so it removes the local identity without retaining a tombstone.

=cut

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

Stores a compact identity effect with a weak facade reference.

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

=item $effect = $scope->_preflight_effect($identity_map, $effect)

Simulates one identity effect against a private map and returns a close-time
copy. Applying effects in order detects conflicts within the complete plan.

=cut

sub _preflight_effect {
    my $self = shift;
    my ($identity_map, $effect) = @_;
    my $row  = $effect->{row};
    my $copy = {
        %$effect,
        old_primary_key => [@{$effect->{old_primary_key}}],
        ($effect->{new_primary_key} ? (new_primary_key => [@{$effect->{new_primary_key}}]) : ()),
        ($row                       ? (row             => $row)                            : ()),
    };

    if ($effect->{operation} eq 'install') {
        $identity_map->install($effect->{source}, $effect->{old_primary_key}, $row, revive => 1) if $row;
    }
    elsif ($effect->{operation} eq 'tombstone') {
        $identity_map->tombstone($effect->{source}, $effect->{old_primary_key}, $row);
    }
    elsif ($effect->{operation} eq 'move') {
        if ($row) {
            $identity_map->move($effect->{source}, $effect->{old_primary_key}, $effect->{new_primary_key}, $row);
        }
        else {
            $identity_map->tombstone($effect->{source}, $effect->{old_primary_key});
        }
    }
    else {
        die "Unknown identity effect '$effect->{operation}'";
    }
    return $copy;
}

=pod

=item $scope->_apply_effect($parent, $effect)

Applies one preflighted identity effect.

=cut

sub _apply_effect {
    my $self = shift;
    my ($parent, $effect) = @_;
    my $map = $parent->{+IDENTITY_MAP};
    my $row = $effect->{row};

    if ($effect->{operation} eq 'install') {
        $map->install($effect->{source}, $effect->{old_primary_key}, $row, revive => 1) if $row;
    }
    elsif ($effect->{operation} eq 'tombstone') {
        $map->tombstone($effect->{source}, $effect->{old_primary_key}, $row);
    }
    elsif ($effect->{operation} eq 'move') {
        if ($row) {
            $map->move($effect->{source}, $effect->{old_primary_key}, $effect->{new_primary_key}, $row);
        }
        else {
            $map->tombstone($effect->{source}, $effect->{old_primary_key});
        }
    }
    else {
        die "Unknown identity effect '$effect->{operation}'";
    }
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
        last                         unless defined $lineage;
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
    $self->{+ROWS}           = {};
    $self->{+ROW_OPERATIONS} = 0;
    $self->{+EFFECTS}        = [];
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
        id            => $self->{+ID},
        kind          => $self->{+KIND},
        epoch         => $self->{+EPOCH},
        status        => $self->{+STATUS},
        states        => $states,
        row_slots     => scalar(keys %{$self->{+ROWS}}),
        effects       => scalar(@{$self->{+EFFECTS}}),
        rollback_only => $self->{+ROLLBACK_ONLY},
        work_started  => $self->{+WORK_STARTED} ? 1 : 0,
        identity      => $self->{+IDENTITY_MAP}->_diagnostic_summary,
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
