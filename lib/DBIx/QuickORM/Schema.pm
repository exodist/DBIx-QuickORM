package DBIx::QuickORM::Schema;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/confess croak/;
use Scalar::Util qw/blessed/;

use DBIx::QuickORM::Util qw/merge_hash_of_objs column_key/;

use DBIx::QuickORM::Link;

use Object::HashBase qw{
    <name
    +tables
    <created
    <compiled
    <row_class
    +_links
    <restricted
    <deferred_tables
    <table_catalog
    <discovered_tables
    <pending_links
    <pending_links_by_endpoint
    <table_name_map
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Schema - Object representing a database schema.

=head1 DESCRIPTION

This object represents a single schema in the database. This includes tables,
indexes, columns, etc.

=head1 SYNOPSIS

In your custom ORM package:

    package My::ORM;
    use strict;
    use warnings;

    use DBIx::QuickORM;

    orm MyORM => sub {
        schema MySchema => sub {
            ...
        };
        ...
    }

In other code:

    use My::ORM qw/orm/;

    my $schema = orm('MyORM')->schema;

=head1 ATTRIBUTES

=over 4

=item name

The name of the schema.

=item tables

Hashref of authoritative ORM table name to
L<DBIx::QuickORM::Schema::Table> instance. The hash key remains authoritative
when it differs from the Table object's C<name> attribute.

=item created

Trace string for where the schema was initially defined.

=item compiled

Trace string for where the schema was compiled.

=item row_class

The row class used by default when fetching rows from this schema.

=item restricted

True when ordinary table enumeration represents only an explicitly selected
initial subset.

=item deferred_tables

Declared Table objects outside a restricted schema's loaded subset.

=item table_catalog

Physical relation-name snapshot retained by restricted introspection. It
records existence and relation facts, not column or key metadata.

=item discovered_tables

Relations discovered after the initial restricted catalog snapshot.

=item pending_links

Direct-link definitions waiting for a known but unloaded endpoint.

=item pending_links_by_endpoint

Index of pending direct links by canonical missing endpoint spelling.

=item table_name_map

Map from accepted declared and physical spellings to canonical ORM table
names.

=back

=cut

sub init {
    my $self = shift;

    delete $self->{+NAME} unless defined $self->{+NAME};

    $self->{+ROW_CLASS} //= 'DBIx::QuickORM::Row';

    if ($self->{+RESTRICTED}) {
        $self->{+DEFERRED_TABLES}   //= {};
        $self->{+TABLE_CATALOG}     //= {};
        $self->{+DISCOVERED_TABLES} //= {};
        $self->{+PENDING_LINKS}     //= [];
        $self->{+PENDING_LINKS_BY_ENDPOINT} = {};
        $self->{+TABLE_NAME_MAP} //= {};
        $self->_index_pending_links;
        $self->_defer_unloaded_concrete_links;
    }

    $self->_resolve_links;

    for my $table ($self->tables) {
        my $autofill = $table->row_class_autofill or next;
        $autofill->define_autorow($table->row_class, $table);
    }
}

=pod

=head1 PUBLIC METHODS

=over 4

=item @tables = $schema->tables()

Get all table objects. Each item is an instance of
L<DBIx::QuickORM::Schema::Table>.

=item $table = $schema->table($name)

Get the table of the specified name. An exception will be thrown if the table
is not defined.

=item $table_or_undef = $schema->maybe_table($table_name)

Get the table with the specified name. Return undef if the table is not
defined.

=cut

sub tables { values %{$_[0]->{+TABLES}} }

sub table {
    my $self = shift;
    my ($name) = @_;
    return $self->{+TABLES}->{$name} if $self->{+TABLES}->{$name};
    croak "Table '$name' is known but was not loaded by this restricted schema"
        if $self->table_is_deferred($name);
    croak "Table '$name' is not defined";
}
sub maybe_table { return $_[0]->{+TABLES}->{$_[1]} // undef }

=pod

=item $bool = $schema->table_is_deferred($name)

True when a table spelling is known from a declaration or the retained catalog
but is outside this restricted schema's loaded subset.

=cut

sub table_is_deferred {
    my $self = shift;
    my ($name) = @_;
    return 0 unless $self->{+RESTRICTED};

    my $canonical = $self->_canonical_table_spelling($name);
    return 0 if $self->{+TABLES}->{$canonical};
    return 1 if $self->{+DEFERRED_TABLES}->{$canonical};
    return 1 if $self->{+TABLE_CATALOG}->{$name};
    return 1 if $self->{+TABLE_CATALOG}->{$canonical};
    return 1 if $self->{+DISCOVERED_TABLES}->{$name};
    return 1 if $self->{+DISCOVERED_TABLES}->{$canonical};
    return 0;
}

=pod

=item @names = $schema->volatile_free_tables

The sorted names of the tables that have no volatile columns (every column is
non-volatile) -- the tables whose written values can be trusted as-is.

=cut

sub volatile_free_tables {
    my $self = shift;

    my @out;
    for my $tbl ($self->tables) {
        next unless $tbl->can('has_volatile_columns');
        push @out => $tbl->name unless $tbl->has_volatile_columns;
    }

    return sort @out;
}

=pod

=item $schema->add_table($table_name, $table_ref)

Add a table to the schema. Requires a table name and an
L<DBIx::QuickORM::Schema::Table> instance.

An exception will be thrown if a table of the given name already exists.

=cut

sub add_table {
    my $self = shift;
    my ($name, $table) = @_;

    croak "Table '$name' already defined" if $self->{+TABLES}->{$name};

    return $self->{+TABLES}->{$name} = $table;
}

=pod

=item $schema3 = $schema->merge($schema2)

Merge 2 schema objects into a single third one.

=cut

sub merge {
    my $self = shift;
    my ($other, %params) = @_;

    $params{+TABLES} //= merge_hash_of_objs($self->_rekey_tables($self->{+TABLES}, $other->{+TABLES}), $other->{+TABLES});
    $params{+NAME}   //= $self->{+NAME} if $self->{+NAME};

    return ref($self)->new(%$self, %$other, %params);
}

=pod

=item $new_schema = $schema->clone(%overrides)

Create a copy of the schema, with any attributes you wish to have changed in
the copy.

=back

=cut

sub clone {
    my $self   = shift;
    my %params = @_;

    $params{+TABLES} //= {map { $_ => $self->{+TABLES}->{$_}->clone } keys %{$self->{+TABLES}}};
    $params{+NAME}   //= $self->{+NAME} if $self->{+NAME};
    if ($self->{+RESTRICTED}) {
        $params{+DEFERRED_TABLES} //= {
            map { $_ => $self->{+DEFERRED_TABLES}->{$_}->clone }
                keys %{$self->{+DEFERRED_TABLES}}
        };
        $params{+TABLE_CATALOG}             //= {%{$self->{+TABLE_CATALOG}}};
        $params{+DISCOVERED_TABLES}         //= {%{$self->{+DISCOVERED_TABLES}}};
        $params{+TABLE_NAME_MAP}            //= {%{$self->{+TABLE_NAME_MAP}}};
        $params{+PENDING_LINKS}             //= [@{$self->{+PENDING_LINKS}}];
        $params{+PENDING_LINKS_BY_ENDPOINT} //= {};
    }

    return blessed($self)->new(%$self, %params);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $links = $schema->_links()

Internal accessor that fetches and clears the pending raw link definitions.

=item $tables = $schema->_rekey_tables(\%mine, \%theirs)

Return a copy of the introspected tables hashref re-keyed so that a declared
table which renames a physical table (via C<db_name>) lands under the declared
ORM name instead of its database name. This lets a declared alias and the
introspected source collapse into a single merged table rather than leaving two
entries behind for one physical table.

=cut

sub _links { delete $_[0]->{+_LINKS} }

sub _rekey_tables {
    my $self = shift;
    my ($mine, $theirs) = @_;

    return $mine unless $mine && $theirs && keys %$mine && keys %$theirs;

    my %by_db_name;
    for my $key (keys %$mine) {
        my $db_name = $mine->{$key}->db_name // $key;
        $by_db_name{$db_name} //= $key;
    }

    my %rekey;
    for my $orm_name (keys %$theirs) {
        my $db_name = $theirs->{$orm_name}->db_name // $orm_name;
        next if $db_name eq $orm_name;

        my $intro_key = $by_db_name{$db_name} // next;
        next if $intro_key eq $orm_name;

        $rekey{$intro_key} = $orm_name;
    }

    return $mine unless %rekey;

    my %out;
    for my $key (keys %$mine) {
        my $new = $rekey{$key} // $key;

        # A db_name alias must not re-key an introspected table onto the name of
        # a *different* real introspected table: that would silently drop one
        # physical table (hash-order dependent). Croak on the genuine conflict.
        confess "Cannot map declared table '$new' onto database table '$key': the name '$new' already belongs to another introspected table"
            if exists $out{$new};

        $out{$new} = $mine->{$key};
    }

    return \%out;
}

=pod

=item $schema->_resolve_links()

Resolve the raw link definitions collected from the schema and its tables into
L<DBIx::QuickORM::Link> objects attached to the relevant tables.

=item $schema->_resolve_link_tuple($link)

Resolve one raw direct-link tuple. Restricted schemas defer a tuple while a
known endpoint remains unloaded.

=item $name = $schema->_canonical_table_spelling($name)

Map declared and physical spellings to the canonical ORM table name used by
restricted state and pending-link indexes.

=item @pairs = $schema->_table_declarations

Return loaded and deferred declarations as sorted C<< [$schema_key, $table] >>
pairs, with a loaded declaration winning over a stale deferred copy at the
same key.

=item $schema->_index_pending_links()

Rebuild the missing-endpoint index for retained pending-link records.

=back

=cut

sub _resolve_links {
    my $self = shift;

    my @links = @{$self->_links // []};
    push @links => @{$_->_links // []} for values %{$self->{+TABLES}};

    for my $link (@links) {
        $self->_resolve_link_tuple($link);
    }

    return;
}

sub _resolve_link_tuple {
    my $self = shift;
    my ($link) = @_;

    my ($local_set, $other_set, $debug) = @$link;
    $debug //= 'unknown';

    my ($local_spelling, $local_cols, $local_alias) = @$local_set;
    my ($other_spelling, $other_cols, $other_alias) = @$other_set;
    my $local_tname = $self->_canonical_table_spelling($local_spelling);
    my $other_tname = $self->_canonical_table_spelling($other_spelling);

    my $local_table = $self->{+TABLES}->{$local_tname};
    my $other_table = $self->{+TABLES}->{$other_tname};
    unless ($local_table && $other_table) {
        my @missing;
        push @missing => $local_spelling unless $local_table;
        push @missing => $other_spelling unless $other_table;
        if ($self->{+RESTRICTED} && !grep { !$self->table_is_deferred($_) } @missing) {
            $self->_defer_link({tuple => $link}, @missing);
            return 0;
        }
        my $missing = $local_table ? $other_spelling : $local_spelling;
        confess "Cannot find table '$missing' ($debug)";
    }

    my $local_key    = column_key(@$other_cols);
    my $other_key    = column_key(@$local_cols);
    my $other_pk_key = $other_table->primary_key ? column_key(@{$other_table->primary_key}) : undef;
    my $local_pk_key = $local_table->primary_key ? column_key(@{$local_table->primary_key}) : undef;

    my $local_unique = ($other_table->unique->{$local_key} || (defined($other_pk_key) && $other_pk_key eq $local_key)) ? 1 : 0;
    my $other_unique = ($local_table->unique->{$other_key} || (defined($local_pk_key) && $local_pk_key eq $other_key)) ? 1 : 0;

    push @{$local_table->links} => DBIx::QuickORM::Link->new(
        local_table   => $local_tname,
        local_columns => $local_cols,
        other_table   => $other_tname,
        other_columns => $other_cols,
        unique        => $local_unique,
        aliases       => [grep { $_ } $local_alias],
        created       => $debug,
    );

    push @{$other_table->links} => DBIx::QuickORM::Link->new(
        local_table   => $other_tname,
        local_columns => $other_cols,
        other_table   => $local_tname,
        other_columns => $local_cols,
        unique        => $other_unique,
        aliases       => [grep { $_ } $other_alias],
        created       => $debug,
    );
    return 1;
}

sub _defer_unloaded_concrete_links {
    my $self = shift;

    for my $table (values %{$self->{+TABLES}}) {
        my @loaded;
        for my $link (@{$table->links}) {
            my $other = $self->_canonical_table_spelling($link->other_table);
            if ($self->{+TABLES}->{$other}) {
                push @loaded => $link;
                next;
            }
            unless ($self->table_is_deferred($link->other_table)) {
                confess "Cannot find table '" . $link->other_table . "' (" . ($link->created // 'unknown') . ')';
            }
            $self->_defer_link(
                {
                    concrete   => $link,
                    local_name => $table->name,
                },
                $link->other_table,
            );
        }
        $table->_replace_links(\@loaded);
    }
    return;
}

sub _defer_link {
    my $self = shift;
    my ($record, @endpoints) = @_;

    push @{$self->{+PENDING_LINKS}} => $record;
    for my $endpoint (@endpoints) {
        my $canonical = $self->_canonical_table_spelling($endpoint);
        push @{$self->{+PENDING_LINKS_BY_ENDPOINT}->{$canonical} //= []} => $record;
    }
    return;
}

sub _index_pending_links {
    my $self = shift;

    for my $record (@{$self->{+PENDING_LINKS}}) {
        my @endpoints;
        if (my $tuple = $record->{tuple}) {
            @endpoints = ($tuple->[0]->[0], $tuple->[1]->[0]);
        }
        elsif (my $link = $record->{concrete}) {
            @endpoints = ($record->{local_name}, $link->other_table);
        }

        for my $endpoint (@endpoints) {
            next unless $self->table_is_deferred($endpoint);
            my $canonical = $self->_canonical_table_spelling($endpoint);
            push @{$self->{+PENDING_LINKS_BY_ENDPOINT}->{$canonical} //= []} => $record;
        }
    }

    return;
}

sub _table_declarations {
    my $self   = shift;
    my %tables = (
        %{$self->{+DEFERRED_TABLES} // {}},
        %{$self->{+TABLES}          // {}},
    );
    return map { [$_, $tables{$_}] } sort keys %tables;
}

sub _canonical_table_spelling {
    my $self   = shift;
    my ($name) = @_;
    my $map    = $self->{+TABLE_NAME_MAP} // return $name;
    return $map->{$name} // $name;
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
