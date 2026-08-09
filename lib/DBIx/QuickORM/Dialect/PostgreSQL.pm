package DBIx::QuickORM::Dialect::PostgreSQL;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use DBIx::QuickORM::Util qw/column_key/;
use DBIx::QuickORM::Affinity qw/affinity_from_type/;

use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;
use DBIx::QuickORM::Schema::View;

use parent 'DBIx::QuickORM::Dialect';
use Object::HashBase;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Dialect::PostgreSQL - PostgreSQL dialect for DBIx::QuickORM.

=head1 DESCRIPTION

The PostgreSQL-specific L<DBIx::QuickORM::Dialect>. Introspects schema
metadata from C<information_schema> and the C<pg_*> catalogs, drives
transactions and savepoints via the C<DBD::Pg> driver, supports async
queries, and maps logical types (such as C<uuid>) to native ones.

=head1 SYNOPSIS

    my $dialect = DBIx::QuickORM::Dialect::PostgreSQL->new(dbh => $dbh, db_name => $name);

=cut

=pod

=head1 PUBLIC METHODS

=over 4

=item $driver = $dialect->dbi_driver

=item $name = $dialect->dialect_name

=item $value = $dialect->quote_binary_data

=item $bool = $dialect->supports_returning_update

=item $bool = $dialect->supports_returning_insert

=item $bool = $dialect->supports_returning_delete

=item $bool = $dialect->supports_on_conflict

=item $how = $dialect->supports_writable_views

=item $bool = $dialect->async_supported

=item $bool = $dialect->async_cancel_supported

Feature flags and constants describing the PostgreSQL dialect. PostgreSQL
writes through a simple view without help; the server decides which views
qualify.

=item $dialect->async_prepare_args

Bind args to issue a statement asynchronously.

=item $result = $dialect->async_result(%params)

=item $bool = $dialect->async_ready(%params)

=item $dialect->async_cancel(%params)

Async query lifecycle: collect a result, check readiness, or cancel.

=cut

# {{{ Feature flags and async support

sub dbi_driver   { 'DBD::Pg' }
sub dialect_name { 'PostgreSQL' }

sub quote_binary_data { {pg_type => DBD::Pg::PG_BYTEA()} }

sub supports_returning_update { 1 }
sub supports_returning_insert { 1 }
sub supports_returning_delete { 1 }
sub supports_on_conflict      { 1 }
sub supports_writable_views   { 'native' }

sub async_supported        { 1 }
sub async_cancel_supported { 1 }
sub async_prepare_args     { my $self = shift; (pg_async => DBD::Pg::PG_ASYNC()) }
sub async_result           { my ($self, %p) = @_; $p{sth}->pg_result() }
sub async_ready            { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->pg_ready() }
sub async_cancel           { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->pg_cancel() }

# }}} Feature flags and async support

=pod

=item $dialect->create_savepoint(%params)

=item $dialect->commit_savepoint(%params)

=item $dialect->rollback_savepoint(%params)

Savepoint control via C<DBD::Pg>'s native savepoint API. Each accepts an
optional C<dbh> parameter, defaulting to the dialect's own handle, and a
C<savepoint> name. Transaction control uses the inherited driver-level
defaults.

=cut

# {{{ Savepoints

