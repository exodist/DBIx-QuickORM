package DBIx::QuickORM::Dialect;
use strict;
use warnings;

use Carp qw/croak confess carp/;
use Scalar::Util qw/blessed/;
use DBI();
use Cpanel::JSON::XS();

our $VERSION = '0.000029';

use DBIx::QuickORM::Util qw/is_real_sql_default load_class screen_dbi_result stringify_safely validate_declared_name warn_safely/;
use DBIx::QuickORM::Util::DBError qw/db_error_category/;

use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::View;
use DBIx::QuickORM::Exception::DB;

use DBIx::QuickORM::Affinity qw/affinity_from_type affinity_from_sql_type_code/;

use Object::HashBase qw{
    <dbh
    <db_name

    +affinity_cache
    +db_type_code_map
    +warned_types
    +trigger_catalog_failed
    +trigger_catalog_available
    +all_triggers
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Dialect - Base class for database-specific dialects.

=head1 DESCRIPTION

A dialect adapts the ORM to a specific database engine. It owns the live
database handle, knows how to build a DSN, introspects schema metadata from
the live database, reports the engine's capabilities (quoting, C<RETURNING>,
upsert and JSON support, nesting mode, async), brokers transactions,
savepoints, and (where supported) async queries, and classifies driver
failures into portable categories. Statements are rendered by the SQL
producers (see L<DBIx::QuickORM::Manual::SQLBuilder>), not by the dialect.

This class is the abstract base: most of its database-specific methods are
stubs that C<confess>/C<croak> until overridden by a concrete subclass such
as L<DBIx::QuickORM::Dialect::SQLite> or L<DBIx::QuickORM::Dialect::PostgreSQL>.

=head1 SYNOPSIS

    my $dialect = DBIx::QuickORM::Dialect::SQLite->new(dbh => $dbh, db_name => $name);

    my $schema = $dialect->build_schema_from_db(autofill => $autofill);

=head1 ATTRIBUTES

=over 4

=item dbh

The live C<DBI> database handle.

=item db_name

Asserted real name of the database this dialect is expected to use.

=back

=cut

=pod

=head1 PUBLIC METHODS

=over 4

=item $field = $dialect->dsn_socket_field

Name of the DSN field used to specify a unix socket. Defaults to C<host>.

=item $field = $dialect->dsn_dbname_field

Name of the DSN field used to specify the database name. Defaults to
C<dbname>; the MySQL family overrides this with C<database>.

=item $name = $dialect->dialect_name

Short name of the dialect, derived from the class name.

=item $value = $dialect->quote_binary_data

DBI bind type/attribute used to quote binary data. The return value is
whatever is valid as C<bind_param>'s third argument — a DBI type constant
(e.g. C<DBI::SQL_BINARY>) or a C<\%attrs> hashref — or C<undef> for none.

=item $char = $dialect->identifier_quote_char

=item $separator = $dialect->identifier_name_separator

Return the active driver's identifier quote character and the separator used
between qualified identifier components. A missing or unusable driver quote
character falls back to a double quote; the default separator is a period.

=item $bool = $dialect->supports_returning_update

=item $bool = $dialect->supports_returning_insert

=item $bool = $dialect->supports_returning_delete

True if the dialect supports a C<RETURNING> clause on the relevant statement.

=item $bool = $dialect->supports_on_conflict

True if the dialect supports PostgreSQL/SQLite-style C<ON CONFLICT> clauses.
The conservative base implementation returns false.

=item $how = $dialect->supports_writable_views

How, if at all, the database can write through a view: C<'native'> when simple
views are updatable on their own, C<'trigger'> when a write needs an
C<INSTEAD OF> trigger on the view, and false when the flavor has no path at
all. Whether one particular view accepts one particular write is still the
database's decision; this only reports whether any path exists. The
conservative base implementation returns false.

=item $bool = $dialect->source_write_is_trigger_handled($source[, $operation])

True when a write through C<$source> is not performed by the statement itself
but by an C<INSTEAD OF> trigger, so the statement reports the trigger's own
view of the operation: an affected-row count that says nothing about the rows
the trigger stored, and a C<RETURNING> clause describing the view's pseudo-row
rather than stored data. C<$operation> is C<insert>, C<update>, or C<delete>
when the caller knows it; omitting it asks whether any write event is
trigger-handled. The base implementation returns false.

=item $bool = $dialect->source_affected_count_trustworthy($source[, $operation])

True when a zero affected-row count for C<$source> proves that no row matched.
C<$operation> has the same event-specific meaning as above. The base
implementation returns true. A dialect may return false for a source whose
write path can change stored rows while reporting zero.

=item $bool = $dialect->failed_call_ended_transaction_by_rollback(%params)

True when an ordinary database call that began inside an aligned managed
transaction failed by rolling back the whole database transaction. The
conservative base implementation returns false.

=item $bool = $dialect->returning_reflects_write($source[, $operation])

