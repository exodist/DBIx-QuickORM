package DBIx::QuickORM::Connection::RowData;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/confess croak carp/;
use Scalar::Util qw/reftype blessed/;

use DBIx::QuickORM::Affinity();

use constant STORED           => 'stored';
use constant PENDING_RAW      => 'pending_raw';
use constant PENDING_INFLATED => 'pending_inflated';
use constant PENDING_LITERAL  => 'pending_literal';
use constant DESYNC           => 'desync';
use constant TRANSACTION      => 'transaction';
use constant ROW_DATA         => 'row_data';
use constant INFLATED         => 'inflated';
use constant INFLATED_DIRTY   => 'inflated_dirty';
use constant STORED_CLEAR     => 'stored_clear';

use Importer Importer => 'import';
our @EXPORT_OK = qw{
    STORED
    PENDING_RAW
    PENDING_INFLATED
    PENDING_LITERAL
    DESYNC
    TRANSACTION
    ROW_DATA
    INFLATED
    STORED_CLEAR
};

use Object::HashBase qw{
    +connection
    +source
    +stack
    +invalid
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Connection::RowData - Per-row state tracked across a
transaction stack.

=head1 DESCRIPTION

Holds the mutable state behind a single row for one connection: the stored
(as-fetched) raw data, pending raw values, pending inflated values, pending
SQL literals, and a desync map flagging fields whose stored value changed
underneath a pending edit. The state is
kept as a stack of frames keyed by transaction, so that committing or rolling
back a transaction merges or discards the right frame.

The frame stack always mirrors the connection's transaction nesting: when a
state frame is pushed for a transaction, carrier frames are inserted for any
open transactions between the current frame's transaction and the new one,
each starting as a copy of the data beneath it. When a transaction commits,
its frame merges into the frame immediately below it (and no further), so
data committed inside a savepoint is still discarded if an enclosing
transaction later rolls back.

A row becomes invalid when the transaction it was created in rolls back, or
when explicitly invalidated; an invalid row has an empty stack and a reason.

The state-frame keys (C<STORED>, C<PENDING_RAW>, C<PENDING_INFLATED>,
C<PENDING_LITERAL>, C<DESYNC>, C<TRANSACTION>, C<ROW_DATA>,
C<STORED_CLEAR>) are available as exported constants. C<STORED_CLEAR> is a
per-field set removing distrusted stored values during a state merge. The set
survives transaction-frame commits until it clears the lower frame, unless a
later stored value supersedes it.

C<INFLATED> names the non-frame cache of typed field values. When STORED
changes or a stored field is cleared, only inflated entries for those fields
are evicted. Transaction frames remember those fields so rollback can evict
values inflated from discarded raw state.

=head1 SYNOPSIS

    my $data = DBIx::QuickORM::Connection::RowData->new(
        source     => $source,
        connection => $connection,
    );

    my $stored   = $data->stored_data;
    my $raw      = $data->pending_raw_data;
    my $inflated = $data->pending_inflated_data;
    my $literal  = $data->pending_literal_data;

=head1 ATTRIBUTES

=over 4

=item connection

The owning L<DBIx::QuickORM::Connection>, stored internally as a coderef and
returned resolved by the C<connection> method.

=item source

The row's source object (consumes C<DBIx::QuickORM::Role::Source>), stored
internally as a coderef and returned resolved by the C<source> method.

=item stack

Arrayref of state frames, newest first. Empty when the row is invalid.

=item invalid

The reason string when the row has been invalidated.

=back

=head1 EXPORTS

Nothing is exported by default. The following state-frame key constants may
be imported by name:

=over 4

=item STORED

=item PENDING_RAW

=item PENDING_INFLATED

=item PENDING_LITERAL

=item DESYNC

=item TRANSACTION

=item ROW_DATA

=item INFLATED

A non-frame slot (C<< { field => inflated } >>) holding the value last computed
for a typed field. It is sparse, holds both reference and scalar inflations,
and is not part of the transaction stack. An entry is deleted when that field's
STORED value changes.

=item STORED_CLEAR

A per-field state set used internally to remove distrusted STORED values. A
transaction frame carries the set through commit folds until it reaches the
frame whose value must be cleared.

=back

=head1 PUBLIC METHODS

=over 4

=item $bool = $data->valid

True when the row has a live active state.

=item $reason = $data->invalid

False when the row is valid, otherwise the invalidation reason string. Note
that the reason may itself be an explicitly falsy value (0 or ''), so this is
not a reliable invalidity predicate; use C<valid> (or a row's C<is_invalid>)
when you need a boolean.

=cut

sub valid   { $_[0]->active(no_fatal => 1) ? 1 : 0 }
sub invalid { $_[0]->active(no_fatal => 1) ? 0 : ($_[0]->{+INVALID} //= 'Unknown') }

=pod

=item $data->invalidate(reason => $why)

Marks the row invalid with the given reason (defaulting to the call site),
clears the state stack, and warns if pending data was discarded.

=cut

sub invalidate {
    my $self   = shift;
    my %params = @_;

    # Definedness, not truthiness: an explicit falsy reason ('' or 0) is a real
    # reason and must survive.
    my $reason = $params{reason};
    unless (defined $reason) {
        my @caller = caller;
        $reason = "unknown at $caller[1] line $caller[2]";
    }

    $self->{+INVALID} = $reason;

    # Only warn when the resolved active frame genuinely holds pending data;
    # falling back to a bottom frame that a rolled-back transaction left behind
    # produced spurious "pending data" warnings.
    carp "Row invalidated with pending data" if $self->has_pending;

    $self->{+STACK} = [];
    $self->_evict_inflated;
}

=pod

=item $source = $data->source

The resolved source object.

=item $connection = $data->connection

The resolved connection object.

=item $href = $data->stored_data

=item $href = $data->pending_raw_data

=item $href = $data->pending_inflated_data

=item $href = $data->pending_literal_data

=item $txn = $data->transaction

=item $bool = $data->has_pending

The data accessors return the respective fields of the active state frame.
C<has_pending> is true when that frame contains pending raw data or SQL
literals.

=back

=cut

sub source     { $_[0]->{+SOURCE}->() }
sub connection { $_[0]->{+CONNECTION}->() }

sub stored_data           { $_[0]->active->{+STORED} }
sub pending_raw_data      { $_[0]->active->{+PENDING_RAW} }
sub pending_inflated_data { $_[0]->active->{+PENDING_INFLATED} }
sub pending_literal_data  { $_[0]->active->{+PENDING_LITERAL} }
sub transaction           { $_[0]->active->{+TRANSACTION} }

sub has_pending {
    my $self   = shift;
    my $active = $self->active(no_fatal => 1) or return 0;
    return $self->_has_pending($active);
}

sub init {
    my $self = shift;

    my $src = $self->{+SOURCE}     or confess "'source' is required";
    my $con = $self->{+CONNECTION} or confess "'connection' is required";

    my ($src_sub, $src_obj);
    if ((reftype($src) // '') eq 'CODE') {
        $src_sub = $src;
        $src_obj = $src_sub->();
    }
    else {
        $src_obj = $src;
        $src_sub = sub { $src_obj };
    }

    croak "'source' must be either a blessed object that consumes the role 'DBIx::QuickORM::Role::Source', or a coderef that returns such an object"
        unless $src_obj && blessed($src_obj) && $src_obj->DOES('DBIx::QuickORM::Role::Source');

    my ($con_sub, $con_obj);
    if ((reftype($con) // '') eq 'CODE') {
        $con_sub = $con;
        $con_obj = $con_sub->();
    }
    else {
        $con_obj = $con;
        $con_sub = sub { $con_obj };
    }

    croak "'connection' must be either a blessed instance of 'DBIx::QuickORM::Connection', or a coderef that returns such an object"
        unless $con_obj && blessed($con_obj) && $con_obj->isa('DBIx::QuickORM::Connection');

    $self->{+CONNECTION} = $con_sub;
    $self->{+SOURCE}     = $src_sub;

    # Rebuild any provided stack through _up_state so carrier frames are
    # inserted for open transactions; the stack must mirror txn nesting.
    my $stack = $self->{+STACK} // [];
    $self->{+STACK} = [];
    $self->_up_state($_) for reverse @$stack;
}

=pod

=over 4

=item $frame = $data->active

=item $frame = $data->active(no_fatal => 1)

Returns the active (top) state frame, first resolving the stack: a frame
whose transaction rolled back is discarded, a frame whose transaction
committed is merged into the frame immediately below it. Confesses when the
row is invalid unless C<no_fatal> is set, in which case it returns nothing.

=cut

sub active {
    my $self   = shift;
    my %params = @_;

    my $stack = $self->{+STACK};
    while (@$stack) {
        my $frame = $stack->[0];
        my $txn   = $frame->{+TRANSACTION} or last;    # No txn, base state

        # A dataless frame on top means every frame that held this row's data
        # was discarded with a rolled-back transaction; it cannot represent
        # the row, discard it too.
        unless (exists($frame->{+STORED}) || exists($frame->{+PENDING_RAW}) || exists($frame->{+PENDING_LITERAL})) {
            shift @$stack;
            next;
        }

        my $res  = $txn->result // last;    # Undef means still open
        my $done = shift @$stack;
        unless ($res) {
            if (exists $done->{+INFLATED_DIRTY}) {
                my $dirty = $done->{+INFLATED_DIRTY};
                $self->_evict_inflated($dirty ? [keys %$dirty] : undef);
            }
            next;
        }

        if (@$stack) {
            # Committed: fold into the immediate next frame only. If that
            # frame's transaction later rolls back, the merged data is
            # discarded along with it.
            $self->_merge_state($done, $stack->[0], preserve_inflated => 1);
        }
        else {
            # Frame fill guarantees no open outer transaction exists when the
            # stack empties under a committed frame, so it becomes the base.
            delete $done->{+TRANSACTION};
            delete $done->{+INFLATED_DIRTY};
            delete $done->{+STORED_CLEAR};
            push @$stack => $done;
        }
    }

    return $stack->[0] if @$stack;

    $self->{+INVALID} //= "Likely inserted during a transaction that was rolled back";

    return if $params{no_fatal};
    confess "This row is invalid (Reason: $self->{+INVALID})";
}

=pod

=item $data->change_state($state)

Applies a new state frame: merges it into the active frame when they share a
transaction (or neither has one), otherwise pushes it as a new frame. Croaks
when asked to merge down a rolled-back transaction.

=back

=cut

sub change_state {
    my $self = shift;
    my ($state) = @_;

    my $active = $self->active(no_fatal => 1);
    unless ($active) {
        # Resurrecting an invalidated row: drop the stale invalidation reason so
        # a later access does not report the old reason on a now-valid row.
        delete $self->{+INVALID};
        return $self->_up_state($state);
    }

    my $row_txn   = $active->{+TRANSACTION};
    my $state_txn = $state->{+TRANSACTION};

    my $state_res = $state_txn ? $state_txn->result : undef;

    croak "Refusing to merge down a rolled-back transaction" if defined($state_res) && !$state_res;

    my $merge = 0;
    $merge ||= !($row_txn || $state_txn);
    $merge ||= $state_txn && $row_txn && $state_txn == $row_txn;

    if ($merge) {
        # If the transactions are the same, or if there are no txns for either, just merge.
        $self->_merge_state($state, $active);
    }
    else {
        $self->_up_state($state);
    }

    return $self;
}

=pod

=over 4

=item $bool = $data->compare_field($field, \%a, \%b)

=item $bool = $data->compare_field($field, \%a, \%b, $source, $connection)

Returns true when the named field compares equal between two field hashes,
using the field's type comparator when one exists and otherwise comparing by
affinity. Treats existence and definedness mismatches as unequal.

C<$source> and C<$connection> are optional and default to the row's own
source and connection; callers that already hold them (or that compare
against a different source) may pass them to avoid the lookup.

=back

=cut

sub compare_field {
    my $self = shift;
    my ($field, $ah, $bh, $source, $connection) = @_;

    $source     //= $self->source;
    $connection //= $self->connection;

    my $ae = exists $ah->{$field};
    my $be = exists $bh->{$field};
    return 0 if ($ae xor $be);       # One exists, one does not
    return 1 if (!$ae) && (!$be);    # Neither exists

    my $a = $ah->{$field};
    my $b = $bh->{$field};

    my $ad = defined($a);
    my $bd = defined($b);
    return 0 if ($ad xor $bd);       # One is defined, one is not
    return 1 if (!$ad) && (!$bd);    # Neither is defined

    # A fetched projection may contain a SQL expression alias that is not a
    # source column. It cannot have a typed inflated entry, but RowData still
    # needs to decide whether its raw value changed without asking the source
    # for nonexistent column metadata.
    return $a eq $b unless $source->has_field($field);

    my $affinity = $source->field_affinity($field, $connection->dialect);
    my $type     = $source->field_type($field);

    # true if same, false if different
    return $type->qorm_compare($a, $b) if $type;

    # true if same, false if different
    return DBIx::QuickORM::Affinity::compare_affinity_values($affinity, $a, $b);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $fields = $data->_changed_stored_fields($into, $stored)

Return the fields whose incoming STORED values differ from the target frame.
Transaction frames compare every incoming field so rollback knows which
later inflations to evict. Base frames compare only fields with cached
inflations or pending changes; the remaining raw values can be replaced
without a typed comparison.

=item $data->_evict_inflated(\@fields)

Delete cached inflations for the listed fields. With no field list, clear the
entire inflated view.

=item $data->_mark_inflated_dirty($frame, \@fields)

Record changed STORED fields on a transaction frame so rollback can evict any
values inflated from that frame. With no field list, mark the whole view.

=item $bool = $data->_has_pending($frame)

True when a frame has pending raw values or pending SQL literals. A pending
inflated value is only a cache for a corresponding raw value and does not make
a row writable by itself.

=cut

sub _changed_stored_fields {
    my $self = shift;
    my ($into, $stored) = @_;

    my $current    = $into->{+STORED} // {};
    my $source     = $self->source;
    my $connection = $self->connection;
    my @fields     = keys %$stored;

    unless ($into->{+TRANSACTION}) {
        my %tracked;
        $tracked{$_} = 1 for keys %{$self->{+INFLATED}        // {}};
        $tracked{$_} = 1 for keys %{$into->{+PENDING_RAW}     // {}};
        $tracked{$_} = 1 for keys %{$into->{+PENDING_LITERAL} // {}};
        @fields      = grep { $tracked{$_} } @fields;
    }

    return [grep { !$self->compare_field($_, $current, $stored, $source, $connection) } @fields];
}

sub _evict_inflated {
    my $self = shift;
    my ($fields) = @_;

    my $inflated = $self->{+INFLATED} or return;
    unless ($fields) {
        delete $self->{+INFLATED};
        return;
    }

    delete @{$inflated}{@$fields};
    delete $self->{+INFLATED} unless keys %$inflated;
    return;
}

sub _mark_inflated_dirty {
    my $self = shift;
    my ($frame, $fields) = @_;

    return unless $frame->{+TRANSACTION};
    return if exists($frame->{+INFLATED_DIRTY}) && !defined($frame->{+INFLATED_DIRTY});

    unless ($fields) {
        $frame->{+INFLATED_DIRTY} = undef;
        return;
    }

    return unless @$fields;
    my $dirty = $frame->{+INFLATED_DIRTY} //= {};
    $dirty->{$_} = 1 for @$fields;
    return;
}

sub _has_pending {
    my $self = shift;
    my ($frame) = @_;

    return 1 if $frame->{+PENDING_RAW}     && keys %{$frame->{+PENDING_RAW}};
    return 1 if $frame->{+PENDING_LITERAL} && keys %{$frame->{+PENDING_LITERAL}};
    return 0;
}

=pod

=item $data->_up_state($state)

Pushes a new state frame onto the stack. When the state carries a
transaction, carrier frames are first inserted for any open transactions
between the current top frame and the new one, and the new frame starts as a
copy of the data beneath it with the state merged in. Croaks when there is
already a base state and the new frame carries no transaction.

=cut

sub _up_state {
    my $self = shift;
    my ($state) = @_;

    my $stack = $self->{+STACK};
    croak "There is already a base state, and no txn was provided" if @$stack && !$state->{+TRANSACTION};

    my $txn = $state->{+TRANSACTION};

    unless ($txn) {
        if (my $clear = $state->{+STORED_CLEAR}) {
            delete @{$state->{+STORED}}{keys %$clear} if $state->{+STORED};
            delete @{$state->{+DESYNC}}{keys %$clear} if $state->{+DESYNC};
        }
        delete $state->{+STORED_CLEAR};
        unshift @$stack => $state;
        return $self;
    }

    $self->_fill_frames($txn);

    my $frame = $self->_carry_frame($txn);
    unshift @$stack => $frame;
    $self->_merge_state($state, $frame);

    # Explicit "clear" markers (a data key present but false) must survive on
    # the frame so they still clear the layer below when this frame merges
    # down on commit.
    for my $key (STORED, PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, DESYNC) {
        next unless exists $state->{$key} && !exists $frame->{$key};
        my $value = $state->{$key};
        if    (ref($value) eq 'HASH' && !keys %$value) { $frame->{$key} = {} }
        elsif (!$value)                                { $frame->{$key} = undef }
    }

    return $self;
}

=pod

=item $data->_fill_frames($txn)

Insert carrier frames for every open transaction between the current top
frame's transaction and C<$txn>, so the stack mirrors the connection's
transaction nesting.

=cut

sub _fill_frames {
    my $self = shift;
    my ($txn) = @_;

    my $stack     = $self->{+STACK};
    my $below_txn = @$stack    ? $stack->[0]->{+TRANSACTION} : undef;
    my $below_id  = $below_txn ? $below_txn->id              : undef;

    for my $open (@{$self->connection->transactions}) {
        next unless $open && !defined($open->result);
        next if defined($below_id) && $open->id <= $below_id;
        last if $open->id >= $txn->id;
        unshift @$stack => $self->_carry_frame($open);
    }

    return $self;
}

=pod

=item $frame = $data->_carry_frame($txn)

Build a new frame owned by C<$txn> carrying a shallow copy of the data in
the current top frame (if any).

=cut

sub _carry_frame {
    my $self = shift;
    my ($txn) = @_;

    my $frame = {TRANSACTION() => $txn};

    my $below = $self->{+STACK}->[0] or return $frame;

    for my $key (STORED, PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, DESYNC) {
        next unless exists $below->{$key};
        my $val = $below->{$key};
        $frame->{$key} = ref($val) eq 'HASH' ? {%$val} : $val;
    }

    return $frame;
}

=pod

=item $data->_merge_state($merge, $into, %params)

Merges the C<$merge> state frame into the C<$into> frame, reconciling
stored, pending, and desync fields. C<preserve_inflated> keeps inflations when
a committed frame is folded down without changing the visible values. A
C<STORED_CLEAR> set removes only the named stored/desync fields and survives
on transaction frames; an incoming stored value for a field supersedes its
clear.

=item $data->_merge_pending_maps($merge, $into)

Merge the pending raw, inflated, and literal maps while keeping their
per-field provenance mutually exclusive. Empty pending maps carried by a
frame are retained because an empty C<PENDING_RAW> marks a valid, unstored row.

=back

=cut

sub _merge_state {
    my $self = shift;
    my ($merge, $into, %params) = @_;

    die "No merge target frame provided" unless $into;

    if (my $stored = $merge->{+STORED}) {
        my $changed = $self->_changed_stored_fields($into, $stored);
        $self->_evict_inflated($changed) unless $params{preserve_inflated};
        $self->_mark_inflated_dirty($into, $changed);

        if ($self->_has_pending($into)) {
            my $pending_raw     = $into->{+PENDING_RAW}     // {};
            my $pending_literal = $into->{+PENDING_LITERAL} // {};
            for my $field (@$changed) {
                $into->{+DESYNC}->{$field} = 1
                    if exists($pending_raw->{$field}) || exists($pending_literal->{$field});
            }
        }
        else {
            delete $into->{+DESYNC};
        }

        $into->{+STORED} = $into->{+STORED} ? {%{$into->{+STORED}}, %{$stored}} : {%$stored};

        if (my $clear = $into->{+STORED_CLEAR}) {
            delete @{$clear}{keys %$stored};
            delete $into->{+STORED_CLEAR} unless keys %$clear;
        }
    }
    elsif (exists $merge->{+STORED}) {
        $self->_evict_inflated unless $params{preserve_inflated};
        $self->_mark_inflated_dirty($into, undef);

        # A stored-clear marker (from a delete). On a transaction frame it must
        # survive as an explicit undef so it still clears the layer below when
        # this frame merges down on commit; only the base frame may delete it.
        if ($into->{+TRANSACTION}) { $into->{+STORED} = undef }
        else                       { delete $into->{+STORED} }
        delete $into->{+DESYNC};
        delete $merge->{+DESYNC};
        delete $into->{+STORED_CLEAR};
        delete $merge->{+STORED_CLEAR};
    }

    if (my $clear = $merge->{+STORED_CLEAR}) {
        my @fields = grep { !($merge->{+STORED} && exists $merge->{+STORED}->{$_}) } keys %$clear;

        if (@fields) {
            delete @{$into->{+STORED}}{@fields} if $into->{+STORED};
            delete @{$into->{+DESYNC}}{@fields} if $into->{+DESYNC};
            $self->_evict_inflated(\@fields);
            $self->_mark_inflated_dirty($into, \@fields);

            if ($into->{+TRANSACTION}) {
                my $into_clear = $into->{+STORED_CLEAR} //= {};
                $into_clear->{$_} = 1 for @fields;
            }
        }
    }

    delete $into->{+DESYNC} if exists $merge->{+DESYNC} && !$merge->{+DESYNC};

    $self->_merge_pending_maps($merge, $into);

    delete $into->{+DESYNC} unless $self->_has_pending($into);

    return $self;
}

sub _merge_pending_maps {
    my $self = shift;
    my ($merge, $into) = @_;

    my %merged_pending_fields;
    $merged_pending_fields{$_} = 1 for keys %{$merge->{+PENDING_RAW}     // {}};
    $merged_pending_fields{$_} = 1 for keys %{$merge->{+PENDING_LITERAL} // {}};

    for my $key (PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL) {
        if (my $pending = $merge->{$key}) {
            $into->{$key} = $into->{$key} ? {%{$into->{$key}}, %$pending} : {%$pending};
        }
        elsif (exists $merge->{$key}) {
            # A pending-clear marker (from a successful insert/update). Keep it
            # as an explicit undef on a transaction frame so the clear still
            # propagates to the layer below on commit; only the base may delete.
            if ($into->{+TRANSACTION}) { $into->{$key} = undef }
            else                       { delete $into->{$key} }
        }
    }

    if (my $raw = $merge->{+PENDING_RAW}) {
        my @fields = keys %$raw;
        delete @{$into->{+PENDING_LITERAL}}{@fields} if @fields && $into->{+PENDING_LITERAL};

        my $merge_inflated = $merge->{+PENDING_INFLATED} // {};
        my @uncached       = grep { !exists $merge_inflated->{$_} } @fields;
        delete @{$into->{+PENDING_INFLATED}}{@uncached} if @uncached && $into->{+PENDING_INFLATED};
    }

    if (my $literal = $merge->{+PENDING_LITERAL}) {
        my @fields = keys %$literal;
        delete @{$into->{+PENDING_RAW}}{@fields}      if @fields && $into->{+PENDING_RAW};
        delete @{$into->{+PENDING_INFLATED}}{@fields} if @fields && $into->{+PENDING_INFLATED};
    }

    # A pending inflation is only a cache for a corresponding raw value.
    # Enforce that invariant after clear markers and cross-map replacement.
    if (my $inflated = $into->{+PENDING_INFLATED}) {
        my $raw = $into->{+PENDING_RAW} // {};
        delete @{$inflated}{grep { !exists $raw->{$_} } keys %$inflated};
    }

    for my $key (PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL) {
        next unless $into->{$key} && !keys %{$into->{$key}};
        my $carried_empty = exists($merge->{$key}) && ref($merge->{$key}) eq 'HASH' && !keys %{$merge->{$key}};
        delete $into->{$key} unless $carried_empty;
    }

    my $desync = $merge->{+DESYNC} // {};
    if (my $current = $into->{+DESYNC}) {
        delete @{$current}{grep { !exists $desync->{$_} } keys %merged_pending_fields};
    }

    if (keys %$desync) {
        $into->{+DESYNC} = $into->{+DESYNC} ? {%{$into->{+DESYNC}}, %$desync} : {%$desync}
            if $self->_has_pending($merge);
    }

    delete $into->{+DESYNC}
        if $into->{+DESYNC} && !keys %{$into->{+DESYNC}};

    return $self;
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
