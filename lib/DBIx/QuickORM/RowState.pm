package DBIx::QuickORM::RowState;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed weaken/;
use Storable qw/dclone/;

use DBIx::QuickORM::Affinity ();

use Importer Importer => 'import';
our @EXPORT_OK = qw{
    COMPLETE
    DESYNC
    INFLATED
    PENDING_BASIS
    PENDING_INFLATED
    PENDING_LITERAL
    PENDING_RAW
    STORED
};

use Object::HashBase qw{
    +connection
    +source
    +stored
    +complete
    +inflated
    +pending_raw
    +pending_inflated
    +pending_literal
    +pending_basis
    +desync
    +invalid
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::RowState - Mutable data for one row in one row scope.

=head1 DESCRIPTION

A RowState keeps the raw database observation, its exact field completeness,
typed-value caches, pending write provenance, and pending-write basis for one
row in one scope. Transaction nesting is represented by separate RowState
objects rather than frames inside this object.

Child state copies raw observations and pending proposals but starts with a
fresh stored-value cache. Cached pending typed values are copied because they
are part of the proposal. Replacing a parent from successful child state is
exact: fields absent from the child are absent from the parent afterward.

=head1 SYNOPSIS

    my $state = DBIx::QuickORM::RowState->new(
        connection => $connection,
        source     => $source,
    );

    $state->observe(stored => {id => 1, name => 'Ada'}, replace => 1);
    $state->stage_raw(name => 'Augusta');

=head1 ATTRIBUTES

=over 4

=item connection

Weak reference to the owning L<DBIx::QuickORM::Connection>.

=item source

Weak reference to the row's source.

=item stored

Raw values observed from the database.

=item complete

Set of fields represented by the stored observation.

=item inflated

Sparse typed-value cache derived from stored values.

=item pending_raw

Raw values proposed for a write.

=item pending_inflated

Sparse typed-value cache for pending raw values.

=item pending_literal

SQL literal values proposed for a write.

=item pending_basis

Stored field observations against which pending proposals were made.

=item desync

Set of pending fields whose stored basis changed.

=item invalid

Invalidation reason, when any.

=back

=head1 EXPORTS

Nothing is exported by default. The attribute key constants C<COMPLETE>,
C<DESYNC>, C<INFLATED>, C<PENDING_BASIS>, C<PENDING_INFLATED>,
C<PENDING_LITERAL>, C<PENDING_RAW>, and C<STORED> may be imported by name.

=head1 PUBLIC METHODS

=over 4

=item $bool = $state->valid

=item $reason = $state->invalid

Report whether this state is usable and, if not, why it was invalidated.

=item $bool = $state->has_stored

=item $bool = $state->has_pending

Report whether stored data or a pending write proposal is present.

=item $connection = $state->connection

=item $source = $state->source

Return the owning connection and source.

=item $href = $state->stored_data

=item $href = $state->pending_raw_data

=item $href = $state->pending_inflated_data

=item $href = $state->pending_literal_data

=item $href = $state->desynced_data

Return the corresponding internal view. Row-facing APIs return copies instead.

=cut

sub valid                 { defined($_[0]->{+INVALID})                                   ? 0     : 1 }
sub invalid               { $_[0]->valid                                                 ? undef : $_[0]->{+INVALID} }
sub has_stored            { ref($_[0]->{+STORED}) eq 'HASH' && keys(%{$_[0]->{+STORED}}) ? 1     : 0 }
sub connection            { $_[0]->{+CONNECTION} }
sub source                { $_[0]->{+SOURCE} }
sub stored_data           { $_[0]->{+STORED} }
sub pending_raw_data      { $_[0]->{+PENDING_RAW} }
sub pending_inflated_data { $_[0]->{+PENDING_INFLATED} }
sub pending_literal_data  { $_[0]->{+PENDING_LITERAL} }
sub desynced_data         { $_[0]->{+DESYNC} }

sub has_pending {
    my $self = shift;
    return 1 if $self->{+PENDING_RAW}     && keys %{$self->{+PENDING_RAW}};
    return 1 if $self->{+PENDING_LITERAL} && keys %{$self->{+PENDING_LITERAL}};
    return 0;
}

=pod

=item $state->init

Validates and weakens the connection and source references.

=cut

sub init {
    my $self = shift;

    my $connection = $self->{+CONNECTION};
    croak "'connection' must be a DBIx::QuickORM::Connection instance"
        unless blessed($connection) && $connection->isa('DBIx::QuickORM::Connection');

    my $source       = $self->{+SOURCE};
    my $valid_source = blessed($source) && $source->DOES('DBIx::QuickORM::Role::Source');
    croak "'source' must consume DBIx::QuickORM::Role::Source" unless $valid_source;

    weaken($self->{+CONNECTION});
    weaken($self->{+SOURCE});

    for my $key (STORED, COMPLETE, INFLATED, PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, DESYNC) {
        $self->{$key} = $self->_copy_map($self->{$key}) if $self->{$key};
    }

    my $pending_raw      = $self->{+PENDING_RAW}      // {};
    my $pending_inflated = $self->{+PENDING_INFLATED} // {};
    my $pending_literal  = $self->{+PENDING_LITERAL}  // {};
    croak "A pending field cannot be both raw and literal"
        if grep { exists $pending_literal->{$_} } keys %$pending_raw;
    croak "A pending inflated value requires a pending raw value"
        if grep { !exists $pending_raw->{$_} } keys %$pending_inflated;

    $self->{+PENDING_BASIS} = $self->_copy_basis($self->{+PENDING_BASIS}) if $self->{+PENDING_BASIS};
    return;
}

=pod

=item $child = $state->clone_for_child

Builds independent child state with the same raw observation and pending
proposal. The stored typed-value cache starts empty; pending typed values are
copied with the proposal.

=cut

sub clone_for_child {
    my $self = shift;
    croak "Cannot copy invalid row state" unless $self->valid;

    my %params = (
        connection => $self->{+CONNECTION},
        source     => $self->{+SOURCE},
    );

    for my $key (STORED, COMPLETE, PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, DESYNC) {
        $params{$key} = $self->_copy_map($self->{$key}) if $self->{$key};
    }

    $params{+PENDING_BASIS} = $self->_copy_basis($self->{+PENDING_BASIS}) if $self->{+PENDING_BASIS};
    return ref($self)->new(%params);
}

=pod

=item $child = $state->clone_proposal_for_child

Builds independent child state containing only the pending proposal, its
basis, and desynchronization markers. Stored observations are not copied.

=cut

sub clone_proposal_for_child {
    my $self = shift;
    croak "Cannot copy invalid row state" unless $self->valid;

    my %params = (
        connection => $self->{+CONNECTION},
        source     => $self->{+SOURCE},
    );

    for my $key (PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, DESYNC) {
        $params{$key} = $self->_copy_map($self->{$key}) if $self->{$key};
    }

    $params{+PENDING_BASIS} = $self->_copy_basis($self->{+PENDING_BASIS}) if $self->{+PENDING_BASIS};
    return ref($self)->new(%params);
}

=pod

=item $state->replace_from($child)

Replaces all row data with successful child state. The parent receives copies
of every map and no references to the child's map containers.

=cut

sub replace_from {
    my $self = shift;
    my ($child) = @_;

    return $self->apply_replacement($self->prepare_replacement($child));
}

=pod

=item $payload = $state->prepare_replacement($child)

Validates and copies a child state into an independent replacement payload.

=cut

sub prepare_replacement {
    my $self = shift;
    my ($child) = @_;

    croak "Replacement must be a RowState" unless blessed($child) && $child->isa(__PACKAGE__);
    croak "Cannot replace state from another source"
        unless $child->{+SOURCE} && $self->{+SOURCE} && $child->{+SOURCE} == $self->{+SOURCE};
    croak "Cannot replace state from another connection"
        unless $child->{+CONNECTION} && $self->{+CONNECTION} && $child->{+CONNECTION} == $self->{+CONNECTION};

    my %payload;

    for my $key (STORED, COMPLETE, INFLATED, PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, DESYNC) {
        $payload{$key} = $self->_copy_map($child->{$key}) if $child->{$key};
    }

    $payload{+PENDING_BASIS} = $self->_copy_basis($child->{+PENDING_BASIS}) if $child->{+PENDING_BASIS};
    $payload{+INVALID}       = $child->{+INVALID}                           if defined $child->{+INVALID};
    return \%payload;
}

=pod

=item $state->apply_replacement($payload)

Applies a prepared replacement using only hash assignments and deletions.

=cut

sub apply_replacement {
    my $self = shift;
    my ($payload) = @_;

    for my $key (STORED, COMPLETE, INFLATED, PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, PENDING_BASIS, DESYNC, INVALID) {
        if (exists $payload->{$key}) { $self->{$key} = $payload->{$key} }
        else                         { delete $self->{$key} }
    }

    return $self;
}

=pod

=item $state->observe(stored => \%raw, replace => $bool, clear_pending => $bool)

Applies a database observation. C<replace> makes its field set exact; otherwise
the observation extends known stored data. Pending proposals remain unless
C<clear_pending> is true, and are marked desynchronized when their basis no
longer matches.

=cut

sub observe {
    my $self   = shift;
    my %params = @_;

    croak "Missing required parameter 'stored'" unless exists $params{stored};
    croak "'stored' must be a hashref or undef" if defined($params{stored}) && ref($params{stored}) ne 'HASH';

    unless ($params{stored}) {
        delete $self->{+INVALID} if $params{replace};
        $self->_check_pending_basis({}, 1);
        delete $self->{+STORED};
        delete $self->{+COMPLETE};
        delete $self->{+INFLATED};
        $self->clear_pending if $params{clear_pending};
        return $self;
    }

    my $stored  = $params{stored};
    my $replace = $params{replace} ? 1 : 0;
    unless (keys %$stored) {
        if ($replace) {
            delete $self->{+INVALID};
            $self->_check_pending_basis({}, 1);
            delete $self->{+STORED};
            delete $self->{+COMPLETE};
            delete $self->{+INFLATED};
        }
        $self->clear_pending if $params{clear_pending};
        return $self;
    }

    delete $self->{+INVALID};
    my $changed = $self->_changed_fields($stored, $replace);
    $self->_evict_inflated($changed);
    $self->_check_pending_basis($stored, $replace);

    if ($replace) {
        $self->{+STORED}   = {%$stored};
        $self->{+COMPLETE} = {map { $_ => 1 } keys %$stored};
    }
    else {
        $self->{+STORED}   = {%{$self->{+STORED}   // {}}, %$stored};
        $self->{+COMPLETE} = {%{$self->{+COMPLETE} // {}}, map { $_ => 1 } keys %$stored};
    }

    $self->clear_pending if $params{clear_pending};
    return $self;
}

=pod

=item $state->stage_raw($field, $raw)

=item $state->stage_inflated($field, $raw, $inflated)

=item $state->stage_literal($field, $literal)

Stage one field with explicit value provenance. The first proposal captures
the current stored basis for later desync detection.

=cut

sub stage_raw {
    my $self = shift;
    my ($field, $raw) = @_;
    $self->_reset_proposal_field($field);
    $self->_capture_basis($field);
    $self->{+PENDING_RAW}->{$field} = $raw;
    delete $self->{+PENDING_INFLATED}->{$field} if $self->{+PENDING_INFLATED};
    delete $self->{+PENDING_LITERAL}->{$field}  if $self->{+PENDING_LITERAL};
    $self->_clean_empty_maps;
    return $self;
}

sub stage_inflated {
    my $self = shift;
    my ($field, $raw, $inflated) = @_;
    $self->stage_raw($field, $raw);
    $self->{+PENDING_INFLATED}->{$field} = $inflated;
    return $self;
}

sub stage_literal {
    my $self = shift;
    my ($field, $literal) = @_;
    $self->_reset_proposal_field($field);
    $self->_capture_basis($field);
    $self->{+PENDING_LITERAL}->{$field} = $literal;
    delete $self->{+PENDING_RAW}->{$field}      if $self->{+PENDING_RAW};
    delete $self->{+PENDING_INFLATED}->{$field} if $self->{+PENDING_INFLATED};
    $self->_clean_empty_maps;
    return $self;
}

=pod

=item $state->clear_pending

=item $state->clear_pending(@fields)

Clears all pending proposals, or only the named fields, including their basis
and desync markers.

=cut

sub clear_pending {
    my $self   = shift;
    my @fields = @_;

    unless (@fields) {
        delete @{$self}{PENDING_RAW(), PENDING_INFLATED(), PENDING_LITERAL(), PENDING_BASIS(), DESYNC()};
        return $self;
    }

    for my $key (PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, PENDING_BASIS, DESYNC) {
        delete @{$self->{$key}}{@fields} if $self->{$key};
    }

    $self->_clean_empty_maps;
    return $self;
}

=pod

=item $state->clear_stored(@fields)

Forgets distrusted stored fields and their typed cache entries. A pending
proposal for a forgotten field becomes desynchronized.

=cut

sub clear_stored {
    my $self   = shift;
    my @fields = @_;

    delete @{$self->{+STORED}}{@fields}   if $self->{+STORED};
    delete @{$self->{+COMPLETE}}{@fields} if $self->{+COMPLETE};
    $self->_evict_inflated(\@fields);

    my $pending = $self->_pending_fields;
    $self->{+DESYNC}->{$_} = 1 for grep { $pending->{$_} } @fields;
    $self->_clean_empty_maps;
    return $self;
}

=pod

=item $state->invalidate($reason)

Invalidates this state and releases all row data.

=cut

sub invalidate {
    my $self = shift;
    my ($reason) = @_;
    $reason //= 'Unknown';

    $self->{+INVALID} = $reason;
    delete @{$self}{STORED(), COMPLETE(), INFLATED(), PENDING_RAW(), PENDING_INFLATED(), PENDING_LITERAL(), PENDING_BASIS(), DESYNC()};
    return $self;
}

=pod

=item $bool = $state->compare_field($field, \%left, \%right)

Compares two raw field observations using the source type or affinity. Missing
and undefined values remain distinct.

=cut

sub compare_field {
    my $self = shift;
    my ($field, $left, $right) = @_;

    my $left_exists  = exists $left->{$field};
    my $right_exists = exists $right->{$field};
    return 0 if $left_exists xor $right_exists;
    return 1 unless $left_exists;

    my $left_value  = $left->{$field};
    my $right_value = $right->{$field};
    return 0 if defined($left_value) xor defined($right_value);
    return 1 unless defined $left_value;

    my $source = $self->{+SOURCE};
    return $left_value eq $right_value unless $source->has_field($field);

    my $type = $source->field_type($field);
    return $type->qorm_compare($left_value, $right_value) if $type;

    my $affinity = $source->field_affinity($field, $self->{+CONNECTION}->dialect);
    return DBIx::QuickORM::Affinity::compare_affinity_values($affinity, $left_value, $right_value);
}

=pod

=back

=head1 PRIVATE METHODS

=over 4

=item $copy = $state->_copy_basis($basis)

Copies the nested pending-basis map.

=cut

sub _copy_basis {
    my $self = shift;
    my ($basis) = @_;
    return $self->_copy_map($basis);
}

=pod

=item $copy = $state->_copy_map($map)

Deep-copies a state map so mutable typed values cannot cross scope boundaries.

=cut

sub _copy_map {
    my $self = shift;
    my ($map) = @_;

    local $@;
    my $copy;
    my $ok  = eval { $copy = dclone($map); 1 };
    my $err = $@;
    croak "Could not copy mutable row state across a scope boundary: $err" unless $ok;
    return $copy;
}

=pod

=item $state->_capture_basis($field)

Records the current stored existence and value the first time a field is
staged.

=cut

sub _capture_basis {
    my $self = shift;
    my ($field) = @_;
    return if exists($self->{+PENDING_BASIS}->{$field});

    my $exists = $self->{+STORED} && exists $self->{+STORED}->{$field};
    $self->{+PENDING_BASIS}->{$field} = {
        exists => $exists ? 1 : 0,
        ($exists ? (value => $self->{+STORED}->{$field}) : ()),
    };
    return;
}

=pod

=item $state->_reset_proposal_field($field)

Clears every pending representation and marker for one field before a new
proposal is staged.

=cut

sub _reset_proposal_field {
    my $self = shift;
    my ($field) = @_;
    for my $key (PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, PENDING_BASIS, DESYNC) {
        delete $self->{$key}->{$field} if $self->{$key};
    }
    $self->_clean_empty_maps;
    return;
}

=pod

=item $state->_check_pending_basis($stored, $replace)

Updates desync markers for pending fields covered by an observation.

=cut

sub _check_pending_basis {
    my $self = shift;
    my ($stored, $replace) = @_;

    my $pending = $self->_pending_fields;
    for my $field (keys %$pending) {
        next unless $replace || exists $stored->{$field};
        my $basis       = $self->{+PENDING_BASIS}->{$field} // {exists => 0};
        my %basis_value = $basis->{exists}          ? ($field => $basis->{value})   : ();
        my %new_value   = exists($stored->{$field}) ? ($field => $stored->{$field}) : ();

        if ($self->compare_field($field, \%basis_value, \%new_value)) {
            delete $self->{+DESYNC}->{$field} if $self->{+DESYNC};
        }
        else {
            $self->{+DESYNC}->{$field} = 1;
        }
    }

    $self->_clean_empty_maps;
    return;
}

=pod

=item $fields = $state->_changed_fields($stored, $replace)

Returns fields whose raw stored observation changed. Exact replacement also
detects fields omitted by the new observation.

=cut

sub _changed_fields {
    my $self = shift;
    my ($stored, $replace) = @_;

    my $current = $self->{+STORED} // {};
    my %fields  = map { $_ => 1 } keys %$stored;
    if ($replace) {
        $fields{$_} = 1 for keys %$current;
    }
    return [grep { !$self->compare_field($_, $current, $stored) } keys %fields];
}

=pod

=item $state->_evict_inflated($fields)

Deletes stored typed-cache entries for the named fields.

=cut

sub _evict_inflated {
    my $self = shift;
    my ($fields) = @_;
    return unless $self->{+INFLATED};

    delete @{$self->{+INFLATED}}{@$fields};
    delete $self->{+INFLATED} unless keys %{$self->{+INFLATED}};
    return;
}

=pod

=item $fields = $state->_pending_fields

Returns the set of fields having raw or literal proposals.

=cut

sub _pending_fields {
    my $self = shift;
    my %fields;
    $fields{$_} = 1 for keys %{$self->{+PENDING_RAW}     // {}};
    $fields{$_} = 1 for keys %{$self->{+PENDING_LITERAL} // {}};
    return \%fields;
}

=pod

=item $state->_clean_empty_maps

Removes empty optional maps.

=back

=cut

sub _clean_empty_maps {
    my $self = shift;
    for my $key (INFLATED, PENDING_RAW, PENDING_INFLATED, PENDING_LITERAL, PENDING_BASIS, DESYNC) {
        delete $self->{$key} if $self->{$key} && !keys %{$self->{$key}};
    }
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
