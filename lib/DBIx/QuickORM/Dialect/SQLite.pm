package DBIx::QuickORM::Dialect::SQLite;
use strict;
use warnings;

our $VERSION = '0.000029';

use DBD::SQLite 1.70;

use Carp qw/croak/;
use DBIx::QuickORM::Affinity qw/affinity_from_type/;
use DBIx::QuickORM::Util qw/column_key stringify_safely warn_safely/;

use parent 'DBIx::QuickORM::Dialect';
use Object::HashBase qw{+in_txn};

use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;
use DBIx::QuickORM::Schema::View;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Dialect::SQLite - SQLite dialect for DBIx::QuickORM.

=head1 DESCRIPTION

The SQLite-specific L<DBIx::QuickORM::Dialect>. Introspects schema metadata
from SQLite's C<pragma_*> tables and C<sqlite_master>, brokers transactions
and savepoints, and reports SQLite's feature set (C<RETURNING> support, no
async support).

=head1 SYNOPSIS

    my $dialect = DBIx::QuickORM::Dialect::SQLite->new(dbh => $dbh, db_name => $name);

=cut

=pod

=head1 PUBLIC METHODS

=over 4

=item $driver = $dialect->dbi_driver

=item $name = $dialect->dialect_name

=item $bool = $dialect->supports_returning_update

=item $bool = $dialect->supports_returning_insert

=item $bool = $dialect->supports_returning_delete

=item $bool = $dialect->supports_on_conflict

=item $how = $dialect->supports_writable_views

=item $bool = $dialect->async_supported

=item $bool = $dialect->async_cancel_supported

Feature flags and constants describing the SQLite dialect. SQLite does not
support async queries. A write through a view needs an C<INSTEAD OF> trigger
on that view.

=item $bool = $dialect->source_write_is_trigger_handled($source[, $operation])

True for every view source: SQLite has no updatable views, so a write a view
accepts at all was performed by an C<INSTEAD OF> trigger, and the statement
reports zero affected rows and a C<RETURNING> pseudo-row regardless of what the
trigger stored. C<$operation> is accepted for the shared dialect contract but
does not change this classification: a successful SQLite view write
necessarily used a matching trigger.

=item $bool = $dialect->failed_call_ended_transaction_by_rollback(%params)

True when a failed ordinary call ended this dialect's active managed
transaction. SQLite only ends such a transaction on these error paths by
rolling it back.

=item $attributes = $dialect->default_dbi_attributes

Returns C<sqlite_extended_result_codes =E<gt> 1> so constraint failures retain
their specific native codes. An explicit connection attribute overrides this
default.

=item $stype = $dialect->supports_type($type)

Returns SQLite's native storage type name for a supported logical type, or
nothing.

=item $dialect->async_prepare_args

=item $dialect->async_ready

=item $dialect->async_result

=item $dialect->async_cancel

SQLite does not support async queries; these C<croak>.

=item $version = $dialect->db_version

The version of the SQLite library itself (not the C<DBD::SQLite> module
version).

=cut

# {{{ Feature flags, version info, and async stubs

sub dbi_driver   { 'DBD::SQLite' }
sub dialect_name { 'SQLite' }

sub default_dbi_attributes { return {sqlite_extended_result_codes => 1} }

sub datetime_formatter { 'DateTime::Format::SQLite' }

# SQLite's real storage types.
my %TYPES = (
    text    => 'TEXT',
    integer => 'INTEGER',
    int     => 'INTEGER',
    real    => 'REAL',
    blob    => 'BLOB',
    numeric => 'NUMERIC',
);

sub supports_type {
    my $self = shift;
    my ($type) = @_;
    return undef unless defined $type;
    return $TYPES{lc($type)};
}

=pod

=item $bool = $dialect->supports_json_operation($operation)

=item $sql = $dialect->json_bind_expression($placeholder)

=item @values = $dialect->json_path_bind_values(\@path)

=item $sql = $dialect->json_path_expression(%params)

Render SQLite JSON operations. Containment is not supported. JSON extraction
uses C<-> and C<->>> so a present JSON null remains distinguishable from a
missing path. Extraction and path-existence operations require SQLite 3.38.0
or newer.

=cut

sub supports_json_operation {
    my $self = shift;
    my ($operation) = @_;
    return 1 if $operation eq 'values';
    return 0 unless grep { $operation eq $_ } qw/extract extract_text path_exists/;
    return $self->_sqlite_version_at_least('3.38.0');
}

sub json_bind_expression {
    my $self = shift;
    my ($placeholder) = @_;
    return $placeholder;
}

sub json_path_bind_values {
    my $self = shift;
    my ($path) = @_;
    return $self->_json_path_string($path);
}

sub json_path_expression {
    my $self   = shift;
    my %params = @_;
    my $path   = $params{placeholders}->[0];
    return "json_type($params{document}, $path) IS NOT NULL"
        if $params{operation} eq 'path_exists';
    my $operator = $params{operation} eq 'extract_text' ? '->>' : '->';
    return "($params{document} $operator $path)";
}

sub supports_returning_update { 1 }
sub supports_returning_insert { 1 }
sub supports_returning_delete { 1 }
sub supports_on_conflict      { 1 }
sub supports_writable_views   { 'trigger' }

