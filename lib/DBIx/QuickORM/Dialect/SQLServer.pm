package DBIx::QuickORM::Dialect::SQLServer;
use strict;
use warnings;

our $VERSION = '0.000040';

use Carp qw/croak/;
use DBI();

use parent 'DBIx::QuickORM::Dialect';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Dialect::SQLServer - Microsoft SQL Server dialect.

=head1 DESCRIPTION

The dialect for Microsoft SQL Server, through L<DBD::ODBC> and Microsoft's
ODBC driver. The ORM uses it to write SQL, bind values, and read the catalog
on SQL Server.

=head1 SYNOPSIS

=for highlighter language=perl

    my $dialect = DBIx::QuickORM::Dialect->for_dbh($dbh);    # this class for DBD::ODBC on SQL Server

    my $sqlserver = DBIx::QuickORM::Dialect->for_name('sqlserver');

B<NOTES:>

=over 4

=item 1.

The examples on this page use the C<$dialect>, C<$dbh>, and C<$sqlserver> above.

=item 2.

This dialect keeps most defaults of L<DBIx::QuickORM::Dialect>. It differs from the base in these ways:

=over 4

=item * Transactions open and end through the driver, and savepoints have no release.

=item * Writes return their rows with C<OUTPUT>. For a table with an enabled trigger, the ORM reads a write's row count from C<@@ROWCOUNT>, a generated key comes from C<SCOPE_IDENTITY()>, and the row is read back by its key.

=item * The isolation level is set for the session when it differs, and set back to the session's baseline when the transaction ends.

=item * QuickORM cannot use SQL Server's temporary tables, and SQL Server has no temporary views.

=item * Errors are classified by their message.

=back

=item 3.

Use L<DBD::ODBC> built with Unicode support, which is the default on Linux. Store text in C<nvarchar>. A C<varchar> column holds only the characters of the database's code page, unless its collation is a UTF-8 one.

=item 4.

SQL Server has no session time zone, so the ORM's C<time_zone> changes no SQL. A C<datetimeoffset> value keeps its own offset. C<SYSDATETIMEOFFSET()> uses the server's zone.

=item 5.

On a table with an enabled trigger, C<insert_many()> cannot return rows with generated keys, since the database cannot return the keys, and an identity column refuses a given key. Pass C<< count => 1 >>.

=item 6.

A C<UNIQUE> constraint allows only one row with a NULL.

=item 7.

SQL Server ends the whole transaction when it is chosen as a deadlock victim, even inside a nested one.

=item 8.

The scan finds C<geography>, C<geometry>, and C<hierarchyid> fields, and fields of user CLR types, with C<string> affinity. Write C<geography> and C<geometry> values as WKT text, such as C<POINT(1 2)>, and C<hierarchyid> values as text, such as C</1/2/>. QuickORM does not support writing a field of a user CLR type.

=item 9.

L<DBD::ODBC> 1.61 cannot fetch a C<geography> or C<geometry> value. Leave those fields out of reads with C<omit> or C<auto_omit> (L<DBIx::QuickORM>), and write them with C<< read_back => ['key_only'] >> or C<['as_given']>, since reading the row back would fetch them. Read the value with SQL, such as a computed field of C<\'loc.STAsText()'>.

=item 10.

A C<hierarchyid> value reads as the hex of its bytes, such as C<5B40> for C</1/2/>. Read it with C<\'node.ToString()'> to get the path.

=item 11.

A C<db_map> given in place of a scan must set C<< triggers => 1 >> on the record of each table with an enabled trigger. Without it, writes to the table fail with the server's error 334 about C<OUTPUT>.

=item 12.

The scan does not set C<triggers> on an updatable view over a table with an enabled trigger, so writes through the view fail with error 334. Set C<< triggers => 1 >> on the view's record in the C<db_map>.

=item 13.

On a table with an enabled trigger, the ORM selects C<@@ROWCOUNT> within the statement of each write whose count or key it reads, so it reports the write's row count even when a trigger without C<SET NOCOUNT ON> sends counts of its own. SQL with several statements given to C<bulk_write()> on the connection gets the count of its last statement.

=item 14.

On a view with an C<INSTEAD OF INSERT> trigger, C<SCOPE_IDENTITY()> is NULL, so the ORM cannot read the key an insert generates. Outside a transaction, the default C<read_back> croaks and writes nothing. Inside a transaction, and with C<load>, C<key_only>, or C<as_given>, the insert writes the row and returns it with an unknown key. Row counts through C<INSTEAD OF> triggers are right.

=back

For more details see L<DBIx::QuickORM::Manual::Dialects>.

=head1 CONNECTING

QuickORM reaches SQL Server through L<DBD::ODBC> and Microsoft's ODBC Driver
for SQL Server (C<msodbcsql>). That driver is not on CPAN. Install it from
Microsoft. Build the DSN like this:

    my $driver = 'ODBC Driver 18 for SQL Server';
    my $dsn    = "dbi:ODBC:DRIVER={$driver};Server=sql.example.com,1433;Database=app;Encrypt=yes";
    my $user   = 'app_user';
    my $pass   = 'app_password';

