package DBIx::QuickORM::Dialect::Oracle;
use strict;
use warnings;

our $VERSION = '0.000040';

use Carp qw/croak/;

use parent 'DBIx::QuickORM::Dialect';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Dialect::Oracle - Oracle dialect.

=head1 DESCRIPTION

The dialect for Oracle Database 23ai and later, through L<DBD::Oracle>. The
ORM uses it to write SQL, bind values, and read the catalog on Oracle.

=head1 SYNOPSIS

=for highlighter language=perl

    my $dialect = DBIx::QuickORM::Dialect->for_dbh($dbh);    # this class for DBD::Oracle

    my $oracle = DBIx::QuickORM::Dialect->for_name('oracle');

    my $page = $oracle->limit_sql(10, 20, 1);    # 'OFFSET 20 ROWS FETCH NEXT 10 ROWS ONLY'

B<NOTES:>

=over 4

=item 1.

Set C<NLS_LANG> to C<AMERICAN_AMERICA.AL32UTF8> before the first connect, or
pass C<< ora_charset => 'AL32UTF8' >> in the connect attributes. Without
either, DBD::Oracle mangles text that is not ASCII.

=item 2.

Oracle stores an empty string as NULL. A row written with C<''> in a field
reads back with undef there.

=item 3.

Oracle has no session temporary tables or views that fit the ORM, so
C<temp_table()> and C<temp_view()> croak. A global temporary table is a
permanent table that every session sees. A private temporary table needs the
C<ORA$PTT_> name prefix and takes no constraints. Oracle has no temporary
views.

=item 4.

Oracle commits before and after each statement that creates, changes, or
drops a table, even inside a transaction.

=item 5.

C<insert_many()> writes one row per C<INSERT>. DBD::Oracle sends bind values
of a multi-row C<VALUES> list as empty strings for every column that is not
text.

=item 6.

DBD::Oracle 1.95 cannot read a column of Oracle's C<JSON> type. Store JSON
in a C<CLOB>.

=back

For more details see L<DBIx::QuickORM::Manual::Dialects>.

=head1 ATTRIBUTES AND METHODS

This section lists only what this class adds or changes. See
L<DBIx::QuickORM::Dialect> for the rest, and for the arguments.

=over 4

=item $why = $dialect->unsupported

Returns why a server older than 23ai cannot be used, or undef. QuickORM needs
the C<BOOLEAN> type and the catalog columns that 23ai added.

=item $bool = $dialect->driver_transactions

Returns true. Oracle has no C<BEGIN> statement, so DBD::Oracle opens each
root transaction.

=item $bool = $dialect->supports_isolation

Returns true. A transaction can ask for C<READ COMMITTED> or C<SERIALIZABLE>.

=item $bool = $dialect->supports_select_for_update

Returns true. The ORM adds C<FOR UPDATE> where it locks the rows it reads.

=item $bool = $dialect->supports_temp_views

Returns false. Oracle has no temporary views.

=item @levels = $dialect->isolation_levels

Returns C<READ COMMITTED> and C<SERIALIZABLE>, the two levels Oracle has.

=item @sql = $dialect->begin_sql($level)

Returns C<SET TRANSACTION ISOLATION LEVEL $level> when given a level,
otherwise nothing. Croaks for a level that is not in C<isolation_levels()>.

=item @sql = $dialect->session_isolation_sql($level)

Returns C<ALTER SESSION SET ISOLATION_LEVEL = $level>. Croaks for a level
that is not in C<isolation_levels()>.

=item @sql = $dialect->release_savepoint_sql($name)

Returns nothing. Oracle releases a savepoint when its transaction ends.

=item $sql = $dialect->limit_sql($limit, $offset, $ordered)

Returns C<OFFSET $offset ROWS FETCH NEXT $limit ROWS ONLY>. A part is left out when its argument is undef.

=item $bool = $dialect->supports_returning_insert

=item $bool = $dialect->supports_returning_update

=item $bool = $dialect->supports_returning_delete

