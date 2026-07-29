package DBIx::QuickORM::Schema;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/confess croak/;
use Scalar::Util qw/blessed refaddr/;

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
    <link_definitions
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
when it differs from the Table object's C<name> attribute. Every key must be a
defined, nonempty string; C<'0'> is a perfectly good key, C<''> is not. Each
physical C<db_name> may belong to only one loaded or deferred Table
declaration.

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

=item link_definitions

Canonical direct-link definitions retained so incremental schema changes can
rebuild links and their reverse mirrors without retaining stale Table
objects.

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
    }

    $self->{+LINK_DEFINITIONS} //= [];
    $self->_assert_unique_table_db_names;
    $self->_collect_link_definitions;
    $self->_rebuild_links;
    $self->_define_autorows;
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
    croak "Table '$name' is known but is not loaded; call load_tables('$name') on the Connection"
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
    return 1
        if grep { $self->_canonical_table_spelling($_) eq $canonical } keys %{$self->{+TABLE_CATALOG}};
    return 1
        if grep { $self->_canonical_table_spelling($_) eq $canonical } keys %{$self->{+DISCOVERED_TABLES}};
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
    for my $declaration ($self->_loaded_table_declarations) {
        my ($name, $tbl) = @$declaration;
        next unless $tbl->can('has_volatile_columns');
        push @out => $name unless $tbl->has_volatile_columns;
    }

    return sort @out;
}

=pod

=item $schema->add_table($table_name, $table_ref)

Add a table to the schema. Requires a table name and an
L<DBIx::QuickORM::Schema::Table> instance.

An exception will be thrown if a table of the given name already exists.
The supplied name is the authoritative ORM name independently of the Table
object's C<name> attribute, and must be a defined, nonempty string. The
table's physical database name must also be unique in this Schema.

=cut

sub add_table {
    my $self = shift;
    my ($name, $table) = @_;

    croak "A Schema key and Table are required" unless defined($name) && $table;
    croak "Table '$name' already defined" if $self->{+TABLES}->{$name};
    $self->_assert_unique_table_db_names($name, $table);

    return $self->{+TABLES}->{$name} = $table;
}

=pod

=item $table = $schema->remove_table($name)

Remove and return one loaded Table. This changes metadata only; callers own
source retirement and Row invalidation.

=cut

sub remove_table {
    my $self = shift;
    my ($name) = @_;
    return delete $self->{+TABLES}->{$name};
}

=pod

=item $schema3 = $schema->merge($schema2)

Merge 2 schema objects into a single third one.

=cut