sub create_savepoint   { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->pg_savepoint($p{savepoint}) }
sub commit_savepoint   { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->pg_release($p{savepoint}) }
sub rollback_savepoint { my ($self, %p) = @_; my $dbh = $p{dbh} // $self->dbh; $dbh->pg_rollback_to($p{savepoint}) }

# }}} Savepoints

=pod

=item $stype = $dialect->supports_type($type)

Returns the native type name for a supported logical type (e.g. C<uuid>,
C<jsonb>), or nothing. Note: C<json> requires PostgreSQL 9.2+ and C<jsonb>
9.4+.

=cut

my %TYPES = (
    uuid        => 'UUID',
    json        => 'JSON',
    jsonb       => 'JSONB',
    text        => 'TEXT',
    timestamp   => 'TIMESTAMP',
    timestamptz => 'TIMESTAMPTZ',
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

=item $sql = $dialect->json_contains_expression($document, $value)

Render PostgreSQL JSON/JSONB operations. Containment requires PostgreSQL 9.4
or newer and compares JSONB values.

=cut

sub supports_json_operation {
    my $self = shift;
    my ($operation) = @_;
    return 1 if grep { $operation eq $_ } qw/values extract extract_text path_exists/;
    return 0 unless $operation eq 'containment';

    my ($major, $minor) = $self->db_version =~ m/^(\d+)(?:\.(\d+))?/;
    return 0 unless defined $major;
    return 1 if $major > 9;
    return $major == 9 && ($minor // 0) >= 4 ? 1 : 0;
}

sub json_bind_expression {
    my $self = shift;
    my ($placeholder) = @_;
    return "CAST($placeholder AS JSON)";
}

sub json_path_bind_values {
    my $self = shift;
    my ($path) = @_;
    return map {
        my (undef, $value) = $self->_json_path_step($_);
        $value;
    } @$path;
}

sub json_path_expression {
    my $self   = shift;
    my %params = @_;
    my $path =
        @{$params{placeholders}}
        ? 'ARRAY[' . join(', ' => map { "CAST($_ AS TEXT)" } @{$params{placeholders}}) . ']'
        : 'ARRAY[]::TEXT[]';
    my $operator = $params{operation} eq 'extract_text' ? '#>>' : '#>';
    my $extract  = "($params{document} $operator $path)";
    return "$extract IS NOT NULL" if $params{operation} eq 'path_exists';
    return $extract;
}

sub json_contains_expression {
    my $self = shift;
    my ($document, $value) = @_;
    return "(CAST($document AS JSONB) @> CAST($value AS JSONB))";
}

sub datetime_formatter { 'DateTime::Format::Pg' }

=pod

=item $version = $dialect->db_version

The PostgreSQL server version.

=back

=cut

sub db_version {
    my $self = shift;

    my $dbh = $self->{+DBH};

    my $sth = $dbh->prepare("SHOW server_version");
    $sth->execute();

    my ($ver) = $sth->fetchrow_array;
    return $ver;
}

###############################################################################
# {{{ Schema Builder Code
###############################################################################

# information_schema.tables.table_type mapped to the normalized catalog
# vocabulary plus the temporariness it implies.
my %CATALOG_TYPES = (
    'BASE TABLE'      => {type => 'table', is_temp => 0},
    'VIEW'            => {type => 'view',  is_temp => 0},
    'LOCAL TEMPORARY' => {type => 'table', is_temp => 1},
);

=pod

=head1 PUBLIC METHODS

=over 4

=item $catalog = $dialect->table_catalog_from_db(%params)

Enumerate the first visible table or view for each unqualified name on the
connection's C<search_path>.

=item $tables = $dialect->build_tables_from_db(%params)

Introspects all tables and views visible through the connection's
C<search_path> and returns a hashref of name to schema-table object. When the
same table name exists in more than one schema on the path, the first match
in C<search_path> order wins, mirroring how PostgreSQL itself resolves
unqualified names.

=cut

sub table_catalog_from_db {
    my $self = shift;
    my $dbh  = $self->{+DBH};

    my $schemas = $self->_search_path_schemas;
    return [] unless @$schemas;

    my $in  = join(', ' => ('?') x @$schemas);
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT table_name, table_type, table_schema
          FROM information_schema.tables
         WHERE table_catalog = current_database()
           AND table_schema IN ($in)
    EOT

    $sth->execute(@$schemas);

    my %rank;
    @rank{@$schemas} = (1 .. @$schemas);

    my %found;
    while (my ($tname, $type, $tschema) = $sth->fetchrow_array) {
        my $cur = $found{$tname};
        next if $cur && $rank{$cur->{schema}} <= $rank{$tschema};
        my $facts = $CATALOG_TYPES{$type} // {type => 'table', is_temp => 0};
        $found{$tname} = {
            db_name     => $tname,
            type        => $facts->{type},
            schema      => $tschema,
            schema_rank => $rank{$tschema},
            is_temp     => $facts->{is_temp},
        };
    }

    my $views = $dbh->prepare(<<"    EOT");
        SELECT c.relname, n.nspname
          FROM pg_catalog.pg_class c
          JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
         WHERE c.relkind = 'v'
           AND c.relpersistence = 't'
           AND n.nspname IN ($in)
    EOT

    $views->execute(@$schemas);

    while (my ($tname, $tschema) = $views->fetchrow_array) {
        my $entry = $found{$tname} or next;
        next unless $entry->{is_temp} && $entry->{schema} eq $tschema;
        $entry->{type} = 'view';
    }

    return [map { $found{$_} } sort keys %found];
}

sub clear_schema_cache {
    my $self = shift;
    delete @{$self}{+ALL_TRIGGERS, +TRIGGER_CATALOG_AVAILABLE};
    return;
}

sub build_tables_from_db {
    my $self   = shift;
    my %params = @_;

    my $catalog = $self->_table_catalog_for_build(%params);
    return {} unless @$catalog;

    my %schema_rank;
    for my $entry (@$catalog) {
        my $rank = $entry->{schema_rank} // 0;
        my $old  = $schema_rank{$entry->{schema}};
        $schema_rank{$entry->{schema}} = $rank
            if !defined($old) || $rank < $old;
    }
    my @schemas = sort { $schema_rank{$a} <=> $schema_rank{$b} } keys %schema_rank;

    # Sweep all columns, constraints, and indexes for the search-path schemas in
    # one query each, keyed by schema then table. The per-table builders below
    # consume these pre-fetched rows for the schema that won name resolution.
    my $all_columns = $self->_fetch_all_columns(\@schemas);
    my $all_indexes = $self->_fetch_all_indexes(\@schemas);
    my $all_keys    = $self->_fetch_all_keys(\@schemas);

    my %tables;

    for my $entry (@$catalog) {
        my $tname = $entry->{db_name};
        next if $params{autofill}->skip(table => $tname);

        my $type    = $entry->{type};
        my $tschema = $entry->{schema};

        my $table = {name => $tname, db_name => $tname, is_temp => $entry->{is_temp}};
        my $class = $self->_relation_class_for_type($type);

        $params{autofill}->hook(pre_table => {table => $table, class => \$class});

        $table->{columns} = $self->build_columns_from_db($tname, %params, relation_class => $class, table_meta => $table, table_schema => $tschema, column_rows => ($all_columns->{$tschema}{$tname} // []));
        $params{autofill}->hook(columns => {columns => $table->{columns}, table => $table});

        $table->{indexes} = $self->build_indexes_from_db($tname, %params, table_schema => $tschema, index_rows => ($all_indexes->{$tschema}{$tname} // []));
        $params{autofill}->hook(indexes => {indexes => $table->{indexes}, table => $table});

        @{$table}{qw/primary_key unique _links/} = $self->build_table_keys_from_db($tname, %params, table_schema => $tschema, key_rows => ($all_keys->{$tschema}{$tname} // []));

        $params{autofill}->hook(post_table => {table => $table, class => \$class});

        my $final_name = $table->{name};
        $tables{$final_name} = $class->new($table);
        $params{autofill}->hook(table => {table => $tables{$final_name}});
    }

    return \%tables;
}

=pod

=item ($pk, $unique, $links) = $dialect->build_table_keys_from_db($table, %params)

Introspects a table's primary key, unique keys, and foreign-key links from
the C<pg_constraint> catalog, scoped to the table's schema (the
C<table_schema> param, or the first C<search_path> schema containing the
table).

=cut

sub build_table_keys_from_db {
    my $self = shift;
    my ($table, %params) = @_;

    my $specs = $params{key_rows};
    unless ($specs) {
        my $tschema = $params{table_schema} // $self->_table_schema($table);
        $specs = $self->_query_keys($table, $tschema);
    }

    my ($pk, %unique, @links);

    for my $spec (@$specs) {
        if (my ($type, $columns) = $spec =~ m/^(UNIQUE|PRIMARY KEY) \(([^\)]+)\)/gi) {
            my @columns = $self->_split_identifiers($columns);

            $pk = \@columns if $type eq 'PRIMARY KEY';

            my $key = column_key(@columns);
            $unique{$key} = \@columns;
        }

        if (my ($type, $columns, $ftable, $fcolumns) = $spec =~ m/(FOREIGN KEY) \(([^\)]+)\) REFERENCES\s+(.+?)\s*\(([^\)]+)\)/gi) {
            my @columns  = $self->_split_identifiers($columns);
            my @fcolumns = $self->_split_identifiers($fcolumns);

            push @links => [[$table, \@columns], [$self->_referenced_table($ftable), \@fcolumns]];
        }
    }

    $params{autofill}->hook(links       => {links       => \@links, table_name => $table});
    $params{autofill}->hook(primary_key => {primary_key => $pk, table_name => $table});
    $params{autofill}->hook(unique_keys => {unique_keys => \%unique, table_name => $table});

    return ($pk, \%unique, \@links);
}

=pod

=item $columns = $dialect->build_columns_from_db($table, %params)

Introspects a table's columns from C<information_schema.columns>, scoped to
the table's schema (the C<table_schema> param, or the first C<search_path>
schema containing the table), and returns a hashref of column name to column
object.

=back

=cut

sub build_columns_from_db {
    my $self = shift;
    my ($table, %params) = @_;

    croak "A table name is required" unless defined($table) && length($table);

    my $rows = $params{column_rows};
    unless ($rows) {
        my $tschema = $params{table_schema} // $self->_table_schema($table);
        $rows = $self->_query_columns($table, $tschema);
    }

    my %columns;
    for my $res (@$rows) {
        next if $params{autofill}->skip(column => ($table, $res->{column_name}));

        my $col = {};

        $params{autofill}->hook(pre_column => {column => $col, table_name => $table, column_info => $res});

        $col->{name}     = $res->{column_name};
        $col->{db_name}  = $res->{column_name};
        $col->{order}    = $res->{ordinal_position};
        $col->{type}     = \"$res->{udt_name}";
        $col->{sql_type} = $res->{udt_name};
        $col->{nullable} = $self->_col_field_to_bool($res->{is_nullable});

        $col->{identity} //= 1 if grep { $self->_col_field_to_bool($res->{$_}) } grep { m/identity/ } keys %$res;
        $col->{identity} //= 1 if $res->{column_default} && $res->{column_default} =~ m/^nextval\(/;

        # is_generated is 'ALWAYS' for stored generated columns and 'NEVER'
        # otherwise; _col_field_to_bool treats 'NEVER' as false.
        $col->{generated} = 1 if $self->_col_field_to_bool($res->{is_generated});

        $self->_apply_column_write_effects(
            $params{table_meta} // {},
            $col,
            default        => $res->{column_default},
            relation_class => $params{relation_class},
        );

        $col->{affinity} //= affinity_from_type($res->{udt_name}) // affinity_from_type($res->{data_type});
        $col->{affinity} //= 'string'  if grep { $self->_col_field_to_bool($res->{$_}) } grep { m/character/ } keys %$res;
        $col->{affinity} //= 'numeric' if grep { $self->_col_field_to_bool($res->{$_}) } grep { m/numeric/ } keys %$res;
        $col->{affinity} //= $self->affinity_from_db_type($res->{udt_name}, $res->{data_type});

        $params{autofill}->process_column($col);

        $params{autofill}->hook(post_column => {column => $col, table_name => $table, column_info => $res});

        $columns{$col->{name}} = DBIx::QuickORM::Schema::Table::Column->new($col);
        $params{autofill}->hook(column => {column => $columns{$col->{name}}, table_name => $table, column_info => $res});
    }

    return \%columns;
}

=pod

=pod

=head1 PUBLIC METHODS

=over 4

=item $indexes = $dialect->build_indexes_from_db($table, %params)

Introspects a table's indexes from the C<pg_index>/C<pg_attribute> catalogs,
scoped to the table's schema (the C<table_schema> param, or the first
C<search_path> schema containing the table), and returns an arrayref of index
specs.

=back

=cut

sub build_indexes_from_db {
    my $self = shift;
    my ($table, %params) = @_;

    my $rows = $params{index_rows};
    unless ($rows) {
        my $tschema = $params{table_schema} // $self->_table_schema($table);
        $rows = $self->_query_indexes($table, $tschema);
    }

    my (%seen, @out);
    for my $row (@$rows) {
        my $idx = $seen{$row->{name}};
        unless ($idx) {
            $idx = $seen{$row->{name}} = {name => $row->{name}, type => $row->{type}, columns => [], unique => $row->{is_unique} ? 1 : 0, definition => $row->{def}};
            push @out => $idx;
        }
        push @{$idx->{columns}} => $row->{column_name} if defined $row->{column_name};
    }

    for my $idx (@out) {
        my $def = delete $idx->{definition};
        $params{autofill}->hook(index => {index => $idx, table_name => $table, definition => $def});
    }

    return \@out;
}

=pod

=over 4

=item @triggers = $dialect->triggers_for_table($table)

Returns the triggers on the visible table of that name, each as a
C<< { event => $events, body => $function_source } >> hashref, for Table
write-effect and C<has_triggers> detection. One PostgreSQL trigger may fire on
several events, so C<event> is a space-separated list drawn from C<INSERT>,
C<UPDATE>, C<DELETE>, and C<TRUNCATE>.

=back

=cut

sub triggers_for_table {
    my $self = shift;
    my ($table) = @_;
    return @{$self->_all_triggers->{$table} // []};
}

=pod

=over 4

=item $bool = $dialect->source_write_is_trigger_handled($source[, $operation])

True for a visible view with a known C<INSTEAD OF> trigger for C<$operation>.
Its C<RETURNING> row is the trigger pseudo-row rather than a trustworthy
observation of the stored base row. Omitting C<$operation> asks whether any
write event is handled that way.

=item $bool = $dialect->source_affected_count_trustworthy($source[, $operation])

False for a visible view with an C<INSTEAD OF> trigger matching
C<$operation>, whose function may change base rows and return no row to
PostgreSQL. Omitting C<$operation> asks about any write event. Also false for
any view while the trigger catalog has not been read on this connection -
either the catalog query failed, or the search path resolves to no schemas so
nothing was queried - because neither case can prove the trigger is absent.
True for every other source.

=back

=cut

sub source_write_is_trigger_handled {
    my $self = shift;
    my ($source, $operation) = @_;

    return 0 unless $source && $source->can('is_view') && $source->is_view;
    my $name     = $source->source_db_moniker;
    my $triggers = $self->_all_triggers;
    return 0 unless $self->{+TRIGGER_CATALOG_AVAILABLE};
    my $event = uc($operation // '');
    return scalar grep {
        my $trigger = $_;
        $trigger->{instead_of}
            && (!$event || grep { $_ eq $event } split m/\s+/ => ($trigger->{event} // ''));
    } @{$triggers->{$name} // []};
}

sub source_affected_count_trustworthy {
    my $self = shift;
    my ($source, $operation) = @_;

    return 1 unless $source && $source->can('is_view') && $source->is_view;
    $self->_all_triggers;
    return 0 unless $self->{+TRIGGER_CATALOG_AVAILABLE};
    return 0 if $self->source_write_is_trigger_handled($source, $operation);
    return 1;
}

=pod

=head1 PRIVATE METHODS (schema introspection)

=over 4

=item $by_table = $dialect->_all_triggers

All non-internal triggers on visible relations keyed by table name, fetched
once per dialect from the C<pg_catalog> trigger/function catalogs and cached,
so trigger detection adds a single query rather than one per table. An
installation that cannot read those catalogs warns once per connection and
reports no triggers rather than failing schema introspection; a search path
that resolves to no schemas queries nothing and reports no triggers silently.
Affected-row counts through views remain conservatively untrusted in both
cases.

=item $by_schema = $dialect->_fetch_all_columns($schemas)

=item $by_schema = $dialect->_fetch_all_keys($schemas)

=item $by_schema = $dialect->_fetch_all_indexes($schemas)

Sweep all column, constraint, and index metadata for the given search-path
schemas in one query each, returning a hashref of schema name to table name to
the rows for that table (in the same shape the matching single-table
C<_query_*> helper returns).

=item $rows = $dialect->_query_columns($table, $tschema)

=item $specs = $dialect->_query_keys($table, $tschema)

=item $rows = $dialect->_query_indexes($table, $tschema)

Single-table fallbacks used when the per-table builders are called without
pre-fetched rows. Each issues one query scoped to C<$table> in C<$tschema>.

=back

=cut

sub _all_triggers {
    my $self = shift;

    return $self->{+ALL_TRIGGERS} if $self->{+ALL_TRIGGERS};

    my $schemas = $self->_search_path_schemas;
    my %map;

    if (@$schemas) {
        my $in = join(', ' => ('?') x @$schemas);

        # pg_trigger.tgtype is a bitmask: INSERT = 4, DELETE = 8, UPDATE = 16,
        # TRUNCATE = 32, INSTEAD OF = 64. Every event this catalog can report
        # must have an arm below: an empty event means "not classified", which
        # write-effect derivation treats as a possible write.
        # tgisinternal excludes the system triggers backing foreign keys, etc.
        # The trigger's real logic lives in its function, so retain
        # pg_proc.prosrc as trigger-body metadata.
        my $sql = <<"        SQL";
            SELECT c.relname AS tbl,
                   (CASE WHEN (tg.tgtype &  4) > 0 THEN 'INSERT ' ELSE '' END ||
                    CASE WHEN (tg.tgtype & 16) > 0 THEN 'UPDATE ' ELSE '' END ||
                    CASE WHEN (tg.tgtype &  8) > 0 THEN 'DELETE ' ELSE '' END ||
                    CASE WHEN (tg.tgtype & 32) > 0 THEN 'TRUNCATE ' ELSE '' END) AS event,
                   p.prosrc AS body,
                   CASE WHEN (tg.tgtype & 64) > 0 THEN 1 ELSE 0 END AS instead_of
              FROM pg_catalog.pg_trigger   tg
              JOIN pg_catalog.pg_class     c ON c.oid = tg.tgrelid
              JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
              JOIN pg_catalog.pg_proc      p ON p.oid = tg.tgfoid
             WHERE NOT tg.tgisinternal
               AND n.nspname IN ($in)
               AND pg_catalog.pg_table_is_visible(c.oid)
        SQL

        my $rows = $self->_query_trigger_catalog($sql, @$schemas);
        for my $r (@$rows) {
            next unless defined $r->{tbl};
            push @{$map{$r->{tbl}}} => {
                event      => $r->{event},
                body       => $r->{body},
                instead_of => $r->{instead_of} ? 1 : 0,
            };
        }
    }

    return $self->{+ALL_TRIGGERS} = \%map;
}

sub _fetch_all_columns {
    my $self = shift;
    my ($schemas) = @_;

    my $dbh = $self->{+DBH};
    my $in  = join(', ' => ('?') x @$schemas);
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT *
          FROM information_schema.columns
         WHERE table_catalog = current_database()
           AND table_schema IN ($in)
    EOT
    $sth->execute(@$schemas);

    my %by_schema;
    while (my $res = $sth->fetchrow_hashref) {
        push @{$by_schema{$res->{table_schema}}{$res->{table_name}} //= []} => $res;
    }

    return \%by_schema;
}

sub _query_columns {
    my $self = shift;
    my ($table, $tschema) = @_;

    my $dbh = $self->{+DBH};
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT *
          FROM information_schema.columns
         WHERE table_catalog = current_database()
           AND table_name    = ?
           AND table_schema  = ?
    EOT
    $sth->execute($table, $tschema);

    return $sth->fetchall_arrayref({});
}

sub _fetch_all_keys {
    my $self = shift;
    my ($schemas) = @_;

    my $dbh = $self->{+DBH};
    my $in  = join(', ' => ('?') x @$schemas);

    # Join on oids rather than casting conrelid through regclass (whose text
    # form is search_path- and quoting-sensitive) or using regnamespace
    # (PostgreSQL 9.5+); this works back to 9.3.
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT nsp.nspname,
               rel.relname,
               pg_get_constraintdef(con.oid)
          FROM pg_constraint con
          JOIN pg_class      rel ON rel.oid = con.conrelid
          JOIN pg_namespace  nsp ON nsp.oid = rel.relnamespace
         WHERE nsp.nspname IN ($in)
      ORDER BY nsp.nspname, rel.relname, con.conname, con.oid
    EOT
    $sth->execute(@$schemas);

    my %by_schema;
    while (my ($schema, $tname, $spec) = $sth->fetchrow_array) {
        push @{$by_schema{$schema}{$tname} //= []} => $spec;
    }

    return \%by_schema;
}

sub _query_keys {
    my $self = shift;
    my ($table, $tschema) = @_;

    my $dbh = $self->{+DBH};

    # Join on oids rather than casting conrelid through regclass (whose text
    # form is search_path- and quoting-sensitive) or using regnamespace
    # (PostgreSQL 9.5+); this works back to 9.3.
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT pg_get_constraintdef(con.oid)
          FROM pg_constraint con
          JOIN pg_class      rel ON rel.oid = con.conrelid
          JOIN pg_namespace  nsp ON nsp.oid = rel.relnamespace
         WHERE rel.relname  = ?
           AND nsp.nspname  = ?
      ORDER BY con.conname, con.oid
    EOT
    $sth->execute($table, $tschema);

    my @specs;
    while (my ($spec) = $sth->fetchrow_array) {
        push @specs => $spec;
    }

    return \@specs;
}

sub _fetch_all_indexes {
    my $self = shift;
    my ($schemas) = @_;

    my $dbh = $self->dbh;
    my $in  = join(', ' => ('?') x @$schemas);

    # Read the catalogs instead of regex-parsing pg_indexes.indexdef, which
    # breaks on quoted mixed-case index names. The generate_series join with
    # indkey subscripting preserves column order and works back to PostgreSQL
    # 9.3 (no unnest WITH ORDINALITY, no array_position). Expression entries
    # have indkey 0, match no pg_attribute row, and are skipped.
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT n.nspname  AS table_schema,
               tc.relname AS table_name,
               ic.relname AS name,
               am.amname  AS type,
               CASE WHEN i.indisunique THEN 1 ELSE 0 END AS is_unique,
               a.attname  AS column_name,
               pg_get_indexdef(i.indexrelid) AS def
          FROM pg_index i
          JOIN pg_class      ic ON ic.oid = i.indexrelid
          JOIN pg_class      tc ON tc.oid = i.indrelid
          JOIN pg_namespace  n  ON n.oid  = tc.relnamespace
          JOIN pg_am         am ON am.oid = ic.relam
          JOIN generate_series(0, 31) s(i) ON s.i < i.indnatts
          LEFT JOIN pg_attribute a ON a.attrelid = tc.oid AND a.attnum = i.indkey[s.i]
         WHERE n.nspname IN ($in)
      ORDER BY n.nspname, tc.relname, ic.relname, s.i
    EOT
    $sth->execute(@$schemas);

    my %by_schema;
    while (my $row = $sth->fetchrow_hashref) {
        push @{$by_schema{$row->{table_schema}}{$row->{table_name}} //= []} => $row;
    }

    return \%by_schema;
}

sub _query_indexes {
    my $self = shift;
    my ($table, $tschema) = @_;

    my $dbh = $self->dbh;

    # Read the catalogs instead of regex-parsing pg_indexes.indexdef, which
    # breaks on quoted mixed-case index names. The generate_series join with
    # indkey subscripting preserves column order and works back to PostgreSQL
    # 9.3 (no unnest WITH ORDINALITY, no array_position). Expression entries
    # have indkey 0, match no pg_attribute row, and are skipped.
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT ic.relname AS name,
               am.amname  AS type,
               CASE WHEN i.indisunique THEN 1 ELSE 0 END AS is_unique,
               a.attname  AS column_name,
               pg_get_indexdef(i.indexrelid) AS def
          FROM pg_index i
          JOIN pg_class      ic ON ic.oid = i.indexrelid
          JOIN pg_class      tc ON tc.oid = i.indrelid
          JOIN pg_namespace  n  ON n.oid  = tc.relnamespace
          JOIN pg_am         am ON am.oid = ic.relam
          JOIN generate_series(0, 31) s(i) ON s.i < i.indnatts
          LEFT JOIN pg_attribute a ON a.attrelid = tc.oid AND a.attnum = i.indkey[s.i]
         WHERE tc.relname = ?
           AND n.nspname  = ?
      ORDER BY ic.relname, s.i
    EOT
    $sth->execute($table, $tschema);

    return $sth->fetchall_arrayref({});
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $selected = $dialect->_assert_database_selection($real_name)

Read C<current_database()> and croak when it does not match an asserted real
database name. PostgreSQL cannot change databases within one connection.

=item $schemas = $dialect->_search_path_schemas

Arrayref of schema names visible to the connection, in C<search_path>
priority order (the session's temp schema first when one exists), excluding
the system catalogs.

=cut

sub _assert_database_selection {
    my $self = shift;
    my ($real_name) = @_;

    my ($selected) = $self->dbh->selectrow_array('SELECT current_database()');
    croak 'PostgreSQL did not report a selected database'
        if !defined($selected) || !length($selected);
    croak "PostgreSQL selected database '$selected' does not match asserted db_name '$real_name'"
        if defined($real_name) && $selected ne $real_name;

    return $selected;
}

sub _search_path_schemas {
    my $self = shift;

    # current_schemas(true) includes the implicit schemas (the session's
    # pg_temp_N first, then pg_catalog) ahead of the configured search_path,
    # matching how PostgreSQL resolves unqualified names.
    my $sth = $self->dbh->prepare("SELECT unnest(current_schemas(true))");
    $sth->execute();

    my @schemas;
    while (my ($s) = $sth->fetchrow_array) {
        next if $s eq 'pg_catalog' || $s eq 'information_schema';
        push @schemas => $s;
    }

    return \@schemas;
}

=pod

=item $affinity_or_undef = $dialect->_affinity_from_native_type($type)

Resolve an affinity for a PostgreSQL type the generic driver catalog does not
list. An enum stores and compares as its label string, so it maps to C<string>;
a domain inherits the affinity of the base type it wraps; otherwise the type's
C<pg_type> category decides. Only categories whose values DBD::Pg returns as a
plain scalar are resolved -- numeric, boolean, string, date/time, range (and
multirange), network, and geometric -- so string affinity's C<eq> comparison is
valid. Array, composite, and unknown/extension types are deliberately left
unresolved (an array comes back as an arrayref, which no scalar affinity can
compare), so they fall through to the warning that prompts a proper C<Type>.
Returns undef when the name is not a resolvable type, letting the caller warn and
default. This keeps enum, range, C<inet>, and geometric columns from tripping the
"unrecognized type" warning during introspection.

=cut

sub _affinity_from_native_type {
    my $self = shift;
    my ($name) = @_;

    my $tname = $self->_normalize_type_name($name);
    return undef unless length $tname;

    # information_schema reports 'USER-DEFINED' as a column's data_type; it is a
    # placeholder, never a pg_type name, so do not bother the catalog with it.
    return undef if $tname eq 'user-defined';

    my ($typtype, $typcategory, $base) = $self->_pg_type_info($tname);
    return undef unless defined $typtype;

    # Enum: values are stored and compared as their label strings.
    return 'string' if $typtype eq 'e';

    # Domain: inherits the affinity of the base type it constrains. (In practice
    # information_schema already reports a domain column as its base type, so this
    # is belt-and-suspenders for callers that hand us the domain name directly.)
    return $self->affinity_from_db_type($base) if $typtype eq 'd' && defined($base) && length $base;

    # Otherwise lean on the type's broad pg_type category. Only categories whose
    # values DBD::Pg hands back as a plain scalar string (so string affinity's eq
    # comparison is correct) are resolved here: numeric, boolean, string, date/
    # time, range/multirange (R), network address (I), and geometric (G) all
    # fetch as scalars. Array (A) is intentionally NOT mapped -- DBD::Pg expands
    # arrays to arrayrefs, which no scalar affinity can compare -- so an array
    # column falls through to the warning, prompting a proper Type. Composite (C)
    # and the user/extension grab-bag (U) likewise fall through.
    my %BY_CATEGORY = (
        N => 'numeric',    # numeric
        B => 'boolean',    # boolean
        S => 'string',     # string
        D => 'string',     # date/time
        R => 'string',     # range / multirange
        I => 'string',     # network address (inet/cidr/macaddr)
        G => 'string',     # geometric (point/line/box/...)
    );
    return $BY_CATEGORY{$typcategory // ''};
}

=pod

=item ($typtype, $typcategory, $base_name) = $dialect->_pg_type_info($type)

Look a type name up in C<pg_type>, scoped to the connection's search-path
schemas plus C<pg_catalog> (where the built-in range/network/geometric types
live). First match in search-path order wins, with C<pg_catalog> last, so a
user-defined type shadows a built-in of the same name, mirroring PostgreSQL's own
unqualified-name resolution. Returns the type's C<typtype> and C<typcategory>
plus, for a domain, the name of the base type it wraps. Returns an empty list
when the name is not found.

=cut

sub _pg_type_info {
    my $self = shift;
    my ($tname) = @_;

    my $dbh = $self->dbh or return ();

    # Look in the search-path schemas (user-defined types such as enums live
    # there) and also in pg_catalog, where the built-in types the driver catalog
    # did not list -- ranges, network, and geometric types -- are defined.
    # _search_path_schemas drops pg_catalog (correct for table introspection),
    # so add it back here at the lowest priority: a user type shadows a built-in
    # of the same name, matching how PostgreSQL resolves unqualified names.
    my @schemas = (@{$self->_search_path_schemas}, 'pg_catalog');
    return () unless @schemas;

    my $in  = join(', ' => ('?') x @schemas);
    my $sth = $dbh->prepare(<<"    EOT");
        SELECT t.typtype, t.typcategory, bt.typname AS base_name, n.nspname
          FROM pg_catalog.pg_type      t
          JOIN pg_catalog.pg_namespace n  ON n.oid = t.typnamespace
     LEFT JOIN pg_catalog.pg_type      bt ON bt.oid = t.typbasetype
         WHERE t.typname = ?
           AND n.nspname IN ($in)
    EOT
    $sth->execute($tname, @schemas);

    my %rank;
    @rank{@schemas} = (1 .. @schemas);

    my $best;
    while (my $row = $sth->fetchrow_hashref) {
        next if $best && $rank{$best->{nspname}} <= $rank{$row->{nspname}};
        $best = $row;
    }

    return () unless $best;
    return ($best->{typtype}, $best->{typcategory}, $best->{base_name});
}

=pod

=item $schema_or_undef = $dialect->_table_schema($table)

The first schema in C<search_path> order that contains the named table, or
undef when none does.

=cut

sub _table_schema {
    my $self = shift;
    my ($table) = @_;

    my $sth = $self->dbh->prepare(<<"    EOT");
        SELECT 1
          FROM pg_class     c
          JOIN pg_namespace n ON n.oid = c.relnamespace
         WHERE c.relname = ?
           AND n.nspname = ?
    EOT

    for my $schema (@{$self->_search_path_schemas}) {
        $sth->execute($table, $schema);
        my ($found) = $sth->fetchrow_array;
        $sth->finish;
        return $schema if $found;
    }

    return undef;
}

=pod

=item @idents = $dialect->_split_identifiers($list)

Split a comma-separated identifier list from C<pg_get_constraintdef> output,
stripping double quotes from each identifier.

=cut

sub _split_identifiers {
    my $self = shift;
    my ($list) = @_;
    return map { $self->_unquote_identifier($_) } split /,\s*/, $list;
}

=pod

=item $ident = $dialect->_unquote_identifier($ident)

Strip surrounding double quotes (and unescape doubled inner quotes) from an
identifier captured out of C<pg_get_constraintdef> output.

=cut

sub _unquote_identifier {
    my $self = shift;
    my ($ident) = @_;

    return $ident unless defined $ident;

    $ident =~ s/^\s+//;
    $ident =~ s/\s+$//;
    $ident =~ s/""/"/g if $ident =~ s/^"(.*)"$/$1/s;

    return $ident;
}

=pod

=item $table = $dialect->_referenced_table($target)

The (unquoted) table name from a C<REFERENCES> target, dropping any schema
qualification.

=back

=cut

sub _referenced_table {
    my $self = shift;
    my ($target) = @_;

    my @parts = $target =~ m/("(?:[^"]|"")*"|[^".]+)/g;

    return $self->_unquote_identifier($parts[-1]);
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