All return false. Oracle returns values only into output binds, which the
ORM does not use. A written row is read back by its key.

=item $n = $dialect->bind_limit

Returns 1000, the most values Oracle takes in one C<IN> list.

=item $rows = $dialect->insert_rows_limit

Returns 1.

=back

=cut

sub supports_isolation         { 1 }
sub driver_transactions        { 1 }
sub supports_returning_insert  { 0 }
sub supports_returning_update  { 0 }
sub supports_returning_delete  { 0 }
sub supports_select_for_update { 1 }
sub supports_temp_views        { 0 }
sub bind_limit                 { 1000 }
sub insert_rows_limit          { 1 }
sub release_savepoint_sql      { () }
sub unsupported                { $_[0]->_too_old(23_000_000, 'Oracle 23ai', 'BOOLEAN columns and the catalog it reads') }

sub isolation_levels { ('READ COMMITTED', 'SERIALIZABLE') }

sub session_isolation_sql {
    my $self = shift;
    my ($level) = @_;
    $self->check_isolation($level);
    return ("ALTER SESSION SET ISOLATION_LEVEL = $level");
}

sub begin_sql {
    my $self = shift;
    my ($level) = @_;
    $self->check_isolation($level);
    return $level ? ("SET TRANSACTION ISOLATION LEVEL $level") : ();
}

sub limit_sql {
    my $self = shift;
    my ($limit, $offset) = @_;
    return join ' ' => (defined($offset) ? "OFFSET $offset ROWS" : ()), (defined($limit) ? "FETCH NEXT $limit ROWS ONLY" : ());
}

=pod

=over 4

=item ($parser, $formatter, \%instants) = $dialect->datetime_format

Returns L<DateTime::Format::Pg> to read values and no formatter, so
L<DBIx::QuickORM::Type::DateTime> writes them in ISO form. The third value lists
C<timestamp with local time zone> as a base type that stores an instant.

    my ($parser, $formatter, $instants) = $oracle->datetime_format;
    # ('DateTime::Format::Pg', undef, {'timestamp with local time zone' => 1})

B<NOTES:>

=over 4

=item 1.

An Oracle C<DATE> holds a time of day, to the second, so its field has the type C<datetime>. Oracle refuses a value with fractional seconds for it.

=item 2.

C<TIMESTAMP WITH LOCAL TIME ZONE> stores an instant and takes no offset. The DateTime type writes a value converted to the session's time zone, which is the ORM's C<time_zone>, and reads it back in that zone. Use C<TIMESTAMP WITH TIME ZONE> to keep the offset a value was written with.

=back

=item $dialect->init_session($dbh, $time_zone)

=item $dialect->init_session($dbh, $time_zone, $level)

Sets the session's time zone, ISO formats for dates and timestamps, and C<.>
as the decimal mark. Given a level, it then runs
C<session_isolation_sql($level)>. Raises the handle's C<LongReadLen> to 16 MiB, unless it
was changed from DBI's default of 80, so C<CLOB> and C<BLOB> values up to
that size can be read.

=back

=cut

sub datetime_format { ('DateTime::Format::Pg', undef, {'timestamp with local time zone' => 1}) }

# DBD::Oracle reads a LOB only up to LongReadLen, and DBI's default is 80 bytes. A LONG column takes a buffer of
# LongReadLen per row fetched, so the size stays moderate.
my $LONG_READ_LEN = 16 * 1024 * 1024;