sub merge {
    my $self = shift;
    my ($other, %params) = @_;

    $params{+TABLES} //= merge_hash_of_objs($self->_rekey_tables($self->{+TABLES}, $other->{+TABLES}), $other->{+TABLES});
    $params{+NAME}   //= $self->{+NAME} if defined($self->{+NAME}) && length($self->{+NAME});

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

    $params{+TABLES}           //= {map { $_ => $self->{+TABLES}->{$_}->clone } keys %{$self->{+TABLES}}};
    $params{+NAME}             //= $self->{+NAME} if defined($self->{+NAME}) && length($self->{+NAME});
    $params{+LINK_DEFINITIONS} //= [map { $self->_clone_link_definition($_) } @{$self->{+LINK_DEFINITIONS} // []}];
    $params{+DEFERRED_TABLES}  //= {
        map { $_ => $self->{+DEFERRED_TABLES}->{$_}->clone }
            keys %{$self->{+DEFERRED_TABLES}}
    } if $self->{+DEFERRED_TABLES};
    $params{+TABLE_CATALOG} //= {
        map {
            $_ => [map { +{%$_} } @{$self->{+TABLE_CATALOG}->{$_}}]
        } keys %{$self->{+TABLE_CATALOG}}
    } if $self->{+TABLE_CATALOG};
    $params{+DISCOVERED_TABLES} //= {
        map { $_ => {%{$self->{+DISCOVERED_TABLES}->{$_}}} }
            keys %{$self->{+DISCOVERED_TABLES}}
    } if $self->{+DISCOVERED_TABLES};
    $params{+TABLE_NAME_MAP} //= {%{$self->{+TABLE_NAME_MAP}}}
        if $self->{+TABLE_NAME_MAP};
    if ($self->{+RESTRICTED}) {
        $params{+PENDING_LINKS}             //= [];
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

=item $schema->_resolve_concrete_link($definition)

Restore one directional prebuilt Link, or defer it while its known endpoint
is unloaded.

=item $name = $schema->_canonical_table_spelling($name)

Map declared and physical spellings to the canonical ORM table name used by
restricted state and pending-link indexes.

=item $schema->_rebuild_links(%params)

Rebuild every direct link and mirror from retained definitions. C<strict>
rejects any endpoint still unloaded.

=item $schema->_clear_materialized_links()

Clear resolved Link objects and their lookup caches without changing retained
definitions.

=item $target = $schema->_pending_link_target($source, %lookup)

Return the one known unloaded endpoint matching a failed direct-link lookup,
or undef when the lookup is unknown or ambiguous.

=item $schema->_define_autorows()

Regenerate applicable Row accessors for all loaded sources.

=item $plans = $schema->_plan_autorows()

=item $schema->_install_autorow_plans($plans)

Validate all Row accessor growth without modifying packages, then install a
successfully validated batch.

=item $schema->_drop_link_origin($table_name)

Remove direct-link definitions owned by one unloaded table. Definitions also
owned elsewhere, and declared definitions, remain.

=item $schema->_retain_declared_link_definitions($declared_schema)

Copy application-declared direct-link definitions into retained metadata with
a durable declaration origin.

=item $bool = $schema->_link_definitions_reference_table($table_name)

True when a retained direct-link definition still names the table.

=item $table = $schema->_install_table($schema_key, $table)

Install one newly loaded Table and update the restricted spelling and
deferred-declaration indexes.

=item $schema->_defer_declared_table($schema_key, $table)

Retain a cloned declaration after its loaded source is retired.

=item @pairs = $schema->_table_declarations

Return loaded and deferred declarations as sorted C<< [$schema_key, $table] >>
pairs, with a loaded declaration winning over a stale deferred copy at the
same key.

=item @pairs = $schema->_loaded_table_declarations

Return only the currently loaded declarations as sorted
C<< [$schema_key, $table] >> pairs.

=item $key_or_undef = $schema->_schema_key_for_source($source)

Return the authoritative Schema key under which this exact source object is
installed, by object identity, or undef when the object is not a loaded
declaration of this Schema.

=item $schema->_assert_unique_table_db_names()

=item $schema->_assert_unique_table_db_names($candidate_name, $candidate)

Croak when a Schema key is not a defined, nonempty string, when two loaded or
deferred Table declarations claim the same physical database relation, or when
one declaration's Schema key equals a different declaration's physical relation
name (a crossed namespace would make spelling-map lookups order-dependent). The
optional candidate is treated as the declaration at the supplied Schema key.

=item $schema->_remember_table_spelling($orm_name, $db_name)

Maintain exact ORM-name lookup and the physical-name shortcut. Schema
validation guarantees that each physical relation has only one ORM name.

=item $schema->_finish_restriction()

Discard the catalog/deferred bookkeeping after strict C<load_all> completion.

=item $schema->_begin_restriction()

Initialize retained restricted-state containers when an eager schema first
unloads a source.

=item $schema->_record_discovered_table($entry)

Retain a relation fact discovered by an exact post-snapshot probe without
changing whether the current schema is restricted.

=item $schema->_forget_discovery_entries($name)

=item $schema->_forget_catalog_entry($entry)

=item $schema->_remember_catalog_entry($entry)

=item $bool = $schema->_catalog_entries_match($left, $right)

Maintain the retained relation facts owned by this Schema.

=item $bool = $schema->_pending_lookup_matches($here, $there, %lookup)

Test whether one pending direct-link endpoint matches a failed relationship
lookup.

=item $bool = $schema->_pending_concrete_lookup_matches($link, %lookup)

Test whether one retained directional Link matches a failed relationship
lookup.

=item $definitions = $schema->_normalize_link_definitions(@definitions)

Canonicalize and exactly deduplicate retained direct-link definitions while
combining their source ownership.

=item ($key, $copy) = $schema->_normalize_tuple_definition($definition)

=item ($key, $copy) = $schema->_normalize_concrete_definition($definition)

Create a stable exact-match key and independent copy for either retained
definition form.

=item $bool = $schema->_link_is_represented($definitions, $local_name, $link)

=item $bool = $schema->_concrete_links_match($left, $right)

=item $bool = $schema->_link_matches_tuple_side($link, $local_name, $local, $other, $debug)

Determine whether a materialized Link is already retained as a raw tuple or a
directional concrete definition.

=item $key = $schema->_link_node_key($node)

Construct the exact-match key for one raw direct-link endpoint.

=item $copy = $schema->_clone_link_definition($definition)

Deep-copy one retained direct-link definition.

=item $aliases = $schema->_link_aliases($value)

Normalize one direct-link alias value to an arrayref.

=back

=cut

sub _resolve_links {
    my $self = shift;

    for my $definition (@{$self->{+LINK_DEFINITIONS}}) {
        if (my $tuple = $definition->{tuple}) {
            $self->_resolve_link_tuple($tuple);
        }
        else {
            $self->_resolve_concrete_link($definition);
        }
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
        aliases       => $self->_link_aliases($local_alias),
        created       => $debug,
    );

    push @{$other_table->links} => DBIx::QuickORM::Link->new(
        local_table   => $other_tname,
        local_columns => $other_cols,
        other_table   => $local_tname,
        other_columns => $local_cols,
        unique        => $other_unique,
        aliases       => $self->_link_aliases($other_alias),
        created       => $debug,
    );
    return 1;
}

sub _resolve_concrete_link {
    my $self         = shift;
    my ($definition) = @_;
    my $link         = $definition->{concrete};
    my $local_name   = $self->_canonical_table_spelling($definition->{local_name});
    my $other_name   = $self->_canonical_table_spelling($link->other_table);
    my $local        = $self->{+TABLES}->{$local_name};
    my $other        = $self->{+TABLES}->{$other_name};

    unless ($local && $other) {
        my @missing;
        push @missing => $local_name unless $local;
        push @missing => $other_name unless $other;
        if ($self->{+RESTRICTED} && !grep { !$self->table_is_deferred($_) } @missing) {
            $self->_defer_link(
                {
                    concrete   => $link,
                    local_name => $local_name,
                },
                @missing,
            );
            return 0;
        }
        my $missing = $local ? $other_name : $local_name;
        confess "Cannot find table '$missing' (" . ($link->created // 'unknown') . ')';
    }

    push @{$local->links} => $link->clone(
        local_table => $local_name,
        other_table => $other_name,
        created     => $link->created,
    );
    return 1;
}

sub _collect_link_definitions {
    my $self = shift;

    my @definitions = @{$self->{+LINK_DEFINITIONS}};
    push @definitions => map { {tuple => $_, origins => {'+declared' => 1}} } @{$self->_links // []};

    # Definitions are keyed and origin-tracked by the authoritative Schema
    # key, never by the Table object's own name, which may legitimately
    # differ from the key it is stored under.
    for my $key (sort keys %{$self->{+TABLES}}) {
        my $table = $self->{+TABLES}->{$key};
        push @definitions => map { {tuple => $_, origins => {$key => 1}} } @{$table->_links // []};
    }
    my $normalized = $self->_normalize_link_definitions(@definitions);

    for my $key (sort keys %{$self->{+TABLES}}) {
        my $table = $self->{+TABLES}->{$key};
        for my $link (@{$table->links}) {
            next if $self->_link_is_represented($normalized, $key, $link);
            push @$normalized => {
                concrete   => $link->clone(created => $link->created),
                local_name => $key,
                origins    => {$key => 1},
            };
        }
    }

    $self->{+LINK_DEFINITIONS} = $self->_normalize_link_definitions(@$normalized);
    return;
}

sub _rebuild_links {
    my $self   = shift;
    my %params = @_;

    $self->_collect_link_definitions;
    for my $table (values %{$self->{+TABLES}}) {
        $table->_replace_links([]);
        $table->_reset_link_cache;
    }
    $self->{+PENDING_LINKS}             = [];
    $self->{+PENDING_LINKS_BY_ENDPOINT} = {};
    $self->_resolve_links;

    if ($params{strict} && @{$self->{+PENDING_LINKS}}) {
        my %missing;
        $missing{$_} = 1 for keys %{$self->{+PENDING_LINKS_BY_ENDPOINT}};
        croak 'Cannot complete schema loading; unresolved direct-link endpoint(s): ' . join(', ' => map { "'$_'" } sort keys %missing);
    }
    unless ($self->{+RESTRICTED}) {
        delete $self->{+PENDING_LINKS};
        delete $self->{+PENDING_LINKS_BY_ENDPOINT};
    }
    return;
}

sub _clear_materialized_links {
    my $self = shift;
    for my $table (values %{$self->{+TABLES}}) {
        $table->_replace_links([]);
        $table->_reset_link_cache;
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

sub _pending_link_target {
    my $self = shift;
    my ($source, %params) = @_;

    # Identify the source by its authoritative Schema key. The Table object's
    # own name is not a Schema identifier and may differ from the key, so a
    # pending link recorded under the key would never match it.
    my $source_name = $self->_schema_key_for_source($source);
    $source_name //= $self->_canonical_table_spelling($source->db_name)
        if $source->can('db_name');
    return undef unless defined $source_name;

    my %targets;
    for my $record (@{$self->{+PENDING_LINKS}}) {
        unless ($record->{tuple}) {
            my $link = $record->{concrete} or next;
            next unless $self->_canonical_table_spelling($record->{local_name}) eq $source_name;
            my $target = $self->_canonical_table_spelling($link->other_table);
            next unless $self->table_is_deferred($target);
            next unless $self->_pending_concrete_lookup_matches($link, %params);
            $targets{$target} = 1;
            next;
        }

        my $tuple = $record->{tuple};
        my ($left, $right) = @$tuple;
        my $left_name  = $self->_canonical_table_spelling($left->[0]);
        my $right_name = $self->_canonical_table_spelling($right->[0]);

        my ($here, $there);
        if ($left_name eq $source_name) {
            ($here, $there) = ($left, $right);
        }
        elsif ($right_name eq $source_name) {
            ($here, $there) = ($right, $left);
        }
        else {
            next;
        }

        my $target = $self->_canonical_table_spelling($there->[0]);
        next unless $self->table_is_deferred($target);
        next unless $self->_pending_lookup_matches($here, $there, %params);
        $targets{$target} = 1;
    }

    return undef unless keys(%targets) == 1;
    return (keys %targets)[0];
}

sub _pending_concrete_lookup_matches {
    my $self = shift;
    my ($link, %params) = @_;
    my $spec          = $params{spec};
    my $table         = $params{table};
    my $alias         = $params{alias};
    my $columns       = $params{columns};
    my $key           = $params{key};
    my $other_columns = $params{other_columns};

    my $target = $self->_canonical_table_spelling($link->other_table);

    return 0
        if defined($table)
        && $self->_canonical_table_spelling($table) ne $target;
    return 0 if defined($alias) && !grep { $_ eq $alias } @{$link->aliases};
    return 0 if $columns        && column_key(@$columns) ne column_key(@{$link->local_columns});
    return 0 if defined($key)   && $key ne column_key(@{$link->local_columns});
    return 0 if $other_columns  && column_key(@$other_columns) ne column_key(@{$link->other_columns});

    return 1 if defined($table) || defined($alias) || $columns || defined($key) || $other_columns;
    return 1
        if defined($spec)
        && $self->_canonical_table_spelling($spec) eq $target;
    return 1 if defined($spec) && grep { $_ eq $spec } @{$link->aliases};
    return 0;
}

sub _define_autorows {
    my $self = shift;
    return $self->_install_autorow_plans($self->_plan_autorows);
}

sub _plan_autorows {
    my $self = shift;
    my (%state, @plans);
    for my $table ($self->tables) {
        my $autofill  = $table->row_class_autofill or next;
        my $row_class = $table->row_class;
        my $key       = join ':' => refaddr($autofill), $row_class;
        $state{$key} //= $autofill->_new_autorow_plan_state($row_class);
        push @plans => [
            $autofill,
            $autofill->_plan_autorow($row_class, $table, $state{$key}),
        ];
    }
    return \@plans;
}

sub _install_autorow_plans {
    my $self = shift;
    my ($plans) = @_;
    $_->[0]->_install_autorow_plan($_->[1]) for @$plans;
    return;
}

sub _drop_link_origin {
    my $self = shift;
    my ($name) = @_;
    my @keep;
    for my $definition (@{$self->{+LINK_DEFINITIONS}}) {
        delete $definition->{origins}->{$name};
        push @keep => $definition
            if keys %{$definition->{origins}};
    }
    $self->{+LINK_DEFINITIONS} = \@keep;
    return;
}

sub _retain_declared_link_definitions {
    my $self = shift;
    my ($declared) = @_;
    return unless $declared;

    my @declared = map {
        my $copy = $declared->_clone_link_definition($_);
        $copy->{origins} = {'+declared' => 1};
        $copy;
    } @{$declared->link_definitions // []};
    $self->{+LINK_DEFINITIONS} = $self->_normalize_link_definitions(
        @{$self->{+LINK_DEFINITIONS}},
        @declared,
    );
    return;
}

sub _link_definitions_reference_table {
    my $self   = shift;
    my ($name) = @_;
    my $wanted = $self->_canonical_table_spelling($name);

    for my $definition (@{$self->{+LINK_DEFINITIONS}}) {
        my @names =
            $definition->{tuple}
            ? map { $_->[0] } @{$definition->{tuple}}[0, 1]
            : ($definition->{local_name}, $definition->{concrete}->other_table);
        return 1
            if grep { $self->_canonical_table_spelling($_) eq $wanted } @names;
    }
    return 0;
}

sub _install_table {
    my $self = shift;
    my ($name, $table) = @_;
    croak "A Schema key and Table are required for installation"
        unless defined($name) && $table;
    croak "Table '$name' is already loaded" if $self->{+TABLES}->{$name};
    $self->_assert_unique_table_db_names($name, $table);
    $self->{+TABLES}->{$name} = $table;
    delete $self->{+DEFERRED_TABLES}->{$name};
    $self->_remember_table_spelling($name, $table->db_name);
    return $table;
}

sub _defer_declared_table {
    my $self = shift;
    my ($name, $table) = @_;
    return unless $self->{+DEFERRED_TABLES};
    croak "A Schema key and Table are required for deferral"
        unless defined($name) && $table;
    $self->_assert_unique_table_db_names($name, $table);
    $self->{+DEFERRED_TABLES}->{$name} = $table->clone;
    $self->_remember_table_spelling($name, $table->db_name);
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

sub _loaded_table_declarations {
    my $self   = shift;
    my $tables = $self->{+TABLES} // {};
    return map { [$_, $tables->{$_}] } sort keys %$tables;
}

sub _schema_key_for_source {
    my $self = shift;
    my ($source) = @_;
    return undef unless $source;
    my $wanted = refaddr($source) or return undef;
    my $tables = $self->{+TABLES} // {};
    for my $key (keys %$tables) {
        return $key if refaddr($tables->{$key}) == $wanted;
    }
    return undef;
}

sub _assert_unique_table_db_names {
    my $self = shift;
    my ($candidate_name, $candidate) = @_;

    croak "A candidate Schema key and Table must be provided together"
        if defined($candidate_name) != defined($candidate);
    my @declarations = $self->_table_declarations;
    if ($candidate) {
        @declarations = grep { $_->[0] ne $candidate_name } @declarations;
        push @declarations => [$candidate_name, $candidate];
    }

    my (%by_db_name, %by_key);
    for my $declaration (sort { $a->[0] cmp $b->[0] } @declarations) {
        my ($name, $table) = @$declaration;
        croak "A Schema key must be a nonempty string"
            unless defined($name) && length($name);
        my $db_name = $table->db_name;

        if (exists $by_db_name{$db_name}) {
            my $prior = $by_db_name{$db_name};
            croak "Tables '$prior' and '$name' both map to database relation '$db_name'; each physical relation may have only one ORM Table declaration";
        }
        $by_db_name{$db_name} = $name;
        $by_key{$name}        = $db_name;
    }

    # Reject a crossed namespace between declarations: one declaration's
    # Schema key must not equal a different declaration's physical relation
    # name (a key equal to its own db_name is the ordinary default). The
    # shared spelling map resolves both spellings, so a crossing would make
    # lookups order-dependent.
    for my $name (sort keys %by_key) {
        if (exists($by_db_name{$name}) && $by_db_name{$name} ne $name) {
            croak "Schema key '$name' collides with table '$by_db_name{$name}' whose database relation is named '$name'; ORM names and physical names of different tables may not cross";
        }
    }
    return;
}

sub _remember_table_spelling {
    my $self = shift;
    my ($orm_name, $db_name) = @_;
    my $map = $self->{+TABLE_NAME_MAP} or return;

    $map->{$orm_name} = $orm_name;
    $map->{$db_name}  = $orm_name;
    return;
}

sub _finish_restriction {
    my $self = shift;
    $self->{+RESTRICTED}                = 0;
    $self->{+DEFERRED_TABLES}           = {};
    $self->{+TABLE_CATALOG}             = {};
    $self->{+DISCOVERED_TABLES}         = {};
    $self->{+PENDING_LINKS}             = [];
    $self->{+PENDING_LINKS_BY_ENDPOINT} = {};
    return;
}

sub _begin_restriction {
    my $self = shift;
    $self->{+RESTRICTED} = 1;
    $self->{+DEFERRED_TABLES}           //= {};
    $self->{+TABLE_CATALOG}             //= {};
    $self->{+DISCOVERED_TABLES}         //= {};
    $self->{+PENDING_LINKS}             //= [];
    $self->{+PENDING_LINKS_BY_ENDPOINT} //= {};
    $self->{+TABLE_NAME_MAP}            //= {};
    return;
}

sub _record_discovered_table {
    my $self = shift;
    my ($entry) = @_;
    $self->{+DISCOVERED_TABLES} //= {};
    $self->{+DISCOVERED_TABLES}->{$entry->{db_name}} = $entry;
    return;
}

sub _forget_discovery_entries {
    my $self       = shift;
    my ($name)     = @_;
    my $discovered = $self->{+DISCOVERED_TABLES} or return;
    delete $discovered->{$_}
        for grep { $self->_canonical_table_spelling($_) eq $name } keys %$discovered;
    return;
}

sub _forget_catalog_entry {
    my $self    = shift;
    my ($entry) = @_;
    my $catalog = $self->{+TABLE_CATALOG} or return;
    for my $key (keys %$catalog) {
        my @keep = grep { !$self->_catalog_entries_match($_, $entry) } @{$catalog->{$key}};
        @keep ? $catalog->{$key} = \@keep : delete $catalog->{$key};
    }
    return;
}

sub _remember_catalog_entry {
    my $self    = shift;
    my ($entry) = @_;
    my $catalog = $self->{+TABLE_CATALOG} or return;
    my $entries = $catalog->{$entry->{db_name}} //= [];
    return
        if grep { $self->_catalog_entries_match($_, $entry) } @$entries;
    push @$entries => {%$entry};
    return;
}

sub _catalog_entries_match {
    my $self = shift;
    my ($left, $right) = @_;
    return 0 unless $left->{db_name} eq $right->{db_name};
    return 0 unless ($left->{type} // 'table') eq ($right->{type} // 'table');
    return 0 unless ($left->{is_temp} ? 1 : 0) == ($right->{is_temp} ? 1 : 0);
    return 1;
}

sub _canonical_table_spelling {
    my $self = shift;
    my ($name) = @_;
    return $name
        if $self->{+TABLES}->{$name}
        || ($self->{+DEFERRED_TABLES} && $self->{+DEFERRED_TABLES}->{$name});

    for my $declaration ($self->_table_declarations) {
        return $declaration->[0]
            if $declaration->[1]->db_name eq $name;
    }

    my $map = $self->{+TABLE_NAME_MAP} // {};
    return $map->{$name} if defined $map->{$name};
    return $name;
}

sub _pending_lookup_matches {
    my $self = shift;
    my ($here, $there, %params) = @_;
    my $spec          = $params{spec};
    my $table         = $params{table};
    my $alias         = $params{alias};
    my $columns       = $params{columns};
    my $key           = $params{key};
    my $other_columns = $params{other_columns};

    my $target = $self->_canonical_table_spelling($there->[0]);

    return 0
        if defined($table)
        && $self->_canonical_table_spelling($table) ne $target;
    return 0 if defined($alias) && !grep { $_ eq $alias } @{$self->_link_aliases($here->[2])};
    if ($columns) {
        return 0 unless column_key(@$columns) eq column_key(@{$here->[1]});
    }
    if (defined $key) {
        return 0 unless $key eq column_key(@{$here->[1]});
    }
    if ($other_columns) {
        return 0 unless column_key(@$other_columns) eq column_key(@{$there->[1]});
    }

    return 1 if defined($table) || defined($alias) || $columns || defined($key) || $other_columns;
    return 1
        if defined($spec)
        && $self->_canonical_table_spelling($spec) eq $target;
    return 1 if defined($spec) && grep { $_ eq $spec } @{$self->_link_aliases($here->[2])};
    return 0;
}

sub _normalize_link_definitions {
    my $self        = shift;
    my @definitions = @_;
    my (%by_key, @order);

    for my $definition (@definitions) {
        my ($key, $copy) =
              $definition->{tuple}
            ? $self->_normalize_tuple_definition($definition)
            : $self->_normalize_concrete_definition($definition);
        my $out = $by_key{$key};
        unless ($out) {
            $out = $by_key{$key} = $copy;
            push @order => $key;
            next;
        }

        @{$out->{origins}}{keys %{$definition->{origins} // {}}} =
            values %{$definition->{origins} // {}};
    }

    return [map { $by_key{$_} } @order];
}

sub _normalize_tuple_definition {
    my $self = shift;
    my ($definition) = @_;
    my ($left, $right, $debug) = @{$definition->{tuple}};
    my @left      = ($left->[0],  [@{$left->[1]}],  [@{$self->_link_aliases($left->[2])}]);
    my @right     = ($right->[0], [@{$right->[1]}], [@{$self->_link_aliases($right->[2])}]);
    my $left_key  = $self->_link_node_key(\@left);
    my $right_key = $self->_link_node_key(\@right);
    if ($right_key lt $left_key) {
        my @swap = @left;
        @left  = @right;
        @right = @swap;
        ($left_key, $right_key) = ($right_key, $left_key);
    }

    my $key = join "\1" => 'tuple', $left_key, $right_key, defined($debug) ? $debug : '';
    return (
        $key,
        {
            tuple   => [\@left, \@right, $debug],
            origins => {%{$definition->{origins} // {}}},
        },
    );
}

sub _normalize_concrete_definition {
    my $self         = shift;
    my ($definition) = @_;
    my $link         = $definition->{concrete};
    my $key          = join "\1" => (
        'concrete',
        $definition->{local_name},
        $link->local_table,
        column_key(@{$link->local_columns}),
        $link->other_table,
        column_key(@{$link->other_columns}),
        $link->unique ? 1 : 0,
        join("\0" => @{$link->aliases}),
        $link->created // '',
    );
    return (
        $key,
        {
            concrete   => $link->clone(created => $link->created),
            local_name => $definition->{local_name},
            origins    => {%{$definition->{origins} // {}}},
        },
    );
}

sub _link_is_represented {
    my $self = shift;
    my ($definitions, $local_name, $link) = @_;

    for my $definition (@$definitions) {
        if (my $existing = $definition->{concrete}) {
            next unless $definition->{local_name} eq $local_name;
            return 1 if $self->_concrete_links_match($existing, $link);
            next;
        }

        my ($left, $right, $debug) = @{$definition->{tuple}};
        return 1
            if $self->_link_matches_tuple_side($link, $local_name, $left,  $right, $debug)
            || $self->_link_matches_tuple_side($link, $local_name, $right, $left,  $debug);
    }
    return 0;
}

sub _concrete_links_match {
    my $self = shift;
    my ($left, $right) = @_;
    return 0 unless $left->local_table eq $right->local_table;
    return 0 unless $left->other_table eq $right->other_table;
    return 0 unless column_key(@{$left->local_columns}) eq column_key(@{$right->local_columns});
    return 0 unless column_key(@{$left->other_columns}) eq column_key(@{$right->other_columns});
    return 0 unless ($left->unique ? 1 : 0) == ($right->unique ? 1 : 0);
    return 0 unless join("\0" => @{$left->aliases}) eq join("\0" => @{$right->aliases});
    return 0 unless ($left->created // '') eq ($right->created // '');
    return 1;
}

sub _link_matches_tuple_side {
    my $self = shift;
    my ($link, $local_name, $local, $other, $debug) = @_;
    return 0 unless $self->_canonical_table_spelling($local->[0]) eq $local_name;
    return 0 unless $self->_canonical_table_spelling($other->[0]) eq $link->other_table;
    return 0 unless column_key(@{$local->[1]}) eq column_key(@{$link->local_columns});
    return 0 unless column_key(@{$other->[1]}) eq column_key(@{$link->other_columns});
    return 0 unless join("\0" => @{$self->_link_aliases($local->[2])}) eq join("\0" => @{$link->aliases});
    return 0 unless ($debug // 'unknown') eq ($link->created // 'unknown');
    return 1;
}

sub _link_node_key {
    my $self = shift;
    my ($node) = @_;
    return join "\0" => (
        $node->[0],
        column_key(@{$node->[1]}),
        @{$node->[2]},
    );
}

sub _clone_link_definition {
    my $self = shift;
    my ($definition) = @_;
    if (my $link = $definition->{concrete}) {
        return {
            concrete   => $link->clone(created => $link->created),
            local_name => $definition->{local_name},
            origins    => {%{$definition->{origins} // {}}},
        };
    }

    my ($left, $right, $debug) = @{$definition->{tuple}};
    return {
        tuple => [
            [$left->[0],  [@{$left->[1]}],  [@{$self->_link_aliases($left->[2])}]],
            [$right->[0], [@{$right->[1]}], [@{$self->_link_aliases($right->[2])}]],
            $debug,
        ],
        origins => {%{$definition->{origins} // {}}},
    };
}

sub _link_aliases {
    my $self = shift;
    my ($aliases) = @_;
    return [] unless defined $aliases;
    return [grep { defined($_) && length($_) } @$aliases]
        if ref($aliases) eq 'ARRAY';
    return [length($aliases) ? $aliases : ()];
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