sub async_supported        { 0 }
sub async_cancel_supported { 0 }

sub source_write_is_trigger_handled {
    my $self = shift;
    my ($source) = @_;
    return 0 unless $source && $source->can('is_view');
    return $source->is_view ? 1 : 0;
}

sub failed_call_ended_transaction_by_rollback {
    my $self   = shift;
    my %params = @_;
    my $dbh    = $params{dbh} // $self->dbh;
    return 0 unless $self->{+IN_TXN} && $dbh && $dbh->{Active};
    return $dbh->sqlite_get_autocommit ? 1 : 0;
}

sub db_version { my $self = shift; $self->dbh->{sqlite_version} }

# }}} Feature flags, version info, and async stubs

=pod

=item $dialect->start_txn(%params)

=item $dialect->commit_txn(%params)

=item $dialect->rollback_txn(%params)

=item $dialect->reconcile_ended_txn(%params)

Transaction control, issued as SQL so the engine's transaction exists before
any savepoint can claim it. Each accepts an optional C<dbh> parameter,
defaulting to the dialect's own handle. Savepoints use the inherited
C<SAVEPOINT> / C<RELEASE SAVEPOINT> / C<ROLLBACK TO SAVEPOINT> defaults. A
C<start_txn> the database rejects, typically a write-lock timeout, restores the
driver's transaction flags before rethrowing that error, so the handle is left
matching the database instead of claiming a transaction that never began. A
rejected C<COMMIT> or C<ROLLBACK> is reported as a failed boundary rather than a
confirmed one. Every rejection is detected whether the driver reported it by
dying or only through its own error state. C<reconcile_ended_txn> verifies
that the engine has no transaction, then restores the driver's transaction
flags and clears the dialect's local marker.

=item $bool = $dialect->in_txn(%params)

True if a transaction is in progress. For a transaction this dialect started
the engine's own autocommit state is authoritative, so a transaction that ends
behind the ORM's back is reported as ended.

=item @keys = $dialect->per_session_state_keys

Appends the transaction marker to the inherited connection-local trigger state
so a dialect clone starts clean on another handle.

=cut

# {{{ Transactions

# $dbh->begin_work does not start the engine's transaction: DBD::SQLite flips
# DBI's flags and defers BEGIN until the next ordinary statement, and a SAVEPOINT
# statement does not flush that deferral. The savepoint then owns the engine
# transaction, releasing the outermost savepoint of a savepoint-owned transaction
# commits it durably, and the transaction's own rollback has nothing left to undo.
# Issue the transaction-control SQL directly instead, using the same BEGIN the
# driver's deferred flush would have used. DBD::SQLite recognizes these
# statements and keeps DBI's AutoCommit/BegunWork flags in step with the engine.
#
# The flag is only meaningful for the dialect's own handle, so only touch it when
# acting on that handle. On commit/rollback the flag is cleared before the
# statement runs: if the engine rejects the COMMIT/ROLLBACK the error still
# propagates, but the flag does not wedge on.
#
# In all three the statement's own result decides success alongside the exception,
# through the shared screen: a boundary the database refused has to fail the same
# way in both driver reporting modes. Treating a rejected COMMIT as confirmed would
# publish Row state for work the engine still holds and later discards.

sub start_txn {
    my ($self, %p) = @_;
    my $own   = !$p{dbh} || $p{dbh} == $self->dbh;
    my $dbh   = $p{dbh} // $self->dbh;
    my $begin = $dbh->{sqlite_use_immediate_transaction} ? 'BEGIN IMMEDIATE TRANSACTION' : 'BEGIN TRANSACTION';

    # A rejection the driver only recorded in its error state poisons the flags
    # below exactly the same way as one it raised.
    my ($error) = $self->_screen_dbi_call($dbh, sub { $dbh->do($begin) });

    unless (defined $error) {
        $self->{+IN_TXN} = 1 if $own;
        return;
    }

    # The driver recognizes the statement before it runs, so a BEGIN that failed
    # (write contention on a busy database) still leaves DBI believing a
    # transaction is open while the engine has none. That pair is
    # indistinguishable from a deferred external begin_work, so every later
    # operation would report an external transaction nobody started. DBI's own
    # rollback restores the flags without sending anything to the engine.
    if ($dbh->{Active} && $dbh->{BegunWork} && $dbh->sqlite_get_autocommit) {
        my $reset       = eval { $self->reconcile_ended_txn(dbh => $dbh); 1 };
        my $reset_error = $@;
        warn_safely('Failed to reset the transaction flags after a failed BEGIN: ' . stringify_safely($reset_error))
            unless $reset;
    }

    die $error;
}

sub commit_txn {
    my ($self, %p) = @_;
    my $own = !$p{dbh} || $p{dbh} == $self->dbh;
    my $dbh = $p{dbh} // $self->dbh;
    $self->{+IN_TXN} = 0 if $own;

    my ($error) = $self->_screen_dbi_call($dbh, sub { $dbh->do('COMMIT') });
    die $error if defined $error;
}