my $NLS = join ' ' => (
    q{NLS_DATE_FORMAT = 'YYYY-MM-DD HH24:MI:SS'},
    q{NLS_TIMESTAMP_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FF'},
    q{NLS_TIMESTAMP_TZ_FORMAT = 'YYYY-MM-DD HH24:MI:SS.FFTZH:TZM'},
    q{NLS_NUMERIC_CHARACTERS = '.,'},
);

sub init_session {
    my $self = shift;
    my ($dbh, $time_zone, $level) = @_;
    $dbh->{LongReadLen} = $LONG_READ_LEN if $dbh->{LongReadLen} == 80;
    my $ret = $dbh->do("ALTER SESSION SET TIME_ZONE = " . $dbh->quote($time_zone) . " $NLS");
    $dbh->do($_) for $level ? $self->session_isolation_sql($level) : ();
    return $ret;
}

=pod

=over 4

=item $ns = $dialect->namespace($dbh)

Returns the session's current schema.

=item $id = $dialect->last_insert_id($dbh, $table, $field)

Returns the value that the session last drew from the identity column
C<$field>, or undef if the field is not an identity column or the session has
not drawn from it.

B<NOTES:>

=over 4

=item 1.

If a trigger fills the key, C<last_insert_id()> does not find it. A row you insert into such a table without giving its key comes back with no key.

=back

=back

=cut

my $CURRENT_SCHEMA = q{SYS_CONTEXT('USERENV', 'CURRENT_SCHEMA')};

sub namespace {
    my $self  = shift;
    my ($dbh) = @_;
    my ($ns)  = $dbh->selectrow_array("SELECT $CURRENT_SCHEMA FROM dual");
    return $ns;
}

# CURRVAL belongs to the session, so another session's inserts do not change it. ORA-08002 means this session has
# drawn no value yet.
my $LAST_ID_SQL = <<"EOT";
DECLARE
    seq VARCHAR2(128);
BEGIN
    SELECT sequence_name INTO seq
      FROM all_tab_identity_cols
     WHERE owner = $CURRENT_SCHEMA AND table_name = :t AND column_name = :c;
    EXECUTE IMMEDIATE 'SELECT "' || REPLACE(seq, '"', '""') || '".CURRVAL FROM dual' INTO :id;
EXCEPTION
    WHEN NO_DATA_FOUND THEN :id := NULL;
    WHEN OTHERS THEN IF SQLCODE = -8002 THEN :id := NULL; ELSE RAISE; END IF;
END;
EOT

sub last_insert_id {
    my $self = shift;
    my ($dbh, $table, $field) = @_;
    my $id;
    my $sth = $dbh->prepare_cached($LAST_ID_SQL);
    $sth->bind_param(':t', $table);
    $sth->bind_param(':c', $field);
    $sth->bind_param_inout(':id', \$id, 40);
    $sth->execute;
    return $id;
}

sub _server_version {
    my $class   = shift;
    my ($dbh)   = @_;
    my $version = $dbh->func('ora_server_version') or return undef;
    return $version->[0] * 1_000_000 + $version->[1] * 1_000 + ($version->[2] // 0);
}

=pod

=over 4

=item $dialect->text_to_db(@values)

Upgrades each value holding non-ASCII characters in place, so its bytes are
UTF-8. DBD::Oracle sends a string's internal bytes as they are, which are
not UTF-8 for a Latin-1 string that was never upgraded.

=item $attrs = $dialect->binary_bind_attrs

Returns C<< {ora_type => ORA_RAW} >>, which DBD::Oracle accepts for a C<BLOB>
column of any size.

=back

=cut

sub text_to_db {
    my $self = shift;
    for (@_) { utf8::upgrade($_) if defined($_) && !ref($_) && m/[^\x00-\x7F]/ }
    return;
}

sub binary_bind_attrs {
    require DBD::Oracle;
    return {ora_type => DBD::Oracle::ORA_RAW()};
}

=pod

=over 4

=item $kind = $dialect->error_kind($native, $state, $errstr)

Reads the kind from the C<ORA-> error number, since DBD::Oracle reports the
SQLSTATE C<S1000> for every error.

=back

=cut

my %NATIVE_KIND = (
    1     => 'unique_violation',
    54    => 'lock_timeout',
    60    => 'deadlock',
    1400  => 'not_null_violation',
    1407  => 'not_null_violation',
    2290  => 'check_violation',
    2291  => 'foreign_key_violation',
    2292  => 'foreign_key_violation',
    8177  => 'serialization_failure',
    30006 => 'lock_timeout',
);

sub native_error_kinds { \%NATIVE_KIND }

=pod

=over 4

=item $affinity = $dialect->affinity($db_type)

Adds Oracle's types to the base list. C<BINARY_FLOAT> and C<BINARY_DOUBLE>
are C<numeric>, and C<LONG RAW> is C<binary>.

B<NOTES:>

=over 4

=item 1.

C<RAW> is C<string>. DBD::Oracle reads a C<RAW> value as hexadecimal text, and Oracle accepts hexadecimal text written to a C<RAW> column.

=back

=back

=cut

my %AFFINITY = (
    binary_double => 'numeric',
    binary_float  => 'numeric',
    'long raw'    => 'binary',
);

sub affinity {
    my $self      = shift;
    my ($db_type) = @_;
    my ($type)    = $self->_base_type($db_type);
    return $AFFINITY{$type} // $self->SUPER::affinity($db_type);
}

sub _base_type {
    my $self = shift;
    my ($type, $size) = $self->SUPER::_base_type(@_);
    return ($type eq 'date' ? 'datetime' : $type, $size);
}

=pod

=over 4

=item $sql = $dialect->pk_sql($dbh, $temp)

=item $sql = $dialect->tables_sql($dbh, $temp)

=item $sql = $dialect->fields_sql($dbh, $temp)

=item $sql = $dialect->unique_sql($dbh, $temp)

=item $sql = $dialect->fk_sql($dbh, $temp)

These return the scan queries. They read the C<ALL_*> catalog views for the
session's current schema. Each croaks if given C<$temp>.

B<NOTES:>

=over 4

=item 1.

A field's C<db_type> is written from the catalog, such as C<VARCHAR2(50)>, C<VARCHAR2(50 CHAR)>, C<NUMBER(10,2)>, or C<TIMESTAMP(6) WITH TIME ZONE>.

=item 2.

Global temporary tables, nested tables, and tables in the recycle bin are left out.

=item 3.

Unique keys come from enabled C<UNIQUE> constraints and from unique indexes on plain columns.

=back

=back

=cut

sub tables_sql {
    my $self  = shift;
    my $owner = $self->_owner(@_);
    return <<"    EOT";
        SELECT t.TABLE_NAME, NULL
          FROM ALL_TABLES t
         WHERE t.OWNER = $owner
           AND t.TEMPORARY = 'N'
           AND t.NESTED = 'NO'
           AND t.DROPPED = 'NO'
           AND t.SECONDARY = 'N'
           AND (t.IOT_TYPE IS NULL OR t.IOT_TYPE = 'IOT')
           AND NOT EXISTS (SELECT 1 FROM ALL_MVIEWS m WHERE m.OWNER = t.OWNER AND m.MVIEW_NAME = t.TABLE_NAME)
     UNION ALL
        SELECT VIEW_NAME, 'view' FROM ALL_VIEWS WHERE OWNER = $owner
     UNION ALL
        SELECT MVIEW_NAME, 'materialized' FROM ALL_MVIEWS WHERE OWNER = $owner
    EOT
}

sub fields_sql {
    my $self  = shift;
    my $owner = $self->_owner(@_);
    return <<"    EOT";
        SELECT TABLE_NAME, COLUMN_NAME,
               CASE
                   WHEN DATA_TYPE IN ('VARCHAR2', 'CHAR') AND CHAR_USED = 'C' THEN DATA_TYPE || '(' || CHAR_LENGTH || ' CHAR)'
                   WHEN DATA_TYPE IN ('VARCHAR2', 'CHAR', 'NVARCHAR2', 'NCHAR') THEN DATA_TYPE || '(' || CHAR_LENGTH || ')'
                   WHEN DATA_TYPE = 'RAW'                                       THEN 'RAW(' || DATA_LENGTH || ')'
                   WHEN DATA_TYPE = 'FLOAT'                                     THEN 'FLOAT(' || DATA_PRECISION || ')'
                   WHEN DATA_TYPE = 'NUMBER' AND DATA_PRECISION IS NOT NULL
                       THEN 'NUMBER(' || DATA_PRECISION || CASE WHEN DATA_SCALE <> 0 THEN ',' || DATA_SCALE END || ')'
                   WHEN DATA_TYPE = 'NUMBER' AND DATA_SCALE = 0                 THEN 'NUMBER(*,0)'
                   ELSE DATA_TYPE
               END,
               NULL,
               CASE WHEN IDENTITY_COLUMN = 'YES' OR VIRTUAL_COLUMN = 'YES' OR UPPER(TRIM(DATA_DEFAULT_VC)) <> 'NULL' THEN 1 END,
               CASE WHEN VIRTUAL_COLUMN = 'YES'
                      OR EXISTS (SELECT 1 FROM ALL_TAB_IDENTITY_COLS i
                                  WHERE i.OWNER = c.OWNER AND i.TABLE_NAME = c.TABLE_NAME AND i.COLUMN_NAME = c.COLUMN_NAME
                                    AND i.GENERATION_TYPE = 'ALWAYS')
                    THEN 1 END
          FROM ALL_TAB_COLS c
         WHERE OWNER = $owner
           AND HIDDEN_COLUMN = 'NO'
    EOT
}

sub pk_sql {
    my $self  = shift;
    my $owner = $self->_owner(@_);
    return <<"    EOT";
        SELECT c.TABLE_NAME, cc.COLUMN_NAME
          FROM ALL_CONSTRAINTS c
          JOIN ALL_CONS_COLUMNS cc ON cc.OWNER = c.OWNER AND cc.CONSTRAINT_NAME = c.CONSTRAINT_NAME
         WHERE c.OWNER = $owner
           AND c.CONSTRAINT_TYPE = 'P'
      ORDER BY c.TABLE_NAME, cc.POSITION
    EOT
}

sub unique_sql {
    my $self  = shift;
    my $owner = $self->_owner(@_);
    return <<"    EOT";
        SELECT c.TABLE_NAME, 'constraint ' || c.CONSTRAINT_NAME, cc.COLUMN_NAME
          FROM ALL_CONSTRAINTS c
          JOIN ALL_CONS_COLUMNS cc ON cc.OWNER = c.OWNER AND cc.CONSTRAINT_NAME = c.CONSTRAINT_NAME
         WHERE c.OWNER = $owner
           AND c.CONSTRAINT_TYPE = 'U'
           AND c.STATUS = 'ENABLED'
     UNION ALL
        SELECT i.TABLE_NAME, 'index ' || i.INDEX_NAME, ic.COLUMN_NAME
          FROM ALL_INDEXES i
          JOIN ALL_IND_COLUMNS ic ON ic.INDEX_OWNER = i.OWNER AND ic.INDEX_NAME = i.INDEX_NAME
         WHERE i.TABLE_OWNER = $owner
           AND i.UNIQUENESS = 'UNIQUE'
           AND i.INDEX_TYPE = 'NORMAL'
    EOT
}

sub fk_sql {
    my $self  = shift;
    my $owner = $self->_owner(@_);
    return <<"    EOT";
        SELECT c.TABLE_NAME, c.CONSTRAINT_NAME, cc.COLUMN_NAME, r.TABLE_NAME, rc.COLUMN_NAME
          FROM ALL_CONSTRAINTS c
          JOIN ALL_CONS_COLUMNS cc ON cc.OWNER = c.OWNER AND cc.CONSTRAINT_NAME = c.CONSTRAINT_NAME
          JOIN ALL_CONSTRAINTS r   ON r.OWNER = c.R_OWNER AND r.CONSTRAINT_NAME = c.R_CONSTRAINT_NAME
          JOIN ALL_CONS_COLUMNS rc ON rc.OWNER = r.OWNER AND rc.CONSTRAINT_NAME = r.CONSTRAINT_NAME AND rc.POSITION = cc.POSITION
         WHERE c.OWNER = $owner
           AND c.CONSTRAINT_TYPE = 'R'
      ORDER BY c.TABLE_NAME, c.CONSTRAINT_NAME, cc.POSITION
    EOT
}

sub _owner {
    my $self = shift;
    my ($dbh, $temp) = @_;
    $self->_no_temp if defined $temp;
    return $CURRENT_SCHEMA;
}

=pod

=over 4

=item $sql = $dialect->identity_sql($table, \%field, $inline_pk)

Returns C<GENERATED BY DEFAULT AS IDENTITY>.

=item $sql = $dialect->generated_sql($expression)

Returns C<GENERATED ALWAYS AS ($expression) VIRTUAL>, since Oracle does not
store generated columns.

=item $sql = $dialect->foreign_key_sql(\%fk)

Writes C<ON DELETE CASCADE> or C<ON DELETE SET NULL>. Writes nothing for
C<restrict> or C<no action>, since Oracle's default refuses the change. That
holds for C<on_update> too. Croaks for any other action, which Oracle does not
have.

=item ($db_type, $check) = $dialect->enum_column($column, $enum, \@values)

Returns C<VARCHAR2(n CHAR)>, sized for the longest value, and a check that
allows only the values. C<create_enum_sql()> returns nothing, since Oracle
has no enum types.

=item $sql = $dialect->setting_sql($name, $value)

Returns C<ALTER SESSION SET $name = $value>.

=item $sql = $dialect->quote_binary($dbh, $bytes)

Returns C<HEXTORAW('...')>.

=item @sql = $dialect->create_table_sql($name, \%spec, temp => 1)

=item $sql = $dialect->create_table_as_sql($name, $select_sql, temp => 1)

=item @sql = $dialect->drop_sql($name, $kind, \%spec, temp => 1)

C<create_table_sql()> croaks when given C<< temp => 1 >>, and the other two
always croak, since Oracle has no session temporary tables that fit the ORM.

=back

=cut

sub identity_sql    { 'GENERATED BY DEFAULT AS IDENTITY' }
sub generated_sql   { "GENERATED ALWAYS AS ($_[1]) VIRTUAL" }
sub create_enum_sql { () }
sub quote_binary    { "HEXTORAW('" . unpack('H*', $_[2]) . "')" }
sub setting_sql     { my $self = shift; my ($name, $value) = @_; "ALTER SESSION SET $name = " . $self->_setting_value($value) }

my %DELETE_ACTION = ('cascade' => 'CASCADE', 'set null' => 'SET NULL', 'no action' => undef, 'restrict' => undef);

sub foreign_key_sql {
    my $self = shift;
    my ($fk) = @_;
    # Oracle always refuses a change to a referenced key, which is what these two ask for.
    croak "Oracle has no ON UPDATE actions, so 'on_update' can only be 'restrict' or 'no action'"
        if defined($fk->{on_update}) && lc($fk->{on_update}) !~ m/^(?:restrict|no action)\z/;
    my %plain  = %$fk;
    my $action = delete $plain{on_delete};
    delete $plain{on_update};
    my $sql = $self->SUPER::foreign_key_sql(\%plain);
    return $sql                                                                                                unless defined $action;
    croak "Oracle has no ON DELETE " . uc($action) . ". Use 'cascade', 'set null', 'restrict', or 'no action'" unless exists $DELETE_ACTION{lc $action};
    my $sql_action = $DELETE_ACTION{lc $action} // return $sql;
    return "$sql ON DELETE $sql_action";
}

sub enum_column {
    my $self = shift;
    my ($column, $enum, $values) = @_;
    my $size = 1;
    length($_) > $size and $size = length($_) for @$values;
    return ("VARCHAR2($size CHAR)", $self->_enum_check($column, $values));
}

sub create_table_sql {
    my $self = shift;
    my ($name, $spec, %opts) = @_;
    $self->_no_temp if $opts{temp};
    return $self->SUPER::create_table_sql(@_);
}

sub create_table_as_sql { $_[0]->_no_temp }
sub drop_sql            { $_[0]->_no_temp }

sub _no_temp { croak "Oracle has no session temporary tables or views that QuickORM can use" }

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
