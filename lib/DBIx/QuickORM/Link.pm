package DBIx::QuickORM::Link;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use List::Util qw/uniq/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/column_key/;

use Object::HashBase qw{
    <local_table
    <local_columns
    <other_table
    <other_columns
    <unique
    <key
    <aliases
    <created
    <compiled
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Link - A relationship between two tables.

=head1 DESCRIPTION

Describes a directional relationship between a local table and another table:
the local columns, the other columns they reference, whether the relationship
is unique on the other side, and any aliases naming it. Links are used to
build joins and to follow related rows.

A link carries a C<key> derived from its local columns, which lets two links
describing the same relationship be merged.

=head1 SYNOPSIS

    my $link = DBIx::QuickORM::Link->new(
        local_table   => 'users',
        local_columns => ['id'],
        other_table   => 'posts',
        other_columns => ['user_id'],
        unique        => 0,
    );

    my $link = DBIx::QuickORM::Link->parse($schema, \%spec);

=head1 ATTRIBUTES

=over 4

=item local_table

Name of the table the relationship is defined from.

=item local_columns

Arrayref of column names on the local table.

=item other_table

Name of the table the relationship points to.

=item other_columns

Arrayref of column names on the other table.

=item unique

True when the relationship is unique on the other side (at most one related
row).

=item key

A stable key derived from the local columns, used to match links for merging.

=item aliases

Arrayref of names this link is known by.

=item created

Human-readable note of where the link was defined.

=item compiled

Cached compiled form of the link.

=back

=cut

sub init {
    my $self = shift;

    # Table identifiers are Schema keys, which may be falsey strings such as
    # '0', so requirements are defined-ness tests, never truthiness.
    croak "'local_table' is a required attribute" unless defined $self->{+LOCAL_TABLE};
    croak "'other_table' is a required attribute" unless defined $self->{+OTHER_TABLE};
    croak "'unique' is a required attribute"      unless defined $self->{+UNIQUE};

    croak "'local_columns' is a required attribute" unless $self->{+LOCAL_COLUMNS};
    croak "'other_columns' is a required attribute" unless $self->{+OTHER_COLUMNS};

    croak "'local_columns' must be an arrayref with at least 1 element" unless ref($self->{+LOCAL_COLUMNS}) eq 'ARRAY' && @{$self->{+LOCAL_COLUMNS}} >= 1;
    croak "'other_columns' must be an arrayref with at least 1 element" unless ref($self->{+OTHER_COLUMNS}) eq 'ARRAY' && @{$self->{+OTHER_COLUMNS}} >= 1;

    $self->{+KEY} //= column_key(@{$self->{+LOCAL_COLUMNS}});

    $self->{+ALIASES} //= [];

    return;
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $merged = $link->merge($other)

Merge another link describing the same relationship (same local table, other
table, and columns) into a new link, combining their C<created> notes and
aliases. Croaks if the two links do not describe the same relationship.

=cut

sub merge {
    my $self = shift;
    my ($other) = @_;

    croak "Links do not have the same 'local' table ($self->{+LOCAL_TABLE} vs $other->{+LOCAL_TABLE})"
        unless $self->{+LOCAL_TABLE} eq $other->{+LOCAL_TABLE};

    croak "Links do not have the same 'other' table ($self->{+OTHER_TABLE} vs $other->{+OTHER_TABLE})"
        unless $self->{+OTHER_TABLE} eq $other->{+OTHER_TABLE};

    my $self_other  = column_key(@{$self->{+OTHER_COLUMNS}});
    my $other_other = column_key(@{$other->{+OTHER_COLUMNS}});
    croak "Links do not have the same columns ([$self->{+KEY}] -> [$self_other] vs [$other->{+KEY}] -> [$other_other])"
        unless $self->{+KEY} eq $other->{+KEY}
        && $self_other eq $other_other;

    my $new = {%$self, %$other};
    $new->{+UNIQUE} = ($self->{+UNIQUE} || $other->{+UNIQUE}) ? 1 : 0;

    $new->{+CREATED} = $self->{+CREATED};
    if ($new->{+CREATED}) {
        if ($other->{+CREATED}) {
            $new->{+CREATED} .= ", " . $other->{+CREATED}
                unless $new->{+CREATED} =~ m/\Q$other->{+CREATED}\E/;
        }
    }
    else {
        $new->{+CREATED} = $other->{+CREATED};
    }

    $new->{+ALIASES} = [uniq(@{$self->{+ALIASES} // []}, @{$other->{+ALIASES} // []})];

    return bless($new, blessed($self));
}

=pod

=item $copy = $link->clone(%overrides)

Return a new link copied from this one, duplicating the column and alias
arrays and dropping the compiled and created state. Any passed overrides win.

=cut

sub clone {
    my $self   = shift;
    my %params = @_;

    $params{+LOCAL_COLUMNS} //= [@{$self->{+LOCAL_COLUMNS}}];
    $params{+OTHER_COLUMNS} //= [@{$self->{+OTHER_COLUMNS}}];
    $params{+ALIASES}       //= [@{$self->{+ALIASES}}];
    $params{+UNIQUE}        //= $self->{+UNIQUE};
    $params{+KEY}           //= column_key(@{$params{+LOCAL_COLUMNS}});

    my $out = blessed($self)->new(%$self, %params);
    delete $out->{+COMPILED};
    delete $out->{+CREATED} unless exists $params{+CREATED};

    return $out;
}

=pod

=item $link = $class->parse(@args)

Build a link from a flexible mix of arguments: schema, connection, and source
objects, plus a link spec given as a hashref or as key/value pairs. Resolves
local and other tables and columns, infers C<unique> from the schema when
possible, and returns a new link (or an existing one when passed a
L<DBIx::QuickORM::Link>). Croaks on ambiguous or insufficient input.

To look an existing link up by name/alias/table/columns, use
C<< $source->resolve_link(...) >> (see L<DBIx::QuickORM::Role::Linked>) rather
than C<parse>.

=back

=cut

sub parse {
    my $class = shift;
    my $input = $class->_parse_inputs(\@_);
    return $input->{existing} if $input->{existing};
    my ($schema, $connection, $source, $link) = @{$input}{qw/schema connection source link/};

    my $spec = $class->_parse_link_spec($link);

    my $local_table = $spec->{+LOCAL_TABLE};
    $local_table = $class->_parse_local_table($schema, $source) unless defined $local_table;

    my $other_table = $spec->{+OTHER_TABLE};
    croak "no other_table provided" unless defined $other_table;

    my ($local, $other);
    if ($schema) {
        $local = $schema->table($local_table) or croak "local table '$local_table' does not exist in the provided schema";
        $other = $schema->table($other_table) or croak "other table '$other_table' does not exist in the provided schema";
    }

    my ($local_columns, $other_columns) = $class->_parse_columns($spec);

    my $unique = $spec->{+UNIQUE};
    if (!defined($unique) && $other) {
        my $key    = column_key(@$other_columns);
        my $pk_key = $other->primary_key ? column_key(@{$other->primary_key}) : undef;
        $unique = ($other->unique->{$key} || (defined($pk_key) && $pk_key eq $key)) ? 1 : 0;
    }
    croak "'unique' not defined, and no schema provided to check" unless defined $unique;

    return $class->new(
        LOCAL_TABLE()   => $local_table,
        OTHER_TABLE()   => $other_table,
        LOCAL_COLUMNS() => $local_columns,
        OTHER_COLUMNS() => $other_columns,
        UNIQUE()        => $unique,
        ALIASES()       => $spec->{+ALIASES} // [],
    );
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $input = $class->_parse_inputs(\@args)

Normalize positional and named schema, Connection, source, and link inputs.

=item @parts = $class->_parse_short_spec(...)

Expand the one-key shorthand link specification.

=item $spec = $class->_parse_link_spec($link)

Drain a link specification hashref into a normalized field set, croaking on
any key left over.

=item $table = $class->_parse_local_table($schema, $source)

Infer the local table name from the source when the specification did not
name one.

=item ($local, $other) = $class->_parse_columns($spec)

Resolve and validate the local and other column lists from a normalized
specification.

=back

=cut

sub _parse_inputs {
    my $class = shift;
    my ($args) = @_;
    my ($schema, $connection, $source, $link);

    while (my $type = ref($args->[0])) {
        my $item = shift @$args;
        if (blessed($item)) {
            return {existing => $item} if $item->isa(__PACKAGE__);
            if ($item->isa('DBIx::QuickORM::Schema')) {
                $schema = $item;
                next;
            }
            if ($item->isa('DBIx::QuickORM::Connection')) {
                $connection = $item;
                next;
            }
            if ($item->DOES('DBIx::QuickORM::Role::Source')) {
                $source = $item;
                next;
            }
            croak "Not sure what to do with arg '$item'";
        }
        if ($type eq 'HASH') {
            $link = $item;
            next;
        }
        croak "Not sure what to do with arg '$item'";
    }

    croak "Link named arguments must be key/value pairs" if @$args % 2;
    my %params = @$args;
    $link       //= delete $params{link};
    $schema     //= delete $params{schema};
    $connection //= delete $params{connection};
    $source     //= delete $params{source};
    $schema     //= $connection->schema if $connection;

    return {
        schema     => $schema,
        connection => $connection,
        source     => $source,
        link       => {%{$link // {}}, %params},
    };
}

sub _parse_short_spec {
    my $class = shift;
    my ($link, $other_table, $local_columns, $other_columns) = @_;
    my @keys = keys %$link;
    return ($other_table, $local_columns, $other_columns)
        unless @keys == 1 && !defined $other_table;

    ($other_table) = @keys;
    my $value = delete $link->{$other_table};
    croak "You must provide an arrayref of columns" unless defined($value) && (ref($value) || length($value));

    my $type = ref($value);
    unless ($type) {
        $value = [$value];
        $type  = 'ARRAY';
    }
    if ($type eq 'ARRAY') {
        $local_columns //= $value;
        $other_columns //= $value;
    }
    elsif ($type eq 'HASH') {
        %$link         = (%$link, %$value);
        $local_columns = delete $link->{+LOCAL_COLUMNS} // delete $link->{local_fields} // delete $link->{local};
        $other_columns = delete $link->{+OTHER_COLUMNS} // delete $link->{other_fields} // delete $link->{other};
    }

    return ($other_table, $local_columns, $other_columns);
}

sub _parse_link_spec {
    my $class = shift;
    my ($link) = @_;

    my $local_table = delete $link->{+LOCAL_TABLE};
    my $other_table = delete $link->{+OTHER_TABLE} // delete $link->{table};

    my $fields        = delete $link->{fields};
    my $local_columns = delete $link->{+LOCAL_COLUMNS} // delete $link->{local_fields} // delete $link->{local};
    my $other_columns = delete $link->{+OTHER_COLUMNS} // delete $link->{other_fields} // delete $link->{other};
    my $unique        = delete $link->{+UNIQUE};
    my $aliases       = delete $link->{+ALIASES};

    ($other_table, $local_columns, $other_columns) = $class->_parse_short_spec($link, $other_table, $local_columns, $other_columns);

    # Drop link-object-internal keys a spec might carry, then reject anything
    # genuinely unknown so a typo is surfaced rather than silently ignored or
    # (with other_table already set) misread as the other-table name.
    delete @{$link}{qw/key created compiled/};
    croak "Unknown link specification key(s): " . join(', ', sort keys %$link)
        if keys %$link;

    return {
        LOCAL_TABLE()   => $local_table,
        OTHER_TABLE()   => $other_table,
        LOCAL_COLUMNS() => $local_columns,
        OTHER_COLUMNS() => $other_columns,
        UNIQUE()        => $unique,
        ALIASES()       => $aliases,
        fields          => $fields,
    };
}

sub _parse_local_table {
    my $class = shift;
    my ($schema, $source) = @_;

    croak "No local_table or source provided" unless $source;

    # Recover the authoritative Schema key for this exact source object.
    # The Table object's own name is not a Schema identifier and may
    # differ from the key the declaration is stored under; the physical
    # db_name is unique per Schema, so its canonical spelling is a sound
    # fallback for a source that is not installed by identity.
    my $local_table;
    if ($schema) {
        $local_table = $schema->_schema_key_for_source($source);
        $local_table //= $schema->_canonical_table_spelling($source->db_name)
            if $source->can('db_name');
    }

    return $local_table if defined $local_table;

    # A Join source has no single local table, so it provides no
    # name(); tell the caller to be explicit rather than dying on a
    # missing method.
    croak "Cannot infer local_table from this source; pass local_table or from"
        unless $source->can('name');

    return $source->name;
}

sub _parse_columns {
    my $class = shift;
    my ($spec) = @_;

    my $fields = $spec->{fields};

    my $local_columns = $spec->{+LOCAL_COLUMNS} // $fields // croak "no local_columns provided";
    my $other_columns = $spec->{+OTHER_COLUMNS} // $fields // croak "no other_columns provided";

    $local_columns = [$local_columns] unless ref $local_columns;
    $other_columns = [$other_columns] unless ref $other_columns;

    croak "expected an arrayref in 'local_columns' got '$local_columns'" unless ref($local_columns) eq 'ARRAY' && @$local_columns;
    croak "expected an arrayref in 'other_columns' got '$other_columns'" unless ref($other_columns) eq 'ARRAY' && @$other_columns;

    return ($local_columns, $other_columns);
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