True if a write's C<RETURNING> clause can be trusted to reflect the final stored
row for C<$source>. On every engine C<RETURNING> is computed before AFTER
triggers run, so this returns false whenever C<mutates_on_write> is true,
including an explicit declaration used when trigger introspection is
unavailable. Such a write may obtain a trusted follow-up read through an
existing refresh path; otherwise its unobserved fields remain absent for lazy
readback, consistently with engines that lack C<RETURNING>. A trigger-handled
write (see above) is never trusted at all, since its clause describes a
pseudo-row rather than anything stored.

=item $stype = $dialect->supports_type($type)

Returns the database-native type name if the dialect supports the given
logical type, otherwise nothing.

=item $bool = $dialect->supports_json_operation($operation)

True when the dialect implements the named semantic JSON operation. Standard
names are C<values>, C<extract>, C<extract_text>, C<path_exists>, and
C<containment>.

=item $sql = $dialect->json_bind_expression($placeholder)

=item @values = $dialect->json_path_bind_values(\@path)

=item $sql = $dialect->json_path_expression(%params)

=item $sql = $dialect->json_contains_expression($document, $value)

Render the dialect-specific pieces of Internal's semantic JSON language.
Unsupported base implementations croak.

=item $bool = $dialect->cas_count_reliable(\%attrs)

True if a connection built with the given attributes reports the affected-row
count that compare-and-set needs (rows matched, not rows changed). The base is
always true; the MySQL family returns false when the found-rows flag was turned
off.

=item $mode = $dialect->nested_txn_mode

Describes how the dialect can implement a nested ORM transaction. The result is
C<savepoint>, C<join_doom_parent>, or C<unsupported>. The base implementation
reports C<savepoint>.

=item $attributes = $dialect->default_dbi_attributes

Default DBI connection attributes for the dialect. Explicit connection
attributes take precedence. The base returns an empty hashref.

=cut

# {{{ Feature flags and simple accessors

sub dsn_socket_field { 'host' }
sub dsn_dbname_field { 'dbname' }

sub quote_binary_data         { my $self = shift; DBI::SQL_BINARY() }
sub identifier_name_separator { '.' }
sub supports_returning_update { 0 }
sub supports_returning_insert { 0 }
sub supports_returning_delete { 0 }
sub supports_on_conflict      { 0 }
sub supports_writable_views   { 0 }

sub identifier_quote_char {
    my $self = shift;

    my $quote;
    my $ok = eval { $quote = $self->dbh->get_info(29); 1 };
    return '"' unless $ok;
    return '"' unless defined $quote;
    return '"' unless $quote =~ m/\S/;
    return $quote;
}

sub source_write_is_trigger_handled           { return 0 }
sub source_affected_count_trustworthy         { return 1 }
sub failed_call_ended_transaction_by_rollback { return 0 }

sub returning_reflects_write {
    my $self = shift;
    my ($source, $operation) = @_;

    # Whether a write's RETURNING clause can be trusted to reflect the final
    # stored row for this source. On every engine that supports RETURNING, the
    # clause is computed before AFTER triggers run, so a column an AFTER trigger
    # changes is not reflected. A true mutates_on_write declaration is the
    # all-or-nothing assertion that submitted values are untrustworthy, including
    # when trigger introspection is unavailable, so RETURNING cannot populate
    # the in-memory row. An explicit false assertion says ordinary database
    # behavior changes no written value and keeps RETURNING trustworthy. A write
    # an INSTEAD OF trigger performs is different in kind: the clause describes
    # the pseudo-row the statement was given, not any stored row, so no mutation
    # assertion can make it trustworthy.
    return 1 unless $source;
    return 0 if $self->source_write_is_trigger_handled($source, $operation);
    return 0 if $source->can('mutates_on_write') && $source->mutates_on_write;
    return 1;
}

sub supports_type { my $self = shift; return undef }

sub supports_json_operation { 0 }

sub json_bind_expression {
    my $self = shift;
    croak "Dialect '" . $self->dialect_name . "' does not support JSON values";
}

sub json_path_bind_values {
    my $self = shift;
    croak "Dialect '" . $self->dialect_name . "' does not support JSON paths";
}

sub json_path_expression {
    my $self = shift;
    croak "Dialect '" . $self->dialect_name . "' does not support JSON paths";
}

sub json_contains_expression {
    my $self = shift;
    croak "Dialect '" . $self->dialect_name . "' does not support JSON containment";
}

sub cas_count_reliable { return 1 }

sub nested_txn_mode { 'savepoint' }

sub default_dbi_attributes { return {} }

sub datetime_formatter { my $self = shift; croak "No datetime formatter is defined for the '" . $self->dialect_name . "' dialect" }

sub dialect_name {
    my $self_or_class = shift;
    my $class         = blessed($self_or_class) || $self_or_class;
    $class =~ s/^DBIx::QuickORM::Dialect:://;
    return $class;
}

# }}} Feature flags and simple accessors

=pod

=item $driver = $dialect->dbi_driver

The C<DBD::*> driver class for this dialect. Stub; subclasses override.

=item $version = $dialect->db_version

The server/engine version. Stub; subclasses override.

=cut

