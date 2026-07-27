package DBIx::QuickORM::Connection::Rows;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/carp croak/;
use Scalar::Util qw/blessed weaken/;
use Storable qw/dclone/;

use DBIx::QuickORM::RowState qw/STORED/;
use DBIx::QuickORM::Util qw/load_class/;

use Object::HashBase qw{
    +connection
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Connection::Rows - Internal stable-row materialization.

=head1 DESCRIPTION

This connection-owned helper constructs stable managed row facades and
detached snapshots, then applies database observations to the RowState owned
by a RowScope. Identity, caching, and transaction state remain in RowScope;
this class owns no second cache or state stack.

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

Returns an adequate cached facade without issuing SQL. Root-transaction state
must already be materialized; savepoint and joined scopes may inherit safe
ancestor state lazily.

=cut

sub cache_lookup {
    my $self = shift;
    my ($source, $primary_key, $scope) = @_;
    $scope //= $self->{+CONNECTION}->_current_row_scope;
    return undef unless $scope->cache;

    my $row   = $scope->lookup_identity($source, $primary_key) or return undef;
    my $state = $scope->state_for($row);
    return $row if $state && $state->valid && $state->has_stored;
    return undef unless $scope->parent;
    return undef if $scope->kind eq 'root';
    $state = $scope->inherit_state($row, $row->_lineage);
    return $row if $state && $state->valid && $state->has_stored;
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
    my $new   = $self->_new_managed($scope, $source, $state);
    $new->_stage_fields($fetched, 'auto') if keys %$fetched;

    my $primary_key = $self->_primary_key_from_data($source, $new->raw_fields);
    return $new unless $primary_key;

    if (my $existing = $scope->lookup_identity($source, $primary_key)) {
        $self->_warn_vivify_discard($source, $fetched, $existing);
        return $existing;
    }

    $scope->register_identity($source, $primary_key, $new);
    return $new;
}

=pod

=item $row = $rows->select(%params)

Materializes fetched raw data into the query's RowScope. A complete primary
key produces a managed stable facade; other table results are immutable
detached snapshots.

=cut

sub select {
    my $self   = shift;
    my %params = @_;
    my ($scope, $source, $fetched, $row) = $self->_normalize(\%params);

    return $self->_new_detached($source, $fetched) if $params{detached};

    if ($source->isa('DBIx::QuickORM::Join')) {
        my $class = $self->_row_class($source);
        return $class->new(connection => $self->{+CONNECTION}, source => $source, fetched => $fetched, scope => $scope);
    }

    my $primary_key = $self->_primary_key_from_data($source, $fetched);
    return $self->_new_detached($source, $fetched) unless $primary_key;

    $row //= $scope->lookup_identity($source, $primary_key);
    unless ($row) {
        my $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
        $row = $self->_new_managed($scope, $source, $state);
    }

    my $state = $scope->state_for($row);
    $state //= $self->_state_for_observation($scope, $row, $source);
    $state->observe(stored => $fetched, replace => 1);
    $scope->register_identity($source, $primary_key, $row);
    return $row;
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

    $row //= $scope->lookup_identity($source, $primary_key) if $primary_key;
    return undef unless $row;

    my $state = $scope->state_for($row);
    unless ($state) {
        $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
        $scope->install_state($row, $row->_lineage, $state);
    }
    $state->invalidate('row was deleted');
    $scope->tombstone_identity($source, $primary_key, $row) if $primary_key;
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
    $row         //= $scope->lookup_identity($source, $primary_key)   if $primary_key;
    return unless $row || $primary_key;

    my $reason = $params{reason};
    unless (defined $reason) {
        my @caller = caller;
        $reason = "$caller[1] line $caller[2]";
    }

    if ($row) {
        my $state = $scope->state_for($row);
        my $basis = $state && $state->valid ? $state : $scope->closest_ancestor_state($row, valid => 1);
        $primary_key //= $self->_primary_key_from_state($source, $basis);
        unless ($state) {
            $state //= DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
            $scope->install_state($row, $row->_lineage, $state) unless $scope->state_for($row);
        }
        $state->invalidate($reason) unless $primary_key;
    }
    $scope->invalidate_key($source, $primary_key, $reason, $row) if $primary_key;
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
    return $self->_new_detached($row->source, {%{$row->raw_fields}}, copy => 1);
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

=item $row = $rows->_new_managed($scope, $source, $state)

=item $row = $rows->_new_detached($source, \%raw, copy => $bool)

Construct the source's configured Row subclass in managed or detached form.
Ordinary query results already have exclusive data and do not need copying;
C<copy> deep-copies data used to snapshot another row.

=cut

sub _new_managed {
    my $self = shift;
    my ($scope, $source, $state) = @_;
    my $connection = $self->{+CONNECTION};
    my $row_class  = $self->_row_class($source);
    my $lineage    = $connection->_next_lineage;
    my $row        = $row_class->new(connection => $connection, source => $source, lineage => $lineage);
    $scope->install_state($row, $lineage, $state);
    return $row;
}

sub _new_detached {
    my $self = shift;
    my ($source, $fetched, %params) = @_;
    my $connection = $self->{+CONNECTION};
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
    return $self->_row_class($source)->new(connection => $connection, source => $source, detached_state => $state);
}

=pod

=item $class = $rows->_row_class($source)

Loads the configured Row subclass.

=cut

sub _row_class {
    my $self       = shift;
    my ($source)   = @_;
    my $connection = $self->{+CONNECTION};
    my $class      = load_class($source->row_class // $connection->schema->row_class // 'DBIx::QuickORM::Row') or die $@;
    return $class;
}

=pod

=item $state = $rows->_state_for_observation($scope, $row, $source)

Builds state for an explicit query observation without performing another
query.

=cut

sub _state_for_observation {
    my $self = shift;
    my ($scope, $row, $source) = @_;
    my $state;
    $state = $scope->inherit_state($row, $row->_lineage)
        if $scope->kind eq 'savepoint' || $scope->kind eq 'joined';
    unless ($state) {
        my $ancestor = $scope->closest_ancestor_state($row, valid => 1);
        $state = $ancestor->clone_proposal_for_child if $ancestor;
    }
    $state //= DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
    $scope->install_state($row, $row->_lineage, $state) unless $scope->state_for($row);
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

    my $identity_row = $scope->lookup_identity($source, $primary_key);
    croak "This database identity now belongs to another live row facade"
        if $identity_row && $identity_row != $row;

    my $fetched = $self->{+CONNECTION}->handle($source)->_with_equality_criteria(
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

=item $row = $rows->_write_observation($operation, %params)

Shared insert/update state transition.

=cut

sub _write_observation {
    my $self = shift;
    my ($operation, %params) = @_;
    my ($scope, $source, $fetched, $row) = $self->_normalize(\%params);

    if (!$row) {
        my $primary_key = $params{old_primary_key} // $params{new_primary_key};
        $primary_key //= $self->_primary_key_from_data($source, $fetched);
        $row = $scope->lookup_identity($source, $primary_key) if $primary_key;
    }

    unless ($row) {
        my $primary_key = $self->_primary_key_from_data($source, $fetched);
        return $self->_new_detached($source, $fetched) unless $primary_key;
        my $state = DBIx::QuickORM::RowState->new(connection => $self->{+CONNECTION}, source => $source);
        $row = $self->_new_managed($scope, $source, $state);
    }

    my $state           = $scope->state_for($row)  // $self->_state_for_observation($scope, $row, $source);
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
        $scope->move_identity($source, $old_primary_key, $new_primary_key, $row);
    }
    elsif ($new_primary_key) {
        $scope->register_identity($source, $new_primary_key, $row);
    }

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
        return undef unless exists($data->{$field}) && defined($data->{$field}) && !ref($data->{$field});
        push @values => $data->{$field};
    }
    return \@values;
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