Then give the ORM a sub that connects, and run a query:

    my $orm = DBIx::QuickORM->new(
        connect => sub { DBI->connect($dsn, $user, $pass, {RaiseError => 1, AutoCommit => 1}) },
    );

    my $count = $orm->handle('users')->count;

The DSN parts:

=over 4

=item * C<DRIVER> - The driver's name in F<odbcinst.ini>. Microsoft's package registers C<ODBC Driver 18 for SQL Server>. You can give the path of the driver's library instead, such as C</opt/microsoft/msodbcsql18/lib64/libmsodbcsql-18.7.so.2.1>.

=item * C<Server> - The host, a comma, and the port. SQL Server listens on 1433 by default.

=item * C<Database> - The database the session opens in.

=item * C<Encrypt=yes> - The connection uses TLS, and the driver checks the server's certificate against the certificates the system trusts.

=item * C<TrustServerCertificate=yes> - Skips the certificate check. Use it only for a local test server, such as a server with a self-signed certificate.

=back

Note 3 above covers the Unicode build of L<DBD::ODBC>, and note 9 covers the C<geography> and C<geometry> values that it cannot fetch.

=head1 ATTRIBUTES AND METHODS

This section lists only what this class adds or changes. See
L<DBIx::QuickORM::Dialect> for the rest, and for the arguments.

=over 4

=item $bool = $dialect->driver_transactions

Returns true. Through ODBC, C<BEGIN TRANSACTION> fails while the handle
commits each statement, so the ORM turns C<AutoCommit> off, then calls
C<commit()> or C<rollback()> on the handle.

    my $driver = $sqlserver->driver_transactions;    # 1

=item @sql = $dialect->begin_sql($level)

=item @sql = $dialect->session_isolation_sql($level)

=item @sql = $dialect->after_txn_sql($level, $baseline)

=item $attrs = $dialect->txn_prepare_attrs

=item $bool = $dialect->begin_sql_before_driver

=item $bool = $dialect->supports_isolation

=item @levels = $dialect->isolation_levels

C<begin_sql()> and C<session_isolation_sql()> return C<SET TRANSACTION
ISOLATION LEVEL $level>, which sets the level for the session. C<begin_sql()>
returns an empty list without a level. C<after_txn_sql()> returns the session
to C<$baseline>, unless the transaction ran at it or set no level.
C<txn_prepare_attrs()> returns C<< {odbc_execdirect => 1} >>.
C<begin_sql_before_driver()> and C<supports_isolation()> return true.
C<isolation_levels()> adds C<SNAPSHOT> to the four standard levels.

    my @sql    = $sqlserver->begin_sql('SERIALIZABLE');    # ('SET TRANSACTION ISOLATION LEVEL SERIALIZABLE')
    my @after  = $sqlserver->after_txn_sql('SERIALIZABLE', 'READ COMMITTED');
    # ('SET TRANSACTION ISOLATION LEVEL READ COMMITTED')
    my $levels = $sqlserver->supports_isolation;           # 1

B<NOTES:>

=over 4

=item 1.

A level set by a prepared statement ends with that statement, so the ORM sends the C<SET> without preparing it. The level then lasts for the session, until the ORM sets it back.

=item 2.

The C<SET> runs before the driver opens the transaction, since SQL Server refuses C<SNAPSHOT> once a transaction has started.

=item 3.

C<snapshot> needs C<ALLOW_SNAPSHOT_ISOLATION ON> for the database.

=item 4.

The ORM tracks the session's level, which starts at its baseline, and sends the C<SET> only when a transaction wants another level. It sends one more statement after such a transaction, to return to the baseline. The baseline is the ORM-wide C<isolation> level, or C<read committed>.

=item 5.

If you set a level through the database handle, such as C<< $dbh->do('SET TRANSACTION ISOLATION LEVEL SERIALIZABLE') >>, the ORM does not see it. A later transaction that asks for the level the ORM last set runs at your level instead, until a transaction at another level sets the level again. The likeliest case is a level set in the C<connect> callback, which transactions at the default level then inherit.

=back

=item $sql = $dialect->savepoint_sql($name)

=item @sql = $dialect->release_savepoint_sql($name)

=item $sql = $dialect->rollback_to_savepoint_sql($name)

Return C<SAVE TRANSACTION $name>, an empty list, and
C<ROLLBACK TRANSACTION $name>. A savepoint ends with its transaction.

    my $open = $sqlserver->savepoint_sql('qorm_txn_2');                # 'SAVE TRANSACTION qorm_txn_2'
    my $undo = $sqlserver->rollback_to_savepoint_sql('qorm_txn_2');    # 'ROLLBACK TRANSACTION qorm_txn_2'

=item $bool = $dialect->supports_returning_insert(\%table)