sub dbi_driver { my $self = shift; confess "Not Implemented" }
sub db_version { my $self = shift; confess "Not Implemented" }

=pod

=item $clone = $dialect->clone_for_dbh($dbh)

Return a shallow clone of this exact dialect class bound to another database
handle. Cached dialect and vendor facts are retained, while subclass-declared
per-session state is removed. Construction and session setup are not rerun.

=item @keys = $dialect->per_session_state_keys

Return the internal object keys that C<clone_for_dbh> must remove. The base
dialect removes its connection-local trigger cache and catalog status;
subclasses append any further per-session state.

=cut

sub clone_for_dbh {
    my $self = shift;
    my ($dbh) = @_;
    croak "A database handle is required to clone a dialect" unless $dbh;

    my %clone = %$self;
    $clone{+DBH} = $dbh;
    delete @clone{$self->per_session_state_keys};
    return bless \%clone, blessed($self);
}

sub per_session_state_keys {
    my $self = shift;
    return (ALL_TRIGGERS, TRIGGER_CATALOG_FAILED, TRIGGER_CATALOG_AVAILABLE);
}

=pod

=item $dialect->start_txn(%params)

=item $dialect->commit_txn(%params)

=item $dialect->rollback_txn(%params)

=item $dialect->reconcile_ended_txn(%params)

=item $dialect->create_savepoint(%params)

=item $dialect->commit_savepoint(%params)

=item $dialect->rollback_savepoint(%params)

Transaction and savepoint control. Each accepts an optional C<dbh> parameter,
defaulting to the dialect's own handle; savepoint methods take a C<savepoint>
name. The defaults drive transactions through the driver's
C<begin_work>/C<commit>/C<rollback> and savepoints through standard
C<SAVEPOINT> / C<RELEASE SAVEPOINT> / C<ROLLBACK TO SAVEPOINT> SQL; dialects
whose engine or driver needs different handling override.
C<reconcile_ended_txn> lets a dialect repair driver-local transaction state
after the engine is confirmed to have ended the transaction itself; the
default has no state to repair.

=cut

sub start_txn           { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->begin_work }
sub commit_txn          { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->commit }
sub rollback_txn        { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->rollback }
sub reconcile_ended_txn { my $self = shift; return }

sub create_savepoint   { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; my $sp = $dbh->quote_identifier($p{savepoint}); $dbh->do("SAVEPOINT $sp") }
sub commit_savepoint   { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; my $sp = $dbh->quote_identifier($p{savepoint}); $dbh->do("RELEASE SAVEPOINT $sp") }
sub rollback_savepoint { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; my $sp = $dbh->quote_identifier($p{savepoint}); $dbh->do("ROLLBACK TO SAVEPOINT $sp") }

=pod

=item $bool = $dialect->async_supported

=item $bool = $dialect->async_cancel_supported

Async feature flags. False by default; dialects with async support override.

=item $dialect->async_prepare_args(%params)

=item $bool = $dialect->async_ready(%params)

=item $result = $dialect->async_result(%params)

=item $dialect->async_cancel(%params)

Async query lifecycle. The defaults croak with a "does not support async
queries" message; dialects with async support override.

=cut

sub async_supported        { 0 }
sub async_cancel_supported { 0 }

sub async_prepare_args { my $self = shift; croak "Dialect '" . $self->dialect_name . "' does not support async queries" }
sub async_ready        { my $self = shift; croak "Dialect '" . $self->dialect_name . "' does not support async queries" }
sub async_result       { my $self = shift; croak "Dialect '" . $self->dialect_name . "' does not support async queries" }
sub async_cancel       { my $self = shift; croak "Dialect '" . $self->dialect_name . "' does not support async queries" }

=pod

=item $bool = $dialect->in_txn(%params)

