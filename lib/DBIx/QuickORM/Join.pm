package DBIx::QuickORM::Join;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use Sub::Util qw/set_subname/;
use DBIx::QuickORM::Join::Row;
use DBIx::QuickORM::Projection ();

use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::Source';
with 'DBIx::QuickORM::Role::Linked';

use Object::HashBase qw{
    <schema
    <primary_source
    <join_as
    <row_class

    <order
    <lookup
    <components
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Join - A query source built from joined tables.

=head1 DESCRIPTION

A source (see L<DBIx::QuickORM::Role::Source>) representing one or more tables
joined together. Each component table is given a short alias; the primary
source is the first component, and additional tables are added with the
C<join> / C<left_join> / C<right_join> / C<inner_join> methods, each of which
returns a clone of the join with the new component added.

The join retains ordered component tables, aliases, join kinds, and link
metadata. The selected SQL builder renders that structure. C<fields_to_fetch>
returns structural qualified field names, and C<fracture> splits a flat
fetched row back into per-alias data. Joins have no primary key and are not
directly cachable.

=head1 SYNOPSIS

    my $join = DBIx::QuickORM::Join->new(
        schema         => $schema,
        primary_source => $table,
    );

    my $joined = $join->left_join($link);

=head1 ATTRIBUTES

=over 4

=item schema

The schema the joined tables belong to.

=item primary_source

The first/anchor table of the join.

=item join_as

Internal alias generator state (the next alias to hand out).

=item row_class

Row class used for fetched rows; defaults to L<DBIx::QuickORM::Join::Row>.

=item order

Arrayref of component aliases in join order.

=item lookup

Hashref mapping a table's ORM name to the aliases it has been joined as.

=item components

Hashref mapping each alias to its component spec (table, link, from, type).

=back

=cut

# {{{ Role::Source interface

sub source_orm_name { 'JOIN' }

sub primary_key    { }
sub fields_to_omit { }
sub is_writable    { 0 }

sub fields_list_all {
    my $self = shift;
    croak "fields_list_all() is not supported on a join source, select fields explicitly instead";
}

sub field_db_name {
    my $self = shift;
    my ($proto) = @_;
    my ($from, $t, $field) = $self->_field_source($proto, no_fatal => 1);
    return $proto unless $t;
    my $db = $t->field_db_name($field);
    return defined($from) ? "$from.$db" : $db;
}

sub field_orm_name {
    my $self = shift;
    my ($proto) = @_;
    my ($from, $t, $field) = $self->_field_source($proto, no_fatal => 1);
    return $proto unless $t;
    my $orm = $t->field_orm_name($field);
    return defined($from) ? "$from.$orm" : $orm;
}

sub field_is_generated {
    my $self = shift;
    my ($proto) = @_;
    my (undef, $t, $field) = $self->_field_source($proto, no_fatal => 1);
    return 0 unless $t;
    return $t->field_is_generated($field);
}

sub source_has_aliases {
    my $self = shift;
    for my $as (@{$self->{+ORDER}}) {
        return 1 if $self->{+COMPONENTS}->{$as}->{table}->source_has_aliases;
    }
    return 0;
}

# }}} Role::Source interface

sub init {
    my $self = shift;
    croak "'schema' is required"         unless $self->{+SCHEMA};
    croak "'primary_source' is required" unless $self->{+PRIMARY_SOURCE};

    $self->{+JOIN_AS} = 'a';

    $self->{+ORDER}      //= [];
    $self->{+LOOKUP}     //= {};
    $self->{+COMPONENTS} //= {};

    my $first = $self->{+JOIN_AS}++;
    push @{$self->{+ORDER}}                                                     => $first;
    push @{$self->{+LOOKUP}->{$self->_component_key($self->{+PRIMARY_SOURCE})}} => $first;
    $self->{+COMPONENTS}->{$first} = {table => $self->{+PRIMARY_SOURCE}, as => $first};

    $self->{+ROW_CLASS} //= 'DBIx::QuickORM::Join::Row';
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $parts = $join->fracture(\%row)

Split a flat fetched row (with C<alias.field> keys) into an arrayref of
per-component pieces, one per alias that has any non-null value. Each piece
carries the component source, its data, alias, and link.

=cut

sub fracture {
    my $self = shift;
    my ($in) = @_;

    my $out = [];

    for my $as (@{$self->{+ORDER}}) {
        my $comp = $self->{+COMPONENTS}->{$as};

        my $not_null = 0;
        my $link     = $comp->{link};
        my $table    = $comp->{table};
        my $data     = {map { $not_null ||= defined($in->{$_}); m/^\Q$as\E\.(.+)$/; ($1 => $in->{$_}) } grep { m/^\Q$as\E\./ } keys %$in};

        next unless $not_null;
        push @$out => {source => $table, data => $data, as => $as, link => $link};
    }

    return $out;
}

=pod

=item $copy = $join->clone(%overrides)

Return a shallow copy of the join with the order, lookup, and components
containers duplicated so the copy can be extended independently.

=cut

sub clone {
    my $self   = shift;
    my %params = @_;

    my $class = blessed($self);

    return bless(
        {
            %$self,
            ORDER() => [@{$self->{+ORDER}}],
            # The LOOKUP values are arrayrefs of aliases that _join push()es
            # onto; a shallow copy would share them, so extending the clone
            # (a self-join / re-join of a table already present) would corrupt
            # the original. Deep-copy each alias list.
            LOOKUP()     => {map { $_ => [@{$self->{+LOOKUP}{$_}}] } keys %{$self->{+LOOKUP}}},
            COMPONENTS() => {%{$self->{+COMPONENTS}}},
            %params,
        },
        $class,
    );
}

=pod

=item ($from, $table, $field) = $join->_field_source($proto, %params)

Resolve a C<alias.field> (or bare C<field>) proto into its alias, table, and
field name. Croaks if the field cannot be resolved unless C<no_fatal> is set.

=cut

sub _field_source {
    my $self = shift;
    my ($proto, %params) = @_;

    # Split on the FIRST dot only, so this resolves the same way as Join::Row
    # (which uses split ..., 2) for a field db-name or alias containing a dot.
    my ($from, $field) = split(/\./, $proto, 2);
    ($from, $field) = (undef, $from) unless defined $field;

    if (defined $from) {
        my $c = $self->{+COMPONENTS}->{$from};
        unless ($c) {
            return undef if $params{no_fatal};
            croak "'$from' is not an alias in this join";
        }
        return ($from, $c->{table}, $field);
    }

    # A bare (unqualified) field must be unambiguous: scan every component and
    # refuse a silent first-match when more than one carries the field.
    my @matches;
    for my $alias (@{$self->{+ORDER}}) {
        my $c = $self->{+COMPONENTS}->{$alias};
        push @matches => [$alias, $c->{table}] if $c->{table}->has_field($field);
    }

    if (@matches > 1) {
        return undef if $params{no_fatal};
        croak "Field '$field' is ambiguous in this join (found in: " . join(', ' => map { $_->[0] } @matches) . "); qualify it as alias.$field";
    }

    return @{$matches[0]}[0, 1], $field if @matches;

    return undef if $params{no_fatal};
    croak "This join does not have a '$field' field";
}

=pod

=item $type = $join->field_type($proto)

=item $affinity = $join->field_affinity($proto, $dialect)

=item $sql_type_or_undef = $join->field_sql_type($proto)

=item $bool = $join->has_field($proto)

Delegate field type, affinity, and existence checks to the component table
that owns the given C<alias.field> (or bare C<field>) proto.

=cut

sub field_type {
    my $self = shift;
    my ($proto) = @_;
    my ($from, $t, $field) = $self->_field_source($proto);
    return $t->field_type($field);
}

sub field_affinity {
    my $self = shift;
    my ($proto, $dialect) = @_;
    my ($from, $t, $field) = $self->_field_source($proto);
    return $t->field_affinity($field, $dialect);
}

sub field_sql_type {
    my $self = shift;
    my ($proto) = @_;
    my ($from, $table, $field) = $self->_field_source($proto);
    return $table->field_sql_type($field);
}

sub has_field {
    my $self = shift;
    my ($proto) = @_;
    my ($from, $t, $field) = $self->_field_source($proto, no_fatal => 1);
    return 0 unless $t;
    return $t->has_field($field);
}

=pod

=item $fields = $join->fields_to_fetch

Return an arrayref of structural C<alias.field> ORM names covering every
component table's fetch fields. A capable SQL builder renders and aliases the
corresponding output expressions.

=cut

sub fields_to_fetch {
    my $self = shift;

    my @fields;

    for my $as (@{$self->{+ORDER}}) {
        my $c = $self->{+COMPONENTS}->{$as};
        my $t = $c->{table};
        push @fields => map { "$as.$_" } @{$t->fields_to_fetch};
    }

    return \@fields;
}

=pod

=back

=head1 PRIVATE METHODS TO DESCRIBE SELECT PROJECTIONS

=over 4

=item $projection = $join->_projection($fields, $dialect)

Describe known joined fields as qualified component expressions with stable
C<alias.orm_field> output names. Opaque expressions retain their position and
make the result shape incomplete.

=back

=cut

sub _projection {
    my $self = shift;
    my ($fields, $dialect) = @_;
    return DBIx::QuickORM::Projection->opaque($fields)
        unless ref($fields) eq 'ARRAY';

    my @records;
    my $complete = 1;
    for my $proto (@$fields) {
        my ($from, $table, $field) =
            !defined($proto) || ref($proto)
            ? ()
            : $self->_field_source($proto, no_fatal => 1);
        unless ($table) {
            push @records => {expression => $proto};
            $complete = 0;
            next;
        }

        my $orm  = $table->field_orm_name($field);
        my $name = defined($from) ? "$from.$orm" : $orm;
        push @records => {
            name         => $name,
            source       => $table,
            source_field => $orm,
            expression   => {
                source    => $table,
                field     => $orm,
                qualifier => $from,
            },
            type     => $table->field_type($orm),
            affinity => $table->field_affinity($orm, $dialect),
            sql_type => $table->field_sql_type($orm),
            computed => 0,
        };
    }

    return DBIx::QuickORM::Projection->new(
        records  => \@records,
        complete => $complete,
    );
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $links = $join->links

Return an arrayref of all links from every component table in the join.

=cut

sub links {
    my $self = shift;

    my @out;

    for my $as (@{$self->{+ORDER}}) {
        my $table = $self->{+COMPONENTS}->{$as}->{table};
        push @out => @{$table->links};
    }

    return \@out;
}

=pod

=item $aliases = $join->save_order

An arrayref of component aliases ordered so a foreign-key parent precedes its
child (safe insert/save order; reverse it for delete). Each non-primary
component is joined from an earlier alias via a link whose C<unique> side is
the "one" (parent) end: C<unique> means the joined component is the parent,
otherwise the from-side is. The order is a topological sort of those edges,
tie-broken by join order, falling back to join order on a foreign-key cycle.

=cut

sub save_order {
    my $self = shift;

    my $order = $self->{+ORDER};
    my $comps = $self->{+COMPONENTS};

    my %rank = map { $order->[$_] => $_ } 0 .. $#$order;

    my (%after, %indeg);
    $indeg{$_} = 0 for @$order;
    for my $as (@$order) {
        my $link = $comps->{$as}->{link} or next;
        my $from = $comps->{$as}->{from};
        next unless defined $from && exists $comps->{$from};
        my ($parent, $child) = $link->unique ? ($as, $from) : ($from, $as);
        next if $parent eq $child;
        push @{$after{$parent}} => $child;
        $indeg{$child}++;
    }

    my @out;
    while (@out < @$order) {
        my ($pick) = sort { $rank{$a} <=> $rank{$b} } grep { defined($indeg{$_}) && !$indeg{$_} } keys %indeg;
        unless (defined $pick) {
            # A foreign-key cycle (relational schemas avoid these): fall back to
            # join order for the remainder so the fan-out stays deterministic.
            push @out => sort { $rank{$a} <=> $rank{$b} } keys %indeg;
            last;
        }
        push @out => $pick;
        $indeg{$_}-- for @{$after{$pick} // []};
        delete $indeg{$pick};
    }

    return \@out;
}

=pod

=item $table = $join->from($alias_or_name)

Resolve an alias or table name to its component table. Croaks when a table
name is ambiguous (joined more than once) or cannot be resolved.

=cut

sub from {
    my $self = shift;
    my ($from) = @_;

    if (my $comp = $self->{+COMPONENTS}->{$from}) {
        return $comp->{table};
    }

    if (my $as_set = $self->{+LOOKUP}->{$from}) {
        croak "Ambiguous table name '$from' which has been joined to multiple times. Select an alias: " . join(', ' => @$as_set)
            if @$as_set > 1;

        my ($as) = @$as_set;
        if (my $comp = $self->{+COMPONENTS}->{$as}) {
            return $comp->{table};
        }
    }

    croak "Unable to resolve '$from' it does not appear to be a table name or an alias";
}

=pod

=item %params = $join->_join_params(@args)

Normalize join arguments: a single argument is treated as the C<link>,
otherwise the arguments are taken as a key/value list.

=cut

sub _join_params {
    my $self = shift;

    return (link => $_[0]) if @_ == 1;
    return @_;
}

=pod

=item $type = $join->_join_type($input)

Normalize and validate a join type.

=item $key = $join->_component_key($source)

The authoritative Schema key for a component source, so the component lookup
shares one namespace with Schema lookups and Link endpoints.

=item $alias = $join->_join_alias($requested)

Validate or allocate an unused component alias.

=item ($table, $from) = $join->_join_target($link, $from, $type, $table)

Resolve the table and existing component joined by a linked or link-less CROSS
component.

=item ($table, $from) = $join->_linked_join_target($link, $from)

Resolve both sides of a linked component.

=item $table = $join->_cross_join_target($table)

Resolve and validate a link-less CROSS component's table.

=item $copy = $join->_join(%params)

Clone the join and add a new component for the given link, resolving its
alias and source-of-join (C<from>) and appending it to the order, lookup, and
components. Returns the new join. A C<CROSS> type component may omit the link
and pass C<< table => $name >> instead; it joins without an C<ON> clause.

=cut

sub _join_type {
    my $self = shift;
    my ($input) = @_;

    my $type = uc($input // '');
    $type =~ s/\s+JOIN\z//;
    $type =~ s/\s+OUTER\z//;
    croak "Unsupported join type '$input'"
        unless grep { $type eq $_ } ('', qw/LEFT RIGHT INNER FULL CROSS/);
    return $type;
}

sub _component_key {
    my $self = shift;
    my ($source) = @_;

    # The authoritative Schema key for a component, so LOOKUP shares one
    # namespace with Schema lookups and Link endpoints. The db_name spelling
    # is the fallback for a source object that is not installed by identity
    # (it is unique per Schema); the object's own name is last-resort only.
    my $schema = $self->{+SCHEMA};
    my $key    = $schema->_schema_key_for_source($source);
    $key //= $schema->_canonical_table_spelling($source->db_name)
        if $source->can('db_name');
    $key //= $source->source_orm_name;
    return $key;
}

sub _join_alias {
    my $self = shift;
    my ($as) = @_;

    croak "Join alias '$as' may not contain a '.' (it delimits alias.field references)"
        if defined($as) && index($as, '.') >= 0;

    until (defined $as) {
        my $try = $self->{+JOIN_AS}++;
        next if $self->{+COMPONENTS}->{$try};
        $as = $try;
    }

    croak "A join has already been made using the identifier '$as'"
        if $self->{+COMPONENTS}->{$as};
    return $as;
}

sub _join_target {
    my $self = shift;
    my ($link, $from, $type, $table) = @_;

    croak "A 'link' is required (only CROSS joins may omit it)"
        unless $link || $type eq 'CROSS';
    return $self->_linked_join_target($link, $from) if $link;
    return ($self->_cross_join_target($table), undef);
}

sub _linked_join_target {
    my $self = shift;
    my ($link, $from) = @_;

    if (defined($from) && !$self->{+COMPONENTS}->{$from}) {
        my $check = $self->{+LOOKUP}->{$from};
        croak "'$from' is not defined" unless $check && @$check;
        croak "'$from' source has multiple aliases: " . join(', ' => @$check)
            if @$check > 1;
        ($from) = @$check;
    }

    unless (defined $from) {
        # Link endpoints and the component lookup are both keyed by
        # authoritative Schema keys, so this resolution stays in one
        # namespace even when a key differs from the Table object's name.
        my $local_table = $link->local_table;
        my $aliases     = $self->{+LOOKUP}->{$local_table};

        croak "Table '$local_table' has been joined multiple times, you must specify which name to use in the join"
            if $aliases && @$aliases > 1;
        if ($aliases && @$aliases == 1) {
            $from = $aliases->[0];
        }
        elsif ($local_table eq $self->_component_key($self->{+PRIMARY_SOURCE})) {
            $from = $self->{+ORDER}->[0];
        }
        else {
            croak "Table '$local_table' is not yet in the join";
        }
    }

    return ($self->schema->table($link->other_table), $from);
}

sub _cross_join_target {
    my $self = shift;
    my ($table) = @_;

    croak "A 'table' is required for a link-less CROSS join" unless defined $table;
    my $joined = blessed($table) ? $table : $self->schema->table($table);
    croak "A CROSS join table must be a table source, got a " . (blessed($joined) || ref($joined) || 'non-object')
        unless blessed($joined) && $joined->isa('DBIx::QuickORM::Schema::Table');
    return $joined;
}

sub _join {
    my $self   = shift;
    my %params = @_;

    $self = $self->clone;

    croak "$params{meth}() should not be called in void context" unless defined wantarray;

    my $as   = $self->_join_alias($params{as});
    my $link = $params{link};
    my $type = $self->_join_type($params{type});
    my ($joined, $from) = $self->_join_target($link, $params{from}, $type, $params{table});

    push @{$self->{+ORDER}} => $as;

    push @{$self->{+LOOKUP}->{$self->_component_key($joined)}} => $as;

    $self->{+COMPONENTS}->{$as} = {
        as    => $as,
        table => $joined,
        link  => $link,
        from  => $from,
        type  => $type,
    };

    return $self;
}

=pod

=item $copy = $join->join($link, ...)

=item $copy = $join->left_join($link, ...)

=item $copy = $join->right_join($link, ...)

=item $copy = $join->inner_join($link, ...)

Return a clone of the join with another table added via the given link. The
named variants set the join type (plain, C<LEFT>, C<RIGHT>, C<INNER>). A
single argument is taken as the link; otherwise pass C<link>, C<as>,
C<from>, etc. as key/value pairs.

=cut

sub left_join {
    my $self   = shift;
    my %params = $self->_join_params(@_);
    $params{type} = 'LEFT';
    return $self->_join(meth => 'left_join', %params);
}

sub right_join {
    my $self   = shift;
    my %params = $self->_join_params(@_);
    $params{type} = 'RIGHT';
    return $self->_join(meth => 'right_join', %params);
}

sub inner_join {
    my $self   = shift;
    my %params = $self->_join_params(@_);
    $params{type} = 'INNER';
    return $self->_join(meth => 'inner_join', %params);
}

{
    no warnings 'once';
    *join = set_subname 'join' => sub {
        my $self   = shift;
        my %params = $self->_join_params(@_);
        return $self->_join(meth => 'join', %params);
    };
}

=pod

=back

=cut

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