=item $bool = $dialect->supports_returning_update(\%table)

=item $bool = $dialect->supports_returning_delete(\%table)

=item ($before, $after) = $dialect->returning_sql($kind, \@fields)

SQL Server returns written rows with an C<OUTPUT> clause, which goes before
C<VALUES> or C<WHERE>. The C<supports_returning_*()> methods return true,
except for a table with an enabled trigger. C<returning_sql()> returns the
C<OUTPUT> clause and an empty string.

    my $returning = $sqlserver->supports_returning_insert;    # 1
    my ($before, $after) = $sqlserver->returning_sql(delete => ['id']);
    # (' OUTPUT deleted."id"', '')

B<NOTES:>

=over 4

=item 1.

SQL Server refuses C<OUTPUT> on a table with an enabled trigger. The scan sets C<triggers> on such a table's record, and the ORM then reads the row back by its key. Run the scan again (C<< rescan => 1 >>) after adding or removing a trigger.

=item 2.

C<OUTPUT> returns the values as written, before C<AFTER> triggers run.

=back

=item $sql = $dialect->lock_hint_sql

Returns C<WITH (UPDLOCK, ROWLOCK)>. SQL Server has no C<SELECT ... FOR UPDATE>,
so the ORM locks rows with this hint in two queries:

=over 4

=item * The query that selects the keys for C<mark_deleted>.

=item * The read by key after a write under the C<'load_txn'> entry of C<read_back>.

=back

With the default C<read_back>, only a table with an enabled trigger needs
these queries, since writes to other tables return their rows with C<OUTPUT>.

    my $hint = $sqlserver->lock_hint_sql;    # 'WITH (UPDLOCK, ROWLOCK)'

=item $case = $dialect->uuid_case

Returns C<upper>, the case SQL Server returns C<uniqueidentifier> values in.

    my $case = $sqlserver->uuid_case;    # 'upper'

=item $n = $dialect->bind_limit

=item $rows = $dialect->insert_rows_limit

Return 2000 and 1000. SQL Server takes at most 2100 parameters in a request,
and the driver uses some of them. One C<INSERT ... VALUES> takes at most 1000
rows.

    my $binds = $sqlserver->bind_limit;           # 2000
    my $rows  = $sqlserver->insert_rows_limit;    # 1000

=item $sql = $dialect->limit_sql($limit, $offset, $ordered)

Returns C<OFFSET $offset ROWS FETCH NEXT $limit ROWS ONLY>. The offset is 0
when not given, and C<FETCH> is left out when there is no limit.

    my $page = $sqlserver->limit_sql(10, 20, 1);    # 'OFFSET 20 ROWS FETCH NEXT 10 ROWS ONLY'
    my $any  = $sqlserver->limit_sql(10, undef, 0);
    # 'ORDER BY (SELECT NULL) OFFSET 0 ROWS FETCH NEXT 10 ROWS ONLY'

B<NOTES:>

=over 4

=item 1.

SQL Server takes C<OFFSET> only after C<ORDER BY>, so a query without an order gets C<ORDER BY (SELECT NULL)>, which keeps the database's order.

=item 2.

C<FETCH> refuses 0 rows. For a limit of 0, the clause uses the largest possible C<OFFSET> instead, so no rows come back.

=back

=back

=cut

sub driver_transactions       { 1 }
sub supports_returning_insert { $_[1] && $_[1]->{triggers} ? 0 : 1 }
sub supports_returning_update { $_[1] && $_[1]->{triggers} ? 0 : 1 }
sub supports_returning_delete { $_[1] && $_[1]->{triggers} ? 0 : 1 }
sub bind_limit                { 2000 }
sub insert_rows_limit         { 1000 }

sub returning_sql {
    my $self = shift;
    my ($kind, $fields) = @_;
    my $from = $kind eq 'delete' ? 'deleted' : 'inserted';
    return (' OUTPUT ' . join(', ' => map { "$from." . $self->quote_identifier($_) } @$fields), '');
}

sub supports_isolation      { 1 }
sub isolation_levels        { ($_[0]->SUPER::isolation_levels, 'SNAPSHOT') }
sub txn_prepare_attrs       { {odbc_execdirect => 1} }
sub begin_sql_before_driver { 1 }
sub lock_hint_sql           { 'WITH (UPDLOCK, ROWLOCK)' }
sub uuid_case               { 'upper' }

sub after_txn_sql {
    my $self = shift;
    my ($level, $baseline) = @_;
    return () unless $level && $baseline && $level ne $baseline;
    return $self->session_isolation_sql($baseline);
}

sub begin_sql {
    my $self = shift;
    my ($level) = @_;
    return $level ? $self->session_isolation_sql($level) : ();
}

sub session_isolation_sql {
    my $self = shift;
    my ($level) = @_;
    $self->check_isolation($level);
    return ("SET TRANSACTION ISOLATION LEVEL $level");
}

