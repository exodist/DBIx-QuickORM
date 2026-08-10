package DBIx::QuickORM::Role::Row;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use List::Util qw/zip/;
use Scalar::Util qw/refaddr/;
use DBIx::QuickORM::Util ();

use Role::Tiny;
with 'DBIx::QuickORM::Role::RawValueFactory';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::Row - Role defining the common row interface.

=head1 DESCRIPTION

Shared behavior for row objects. Consumers provide the low-level state and
field accessors (storage state, desync tracking, the various field views);
this role builds the higher-level operations on top of them: insert / save /
touch / delete, primary-key helpers, field metadata lookups, and link traversal
(C<follow>, C<obtain>, C<insert_related>, C<siblings>).

=head1 SYNOPSIS

    package My::Row;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::Row';

    sub source { ... }
    # ...and the other required methods

    $row->save;
    my @sibs = $row->siblings('some_link');

=head1 REQUIRED METHODS

Consumers must provide the state predicates and accessors (C<source>,
C<connection>, C<is_invalid>, C<is_valid>, C<in_storage>, C<is_desynced>,
C<has_pending>), the sync check (C<check_sync>), the manipulation primitives
(C<force_sync>, C<refresh>, C<discard>, C<update>), and the field views
(C<field>, C<inflated_field>, C<raw_field>, C<literal_field>, C<fields>,
C<raw_fields>, C<stored_field>,
C<pending_field>, C<raw_stored_field>, C<raw_pending_field>,
C<stored_fields>, C<pending_fields>, C<raw_stored_fields>,
C<raw_pending_fields>, C<field_is_desynced>), and the private current-state
accessor C<_state>.

=cut

requires qw{
    source
    connection
    is_invalid
    is_valid
    in_storage
    is_desynced
    has_pending
};

=pod

=head1 PUBLIC METHODS

=over 4

=item $bool = $row->track_desync

=item $bool = $row->is_stored

=item $dialect = $row->dialect

=item $bool = $row->has_field($name)

=item $affinity = $row->field_affinity($name)

=item @fields = $row->primary_key_field_list

=item @values = $row->primary_key_value_list

=item %pk = $row->primary_key_hash

=item $pk = $row->primary_key_hashref

Convenience accessors and primary-key helpers built on the source and
connection. C<has_field> croaks without a field name; the C<primary_key_*>
helpers croak (via C<check_pk>) when the source has no primary key.

=back

=cut

sub track_desync { 0 }
sub is_stored    { $_[0]->in_storage }
sub dialect      { $_[0]->connection->dialect }