sub rollback_txn {
    my ($self, %p) = @_;
    my $own = !$p{dbh} || $p{dbh} == $self->dbh;
    my $dbh = $p{dbh} // $self->dbh;
    $self->{+IN_TXN} = 0 if $own;

    my ($error) = $self->_screen_dbi_call($dbh, sub { $dbh->do('ROLLBACK') });
    die $error if defined $error;
}

sub reconcile_ended_txn {
    my $self = shift;
    my %p    = @_;
    my $own  = !$p{dbh} || $p{dbh} == $self->dbh;
    my $dbh  = $p{dbh} // $self->dbh;

    die "Cannot reconcile transaction state on an inactive SQLite handle"
        unless $dbh->{Active};
    die "Cannot reconcile transaction state while SQLite still has an active transaction"
        unless $dbh->sqlite_get_autocommit;

    my $stale = !$dbh->{AutoCommit} || $dbh->{BegunWork};
    if ($stale) {
        my ($error) = $self->_screen_dbi_call(
            $dbh,
            sub { $dbh->rollback },
            'DBD::SQLite did not restore its transaction flags',
        );
        die $error if defined $error;
    }

    die "DBD::SQLite did not restore its transaction flags"
        unless $dbh->{AutoCommit} && !$dbh->{BegunWork};

    $self->{+IN_TXN} = 0 if $own;
    return;
}

# DBI's flags cannot tell "the transaction we started ended outside the ORM" from
# "an external begin_work has not issued its deferred BEGIN yet", so for our own
# transaction the engine's autocommit state decides, which is what lets the
# managed/database alignment check see a transaction that ended behind our back.
# Otherwise the engine is consulted first and DBI's view second, so an external
# transaction the driver has so far only recorded in its flags is still detected.
sub in_txn {
    my $self   = shift;
    my %params = @_;
    my $dbh    = $params{dbh} // $self->dbh;

    # sqlite_get_autocommit() reads the driver's database pointer, which is gone
    # once the handle is disconnected: asking a dead handle segfaults the process.
    return $self->SUPER::in_txn(%params) unless $dbh->{Active};

    my $engine = $dbh->sqlite_get_autocommit ? 0 : 1;
    my $own    = !$params{dbh} || $params{dbh} == $self->dbh;
    return $engine if $own && $self->{+IN_TXN};
    return 1       if $engine;
    return $self->SUPER::in_txn(%params);
}

sub per_session_state_keys {
    my $self = shift;
    return ($self->SUPER::per_session_state_keys, IN_TXN);
}

# }}} Transactions

=pod

=item $dsn = $dialect->dsn($db)

Builds a SQLite DSN string from a database config object.

=back

=cut

sub dsn { my $self_or_class = shift; $self_or_class->_dsn_dbname_only(@_) }

###############################################################################
# {{{ Schema Builder Code
###############################################################################

# sqlite_master.type spelled as the normalized catalog vocabulary.
my %CATALOG_TYPES = (
    'table' => 'table',
    'view'  => 'view',
);

# Permanent and temporary schema catalogs. A temporary object shadows a
# permanent one of the same name, so the pragma sweeps qualify each catalog by
# its schema name ('main' vs 'temp') and key their results by (is_temp, name).
# Without the schema qualifier the unqualified pragma table-functions resolve
# temp-first, poisoning a shadowed permanent table with the temp object's
# metadata.
my @MASTERS = ('sqlite_master', 'sqlite_temp_master');
my @SCHEMAS = ('main',          'temp');

=pod

=head1 PUBLIC METHODS

=over 4

=item $catalog = $dialect->table_catalog_from_db(%params)

Enumerate permanent and temporary tables and views without constructing Table
objects.

=item $tables = $dialect->build_tables_from_db(%params)

Introspects all tables and views (including temp ones) and returns a hashref
of name to schema-table object.

=cut

sub table_catalog_from_db {
    my $self = shift;

    my @queries = (
        "SELECT name, type, 0 FROM sqlite_master      WHERE type IN ('table', 'view')",
        "SELECT name, type, 1 FROM sqlite_temp_master WHERE type IN ('table', 'view')",
    );

    my @catalog;
    for my $q (@queries) {
        my $sth = $self->{+DBH}->prepare($q);
        $sth->execute();
        while (my ($name, $type, $is_temp) = $sth->fetchrow_array) {
            next if $name =~ m/^sqlite_/;
            push @catalog => {
                db_name => $name,
                type    => $CATALOG_TYPES{lc($type)} // 'table',
                is_temp => $is_temp,
            };
        }
    }
    return \@catalog;
}

sub clear_schema_cache {
    my $self = shift;
    delete $self->{+ALL_TRIGGERS};
    return;
}