True if a transaction is currently in progress on the handle (the C<dbh>
parameter, or the dialect's own handle).

=cut

sub in_txn {
    my $self   = shift;
    my %params = @_;
    my $dbh    = $params{dbh} // $self->dbh;

    return 1 if $dbh->{BegunWork};
    return 0 if $dbh->{AutoCommit};
    return 1;
}

=pod

=item $dialect->init

Validates that C<dbh> is present and C<db_name> is a defined, nonempty,
non-reference string.

=cut

sub init {
    my $self = shift;

    croak "A 'dbh' is required" unless $self->{+DBH};
    validate_declared_name($self->{+DB_NAME}, 'db_name');
}

=pod

=item $dsn = $dialect->dsn($db)

Builds a DSN string from a database config object, loading the driver as
needed.

=cut

sub dsn {
    my $self_or_class = shift;
    my ($db) = @_;

    my $driver = $db->dbi_driver // $self_or_class->dbi_driver;
    load_class($driver) or croak "Could not load '$driver': $@";
    my $dsn_driver = $driver;
    $dsn_driver =~ s/^DBD:://;

    my $db_name      = $db->db_name;
    my $dbname_field = $self_or_class->dsn_dbname_field($driver);
    my $dsn          = "dbi:${dsn_driver}:${dbname_field}=${db_name};";

    if (my $socket = $db->socket) {
        $dsn .= $self_or_class->dsn_socket_field($driver) . "=$socket";
    }
    elsif (my $host = $db->host) {
        $dsn .= "host=$host;";
        if (my $port = $db->port) {
            $dsn .= "port=$port;";
        }
    }
    else {
        croak "Cannot construct dsn without a host or socket";
    }

    return $dsn;
}

=pod

=item $sql = $dialect->upsert_statement($pk)

Returns the SQL fragment implementing an upsert keyed on the given primary
key columns. Column names are quoted so reserved-word or mixed-case columns
work.

=cut

sub upsert_statement {
    my $self = shift;
    my ($pk) = @_;
    my $dbh  = $self->dbh;
    return "ON CONFLICT(" . join(", " => map { $dbh->quote_identifier($_) } @$pk) . ") DO UPDATE SET";
}

sub upsert_noop_assignment {
    my $self = shift;
    my ($quoted_col) = @_;
    # A self-assignment keeps the conflict clause a valid no-op (so RETURNING
    # still yields the row) without changing any data.
    return "$quoted_col = $quoted_col";
}

###############################################################################
# {{{ Error classification
###############################################################################

=pod

=item $category = $dialect->error_category(%metadata)

Classify captured database metadata into C<unique_violation>,
C<foreign_key_violation>, C<not_null_violation>, C<check_violation>,
C<deadlock>, C<serialization_failure>, C<connection_lost>, C<lock_timeout>, or
C<unknown>. Native codes take precedence for SQLite and the MySQL family;
other dialects prefer SQLSTATE. Message fallback is for errors caught directly
at a known database-operation boundary, not arbitrary application exceptions.

=item $exception = $dialect->db_exception(%metadata)

Construct a L<DBIx::QuickORM::Exception::DB> from already-captured scalar
metadata. C<message> is required. This method does not inspect a DBI handle,
retain bind values, or issue SQL.

=item $dialect->throw_db_exception($error, %metadata)

Throw a classified database exception for a plain driver error. Reference
exceptions are rethrown unchanged. If classification fails, warns about that
secondary failure and rethrows the original error.

=cut

sub error_category {
    my $self = shift;
    return db_error_category($self->dialect_name, @_);
}

sub db_exception {
    my $self     = shift;
    my %metadata = @_;

    $metadata{category} //= $self->error_category(%metadata);
    return DBIx::QuickORM::Exception::DB->new(%metadata);
}

sub throw_db_exception {
    my $self = shift;
    my ($error, %metadata) = @_;

    die $error if ref($error);

    my $exception;
    local $@;
    my $ok = eval {
        $exception = $self->db_exception(
            %metadata,
            message => "$error",
        );
        1;
    };
    my $classification_error = $@;

    unless ($ok && $exception) {
        warn_safely('Failed to classify database error, propagating the original: ' . stringify_safely($classification_error))
            unless $ok;
        die $error;
    }

    die $exception;
}

###############################################################################
# }}} Error classification
###############################################################################

###############################################################################
# {{{ Schema Builder Code
###############################################################################

=pod

=item $schema = $dialect->build_schema_from_db(%params)

Introspects the live database and returns a L<DBIx::QuickORM::Schema>.
Requires an C<autofill> object. After all tables are built it runs the
autofill C<tables> hook with the complete name-to-table hashref under the
C<tables> key, giving callbacks one place to inspect or adjust the full set.

=cut

sub build_schema_from_db {
    my $self   = shift;
    my %params = @_;

    croak "No autofill object provided" unless $params{autofill};

    my $tables = $self->build_tables_from_db(%params);
    $self->_finalize_tables_from_db($tables, %params);

    return DBIx::QuickORM::Schema->new(
        tables => $tables,
    );
}

sub _finalize_tables_from_db {
    my $self = shift;
    my ($tables, %params) = @_;

    $self->_apply_trigger_write_effects($tables);

    $params{autofill}->hook(tables => {tables => $tables});
    return $tables;
}

sub triggers_for_table {
    my $self = shift;
    # Subclasses that support triggers override this to return a list of
    # { event => $events, body => $trigger_sql } hashrefs for the physical table
    # identity. The event names every event the trigger fires on, so a
    # subclass must classify every event its catalog can report; an empty event
    # means the trigger could not be classified and is treated as a write
    # trigger. The base class reports none.
    return ();
}

=pod

=item $tables = $dialect->build_tables_from_db(%params)

=item $catalog = $dialect->table_catalog_from_db(%params)

=item $tables = $dialect->build_table_subset_from_db($catalog, %params)

=item $dialect->clear_schema_cache()

=item ($pk, $unique, $links) = $dialect->build_table_keys_from_db($table, %params)

=item $columns = $dialect->build_columns_from_db($table, %params)

=item $indexes = $dialect->build_indexes_from_db($table, %params)

Per-table introspection helpers. Stubs; subclasses override.

C<table_catalog_from_db> enumerates relation names and the facts required to
build them. Each entry carries at least C<db_name>, C<is_temp>, and a C<type>
of C<'table'> or C<'view'>: the engine's own relation-type vocabulary is
normalized to those two values by the dialect that produced it, so catalog
entries from different flavors compare and match identically.
C<build_table_subset_from_db> applies the same table construction path to a
caller-selected catalog subset without creating a second Schema.
C<clear_schema_cache> drops only memoized introspection facts whose values may
change before an explicit introspection request.

=item $affinity = $dialect->affinity_from_db_type(@type_names)

Resolve a storage affinity for a database column type during introspection.
Tries the static type-name map first (the fast, authoritative path); on a miss,
consults the database's own type catalog to turn the name into a numeric SQL
type code and maps that code to an affinity; on a further miss, gives the
dialect a chance to resolve the name from its own system catalogs (see
C<_affinity_from_native_type>, which the PostgreSQL dialect uses for enums and
other user-defined types). The result is cached. When nothing recognizes the
type, warns once (asking for a ticket so the type can be added) and defaults to
C<string>. Always returns a defined affinity. Accepts more than one candidate
name (e.g. a driver's concrete and standard names) and tries each in turn.

=item $effects = $dialect->column_write_effects_by_metadata(\%col, default => $raw, server_on_update => $bool, relation_class => $class)

Return the two direct operational effects derived from one column's database
metadata. The result is a hashref containing true C<fills_on_insert> and/or
C<mutates_on_write> entries. Generated columns set both; identity or a real
server default sets only C<fills_on_insert>; database-side C<ON UPDATE> sets
only C<mutates_on_write>. A bare C<NULL> default is not real. A default reported
through a view is ignored because engines may copy or invent the underlying
table's default there. Trigger effects are applied at Table scope separately.

=cut

sub table_catalog_from_db {
    my $self = shift;
    croak ref($self) . ' does not implement table_catalog_from_db()';
}

sub build_table_subset_from_db {
    my $self = shift;
    my ($catalog, %params) = @_;
    croak 'build_table_subset_from_db() requires a catalog arrayref'
        unless ref($catalog) eq 'ARRAY';
    return $self->build_tables_from_db(%params, table_catalog => $catalog);
}

my %RELATION_CLASSES = (
    table => 'DBIx::QuickORM::Schema::Table',
    view  => 'DBIx::QuickORM::Schema::View',
);

sub _relation_class_for_type {
    my $self = shift;
    my ($type) = @_;
    return $RELATION_CLASSES{$type // ''} // 'DBIx::QuickORM::Schema::Table';
}

sub _table_catalog_for_build {
    my $self   = shift;
    my %params = @_;

    # A caller-supplied catalog is an already-made selection, and an unnamed
    # relation is never selectable, so drop it instead of failing a build the
    # caller deliberately restricted.
    if (my $selected = $params{table_catalog}) {
        return [grep { length($_->{db_name} // '') } @$selected];
    }

    my $catalog = $self->table_catalog_from_db(%params);

    croak 'Introspection found a database relation with an empty name; an ORM table name must be a nonempty string. Use only_tables to restrict introspection, which leaves the unnamed relation permanently unselectable'
        if grep { !length($_->{db_name} // '') } @$catalog;

    return $catalog;
}

sub build_tables_from_db     { my $self = shift; confess "Not Implemented" }
sub build_table_keys_from_db { my $self = shift; confess "Not Implemented" }
sub build_columns_from_db    { my $self = shift; confess "Not Implemented" }
sub build_indexes_from_db    { my $self = shift; confess "Not Implemented" }
sub clear_schema_cache       { return }

sub column_write_effects_by_metadata {
    my $self = shift;
    my ($col, %sig) = @_;

    my %effects;
    if ($col->{generated}) {
        $effects{fills_on_insert}  = 1;
        $effects{mutates_on_write} = 1;
    }
    $effects{fills_on_insert}  = 1 if $col->{identity};
    $effects{mutates_on_write} = 1 if $sig{server_on_update};

    my $class = $sig{relation_class};
    $effects{fills_on_insert} = 1
        if !($class && $class->isa('DBIx::QuickORM::Schema::View'))
        && $self->_has_real_default($sig{default});

    return \%effects;
}

sub _apply_column_write_effects {
    my $self = shift;
    my ($table, $col, %sig) = @_;

    my $effects = $self->column_write_effects_by_metadata($col, %sig);
    $col->{fills_on_insert}    //= 1 if $effects->{fills_on_insert};
    $table->{mutates_on_write} //= 1 if $effects->{mutates_on_write};

    return $effects;
}

sub _has_real_default {
    my $self = shift;
    my ($raw) = @_;
    return is_real_sql_default($raw);
}

sub affinity_from_db_type {
    my $self  = shift;
    my @names = grep { defined && length } @_;

    return 'string' unless @names;

    # 1. Static type-name map: fast and authoritative.
    for my $name (@names) {
        my $aff = affinity_from_type($name);
        return $aff if $aff;
    }

    my $key   = $self->_normalize_type_name($names[0]);
    my $cache = $self->{+AFFINITY_CACHE} //= {};
    return $cache->{$key} if exists $cache->{$key};

    # 2. Database type catalog: name -> numeric code -> affinity.
    for my $name (@names) {
        my $code = $self->_sql_type_code_for($name)   // next;
        my $aff  = affinity_from_sql_type_code($code) // next;
        return $cache->{$key} = $aff;
    }

    # 3. Dialect-native type catalog. The generic driver catalog above does not
    #    list a database's user-defined types (e.g. a PostgreSQL enum), so a
    #    dialect that can resolve those from its own system catalogs gets a shot
    #    before we give up. Base classes return undef; the PostgreSQL dialect
    #    overrides this.
    for my $name (@names) {
        my $aff = $self->_affinity_from_native_type($name) // next;
        return $cache->{$key} = $aff;
    }

    # 4. Unknown even to the database catalog: warn once, default to string.
    $self->_warn_unknown_type($names[0]);
    return $cache->{$key} = 'string';
}

=pod

=back

=cut

###############################################################################
# }}} Schema Builder Code
###############################################################################

=pod

=head1 PRIVATE METHODS

=over 4

=item $result = $dialect->_dbi_call(%params)

Invoke exactly one method on a supplied DBI handle while preserving caller
context. A plain failure is promoted using immediately captured driver
metadata; a reference failure is rethrown unchanged.

=item $selected_or_undef = $dialect->_assert_database_selection($real_name)

Verify that the live handle selects the asserted real database before hooks or
introspection. The base implementation is a no-op for engines without a
specialized selection contract.

=item $dialect->_record_failed_call_rollback($connection, $dbh, $operation)

Records rollback provenance when a dialect can prove that a failed ordinary
database call ended an aligned managed transaction by rollback. A failed
provenance probe warns without replacing the original database failure.

=item ($error, $result) = $dialect->_screen_dbi_call($dbh, $callback, $fallback)

Run one DBI call on C<$dbh> and describe a failure the driver may only have
recorded in its own error state: a call that dies reports its exception, and a
call that returns nothing reports the handle's C<errstr>, or C<$fallback> when
the driver describes nothing at all. C<$error> is undef only when the call
succeeded, so a rejection is detected identically whether the driver raises it
or not, and the caller decides whether to throw or degrade. C<$callback> runs in
scalar context, and only a call that cannot return undef on success may be
screened this way, because a successful undef return is reported as a failure.

=item $dsn = $dialect->_dsn_dbname_only($db)

Builds a C<dbi:$driver:dbname=$name> DSN for embedded, file-backed engines
(no host, port, or socket). Shared by the SQLite and DuckDB dialects.

=item ($kind, $value) = $dialect->_json_path_step($step)

Normalize one JSON path step. C<< {key => $name} >> explicitly selects an
object key and C<< {index => $number} >> explicitly selects an array index.
For convenience, a digit-only plain scalar is an index and another plain
scalar is a key.

=item $path = $dialect->_json_path_string(\@steps)

Encode normalized string/index steps as a SQL/JSON path string.

=cut

my $JSON_PATH_ENCODER = Cpanel::JSON::XS->new->allow_nonref(1);

sub _assert_database_selection { return }

sub _json_path_step {
    my $self = shift;
    my ($step) = @_;

    if (ref($step) eq 'HASH') {
        my @keys = keys %$step;
        croak "A structured JSON path step needs exactly one 'key' or 'index'"
            unless @keys == 1 && ($keys[0] eq 'key' || $keys[0] eq 'index');
        my $kind  = $keys[0];
        my $value = $step->{$kind};
        croak "JSON path $kind must be a defined plain scalar"
            if !defined($value) || ref($value);
        croak 'JSON path index must be a nonnegative integer'
            if $kind eq 'index' && $value !~ m/^\d+$/;
        return ($kind, "$value");
    }

    croak 'JSON path steps must be defined plain scalars or key/index hashes'
        if !defined($step) || ref($step);
    return $step =~ m/^\d+$/ ? (index => "$step") : (key => "$step");
}

sub _json_path_string {
    my $self = shift;
    my ($steps) = @_;

    my $path = '$';
    for my $step (@$steps) {
        my ($kind, $value) = $self->_json_path_step($step);
        if ($kind eq 'index') {
            $path .= "[$value]";
        }
        else {
            $path .= '.' . $JSON_PATH_ENCODER->encode($value);
        }
    }
    return $path;
}

sub _dbi_call {
    my $self   = shift;
    my %params = @_;

    my $transaction_connection = delete $params{transaction_connection};
    my $target                 = delete $params{target} or croak "A DBI call target is required";
    my $method                 = delete $params{method} or croak "A DBI method is required";
    my $args                   = delete $params{args} // [];
    my $probe_dbh              = $params{dbh};
    croak "DBI call arguments must be an arrayref" unless ref($args) eq 'ARRAY';

    my $want = wantarray;
    my ($scalar, @list);
    local $@;
    my $ok = eval {
        if (!defined $want) {
            $target->$method(@$args);
        }
        elsif ($want) {
            @list = $target->$method(@$args);
        }
        else {
            $scalar = $target->$method(@$args);
        }
        1;
    };
    my $error = $@;

    unless ($ok) {
        die $error if ref($error);

        my ($sqlstate, $dberr);
        local $@;
        my $captured = eval {
            for my $handle (grep { $_ } delete($params{sth}), delete($params{dbh}), $target) {
                next unless ref($handle);
                $sqlstate = $handle->state
                    if (!defined($sqlstate) || !length($sqlstate)) && $handle->can('state');
                $dberr = $handle->err
                    if (!defined($dberr) || !length($dberr)) && $handle->can('err');
                last
                    if defined($sqlstate)
                    && length($sqlstate)
                    && defined($dberr)
                    && length($dberr);
            }
            1;
        };
        my $capture_error = $@;
        unless ($captured) {
            warn_safely('Failed to capture database error metadata, propagating the original: ' . stringify_safely($capture_error));
            die $error;
        }

        $self->_record_failed_call_rollback(
            $transaction_connection,
            $probe_dbh,
            $params{operation},
        );
        $params{sqlstate} = $sqlstate if defined($sqlstate) && length($sqlstate);
        $params{dberr}    = $dberr    if defined($dberr)    && length($dberr);
        $self->throw_db_exception($error, %params);
    }

    return unless defined $want;
    return $want ? @list : $scalar;
}

sub _record_failed_call_rollback {
    my $self = shift;
    my ($connection, $dbh, $operation) = @_;
    return unless $connection;

    my $observed;
    local $@;
    my $probed = eval {
        $observed = $self->failed_call_ended_transaction_by_rollback(
            dbh       => $dbh,
            operation => $operation,
        );
        1;
    };
    my $probe_error = $@;
    unless ($probed) {
        warn_safely('Failed to determine whether the database call rolled back the transaction: ' . stringify_safely($probe_error));
        return;
    }

    $connection->_mark_failed_call_transaction_rollback($dbh) if $observed;
    return;
}

sub _screen_dbi_call {
    my $self = shift;
    my ($dbh, $callback, $fallback) = @_;

    my $result;
    my $ok    = eval { $result = $callback->(); 1 };
    my $error = $@;

    return ($error, undef) unless $ok;

    $error = screen_dbi_result($dbh, $result, $fallback);

    return ($error, $result);
}

sub _dsn_dbname_only {
    my $self_or_class = shift;
    my ($db) = @_;

    my $driver = $db->dbi_driver // $self_or_class->dbi_driver;
    $driver =~ s/^DBD:://;

    my $db_name = $db->db_name;

    return "dbi:${driver}:dbname=${db_name}";
}

=pod

=item $name = $dialect->_normalize_type_name($type)

Lower-cases a database type name and strips any parenthesized size/precision so
it can key the type-name caches consistently.

=item $map = $dialect->_type_code_map

A per-dialect (built once, cached) map of normalized type name to its numeric
SQL type code, derived from the driver's C<type_info_all> catalog.

=item $code_or_undef = $dialect->_sql_type_code_for($type)

The numeric SQL type code for a type name from the driver's catalog, or undef
when the driver does not list it.

=item $affinity_or_undef = $dialect->_affinity_from_native_type($type)

Resolve an affinity for a type the generic driver catalog does not list, using
the dialect's own system catalogs. The base implementation returns undef (no
native resolution); the PostgreSQL dialect overrides it to resolve user-defined
types such as enums. Called by C<affinity_from_db_type> as a last step before
warning and defaulting to C<string>.

=item $dialect->_warn_unknown_type($type)

Warn (once per type) that a database type could not be mapped to an affinity,
asking for a ticket so it can be added.

=item $class = $dialect->_relation_class_for_type($type)

Map a normalized catalog relation type (C<'table'> or C<'view'>) to the Schema
class that represents it. Anything else builds a plain table.

=item $catalog = $dialect->_table_catalog_for_build(%params)

Return the catalog a table build should use. An ORM table name must be a
nonempty string, so a relation with an empty name can never be introspected: a
freshly enumerated catalog containing one croaks, pointing at C<only_tables>,
while a caller-supplied (already selected) catalog simply drops it.

=item $effects = $dialect->_apply_column_write_effects(\%table, \%column, %signals)

Apply the shared metadata classifier to an in-progress table/column pair while
preserving explicit true or false hook values.

=item $dialect->_apply_trigger_write_effects(\%tables)

Mark each introspected Table carrying an insert/update trigger with factual
C<has_triggers> metadata and derived C<mutates_on_write>, preserving an
explicit false assertion. A trigger a dialect reports without an event is
counted as a write trigger, because an unclassified trigger is unknown rather
than known to be delete-only.

=item $rows = $dialect->_query_trigger_catalog($sql, @binds)

Run one trigger-catalog query for a dialect whose engine keeps its triggers in a
server-side catalog. Reading that catalog is best-effort: an installation that
cannot read it degrades to "no triggers known" while retaining the fact that
the metadata is unavailable. Because the failure repeats on every schema build,
it is described once per connection whether the driver reported it by dying or
only through its own error state. The configured driver reporting mode is left
untouched.

=cut

sub _normalize_type_name {
    my $self = shift;
    my ($name) = @_;

    return '' unless defined $name;
    $name = lc($name);
    $name =~ s/\s*\(.*\)\s*$//;
    $name =~ s/^\s+//;
    $name =~ s/\s+$//;
    return $name;
}

sub _type_code_map {
    my $self = shift;

    return $self->{+DB_TYPE_CODE_MAP} if $self->{+DB_TYPE_CODE_MAP};

    my %map;
    my $info = eval { $self->dbh->type_info_all };
    if ($info && ref($info) eq 'ARRAY' && @$info) {
        my $idx = shift @$info;    # first element maps column name -> position
        if (ref($idx) eq 'HASH') {
            my $ni = $idx->{TYPE_NAME};
            my $di = $idx->{DATA_TYPE};
            if (defined($ni) && defined($di)) {
                for my $row (@$info) {
                    next unless ref($row) eq 'ARRAY';
                    my $name = $row->[$ni];
                    next unless defined $name;
                    $map{$self->_normalize_type_name($name)} //= $row->[$di];
                }
            }
        }
    }

    return $self->{+DB_TYPE_CODE_MAP} = \%map;
}

sub _sql_type_code_for {
    my $self = shift;
    my ($name) = @_;
    return $self->_type_code_map->{$self->_normalize_type_name($name)};
}

sub _affinity_from_native_type { my $self = shift; return undef }

sub _warn_unknown_type {
    my $self = shift;
    my ($name) = @_;

    my $key  = $self->_normalize_type_name($name);
    my $seen = $self->{+WARNED_TYPES} //= {};
    return if $seen->{$key}++;

    carp "DBIx::QuickORM does not recognize the database type '$name' for the '" . $self->dialect_name . "' dialect, and could not derive its affinity from " . "the database's own type catalog; defaulting to 'string' affinity. If " . "this type should map to a specific affinity, please file a ticket at " . "https://github.com/exodist/DBIx-QuickORM/issues so it can be added.";
}

sub _apply_trigger_write_effects {
    my $self = shift;
    my ($tables) = @_;

    for my $tname (sort keys %$tables) {
        my $table = $tables->{$tname};
        next unless $table->can('mark_has_triggers');

        my $db_name  = $table->can('db_name') ? $table->db_name : $tname;
        my @triggers = grep {
            my $event = $_->{event} // '';

            # An unreported event is uncertainty, not evidence that the trigger
            # only deletes. Treat it as a write trigger so the Table is marked
            # mutating and its written values are re-read.
            $event =~ m/\S/ ? $event =~ m/\b(?:INSERT|UPDATE)\b/i : 1;
        } $self->triggers_for_table($db_name, is_temp => ($table->can('is_temp') && $table->is_temp ? 1 : 0));
        next unless @triggers;

        $table->mark_has_triggers;
    }

    return;
}

sub _query_trigger_catalog {
    my $self = shift;
    my ($sql, @binds) = @_;

    my $dbh = $self->dbh;
    my ($error, $rows) = $self->_screen_dbi_call(
        $dbh,
        sub { $dbh->selectall_arrayref($sql, {Slice => {}}, @binds) },
        'the driver reported neither rows nor an error',
    );

    if ($rows) {
        $self->{+TRIGGER_CATALOG_AVAILABLE} = 1;
        return $rows;
    }

    my $why = stringify_safely($error);
    chomp($why);
    $self->{+TRIGGER_CATALOG_AVAILABLE} = 0;
    warn_safely(
        "Could not read the trigger catalog for database '" . ($self->{+DB_NAME} // '') . "' ($why); trigger-driven write mutation will not be detected automatically on this connection, declare the affected Table mutates_on_write if needed.",
    ) unless $self->{+TRIGGER_CATALOG_FAILED}++;

    return [];
}

=pod

=item $bool = $dialect->_col_field_to_bool($val)

Interprets an C<information_schema> string field as a boolean, treating
C<no>/C<undef>/C<never> and empty/undefined values as false.

=cut

sub _col_field_to_bool {
    my $self = shift;
    my ($val) = @_;

    return 0 unless defined $val;
    return 0 unless $val;
    $val = lc($val);
    return 0 if $val eq 'no';
    return 0 if $val eq 'undef';
    return 0 if $val eq 'never';
    return 1;
}

=pod

=item $sql = $dialect->_strip_sql_noise($sql)

Returns the SQL with string literals replaced by empty strings and comments
removed, so keyword matching cannot false-positive on either.

=back

=cut

sub _strip_sql_noise {
    my $self = shift;
    my ($sql) = @_;

    # One left-to-right pass so a quote inside a comment (or a comment marker
    # inside a string) cannot derail the other rule.
    $sql =~ s{('(?:[^']|'')*')|(--[^\n]*)|(/\*.*?\*/)}{defined $1 ? "''" : " "}ges;

    return $sql;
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
