package DBIx::QuickORM::IdentityMap;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Encode qw/encode_utf8/;
use Scalar::Util qw/blessed refaddr weaken/;
use DBIx::QuickORM::RowIdentity ();

use Object::HashBase qw{
    +epoch
    +entries
    +tombstones
    +operations
    +sources
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::IdentityMap - Weak database-identity index for Row identities.

=head1 DESCRIPTION

An IdentityMap indexes live RowIdentity cells by connection epoch, source object,
and complete raw primary-key tuple. Keys use length-prefixed bytes, so binary
values and composite-key boundaries cannot collide. Entries are weak; a
tombstone is stored separately and remains distinguishable from a collected
weak entry.

=head1 SYNOPSIS

    my $map = DBIx::QuickORM::IdentityMap->new(epoch => 1);
    $map->install($source, [$raw_id], $cell);

    my $same = $map->lookup($source, [$raw_id]);

=head1 ATTRIBUTES

=over 4

=item epoch

Positive connection-epoch identifier included in every identity key.

=item entries

Hash of encoded identities to weak RowIdentity cells.

=item tombstones

Set of identities hidden by this map.

=item operations

Counter used to amortize dead-entry cleanup.

=item sources

Strong references to source objects used by encoded identities.

=back

=head1 PUBLIC METHODS

=over 4

=item $map->init

Validates the epoch and initializes the indexes.

=cut

sub init {
    my $self = shift;
    croak "'epoch' must be a positive integer"
        unless defined($self->{+EPOCH}) && !ref($self->{+EPOCH}) && $self->{+EPOCH} =~ m{^[1-9][0-9]*$};

    $self->{+ENTRIES}    //= {};
    $self->{+TOMBSTONES} //= {};
    $self->{+OPERATIONS} //= 0;
    $self->{+SOURCES}    //= {};
    return;
}

=pod

=item $key = $map->identity_key($source, \@raw_primary_key)

Returns the collision-safe encoded identity. Every primary-key value must be a
defined scalar in database format.

=cut

sub identity_key {
    my $self = shift;
    my ($source, $primary_key) = @_;

    croak "A blessed source object is required" unless blessed($source);
    croak "The raw primary key must be a non-empty arrayref"
        unless ref($primary_key) eq 'ARRAY' && @$primary_key;

    my $source_id = refaddr($source);
    $self->{+SOURCES}->{$source_id} //= $source;
    my @parts = ($self->{+EPOCH}, ref($source), $source_id, scalar(@$primary_key), @$primary_key);
    return join '' => map { $self->_encode_part($_) } @parts;
}

=pod

=item $cell = $map->lookup($source, \@raw_primary_key)

Returns the live identity cell, or nothing for a missing, collected, or tombstoned
identity. Looking up a collected entry removes its dead slot.

=cut

sub lookup {
    my $self = shift;
    my ($source, $primary_key) = @_;
    my $key = $self->identity_key($source, $primary_key);
    return $self->_lookup_key($key);
}

=pod

=item $status = $map->entry_status($source, \@raw_primary_key)

Returns C<live>, C<dead>, C<tombstone>, or C<missing>. Unlike C<lookup>, this
does not remove a collected weak slot.

=cut

sub entry_status {
    my $self = shift;
    my ($source, $primary_key) = @_;
    my $key = $self->identity_key($source, $primary_key);

    return 'tombstone' if $self->{+TOMBSTONES}->{$key};
    return 'missing' unless exists $self->{+ENTRIES}->{$key};
    return defined($self->{+ENTRIES}->{$key}) ? 'live' : 'dead';
}

=pod

=item $cell = $map->install($source, \@raw_primary_key, $cell, %params)

Installs a weak identity cell. A different live cell at the same identity is
an error. C<revive> permits replacing a tombstone.

=cut

sub install {
    my $self = shift;
    my ($source, $primary_key, $cell, %params) = @_;
    $cell = $self->_identity_cell($cell);
    my $key = $self->assert_installable($source, $primary_key, $cell, %params);

    delete $self->{+TOMBSTONES}->{$key};
    $self->{+ENTRIES}->{$key} = $cell;
    weaken($self->{+ENTRIES}->{$key});
    $self->_tick;
    return $cell;
}

=pod

=item $key = $map->assert_installable($source, \@raw_primary_key, $cell, %params)

Validates an installation without changing the map and returns its encoded
key. This supports transaction merge preflight.

=cut

sub assert_installable {
    my $self = shift;
    my ($source, $primary_key, $cell, %params) = @_;
    $cell = $self->_identity_cell($cell);

    my $key = $self->identity_key($source, $primary_key);
    croak "Cannot install a tombstoned database identity" if $self->{+TOMBSTONES}->{$key} && !$params{revive};

    my $current = $self->{+ENTRIES}->{$key};
    croak "A different live Row identity cell already has this database identity"
        if $current && $current != $cell;
    return $key;
}

=pod

=item $map->remove($source, \@raw_primary_key, $cell)

Removes an identity. When C<$cell> is supplied, a different live cell is not
removed.

=item $map->purge_source($source)

Remove every identity and strong source reference for one structurally
retired source.

=cut

sub remove {
    my $self = shift;
    my ($source, $primary_key, $cell) = @_;
    $cell = $self->_identity_cell($cell) if $cell;
    my $key = $self->identity_key($source, $primary_key);

    my $current = $self->{+ENTRIES}->{$key};
    return 0 if $cell && $current && $current != $cell;
    delete $self->{+ENTRIES}->{$key};
    delete $self->{+TOMBSTONES}->{$key};
    $self->_tick;
    return 1;
}

sub purge_source {
    my $self      = shift;
    my ($source)  = @_;
    my $source_id = refaddr($source);
    my $prefix    = join '' => map { $self->_encode_part($_) } ($self->{+EPOCH}, ref($source), $source_id);

    delete $self->{+ENTRIES}->{$_}
        for grep { index($_, $prefix) == 0 } keys %{$self->{+ENTRIES}};
    delete $self->{+TOMBSTONES}->{$_}
        for grep { index($_, $prefix) == 0 } keys %{$self->{+TOMBSTONES}};
    delete $self->{+SOURCES}->{$source_id};
    $self->_tick;
    return;
}

=pod

=item $map->tombstone($source, \@raw_primary_key, $cell)

Hides an identity in this map. When C<$cell> is supplied, a different live
cell is not replaced.

=cut

sub tombstone {
    my $self = shift;
    my ($source, $primary_key, $cell) = @_;
    $cell = $self->_identity_cell($cell) if $cell;
    my $key = $self->assert_tombstonable($source, $primary_key, $cell);
    delete $self->{+ENTRIES}->{$key};
    $self->{+TOMBSTONES}->{$key} = 1;
    $self->_tick;
    return 1;
}

=pod

=item $key = $map->assert_tombstonable($source, \@raw_primary_key, $cell)

Validates a tombstone without changing the map and returns its encoded key.

=cut

sub assert_tombstonable {
    my $self = shift;
    my ($source, $primary_key, $cell) = @_;
    $cell = $self->_identity_cell($cell) if $cell;
    my $key = $self->identity_key($source, $primary_key);

    my $current = $self->{+ENTRIES}->{$key};
    croak "The database identity belongs to a different live Row identity cell"
        if $cell && $current && $current != $cell;
    return $key;
}

=pod

=item $map->move($source, \@old_key, \@new_key, $cell)

Moves a cell to a new identity and tombstones the old one. Validation is
completed before either index is changed.

=cut

sub move {
    my $self = shift;
    my ($source, $old_primary_key, $new_primary_key, $cell) = @_;
    $cell = $self->_identity_cell($cell);
    my ($old_key, $new_key) = $self->assert_movable($source, $old_primary_key, $new_primary_key, $cell);

    delete $self->{+TOMBSTONES}->{$new_key};
    $self->{+ENTRIES}->{$new_key} = $cell;
    weaken($self->{+ENTRIES}->{$new_key});
    if ($old_key ne $new_key) {
        delete $self->{+ENTRIES}->{$old_key};
        $self->{+TOMBSTONES}->{$old_key} = 1;
    }
    $self->_tick;
    return $cell;
}

=pod

=item ($old_key, $new_key) = $map->assert_movable($source, \@old_key, \@new_key, $cell)

Validates a rekey without changing the map and returns both encoded keys.

=cut

sub assert_movable {
    my $self = shift;
    my ($source, $old_primary_key, $new_primary_key, $cell) = @_;
    $cell = $self->_identity_cell($cell);

    my $old_key = $self->identity_key($source, $old_primary_key);
    my $new_key = $self->identity_key($source, $new_primary_key);
    my $old_row = $self->{+ENTRIES}->{$old_key};
    my $new_row = $self->{+ENTRIES}->{$new_key};

    croak "The old database identity belongs to a different live Row identity cell"
        if $old_row && $old_row != $cell;
    croak "The new database identity belongs to a different live Row identity cell"
        if $new_row && $new_row != $cell;
    return ($old_key, $new_key);
}

=pod

=item $map->clear

Removes all entries and tombstones.

=cut

sub clear {
    my $self = shift;
    $self->{+ENTRIES}    = {};
    $self->{+TOMBSTONES} = {};
    $self->{+OPERATIONS} = 0;
    $self->{+SOURCES}    = {};
    return;
}

=pod

=back

=head1 PRIVATE METHODS

=over 4

=item $encoded = $map->_encode_part($value)

Encodes one identity component with a byte length prefix.

=cut

sub _encode_part {
    my $self = shift;
    my ($value) = @_;
    croak "Database identity values must be defined scalars" unless defined($value) && !ref($value);

    my $bytes = encode_utf8("$value");
    return pack('N', length($bytes)) . $bytes;
}

=pod

=item $cell = $map->_lookup_key($key)

Looks up an already encoded key.

=cut

sub _lookup_key {
    my $self = shift;
    my ($key) = @_;
    $self->_tick;
    return undef if $self->{+TOMBSTONES}->{$key};
    return undef unless exists $self->{+ENTRIES}->{$key};

    my $row = $self->{+ENTRIES}->{$key};
    return $row if $row;
    delete $self->{+ENTRIES}->{$key};
    return undef;
}

=pod

=item $map->_move_deferred($source, \@old_key, \@new_key, $cell)

Moves an identity inside an active RowScope while permitting temporary
displacement during a deferred-constraint key swap. RowScope merge preflight
validates the final identities.

=cut

sub _move_deferred {
    my $self = shift;
    my ($source, $old_primary_key, $new_primary_key, $cell) = @_;
    $cell = $self->_identity_cell($cell);

    my $old_key = $self->identity_key($source, $old_primary_key);
    my $new_key = $self->identity_key($source, $new_primary_key);
    my $old_row = $self->{+ENTRIES}->{$old_key};

    delete $self->{+TOMBSTONES}->{$new_key};
    $self->{+ENTRIES}->{$new_key} = $cell;
    weaken($self->{+ENTRIES}->{$new_key});
    if ($old_key ne $new_key && (!$old_row || $old_row == $cell)) {
        delete $self->{+ENTRIES}->{$old_key};
        $self->{+TOMBSTONES}->{$old_key} = 1;
    }
    $self->_tick;
    return $cell;
}

sub _identity_cell {
    my $self = shift;
    return DBIx::QuickORM::RowIdentity->coerce(@_);
}

=pod

=item $map->_tick

Performs a small dead-entry sweep after every thirty-two index operations.

=cut

sub _tick {
    my $self = shift;
    $self->{+OPERATIONS}++;
    return unless $self->{+OPERATIONS} % 32 == 0;

    my $entries = $self->{+ENTRIES};
    for (1 .. 64) {
        my ($key, $row) = each %$entries;
        last                    unless defined $key;
        delete $entries->{$key} unless $row;
    }
    return;
}

=pod

=item $summary = $map->_diagnostic_summary

Returns counts used by the private test probe without exposing the index.

=cut

sub _diagnostic_summary {
    my $self = shift;
    my ($live, $dead) = (0, 0);
    defined($_) ? $live++ : $dead++ for values %{$self->{+ENTRIES}};
    return {
        epoch      => $self->{+EPOCH},
        live       => $live,
        dead       => $dead,
        tombstones => scalar(keys %{$self->{+TOMBSTONES}}),
        sources    => scalar(keys %{$self->{+SOURCES}}),
    };
}

=pod

=item $copy = $map->_copy_for_preflight

Builds an internal weak copy for simulating a complete merge plan.

=back

=cut

sub _copy_for_preflight {
    my $self = shift;
    my $copy = ref($self)->new(epoch => $self->{+EPOCH});
    $copy->{+TOMBSTONES} = {%{$self->{+TOMBSTONES}}};
    $copy->{+SOURCES}    = {%{$self->{+SOURCES}}};

    for my $key (keys %{$self->{+ENTRIES}}) {
        my $row = $self->{+ENTRIES}->{$key} or next;
        $copy->{+ENTRIES}->{$key} = $row;
        weaken($copy->{+ENTRIES}->{$key});
    }
    return $copy;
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