sub build_tables_from_db {
    my $self   = shift;
    my %params = @_;

    my $table_list = $self->_table_catalog_for_build(%params);

    # Sweep column, index, foreign-key, and DDL metadata for every table in one
    # query each (per catalog) instead of a query-per-table. The pragma_* table
    # functions are joined laterally against sqlite_master / sqlite_temp_master
    # so a single statement iterates all tables. The per-table builders below
    # consume these pre-fetched rows; primary key and rowid-alias detection are
    # derived from the pre-fetched xinfo rather than extra queries.
    my $all_xinfo   = $self->_fetch_all_xinfo;
    my $all_indexes = $self->_fetch_all_index_info;
    my $all_fks     = $self->_fetch_all_fks;
    my $all_ddl     = $self->_fetch_all_ddl;

    my %tables;
    for my $row (@$table_list) {
        my $tname = $row->{db_name};
        my $type  = $row->{type};
        my $temp  = $row->{is_temp};
        next if $params{autofill}->skip(table => $tname);

        # Pre-fetched metadata is keyed by (is_temp, name): a temporary object
        # shadows a permanent one of the same name, so both catalogs may hold a
        # table with the same name; keying by catalog keeps each one's columns,
        # indexes, foreign keys, and DDL separate.
        my $xinfo        = $all_xinfo->{$temp}{$tname} // [];
        my @pk           = $self->_pk_from_xinfo($xinfo);
        my $identity_col = $self->_rowid_alias_from($xinfo, $all_ddl->{$temp}{$tname});

        my $table = {name => $tname, db_name => $tname, is_temp => $temp};
        my $class = $self->_relation_class_for_type($type);
        $params{autofill}->hook(pre_table => {table => $table, class => \$class});

        $table->{columns} = $self->build_columns_from_db($tname, %params, relation_class => $class, table_meta => $table, column_rows => $xinfo, identity_col => $identity_col);
        $params{autofill}->hook(columns => {columns => $table->{columns}, table => $table});

        $table->{indexes} = $self->build_indexes_from_db($tname, %params, index_rows => ($all_indexes->{$temp}{$tname} // []), pk_fallback => \@pk);
        $params{autofill}->hook(indexes => {indexes => $table->{indexes}, table => $table});

        @{$table}{qw/primary_key unique _links/} = $self->build_table_keys_from_db($tname, %params, index_rows => ($all_indexes->{$temp}{$tname} // []), fk_rows => ($all_fks->{$temp}{$tname} // []), pk_fallback => \@pk);

        $params{autofill}->hook(post_table => {table => $table, class => \$class});

        # Hooks may rename the table; key by the final name.
        my $final_name = $table->{name};
        $tables{$final_name} = $class->new($table);
        $params{autofill}->hook(table => {table => $tables{$final_name}});
    }

    return \%tables;
}

=pod

=item ($pk, $unique, $links) = $dialect->build_table_keys_from_db($table, %params)

Introspects a table's primary key, unique keys, and foreign-key links.

=cut

sub build_table_keys_from_db {
    my $self = shift;
    my ($table, %params) = @_;

    my $index_rows = $params{index_rows} // $self->_query_index_info($table);
    my $fk_rows    = $params{fk_rows}    // $self->_query_fks($table);

    my ($pk, %unique, @links);

    my %index;
    for my $row (@$index_rows) {
        my $idx = $index{$row->{name}} //= {cols => []};
        $idx->{type}    = $row->{origin};
        $idx->{unique}  = $row->{unique};
        $idx->{partial} = $row->{partial};

        # An expression index member (e.g. lower(a)) has no column name; record
        # that the index has expression parts and skip it in the column list.
        if (defined $row->{column}) {
            push @{$idx->{cols}} => $row->{column};
        }
        else {
            $idx->{has_expr} = 1;
        }
    }

    # Only indexes flagged unique are unique constraints; a plain CREATE INDEX
    # must not be recorded as one. The flag (not the origin) is the signal:
    # CREATE UNIQUE INDEX also has origin 'c'. A partial unique index (WHERE
    # clause) or one over expressions does not constrain the whole table, so it
    # is not a table-wide unique key.
    for my $grp (sort keys %index) {
        my $idx = $index{$grp};
        $unique{column_key(@{$idx->{cols}})} = $idx->{cols}
            if $idx->{unique} && !$idx->{partial} && !$idx->{has_expr};
        $pk = $idx->{cols} if $idx->{type} eq 'pk';
    }

    unless ($pk && @$pk) {
        my @found = $params{pk_fallback} ? @{$params{pk_fallback}} : $self->_primary_key($table);

        if (@found) {
            $pk = \@found;
            $unique{column_key(@found)} = \@found;
        }
        else {
            $pk = undef;
        }
    }

    %index = ();
    for my $row (@$fk_rows) {
        my $idx = $index{$row->{id}} //= {};

        push @{$idx->{columns} //= []} => $row->{from};

        $idx->{ftable} //= $row->{table};
        push @{$idx->{fcolumns} //= []} => $row->{to};
    }

    @links = map { [[$table, $_->{columns}], [$_->{ftable}, $_->{fcolumns}]] } values %index;

    $params{autofill}->hook(links       => {links       => \@links, table_name => $table});
    $params{autofill}->hook(primary_key => {primary_key => $pk, table_name => $table});
    $params{autofill}->hook(unique_keys => {unique_keys => \%unique, table_name => $table});

    return ($pk, \%unique, \@links);
}

=pod

=item $bool = $dialect->table_has_autoinc($table)

True if the named table declares an C<AUTOINCREMENT> column.

=cut

sub table_has_autoinc {
    my $self = shift;
    my ($table) = @_;

    croak "A table name is required" unless defined($table) && length($table);

    my $ddl = $self->_table_ddl($table) // return 0;

    # AUTOINCREMENT is only valid as part of a column definition's PRIMARY KEY
    # constraint, so match that grammar in the table's own CREATE TABLE DDL.
    # Matching the bare word against every sqlite_master row for the table
    # would false-positive on triggers (separate rows, excluded by the
    # type='table' filter in _table_ddl) and on comments or string literals
    # (stripped by _strip_sql_noise).
    return $self->_strip_sql_noise($ddl) =~ m/\bPRIMARY\s+KEY(?:\s+(?:ASC|DESC))?(?:\s+ON\s+CONFLICT\s+\w+)?\s+AUTOINCREMENT\b/i ? 1 : 0;
}

=pod

=item $columns = $dialect->build_columns_from_db($table, %params)

Introspects a table's columns and returns a hashref of column name to
column object.

=cut

sub build_columns_from_db {
    my $self = shift;
    my ($table, %params) = @_;

    croak "A table name is required" unless defined($table) && length($table);

    # pragma_table_xinfo (SQLite 3.31.0+, 2020-01-22) lists every column
    # including hidden virtual-table columns and GENERATED columns; the
    # older pragma_table_info silently omits them. The `hidden` flag
    # distinguishes them: 0 ordinary, 1 hidden virtual-table column,
    # 2 virtual generated column, 3 stored generated column.
    my $rows = $params{column_rows} // $self->_query_xinfo($table);

    # A rowid-alias column auto-assigns on insert (with or without
    # AUTOINCREMENT, which only changes rowid allocation policy), matching the
    # identity semantics of the other engines.
    my $identity_col = exists $params{identity_col} ? $params{identity_col} : $self->_rowid_alias_column($table);

    my %columns;
    for my $res (@$rows) {
        my $hidden = $res->{hidden} // 0;
        next if $hidden == 1;    # hidden virtual-table columns are not part of the ORM schema

        next if $params{autofill}->skip(column => ($table, $res->{name}));

        my $col = {};

        $params{autofill}->hook(pre_column => {column => $col, table_name => $table, column_info => $res});

        $col->{name}      = $res->{name};
        $col->{db_name}   = $res->{name};
        $col->{order}     = $res->{cid} + 1;
        $col->{identity}  = 1 if defined($identity_col) && $res->{name} eq $identity_col;
        $col->{generated} = 1 if $hidden >= 2;
        $self->_apply_column_write_effects(
            $params{table_meta} // {},
            $col,
            default        => $res->{dflt_value},
            relation_class => $params{relation_class},
        );

        $col->{sql_type} = $res->{type};
        my $type = $res->{type};
        $type =~ s/\(.*$//;
        $col->{type} = \$type;

        $col->{nullable} = $res->{notnull} ? 0 : 1;
        $col->{affinity} //= $self->affinity_from_db_type($type);

        $params{autofill}->process_column($col);
        $params{autofill}->hook(post_column => {column => $col, table_name => $table, column_info => $res});

        $columns{$col->{name}} = DBIx::QuickORM::Schema::Table::Column->new($col);
        $params{autofill}->hook(column => {column => $columns{$col->{name}}, table_name => $table, column_info => $res});
    }

    return \%columns;
}

=pod

=item $indexes = $dialect->build_indexes_from_db($table, %params)

Introspects a table's indexes and returns an arrayref of index specs.

=item @triggers = $dialect->triggers_for_table($table, is_temp => $bool)

Returns the C<CREATE TRIGGER> statements defined on the named physical table
in the selected permanent or temporary catalog, each as a C<< { event =>
'INSERT'|'UPDATE'|'DELETE', body => $sql } >> hashref, for Table write-effect
detection. Omitting C<is_temp> returns matching triggers from both catalogs.

=back

=cut

sub build_indexes_from_db {
    my $self = shift;
    my ($table, %params) = @_;

    my $rows = $params{index_rows} // $self->_query_index_info($table);

    my %out;
    for my $row (@$rows) {
        my $idx = $out{$row->{name}} //= {name => $row->{name}, columns => [], unique => $row->{unique} ? 1 : 0};
        # Expression index members have no column name; keep the index but leave
        # the expression out of the column list.
        push @{$idx->{columns}} => $row->{column} if defined $row->{column};
    }

    my @pk = $params{pk_fallback} ? @{$params{pk_fallback}} : $self->_primary_key($table);
    if (@pk) {
        $out{"${table}:pk"} = {name => "${table}:pk", unique => 1, columns => \@pk};
    }

    return [map { $params{autofill}->hook(index => {index => $out{$_}, table_name => $table}); $out{$_} } sort keys %out];
}

sub triggers_for_table {
    my $self = shift;
    my ($table, %params) = @_;
    my @catalogs  = exists($params{is_temp}) ? ($params{is_temp} ? 1 : 0) : (0, 1);
    my $table_key = $self->_sqlite_identifier_key($table);

    my @out;
    my %seen;
    for my $is_temp (@catalogs) {
        for my $sql (@{$self->_all_triggers->{$is_temp}{$table_key} // []}) {
            next if $seen{$sql}++;
            my ($event) = $self->_trigger_metadata($sql);
            $event //= '';
            push @out => {event => $event, body => $sql};
        }
    }

    return @out;
}

# All triggers keyed by target-relation catalog and table name, fetched once
# per dialect. A TEMP trigger may target a permanent relation, so the catalog
# containing the trigger definition is not itself the target identity.
sub _all_triggers {
    my $self = shift;

    return $self->{+ALL_TRIGGERS} if $self->{+ALL_TRIGGERS};

    my %map;
    for my $trigger_is_temp (0 .. $#MASTERS) {
        my $master = $MASTERS[$trigger_is_temp];
        my $rows   = $self->dbh->selectall_arrayref("SELECT tbl_name, sql FROM $master WHERE type = 'trigger'", {Slice => {}});
        for my $r (@$rows) {
            next unless defined $r->{tbl_name} && defined $r->{sql};
            my $table_key = $self->_sqlite_identifier_key($r->{tbl_name});
            push @{$map{$_}{$table_key}} => $r->{sql}
                for $self->_trigger_target_catalogs($trigger_is_temp, $r->{sql});
        }
    }

    return $self->{+ALL_TRIGGERS} = \%map;
}

sub _sqlite_identifier_key {
    my $self = shift;
    my ($name) = @_;

    return undef unless defined $name;
    $name =~ tr/A-Z/a-z/;
    return $name;
}

my $SQLITE_IDENTIFIER = qr{
    "(?:[^"]|"")*"
    | '(?:[^']|'')*'
    | `(?:[^`]|``)*`
    | \[(?:[^\]]|\]\])*\]
    | [A-Za-z_\x{80}-\x{10ffff}][A-Za-z0-9_\$\x{80}-\x{10ffff}]*
}x;

my $SQLITE_NOISE = qr{
    (?:
        \s+
        | --[^\r\n]*(?:\r\n?|\n|\z)
        | /\*.*?\*/
    )+
}xs;

sub _trigger_metadata {
    my $self = shift;
    my ($sql) = @_;

    return unless $sql =~ m{
        \A(?:$SQLITE_NOISE)?CREATE$SQLITE_NOISE
        (?:TEMP(?:ORARY)?$SQLITE_NOISE)?TRIGGER$SQLITE_NOISE
        (?:IF$SQLITE_NOISE NOT$SQLITE_NOISE EXISTS$SQLITE_NOISE)?
        (?:$SQLITE_IDENTIFIER(?:$SQLITE_NOISE)?\.(?:$SQLITE_NOISE)?)?
        $SQLITE_IDENTIFIER$SQLITE_NOISE
        (?:(?:BEFORE|AFTER|INSTEAD$SQLITE_NOISE OF)$SQLITE_NOISE)?
        (DELETE|INSERT|UPDATE)\b
        (?:$SQLITE_NOISE OF$SQLITE_NOISE
            $SQLITE_IDENTIFIER
            (?:(?:$SQLITE_NOISE)?,(?:$SQLITE_NOISE)?$SQLITE_IDENTIFIER)*
        )?
        $SQLITE_NOISE ON$SQLITE_NOISE
        (?:($SQLITE_IDENTIFIER)(?:$SQLITE_NOISE)?\.(?:$SQLITE_NOISE)?)?
        $SQLITE_IDENTIFIER(?=$SQLITE_NOISE|\z)
    }isx;

    return (uc($1), $2);
}

sub _trigger_target_catalogs {
    my $self = shift;
    my ($trigger_is_temp, $sql) = @_;

    return (0) unless $trigger_is_temp;

    my $qualified = ($self->_trigger_metadata($sql))[1];

    return (0, 1) unless defined $qualified;
    return (1) if $qualified =~ m/\A(?:temp|"temp"|'temp'|`temp`|\[temp\])\z/i;
    return (0) if $qualified =~ m/\A(?:main|"main"|'main'|`main`|\[main\])\z/i;
    return;
}

=pod

=head1 PRIVATE METHODS (schema introspection)

=over 4

=item $by_table = $dialect->_fetch_all_xinfo

=item $by_table = $dialect->_fetch_all_index_info

=item $by_table = $dialect->_fetch_all_fks

=item $by_table = $dialect->_fetch_all_ddl

Sweep column (C<pragma_table_xinfo>), index (C<pragma_index_list> +
C<pragma_index_info>), foreign-key (C<pragma_foreign_key_list>), and stored-DDL
metadata for every table in a single statement per catalog. The pragma table
functions are qualified by catalog schema (C<main> / C<temp>) and joined
laterally against C<sqlite_master> / C<sqlite_temp_master> so one statement
iterates all tables. All four sweeps return a hashref keyed by temp-flag
(0 permanent, 1 temporary) then table name, so a temporary object never merges
with (or shadows) a permanent one of the same name.

=item $by_table = $dialect->_all_triggers

All triggers keyed by target-relation temporary flag and table name, fetched
once per dialect from both trigger-definition catalogs (cached), so Table
write-effect detection adds a fixed two queries rather than one per table and
keeps shadowed relation identities apart.

=item @catalogs = $dialect->_trigger_target_catalogs($trigger_is_temp, $sql)

Return the target relation's permanent/temporary catalog flags. A TEMP trigger
with an explicit C<main> or C<temp> target is classified from that qualifier.
Another qualifier names an attached database outside these introspection
catalogs and returns no flags. SQLite does not retain enough catalog metadata
for an unqualified TEMP-trigger target, so that case conservatively returns
both catalogs.

=item $key = $dialect->_sqlite_identifier_key($name)

Normalize a trigger/Table association key with SQLite's ASCII-only identifier
case folding. Non-ASCII name characters remain distinct.

=item ($event, $target_catalog) = $dialect->_trigger_metadata($sql)

Parse the event and optional target-catalog qualifier from SQLite's stored
trigger definition. The timing clause is optional in valid SQLite trigger
syntax. SQL whitespace and comments separate tokens without altering quoted
identifiers, and unquoted identifiers accept SQLite's non-ASCII name
characters.

=item @cols = $dialect->_pk_from_xinfo($xinfo_rows)

The primary-key column names (ordered by key position) derived from pre-fetched
C<pragma_table_xinfo> rows, without an extra query.

=item $col_or_undef = $dialect->_rowid_alias_from($xinfo_rows, $ddl)

The rowid-alias column derived from pre-fetched xinfo rows and stored DDL,
without an extra query. See C<_rowid_alias_column> for the alias rule.

=item $rows = $dialect->_query_xinfo($table)

=item $rows = $dialect->_query_index_info($table)

=item $rows = $dialect->_query_fks($table)

Single-table fallbacks used when the per-table builders are called without
pre-fetched rows.

=back

=cut

sub _fetch_all_xinfo {
    my $self = shift;

    my $dbh = $self->{+DBH};

    my %by_table;
    for my $is_temp (0 .. $#MASTERS) {
        my $master = $MASTERS[$is_temp];
        my $schema = $SCHEMAS[$is_temp];
        my $sth    = $dbh->prepare(<<"        EOT");
            SELECT m.name AS qorm_tbl, x.*
              FROM $master m
              JOIN pragma_table_xinfo(m.name, '$schema') x
             WHERE m.type IN ('table', 'view')
          ORDER BY m.name, x.cid
        EOT
        $sth->execute();
        while (my $row = $sth->fetchrow_hashref) {
            my $tname = delete $row->{qorm_tbl};
            push @{$by_table{$is_temp}{$tname} //= []} => $row;
        }
    }

    return \%by_table;
}

sub _query_xinfo {
    my $self = shift;
    my ($table) = @_;

    my $dbh = $self->{+DBH};
    my $sth = $dbh->prepare("SELECT * FROM pragma_table_xinfo(?)");
    $sth->execute($table);

    return $sth->fetchall_arrayref({});
}

sub _fetch_all_index_info {
    my $self = shift;

    my $dbh = $self->{+DBH};

    my %by_table;
    for my $is_temp (0 .. $#MASTERS) {
        my $master = $MASTERS[$is_temp];
        my $schema = $SCHEMAS[$is_temp];
        my $sth    = $dbh->prepare(<<"        EOT");
            SELECT m.name, il.name, il.`unique`, il.origin, il.partial, ii.name
              FROM $master m
              JOIN pragma_index_list(m.name, '$schema')  AS il
              JOIN pragma_index_info(il.name, '$schema') AS ii
             WHERE m.type IN ('table', 'view')
          ORDER BY m.name, il.name, ii.seqno
        EOT
        $sth->execute();
        while (my ($tbl, $name, $uniq, $origin, $partial, $col) = $sth->fetchrow_array) {
            push @{$by_table{$is_temp}{$tbl} //= []} => {name => $name, unique => $uniq, origin => $origin, partial => $partial, column => $col};
        }
    }

    return \%by_table;
}

sub _query_index_info {
    my $self = shift;
    my ($table) = @_;

    my $dbh = $self->{+DBH};
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT il.name, il.`unique`, il.origin, il.partial, ii.name
          FROM pragma_index_list(?)       AS il,
               pragma_index_info(il.name) AS ii
      ORDER BY il.name, ii.seqno
    EOT
    $sth->execute($table);

    my @rows;
    while (my ($name, $uniq, $origin, $partial, $col) = $sth->fetchrow_array) {
        push @rows => {name => $name, unique => $uniq, origin => $origin, partial => $partial, column => $col};
    }

    return \@rows;
}

sub _fetch_all_fks {
    my $self = shift;

    my $dbh = $self->{+DBH};

    my %by_table;
    for my $is_temp (0 .. $#MASTERS) {
        my $master = $MASTERS[$is_temp];
        my $schema = $SCHEMAS[$is_temp];
        my $sth    = $dbh->prepare(<<"        EOT");
            SELECT m.name, fk.id, fk.`table`, fk.`from`, fk.`to`
              FROM $master m
              JOIN pragma_foreign_key_list(m.name, '$schema') AS fk
             WHERE m.type IN ('table', 'view')
          ORDER BY m.name, fk.id, fk.seq
        EOT
        $sth->execute();
        while (my ($tbl, $id, $ftable, $ffrom, $fto) = $sth->fetchrow_array) {
            push @{$by_table{$is_temp}{$tbl} //= []} => {id => $id, table => $ftable, from => $ffrom, to => $fto};
        }
    }

    return \%by_table;
}

sub _query_fks {
    my $self = shift;
    my ($table) = @_;

    my $dbh = $self->{+DBH};
    my $sth = $dbh->prepare("SELECT `id`, `table`, `from`, `to` FROM pragma_foreign_key_list(?) order by id, seq");
    $sth->execute($table);

    return $sth->fetchall_arrayref({});
}

sub _fetch_all_ddl {
    my $self = shift;

    my $dbh = $self->{+DBH};

    my %by_table;
    for my $is_temp (0 .. $#MASTERS) {
        my $master = $MASTERS[$is_temp];
        my $sth    = $dbh->prepare("SELECT name, sql FROM $master WHERE type = 'table'");
        $sth->execute();
        while (my ($name, $sql) = $sth->fetchrow_array) {
            $by_table{$is_temp}{$name} = $sql;
        }
    }

    return \%by_table;
}

sub _pk_from_xinfo {
    my $self = shift;
    my ($rows) = @_;

    my @pk = grep { ($_->{pk} // 0) > 0 && (!defined $_->{hidden} || $_->{hidden} < 2) } @$rows;

    return map { $_->{name} } sort { $a->{pk} <=> $b->{pk} } @pk;
}

sub _rowid_alias_from {
    my $self = shift;
    my ($rows, $ddl) = @_;

    my @pk = grep { ($_->{pk} // 0) > 0 && (!defined $_->{hidden} || $_->{hidden} < 2) } @$rows;

    return undef unless @pk == 1;
    return undef unless uc($pk[0]->{type} // '') eq 'INTEGER';
    return undef if defined($ddl) && $self->_strip_sql_noise($ddl) =~ m/\bWITHOUT\s+ROWID\b/i;

    return $pk[0]->{name};
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $bool = $dialect->_sqlite_version_at_least($minimum)

Compare the connected SQLite version with a three-component minimum version.

=cut

sub _sqlite_version_at_least {
    my $self = shift;
    my ($minimum) = @_;

    my @have = split /\./, $self->db_version;
    my @need = split /\./, $minimum;

    for my $idx (0 .. 2) {
        my $have = $have[$idx] // 0;
        my $need = $need[$idx] // 0;
        return 1 if $have > $need;
        return 0 if $have < $need;
    }

    return 1;
}

=pod

=item @cols = $dialect->_primary_key($table)

Returns the primary-key column names for a table, ordered by key position.

=cut

sub _primary_key {
    my $self = shift;
    my ($table) = @_;

    my $sth = $self->dbh->prepare("SELECT name FROM pragma_table_xinfo(?) WHERE pk > 0 AND (hidden IS NULL OR hidden < 2) ORDER BY pk ASC");
    $sth->execute($table);

    my @out;
    while (my $row = $sth->fetchrow_hashref()) {
        push @out => $row->{name};
    }

    return @out;
}

=pod

=item $ddl_or_undef = $dialect->_table_ddl($table)

The stored C<CREATE TABLE> statement for the named table (permanent or temp),
or undef when the table does not exist.

=cut

sub _table_ddl {
    my $self = shift;
    my ($table) = @_;

    my $dbh = $self->dbh;

    # A temp table shadows a permanent one of the same name, and the
    # unqualified pragma introspection resolves to the temp object, so prefer
    # the temp DDL here to stay consistent.
    my ($ddl) = $dbh->selectrow_array("SELECT sql FROM sqlite_temp_master WHERE type = 'table' AND name = ?", undef, $table);
    ($ddl) = $dbh->selectrow_array("SELECT sql FROM sqlite_master WHERE type = 'table' AND name = ?", undef, $table) unless defined $ddl;

    return $ddl;
}

=pod

=item $col_or_undef = $dialect->_rowid_alias_column($table)

The name of the column that aliases SQLite's rowid, or undef if the table has
none. The alias rule: a rowid table (no C<WITHOUT ROWID>) with a single-column
primary key whose declared type is exactly C<INTEGER> (C<INT>, C<BIGINT>, etc.
do not alias). Not handled: the obscure C<x INTEGER PRIMARY KEY DESC>
column-definition form, which SQLite does not treat as an alias.

=back

=cut

sub _rowid_alias_column {
    my $self = shift;
    my ($table) = @_;

    my $sth = $self->dbh->prepare("SELECT name, type FROM pragma_table_xinfo(?) WHERE pk > 0 AND (hidden IS NULL OR hidden < 2)");
    $sth->execute($table);

    my @pk;
    while (my $row = $sth->fetchrow_hashref()) {
        push @pk => $row;
    }

    return undef unless @pk == 1;
    return undef unless uc($pk[0]->{type} // '') eq 'INTEGER';

    my $ddl = $self->_table_ddl($table);
    return undef if defined($ddl) && $self->_strip_sql_noise($ddl) =~ m/\bWITHOUT\s+ROWID\b/i;

    return $pk[0]->{name};
}

###############################################################################
# }}} Schema Builder Code
###############################################################################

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