sub savepoint_sql             { "SAVE TRANSACTION $_[1]" }
sub release_savepoint_sql     { () }
sub rollback_to_savepoint_sql { "ROLLBACK TRANSACTION $_[1]" }

my $NO_ROWS = '9223372036854775807';

sub limit_sql {
    my $self = shift;
    my ($limit, $offset, $ordered) = @_;
    return '' unless defined($limit) || defined($offset);
    my $sql = $ordered ? '' : 'ORDER BY (SELECT NULL) ';

    # FETCH refuses 0 rows, but no table has a row past the largest offset.
    return $sql . "OFFSET $NO_ROWS ROWS" if defined($limit) && !$limit;

    $sql .= 'OFFSET ' . ($offset // 0) . ' ROWS';
    $sql .= " FETCH NEXT $limit ROWS ONLY" if defined $limit;
    return $sql;
}

=pod

=over 4

=item $dialect->init_session($dbh, $time_zone)

=item $dialect->init_session($dbh, $time_zone, $level)

Runs C<SET DATEFORMAT ymd>, so SQL Server reads C<2026-03-04> as March 4 in
every language, and C<session_isolation_sql($level)> when given a level. It also raises the handle's C<LongReadLen> to 64 MiB, when it
is still DBI's default of 80 bytes.

    $dialect->init_session($dbh, 'UTC');

    my $long = $dbh->{LongReadLen};    # 67108864

B<NOTES:>

=over 4

=item 1.

C<$time_zone> is not used, since SQL Server has no session time zone.

=item 2.

L<DBD::ODBC> refuses to fetch a C<nvarchar(max)>, C<varbinary(max)>, or C<json> value longer than C<LongReadLen>. Set C<LongReadLen> on the handle in your C<connect> sub to allow longer values.

=back

=item $ns = $dialect->namespace($dbh)

Returns C<SCHEMA_NAME()>, the session's default schema.

    my $ns = $dialect->namespace($dbh);    # 'dbo'

=item $key = $dialect->scan_cache_key($dbh, $namespace)

Returns the base key with the current database, C<DB_NAME()>, added.

    my $key = $dialect->scan_cache_key($dbh, $dialect->namespace($dbh));

=back

=cut

# DBI's default LongReadLen of 80 bytes is too small for nvarchar(max), varbinary(max), and json values. A handle
# whose LongReadLen was changed from DBI's default keeps its own.
use constant LONG_READ_LEN => 64 * 1024 * 1024;

# One batch. do() runs it without preparing it, so a level it sets lasts for the session.
sub init_session {
    my $self = shift;
    my ($dbh, undef, $level) = @_;
    $dbh->{LongReadLen} = LONG_READ_LEN if ($dbh->{LongReadLen} // 80) == 80;
    return $dbh->do(join '; ' => 'SET DATEFORMAT ymd', ($level ? $self->session_isolation_sql($level) : ()));
}

sub namespace {
    my $self  = shift;
    my ($dbh) = @_;
    my ($ns)  = $dbh->selectrow_array('SELECT SCHEMA_NAME()');
    return $ns;
}

sub scan_cache_key {
    my $self = shift;
    my ($dbh, $namespace) = @_;
    my ($db) = $dbh->selectrow_array('SELECT DB_NAME()');
    return $self->_scan_key($dbh, $namespace, $db);
}

# Reads the namespace and the scan cache key in one query when connecting. If a subclass overrides namespace() or
# scan_cache_key(), the two are read separately so the overrides are used.
sub _namespace_and_scan_key {
    my $self = shift;
    my ($dbh) = @_;
    return $self->SUPER::_namespace_and_scan_key($dbh) if $self->can('namespace') != \&namespace || $self->can('scan_cache_key') != \&scan_cache_key;

    my ($ns, $db) = $dbh->selectrow_array('SELECT SCHEMA_NAME(), DB_NAME()');
    return (undef, undef) unless defined $ns;
    return ($ns,   $self->_scan_key($dbh, $ns, $db));
}

sub _scan_key {
    my $self = shift;
    my ($dbh, $namespace, $db) = @_;
    return join "\0" => $self->SUPER::scan_cache_key($dbh, $namespace), $db // '';
}

# SQL_DBMS_VER, such as 17.00.5075, needs no query.
sub _server_version { $_[0]->_version_number($_[1]->get_info(18)) }

=pod

=over 4

=item $sql = $dialect->generated_key_sql($table, $field)

Returns an expression of C<SCOPE_IDENTITY()> when C<$field> is an identity
column of C<$table>. The expression is NULL for any other field.

    my $sql = $sqlserver->generated_key_sql('users', 'id');

=item $bool = $dialect->insert_selects_key

Returns true. SQL Server reports a generated key only to the statement that
ran the insert, so the ORM selects C<generated_key_sql()> in that statement.

    my $own = $sqlserver->insert_selects_key;    # 1

=item $sql = $dialect->write_count_sql(\%table)

Returns C<@@ROWCOUNT> for a table with an enabled trigger, and undef for any
other table.

    my $sql = $sqlserver->write_count_sql({triggers => 1});    # '@@ROWCOUNT'

=item $count = $dialect->write_count($sth, \%table)

For a table with an enabled trigger, reads the row count that the write
selected from C<$sth>, and finishes it. For any other table, returns
C<< $sth->rows >>.

    my $count = $sqlserver->write_count($sth, $table);

=item $id = $dialect->last_insert_id($dbh, $table, $field, $sth)

Returns the key that C<write_count()> read from C<$sth>, the insert's
statement handle. Returns undef without C<$sth>.

    my $id = $sqlserver->last_insert_id($dbh, 'users', 'id');    # undef

B<NOTES:>

=over 4

=item 1.

The ORM does not use C<@@IDENTITY>. It returns the key of the last insert run by any trigger, which may be another table's.

=back

=back

=cut

sub insert_selects_key { 1 }
sub write_count_sql    { $_[1] && $_[1]->{triggers} ? '@@ROWCOUNT' : undef }

# DBD::ODBC moves past the row counts of the write and its triggers to the result of the SELECT by itself. The
# SELECT holds the count, then any key the insert selected, which is kept on the handle for last_insert_id(). So the
# ORM must call write_count() before last_insert_id() on the same handle.
sub write_count {
    my $self = shift;
    my ($sth, $t) = @_;
    return $sth->rows unless $t && $t->{triggers};
    my ($count, $id) = $sth->fetchrow_array;
    $sth->finish;
    $sth->{private_quickorm_key} = $id;
    return $count;
}

# Reads the key that write_count() stored on the same handle, so write_count() must run first.
sub last_insert_id {
    my $self = shift;
    my (undef, undef, undef, $sth) = @_;
    return $sth ? $sth->{private_quickorm_key} : undef;
}

sub generated_key_sql {
    my $self = shift;
    my ($table, $field) = @_;
    my $object = $self->quote_literal($self->quote_identifier($table));
    my $column = $self->quote_literal($field);
    return "CASE WHEN COLUMNPROPERTY(OBJECT_ID($object), $column, 'IsIdentity') = 1 THEN SCOPE_IDENTITY() END";
}

=pod

=over 4

=item $kind = $dialect->error_kind($native, $state, $errstr)

Reads the kind from the error message, since DBD::ODBC reports the same code
for every error, and its SQLSTATE often belongs to a later message.

    my $pre  = '[Microsoft][ODBC Driver 18 for SQL Server][SQL Server]';
    my $kind = $sqlserver->error_kind(1, '01000', "${pre}Cannot insert the value NULL into column 'name'");
    # 'not_null_violation'

B<NOTES:>

=over 4

=item 1.

C<error_kind()> recognizes only SQL Server's English messages. For a login whose language is not English, it returns undef.

=item 2.

It recognizes unique, not null, foreign key, and check violations, deadlocks, snapshot update conflicts (C<serialization_failure>), and lock timeouts. For any other error it returns undef.

=back

=back

=cut

my @MESSAGE_KIND = (
    [qr/Violation of (?:PRIMARY|UNIQUE) KEY constraint/                               => 'unique_violation'],
    [qr/Cannot insert duplicate key row in object/                                    => 'unique_violation'],
    [qr/Cannot insert the value NULL into column/                                     => 'not_null_violation'],
    [qr/conflicted with the (?:SAME TABLE )?(?:FOREIGN KEY|REFERENCE)\b.* constraint/ => 'foreign_key_violation'],
    [qr/conflicted with the CHECK constraint/                                         => 'check_violation'],
    [qr/was deadlocked on .*deadlock victim/s                                         => 'deadlock'],
    [qr/Snapshot isolation transaction aborted due to update conflict/                => 'serialization_failure'],
    [qr/Lock request time out period exceeded/                                        => 'lock_timeout'],
);

sub error_kind {
    my $self = shift;
    my (undef, undef, $errstr) = @_;
    return undef unless defined $errstr;

    for my $pair (@MESSAGE_KIND) {
        return $pair->[1] if $errstr =~ $pair->[0];
    }

    return undef;
}

=pod

=over 4

=item ($parser, $formatter, \%instants) = $dialect->datetime_format

Returns L<DateTime::Format::Pg> as the parser, no formatter, and
C<datetimeoffset> as the type that stores an instant.

    my ($parser, $formatter, $instants) = $sqlserver->datetime_format;
    # 'DateTime::Format::Pg', undef, {datetimeoffset => 1}

B<NOTES:>

=over 4

=item 1.

L<DBIx::QuickORM::Type::DateTime> then writes values itself, with up to 9 digits of fractional seconds. SQL Server rounds them to the column's scale, at most 7 digits.

=item 2.

C<datetime2> has no zone, so it keeps the wall clock time of the value written.

=back

=item $attrs = $dialect->bind_attrs(\%field)

Returns C<< {TYPE => SQL_WVARCHAR} >> for a C<datetimeoffset> field, since the
ODBC driver otherwise refuses fractional seconds for it. It does the same for
C<geography>, C<geometry>, and C<hierarchyid> fields, so they take text such
as C<POINT(1 2)> or C</1/2/>. Returns undef for every other field, binary ones
included.

    my $attrs = $sqlserver->bind_attrs({type => 'datetimeoffset'});    # {TYPE => SQL_WVARCHAR}

=item $attrs = $dialect->binary_bind_attrs

Returns undef. DBD::ODBC then asks the server for the parameter's type.

    my $attrs = $sqlserver->binary_bind_attrs;    # undef

B<NOTES:>

=over 4

=item 1.

C<SQL_VARBINARY> refuses a value over 8000 bytes, and C<SQL_LONGVARBINARY> cannot be compared with a C<varbinary> column.

=back

=item $affinity = $dialect->affinity($db_type)

Adds SQL Server's types to the base: C<bit> is C<boolean>, C<image> and
C<rowversion> are C<binary>, and C<money> and C<smallmoney> are C<numeric>.

    my $flag = $sqlserver->affinity('bit');           # 'boolean'
    my $raw  = $sqlserver->affinity('rowversion');    # 'binary'

=item \%field = $dialect->field_facts($db_type, $base_db_type, $db_fills, $db_refuses_value, $db_fills_after_insert, $identity)

Marks the field with C<db_refuses_value> when C<$identity> is true, since an
identity column takes no value unless C<IDENTITY_INSERT> is on.

    my $id = $sqlserver->field_facts('int', undef, 1, undef, undef, 1);
    # db_fills 1, db_refuses_value 1

=back

=cut

# With no type, DBD::ODBC asks the server for each parameter's type. A forced SQL_VARBINARY refuses values longer than
# 8000 bytes, and SQL_LONGVARBINARY cannot be compared with varbinary.
sub binary_bind_attrs { undef }
sub datetime_format   { ('DateTime::Format::Pg', undef, {datetimeoffset => 1}) }

# Types the ODBC driver refuses text for unless the value is bound as text.
my %TEXT_BIND = map { $_ => 1 } qw/datetimeoffset geography geometry hierarchyid/;

sub bind_attrs {
    my $self = shift;
    my ($field) = @_;
    return {TYPE => DBI::SQL_WVARCHAR()} if $field && $TEXT_BIND{$field->{type} // ''};
    return $self->SUPER::bind_attrs(@_);
}

my %AFFINITY = (
    bit        => 'boolean',
    image      => 'binary',
    rowversion => 'binary',
    money      => 'numeric',
    smallmoney => 'numeric',
);

sub affinity {
    my $self      = shift;
    my ($db_type) = @_;
    my ($type)    = $self->_base_type($db_type);
    return $AFFINITY{$type} // $self->SUPER::affinity($db_type);
}

sub field_facts {
    my $self  = shift;
    my $field = $self->SUPER::field_facts(@_[0 .. 4]);
    $field->{db_refuses_value} = 1 if $_[5];
    return $field;
}

# {{{ Schema building

=pod

=over 4

=item $sql = $dialect->identity_sql($table, \%field, $inline_pk)

Returns C<IDENTITY(1,1)>.

    my $sql = $sqlserver->identity_sql('posts', {name => 'id'}, 0);    # IDENTITY(1,1)

=item $sql = $dialect->generated_sql($expression)

Returns C<AS ($expression) PERSISTED>. The column is written with no type,
since a computed column takes its type from the expression.

    my $sql = $sqlserver->generated_sql('views * 2');    # AS (views * 2) PERSISTED

=item $sql = $dialect->quote_binary($dbh, $bytes)

Returns a C<0x> literal.

    my $literal = $sqlserver->quote_binary(undef, "\xDE\xAD");    # 0xdead

=item $sql = $dialect->quote_literal($value)

Adds the C<N> prefix to a string holding characters outside ASCII, so SQL
Server keeps them.

    my $text = $sqlserver->quote_literal("caf\x{e9}");    # N'café'

=item $sql = $dialect->fk_action_sql($action)

Writes C<restrict>, which SQL Server does not have, as C<NO ACTION>, which
refuses the same changes.

    my $sql = $sqlserver->fk_action_sql('restrict');    # NO ACTION

=item $sql = $dialect->setting_sql($name, $value)

Returns C<SET $name $value>, with no C<=>. A number or a single word such as
C<ON> is written as given, and other text is quoted.

    my $sql = $sqlserver->setting_sql(LOCK_TIMEOUT => 5000);    # SET LOCK_TIMEOUT 5000

=item @sql = $dialect->create_enum_sql($name, \@values)

=item ($db_type, $check) = $dialect->enum_column($column, $enum, \@values)

SQL Server has no enum types. C<create_enum_sql()> returns an empty list, and
a column of the enum is an C<nvarchar> as wide as the longest value, with a
check.

    my ($type, $check) = $sqlserver->enum_column('mood', 'mood', ['happy', 'sad']);
    # 'nvarchar(5)' and q{"mood" IN ('happy', 'sad')}

=item $bool = $dialect->supports_temp_views

Returns false, since SQL Server has no temporary views.

    my $views = $sqlserver->supports_temp_views;    # 0

=item @sql = $dialect->create_table_sql($name, \%spec, temp => 1)

=item $sql = $dialect->create_table_as_sql($name, $select_sql, temp => 1)

=item @sql = $dialect->drop_sql($name, $kind, \%spec, temp => 1)

=item \%table = $dialect->scan_temp($dbh, $name)

Each croaks for a temporary table. Without C<temp>, C<create_table_sql()>
returns the statements that create a regular table.

    my $ok = eval { $sqlserver->create_table_as_sql(busy => 'SELECT 1', temp => 1); 1 };    # croaks

B<NOTES:>

=over 4

=item 1.

A temporary table's name must start with C<#>, and a table created by a prepared statement is dropped when the statement ends. The ORM prepares every statement it runs on a table.

=item 2.

This is a known limitation. Temporary tables need the ORM to create and use them through ODBC's direct execution (C<odbc_execdirect>). The ORM uses direct execution only for its session setup and transaction statements.

=back

=back

=cut

sub identity_sql  { 'IDENTITY(1,1)' }
sub generated_sql { "AS ($_[1]) PERSISTED" }
sub quote_binary  { '0x' . unpack('H*', $_[2]) }

sub quote_literal {
    my $self    = shift;
    my ($value) = @_;
    my $sql     = $self->SUPER::quote_literal($value);
    return defined($value) && $value =~ m/[^\x00-\x7F]/ ? "N$sql" : $sql;
}

sub fk_action_sql {
    my $self = shift;
    my ($action) = @_;
    return 'NO ACTION' if lc($action // '') eq 'restrict';    # refuses the same changes
    return $self->SUPER::fk_action_sql($action);
}

sub setting_sql {
    my $self = shift;
    my ($name, $value) = @_;
    # ON, OFF, and other keyword values are written bare. SQL Server refuses them quoted.
    return "SET $name " . (defined($value) && $value =~ m/^\w+\z/ ? $value : $self->_setting_value($value));
}

sub create_enum_sql { () }

sub enum_column {
    my $self = shift;
    my ($column, $enum, $values) = @_;
    my $width = 1;
    length($_) > $width and $width = length($_) for @$values;
    return ("nvarchar($width)", $self->_enum_check($column, $values));
}

# A computed column has no type of its own.
sub _column_parts {
    my $self  = shift;
    my $parts = $self->SUPER::_column_parts(@_);
    $parts->{type} = '' if defined $_[1]->{generated};
    return $parts;
}

sub supports_temp_views { 0 }

my $NO_TEMP = "QuickORM cannot use SQL Server temporary tables: their names start with '#', and one created by a prepared statement is dropped when the statement ends";

sub create_table_sql {
    my $self = shift;
    my ($name, $spec, %opts) = @_;
    croak $NO_TEMP if $opts{temp};
    return $self->SUPER::create_table_sql(@_);
}

sub create_table_as_sql { croak $NO_TEMP }
sub drop_sql            { croak $NO_TEMP }
sub scan_temp           { croak $NO_TEMP }

# }}} Schema building

# {{{ Scanning

=pod

=over 4

=item $sql = $dialect->tables_sql($dbh, $temp)

=item $sql = $dialect->fields_sql($dbh, $temp)

=item $sql = $dialect->pk_sql($dbh, $temp)

=item $sql = $dialect->unique_sql($dbh, $temp)

=item $sql = $dialect->fk_sql($dbh, $temp)

These return the scan queries. They read the C<sys> catalog views for the
tables and views of the session's default schema in the current database.
Each croaks when given C<$temp>.

    my $rows = $dbh->selectall_arrayref($dialect->pk_sql($dbh, undef));    # [['posts', 'id'], ['users', 'id']]

B<NOTES:>

=over 4

=item 1.

A field's type is written as declared, such as C<nvarchar(50)>, C<varbinary(max)>, or C<decimal(10,2)>. A field of an alias type has the alias as its type, and its base type sets its affinity.

=item 2.

SQL Server's catalog names the C<rowversion> type C<timestamp>. The scan calls it C<rowversion>, so it is not taken for a date and time.

=item 3.

Identity, computed, and C<rowversion> fields are marked C<db_fills> and C<db_refuses_value>. A field with a default is marked C<db_fills>.

=item 4.

Unique keys come from unique constraints and unique indexes. Filtered indexes are left out, and so are C<INCLUDE> columns.

=item 5.

C<tables_sql()> also returns 1 for a table or view with an enabled trigger, and the scan sets C<triggers> on its record.

=back

=back

=cut

sub tables_sql {
    my $self = shift;
    $self->_no_temp(@_);
    return <<"    EOT";
        SELECT o.name, CASE o.type WHEN 'V' THEN 'view' END,
               CASE WHEN EXISTS (SELECT 1 FROM sys.triggers tr WHERE tr.parent_id = o.object_id AND tr.is_disabled = 0) THEN 1 END
          FROM sys.objects o
         WHERE o.schema_id = SCHEMA_ID()
           AND o.type IN ('U', 'V')
           AND o.is_ms_shipped = 0
    EOT
}

sub fields_sql {
    my $self = shift;
    $self->_no_temp(@_);
    my $type = $self->_type_sql('t.name');
    my $base = $self->_type_sql('st.name');
    return <<"    EOT";
        SELECT o.name, c.name,
               CASE WHEN t.is_user_defined = 1 THEN t.name ELSE $type END,
               CASE WHEN t.is_user_defined = 1 THEN $base END,
               CASE WHEN c.is_identity = 1 OR c.is_computed = 1 OR c.default_object_id <> 0 OR st.name = 'timestamp' THEN 1 END,
               CASE WHEN c.is_identity = 1 OR c.is_computed = 1 OR st.name = 'timestamp' THEN 1 END
          FROM sys.columns c
          JOIN sys.objects o  ON o.object_id = c.object_id
          JOIN sys.types   t  ON t.user_type_id = c.user_type_id
     LEFT JOIN sys.types   st ON st.user_type_id = c.system_type_id
         WHERE o.schema_id = SCHEMA_ID()
           AND o.type IN ('U', 'V')
           AND o.is_ms_shipped = 0
    EOT
}

sub pk_sql {
    my $self = shift;
    $self->_no_temp(@_);
    return <<"    EOT";
        SELECT o.name, c.name
          FROM sys.indexes       i
          JOIN sys.objects       o  ON o.object_id = i.object_id
          JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
          JOIN sys.columns       c  ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         WHERE o.schema_id = SCHEMA_ID()
           AND i.is_primary_key = 1
      ORDER BY o.name, ic.key_ordinal
    EOT
}

sub unique_sql {
    my $self = shift;
    $self->_no_temp(@_);
    return <<"    EOT";
        SELECT o.name, i.name, c.name
          FROM sys.indexes       i
          JOIN sys.objects       o  ON o.object_id = i.object_id
          JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id
          JOIN sys.columns       c  ON c.object_id = ic.object_id AND c.column_id = ic.column_id
         WHERE o.schema_id = SCHEMA_ID()
           AND i.is_unique = 1
           AND i.is_primary_key = 0
           AND i.has_filter = 0
           AND ic.is_included_column = 0
    EOT
}

sub fk_sql {
    my $self = shift;
    $self->_no_temp(@_);
    return <<"    EOT";
        SELECT o.name, fk.name, c.name, ro.name, rc.name
          FROM sys.foreign_keys        fk
          JOIN sys.objects             o   ON o.object_id = fk.parent_object_id
          JOIN sys.objects             ro  ON ro.object_id = fk.referenced_object_id
          JOIN sys.foreign_key_columns fkc ON fkc.constraint_object_id = fk.object_id
          JOIN sys.columns             c   ON c.object_id = fkc.parent_object_id AND c.column_id = fkc.parent_column_id
          JOIN sys.columns             rc  ON rc.object_id = fkc.referenced_object_id AND rc.column_id = fkc.referenced_column_id
         WHERE o.schema_id = SCHEMA_ID()
      ORDER BY o.name, fk.name, fkc.constraint_column_id
    EOT
}

# The type with its size, as it is declared: nvarchar(50), varbinary(max), decimal(10,2), datetime2(3). The catalog's
# 'timestamp' is rowversion.
sub _type_sql {
    my $self   = shift;
    my ($name) = @_;
    my $len    = "CASE WHEN c.max_length = -1 THEN 'max' ELSE CAST(c.max_length AS VARCHAR(10)) END";
    my $nlen   = "CASE WHEN c.max_length = -1 THEN 'max' ELSE CAST(c.max_length / 2 AS VARCHAR(10)) END";
    return <<"    EOT";
        CASE WHEN $name IN ('char', 'varchar', 'binary', 'varbinary') THEN $name + '(' + $len + ')'
             WHEN $name IN ('nchar', 'nvarchar') THEN $name + '(' + $nlen + ')'
             WHEN $name IN ('decimal', 'numeric') THEN $name + '(' + CAST(c.precision AS VARCHAR(10)) + ',' + CAST(c.scale AS VARCHAR(10)) + ')'
             WHEN $name IN ('datetime2', 'datetimeoffset', 'time') THEN $name + '(' + CAST(c.scale AS VARCHAR(10)) + ')'
             WHEN $name = 'timestamp' THEN 'rowversion'
             ELSE $name END
    EOT
}

sub _no_temp {
    my $self = shift;
    my (undef, $temp) = @_;
    croak $NO_TEMP if defined $temp;
}

# }}} Scanning

1;

__END__

=head1 SOURCE

The source code repository for DBIx-QuickORM can be found at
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