sub has_field      { $_[0]->source->has_field($_[1] // croak "Must specify a field name") }
sub field_affinity { $_[0]->source->field_affinity($_[1], $_[0]->dialect) }

#<<<
sub primary_key_field_list { @{$_[0]->source->primary_key // []} }
sub primary_key_value_list { map { $_[0]->raw_stored_field($_) } $_[0]->check_pk->primary_key_field_list }
sub primary_key_hash       { map { $_ => $_[0]->raw_stored_field($_) } $_[0]->check_pk->primary_key_field_list }
sub primary_key_hashref    { +{ $_[0]->primary_key_hash } }
#>>>

=pod

=over 4

=item $handle = $row->handle(@args)

Return a handle scoped to this row's source and row.

=back

=cut

sub handle {
    my $self       = shift;
    my $connection = $self->connection;
    my $handle     = $connection->_new_handle(source => $self->source, row => $self)->handle(@_);
    return $handle;
}

=pod

=over 4

=item $str = $row->display

Human-readable identifier: the source name plus the primary-key values.

=back

=cut

sub display {
    my $self   = shift;
    my $source = $self->source;
    return $source->source_orm_name . "(" . join(', ' => $self->primary_key_value_list) . ")";
}

=pod

=over 4

=item %args = $row->conflate_args($field, $value)

Return the argument list used for inflate/deflate of a single field value.

=back

=cut

sub conflate_args {
    my $self = shift;
    my ($field, $val) = @_;

    my $source   = $self->source;
    my $sql_type = $source->can('field_sql_type') ? $source->field_sql_type($field) : undef;
    if (my $capture = $DBIx::QuickORM::Util::CONFLATE_SQL_TYPE_CAPTURE) {
        %$capture = (
            source   => $source,
            field    => $field,
            resolved => 1,
            sql_type => $sql_type,
        );
    }

    return (
        field    => $field,
        value    => $val,
        source   => $source,
        dialect  => $self->dialect,
        affinity => $self->field_affinity($field),
        sql_type => $sql_type,
    );
}

#####################
# {{{ Sanity Checks #
#####################

requires qw{
    check_sync
};

=pod

=over 4

=item $row = $row->check_pk

Return the row if its source has a primary key, otherwise croak.

=back

=cut

sub check_pk {
    return $_[0] if $_[0]->source->primary_key;

    croak "Operation not allowed: the table this row is from does not have a primary key";
}

#####################
# }}} Sanity Checks #
#####################

############################
# {{{ Manipulation Methods #
############################

requires qw{
    force_sync
    refresh
    discard
    update
};

=pod

=over 4

=item $row = $row->insert_or_save

Save the row if it is already stored, or insert it if it has pending data.
Croaks when the row is neither stored nor has pending data to write.

=item $row = $row->insert

Insert a not-yet-stored row that has pending data; croaks otherwise.

=item $row = $row->save

Write pending changes for a stored row. Checks the primary key and sync
state first; a no-op when there is nothing pending.

=item $row = $row->touch

Write existing pending changes plus eligible C<perl_on_update> values. With no
pending changes, the update hooks alone supply the write. Croaks before SQL if
there are no values to write or if any arguments are provided.

A Row class accessor named C<touch> masks this native method and is likely to
be confusing. Prefer to alias a same-named field or relationship accessor with
an C<autoname> hook. If the accessor must keep its name, call the native
operation as C<< $row->DBIx::QuickORM::Row::touch() >>.

=item $row->delete

Delete the row from storage (requires a primary key). Like the other write
methods it rejects an immutable (detached) row.

=back

=cut

sub insert_or_save {
    my $self = shift;
    $self->_assert_mutable;

    return $self->save(@_)   if $self->is_stored;
    return $self->insert(@_) if $self->has_pending;

    croak "This row has no data to write";
}

sub insert {
    my $self = shift;
    $self->_assert_mutable;

    croak "This row is already in the database" if $self->is_stored;
    croak "This row has no data to write" unless $self->has_pending;

    $self->connection->_new_handle($self->source)->insert($self);

    return $self;
}

sub save {
    my $self = shift;
    $self->_assert_mutable;

    $self->check_pk;
    $self->check_sync;

    croak "This row is not in the database yet" unless $self->is_stored;

    return $self unless $self->has_pending;

    $self->connection->_new_handle($self->source)->update($self);

    return $self;
}

sub touch {
    my $self = shift;
    croak "touch() does not accept arguments" if @_;
    $self->_assert_mutable;

    $self->check_pk;
    $self->check_sync;

    croak "This row is not in the database yet" unless $self->is_stored;

    $self->connection->_new_handle($self->source)->row($self)->touch;
    return $self;
}

sub delete {
    my $self = shift;
    $self->_assert_mutable;

    $self->check_pk;

    croak "This row is not in the database yet" unless $self->is_stored;

    $self->connection->_new_handle($self->source)->delete($self);
}

############################
# }}} Manipulation Methods #
############################

#####################
# {{{ Field methods #
#####################

requires qw{
    field
    inflated_field
    raw_field
    literal_field
    fields
    raw_fields
    stored_field
    pending_field
    raw_stored_field
    raw_pending_field
    stored_fields
    pending_fields
    raw_stored_fields
    raw_pending_fields
    field_is_desynced
    _state
};

#####################
# }}} Field methods #
#####################

####################
# {{{ Link methods #
####################

=pod

=over 4

=item $handle = $row->follow($link)

Return a handle for the rows reached by following C<$link> from this row. The
handle freezes the relationship values and may insert a related row when the
source row is stored and its linking fields remain unchanged and unmodified.

=item $row = $row->obtain($link)

Like C<follow>, but for a unique link: returns the single related row.

=item $row->insert_related($link, \%row_data)

Insert a related row across C<$link>, filling in the linking columns from
this row's confirmed stored values. This delegates to C<< follow($link)->insert
>> and does not modify C<%row_data>. Croaks when this row is not stored or a
local linking field has a pending raw value or SQL literal; insert the row
directly or through C<insert_or_save> first, or save/discard the pending
linking-field change.

=item $handle = $row->siblings($link_or_fields)

Return a handle for rows sharing the same values on the given link's local
columns (or an explicit arrayref of fields); includes this row.

=back

=cut

sub follow {
    my $self = shift;
    my ($link) = @_;

    $link = $self->source->resolve_link($link, connection => $self->connection);

    my @pairs;
    my $pending = $self->raw_pending_fields;
    my $write_error =
        $self->in_storage
        ? undef
        : "the source row is not in storage; insert it or call insert_or_save() before linking";
    for my $set (zip($link->local_columns, $link->other_columns)) {
        my ($local, $other) = @$set;
        $self->_require_detached_field($local);
        my $read = $self->raw_field($local);
        my %pair = (
            local  => $local,
            target => $other,
            read   => $read,
        );
        unless ($write_error) {
            if (exists $pending->{$local}) {
                $write_error = "there was a pending raw value or SQL literal for link field '$local' when follow() was called; save or discard it before linking";
            }
            else {
                $pair{raw} = $self->raw_stored_field($local);
            }
        }
        push @pairs => \%pair;
    }

    my $connection = $self->connection;

    # The target is addressed by name: a positional digit-only string is always
    # a limit, so a Schema key like '2024' must travel as source => $key.
    my $handle = $connection->_new_handle(source => $link->other_table)->_with_relationship_scope(
        row         => $self,
        link        => $link,
        pairs       => \@pairs,
        write_error => $write_error,
    );
    return $handle;
}

sub obtain {
    my $self = shift;
    my ($link) = @_;

    $link = $self->source->resolve_link($link, connection => $self->connection);
    croak "The specified link does not point to a unique row" unless $link->unique;

    $self->follow($link)->one;
}

sub insert_related {
    my $self = shift;
    my ($link, $row_data) = @_;

    croak "insert_related() row data must be a hashref"
        unless ref($row_data) eq 'HASH';
    return $self->follow($link)->insert($row_data);
}

sub siblings {    # This includes the original
    my $self = shift;
    my ($link_or_fields) = @_;

    my $have_spec = ref($link_or_fields) || (defined($link_or_fields) && length($link_or_fields));
    croak "You must specify a link or arrayref of fields to search on" unless $have_spec;

    my $fields;
    if (ref($link_or_fields) eq 'ARRAY') {
        $fields = $link_or_fields;
    }
    else {
        my $link = $self->source->resolve_link($link_or_fields, connection => $self->connection);
        $fields = $link->local_columns;
    }

    $self->_require_detached_field($_) for @$fields;
    my $where      = +{map { $_ => $self->field($_) } @$fields};
    my $connection = $self->connection;
    my $handle     = $connection->_new_handle($self->source)->_with_equality_criteria($where);
    return $handle;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $result = $row->_invoke_type_method($type, $method, $field, $value)

Invoke a Type method with the field's conflation context while keeping
internal SQL-type resolution state out of the callback arguments.

=item $row->_require_detached_field($field)

Croaks when a detached snapshot does not contain a field needed to resolve a
relationship.

=back

=cut

sub _invoke_type_method {
    my $self = shift;
    my ($type, $method, $field, $value) = @_;

    my (%args, $captured);
    {
        local $DBIx::QuickORM::Util::CONFLATE_SQL_TYPE_CAPTURE = {};
        %args     = $self->conflate_args($field, $value);
        $captured = {%{$DBIx::QuickORM::Util::CONFLATE_SQL_TYPE_CAPTURE}}
            if $DBIx::QuickORM::Util::CONFLATE_SQL_TYPE_CAPTURE->{resolved};
    }

    my $captured_matches = 0;
    if ($captured && defined($args{source}) && defined($args{field}) && defined($captured->{source}) && defined($captured->{field})) {
        my $same_source;
        if (ref($args{source})) {
            $same_source = ref($captured->{source}) && refaddr($args{source}) == refaddr($captured->{source});
        }
        elsif (!ref($captured->{source})) {
            $same_source = $args{source} eq $captured->{source};
        }
        $captured_matches = 1 if $same_source && $args{field} eq $captured->{field};
    }

    my $resolution;
    if (defined($args{sql_type})) {
        $resolution = {
            source   => $args{source},
            field    => $args{field},
            resolved => 1,
            sql_type => $args{sql_type},
        };
    }
    elsif ($captured_matches) {
        $resolution = $captured;
    }
    else {
        $resolution = {
            source   => $args{source},
            field    => $args{field},
            resolved => 0,
        };
    }

    local $DBIx::QuickORM::Util::CONFLATE_SQL_TYPE_RESOLUTION = $resolution;
    return $type->$method(%args);
}

sub _require_detached_field {
    my $self = shift;
    my ($field) = @_;
    return unless $self->_detached;
    return if exists $self->stored_data->{$field};

    croak "Cannot resolve a relationship through field '$field': the detached row snapshot did not fetch that field";
}

####################
# }}} Link methods #
####################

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
