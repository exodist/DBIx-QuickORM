# Test origin: AI
use Test2::V0;

use DBI;
use DBIx::QuickORM::Dialect;
use DBIx::QuickORM::Dialect::SQLServer;

my $D = 'DBIx::QuickORM::Dialect::SQLServer';

isa_ok($D,                                             ['DBIx::QuickORM::Dialect'], "Inherits the defaults");
isa_ok(DBIx::QuickORM::Dialect->for_name('sqlserver'), [$D],                        "for_name('sqlserver')");

subtest facts => sub {
    is($D->quote_identifier('a"b'),                                                                                         '"a""b"',                                               "Double-quote quoting");
    is([map { $D->$_ } qw/supports_returning_insert supports_returning_update supports_returning_delete/],                  [1, 1, 1],                                              "Writes return rows");
    is([map { $D->$_({triggers => 1}) } qw/supports_returning_insert supports_returning_update supports_returning_delete/], [0, 0, 0],                                              "except on a table with a trigger");
    is([map { $D->$_ } qw/driver_transactions supports_savepoints supports_isolation/],                                     [1, 1, 1],                                              "Driver transactions, savepoints, isolation levels");
    is($D->bind_attrs({type => "datetimeoffset"}),                                                                          {TYPE => DBI::SQL_WVARCHAR()},                          "datetimeoffset binds as text");
    is([map { $D->$_ } qw/supports_temp_views supports_select_for_update/],                                                 [0, 0],                                                 "No temporary views, no FOR UPDATE");
    is([$D->bind_limit, $D->insert_rows_limit],                                                                             [2000, 1000],                                           "Bind and row limits");
    is($D->bind_attrs({affinity => 'binary'}),                                                                              undef,                                                  "Binary binds take the type the server reports");
    is([$D->datetime_format],                                                                                               ['DateTime::Format::Pg', undef, {datetimeoffset => 1}], "Pg parses, the type formats, datetimeoffset holds an instant");
};

subtest transactions => sub {
    is([$D->begin_sql],                 [],                                                                                    "The driver opens the transaction, so no statement");
    is([$D->begin_sql('SERIALIZABLE')], ['SET TRANSACTION ISOLATION LEVEL SERIALIZABLE'],                                      "A level is set for the session");
    is([$D->begin_sql('SNAPSHOT')],     ['SET TRANSACTION ISOLATION LEVEL SNAPSHOT'],                                          "SNAPSHOT is one of the levels");
    is([$D->isolation_levels],          ['READ UNCOMMITTED', 'READ COMMITTED', 'REPEATABLE READ', 'SERIALIZABLE', 'SNAPSHOT'], "The standard levels and SNAPSHOT");
    like(dies { $D->begin_sql('CHAOS') }, qr/^The SQLServer dialect has no 'chaos' isolation level\. Use 'read uncommitted', 'read committed', 'repeatable read', 'serializable', 'snapshot', or 'server'/, "Another level croaks");
    is([$D->session_isolation_sql('SERIALIZABLE')],         ['SET TRANSACTION ISOLATION LEVEL SERIALIZABLE'],   "The same SET sets the session's level");
    is($D->session_isolation_level,                         'READ COMMITTED',                                   "A new session starts at read committed");
    is([$D->after_txn_sql('SNAPSHOT', 'READ COMMITTED')],   ['SET TRANSACTION ISOLATION LEVEL READ COMMITTED'], "and returns to the baseline after the transaction");
    is([$D->after_txn_sql('SNAPSHOT', 'SERIALIZABLE')],     ['SET TRANSACTION ISOLATION LEVEL SERIALIZABLE'],   "whatever the baseline is");
    is([$D->after_txn_sql('SERIALIZABLE', 'SERIALIZABLE')], [],                                                 "but not when the transaction ran at it");
    is([$D->after_txn_sql(undef, 'READ COMMITTED')],        [],                                                 "or when no level was set");
    is([$D->after_txn_sql('SNAPSHOT', undef)],              [],                                                 "or when the baseline is not known");
    is($D->txn_prepare_attrs,                               {odbc_execdirect => 1},                             "The SET is not prepared, so it lasts for the session");
    is($D->begin_sql_before_driver,                         1,                                                  "and runs before the driver opens the transaction");
    is($D->lock_hint_sql,                                   'WITH (UPDLOCK, ROWLOCK)',                          "mark_deleted locks the keys it selects with a table hint");
    is($D->savepoint_sql('qorm_txn_2'),                     'SAVE TRANSACTION qorm_txn_2',                      "Savepoint");
    is([$D->release_savepoint_sql('qorm_txn_2')],           [],                                                 "No release");
    is($D->rollback_to_savepoint_sql('qorm_txn_2'),         'ROLLBACK TRANSACTION qorm_txn_2',                  "Rollback to a savepoint");
};

subtest limit_sql => sub {
    is($D->limit_sql(10,    20,    1), 'OFFSET 20 ROWS FETCH NEXT 10 ROWS ONLY',                        "Limit and offset with an order");
    is($D->limit_sql(10,    undef, 1), 'OFFSET 0 ROWS FETCH NEXT 10 ROWS ONLY',                         "Limit alone");
    is($D->limit_sql(undef, 5,     1), 'OFFSET 5 ROWS',                                                 "Offset alone");
    is($D->limit_sql(10,    20,    0), 'ORDER BY (SELECT NULL) OFFSET 20 ROWS FETCH NEXT 10 ROWS ONLY', "No order: an order that changes nothing");
    is($D->limit_sql(undef, undef, 0), '',                                                              "Neither");
    is($D->limit_sql(0,     5,     0), 'ORDER BY (SELECT NULL) OFFSET 9223372036854775807 ROWS',        "A limit of 0 skips every row");
};

subtest session => sub {
    my @sql;
    my $dbh = mock {LongReadLen => 80} => (add => [do => sub { push @sql => $_[1]; 1 }]);
    $D->init_session($dbh, 'Asia/Tokyo');
    is(\@sql,               ['SET DATEFORMAT ymd'], "DATEFORMAT ymd, and no time zone");
    is($dbh->{LongReadLen}, 64 * 1024 * 1024,       "DBI's default LongReadLen is raised");

    $dbh = mock {LongReadLen => 1000} => (add => [do => sub { 1 }]);
    $D->init_session($dbh, 'UTC');
    is($dbh->{LongReadLen}, 1000, "A LongReadLen set by the caller is kept");

    @sql = ();
    $dbh = mock {LongReadLen => 80} => (add => [do => sub { push @sql => $_[1]; 1 }]);
    $D->init_session($dbh, 'UTC', 'SERIALIZABLE');
    is(\@sql, ['SET DATEFORMAT ymd; SET TRANSACTION ISOLATION LEVEL SERIALIZABLE'], "A level goes in the same batch");
};

subtest namespace_and_scan_key => sub {
    my @sql;
    my $dbh = mock {Driver => {Name => 'ODBC'}, Name => 'DRIVER={x};Server=db', Username => 'sa'} => (
        add => [
            selectrow_array => sub {
                push @sql => $_[1];
                return $_[1] eq 'SELECT SCHEMA_NAME(), DB_NAME()' ? ('dbo', 'app') : $_[1] eq 'SELECT DB_NAME()' ? 'app' : 'dbo';
            },
        ],
    );
    my $key = join "\0" => 'ODBC', 'DRIVER={x};Server=db', 'sa', 'dbo', 'app';
    is([$D->_namespace_and_scan_key($dbh)], ['dbo', $key],                       "The namespace and the key");
    is(\@sql,                               ['SELECT SCHEMA_NAME(), DB_NAME()'], "in one query");
    is($D->namespace($dbh),                 'dbo',                               "namespace() alone");
    is($D->scan_cache_key($dbh, 'dbo'),     $key,                                "the same key from scan_cache_key()");
};

subtest server_version => sub {
    my $dbh = mock {} => (add => [get_info => sub { $_[1] == 18 ? '17.00.5075' : undef }]);
    is($D->_server_version($dbh), 17_000_075 + 5000, "SQL_DBMS_VER, with no query");
};

subtest returning => sub {
    is([$D->returning_sql(insert => ['id', 'a"b'])], [' OUTPUT inserted."id", inserted."a""b"', ''], "OUTPUT inserted for an insert");
    is([$D->returning_sql(update => ['id'])],        [' OUTPUT inserted."id"',                  ''], "and an update");
    is([$D->returning_sql(delete => ['id'])],        [' OUTPUT deleted."id"',                   ''], "OUTPUT deleted for a delete");
};

subtest insert_id => sub {
    is($D->insert_selects_key,                   1,     "The insert's own statement selects the key");
    is($D->last_insert_id(undef, 'users', 'id'), undef, "No key without the insert's handle");

    my $finished = 0;
    my $sth      = mock {} => (add => [fetchrow_array => sub { (1, 42) }, finish => sub { $finished++ }, rows => sub { 7 }]);
    is($D->write_count_sql({triggers => 1}),           '@@ROWCOUNT', "A table with a trigger selects its row count");
    is($D->write_count_sql({}),                        undef,        "another table does not");
    is($D->last_insert_id(undef, 'users', 'id', $sth), undef,        "No key before write_count() reads the write's SELECT");
    is($D->write_count($sth, {}),                      7,            "and its count is the handle's");
    is($D->write_count($sth, {triggers => 1}),         1,            "The count comes from the write's SELECT");
    is($finished,                                      1,            "which is finished");
    is($D->last_insert_id(undef, 'users', 'id', $sth), 42,           "The key comes from the same row");

    is(
        $D->generated_key_sql(q{my"t'able}, 'id'),
        q{CASE WHEN COLUMNPROPERTY(OBJECT_ID('"my""t''able"'), 'id', 'IsIdentity') = 1 THEN SCOPE_IDENTITY() END},
        "SCOPE_IDENTITY(), only for an identity column, named by the quoted table",
    );
};

subtest error_kind => sub {
    my $pre      = '[Microsoft][ODBC Driver 18 for SQL Server][SQL Server]';
    my %messages = (
        "${pre}Violation of PRIMARY KEY constraint 'PK__p'. Cannot insert duplicate key in object 'dbo.p'. The duplicate key value is (1). (SQL-23000)"                          => 'unique_violation',
        "${pre}Violation of UNIQUE KEY constraint 'UQ__p'. Cannot insert duplicate key in object 'dbo.p'. (SQL-23000)"                                                           => 'unique_violation',
        "${pre}Cannot insert duplicate key row in object 'dbo.p' with unique index 'p_n'. (SQL-23000)"                                                                           => 'unique_violation',
        "${pre}Cannot insert the value NULL into column 'n', table 'qorm.dbo.p'; column does not allow nulls. INSERT fails. (SQL-23000)"                                         => 'not_null_violation',
        "${pre}The INSERT statement conflicted with the FOREIGN KEY constraint \"FK__ch\". (SQL-23000)"                                                                          => 'foreign_key_violation',
        "${pre}The DELETE statement conflicted with the REFERENCE constraint \"FK__ch\". (SQL-23000)"                                                                            => 'foreign_key_violation',
        "${pre}The UPDATE statement conflicted with the FOREIGN KEY SAME TABLE constraint \"FK__self\". (SQL-23000)"                                                             => 'foreign_key_violation',
        "${pre}The DELETE statement conflicted with the SAME TABLE REFERENCE constraint \"FK__self\". (SQL-23000)"                                                               => 'foreign_key_violation',
        "${pre}The INSERT statement conflicted with the CHECK constraint \"CK__p__c\". (SQL-23000)"                                                                              => 'check_violation',
        "${pre}Transaction (Process ID 52) was deadlocked on lock resources with another process and has been chosen as the deadlock victim. Rerun the transaction. (SQL-40001)" => 'deadlock',
        "${pre}Snapshot isolation transaction aborted due to update conflict. (SQL-HY000)"                                                                                       => 'serialization_failure',
        "${pre}Lock request time out period exceeded. (SQL-HY000)"                                                                                                               => 'lock_timeout',
        "${pre}Invalid object name 'nope'. (SQL-42S02)"                                                                                                                          => undef,
    );
    is($D->error_kind(1, '01000', $_),    $messages{$_}, "Kind from the message: $_") for sort keys %messages;
    is($D->error_kind(1, '01000', undef), undef,         "No message, no kind");
};

subtest affinity => sub {
    is($D->affinity('bit'),               'boolean', "bit is boolean");
    is($D->affinity('rowversion'),        'binary',  "rowversion is binary");
    is($D->affinity('varbinary(max)'),    'binary',  "varbinary is binary");
    is($D->affinity('image'),             'binary',  "image is binary");
    is($D->affinity('money'),             'numeric', "money is numeric");
    is($D->affinity('nvarchar(50)'),      'string',  "nvarchar is a string");
    is($D->affinity('datetimeoffset(7)'), 'string',  "datetimeoffset is a string");
    is($D->affinity('uniqueidentifier'),  'string',  "uniqueidentifier is a string");

    is($D->field_facts('int', undef, 1, undef, undef, 1), {db_type => 'int', type => 'int', affinity => 'numeric', db_fills => 1, db_refuses_value => 1}, "A builder's identity column refuses a value");
};

subtest schema_building => sub {
    is($D->identity_sql('posts', {name => 'id'}, 1), 'IDENTITY(1,1)',             "Identity");
    is($D->generated_sql('views * 2'),               'AS (views * 2) PERSISTED',  "Computed column");
    is($D->quote_binary(undef, "\xDE\xAD"),          '0xdead',                    "Binary literal");
    is($D->quote_binary(undef, ''),                  '0x',                        "Empty binary literal");
    is($D->quote_literal("it's"),                    q{'it''s'},                  "ASCII literal");
    is($D->quote_literal("caf\x{e9}"),               "N'caf\x{e9}'",              "A literal outside ASCII gets N");
    is($D->quote_literal(undef),                     'NULL',                      "NULL");
    is($D->setting_sql(LOCK_TIMEOUT => 5000),        'SET LOCK_TIMEOUT 5000',     "A setting");
    is($D->setting_sql(XACT_ABORT => 'ON'),          'SET XACT_ABORT ON',         "A keyword value is written bare");
    is($D->setting_sql(LANGUAGE => 'us english'),    "SET LANGUAGE 'us english'", "Other text is quoted");
    is($D->fk_action_sql('set null'),                'SET NULL',                  "A foreign key action");
    is($D->fk_action_sql('restrict'),                'NO ACTION',                 "restrict is written as NO ACTION");

    is([$D->create_enum_sql(mood => ['happy', 'sad'])],     [],                                             "No enum types");
    is([$D->enum_column('mood', 'mood', ['happy', 'sad'])], ['nvarchar(5)', q{"mood" IN ('happy', 'sad')}], "An enum is a string with a check");

    my @sql = $D->create_table_sql(
        posts => {
            columns => [
                {name => 'id',      db_type => 'bigint', identity  => 1},
                {name => 'views',   db_type => 'int',    not_null  => 1, default => 0},
                {name => 'doubled', db_type => 'int',    generated => \'views * 2'},
            ],
            pk => ['id'],
        },
    );
    is(\@sql, [q{CREATE TABLE "posts" ("id" bigint IDENTITY(1,1), "views" int DEFAULT '0' NOT NULL, "doubled" AS (views * 2) PERSISTED, PRIMARY KEY ("id"))}], "A computed column has no type");
};

subtest no_temp_tables => sub {
    my $spec = {columns => [{name => 'id', db_type => 'int'}]};
    like(dies { $D->create_table_sql('t', $spec, temp => 1) },         qr/cannot use SQL Server temporary tables/, "create_table_sql(temp)");
    like(dies { $D->create_table_as_sql('t', 'SELECT 1', temp => 1) }, qr/cannot use SQL Server temporary tables/, "create_table_as_sql()");
    like(dies { $D->drop_sql('t', 'table', undef, temp => 1) },        qr/cannot use SQL Server temporary tables/, "drop_sql()");
    like(dies { $D->scan_temp(undef, 't') },                           qr/cannot use SQL Server temporary tables/, "scan_temp()");
    like(dies { $D->tables_sql(undef, 't') },                          qr/cannot use SQL Server temporary tables/, "a scan query for one");
    like(dies { $D->create_view_sql('v', 'SELECT 1', temp => 1) },     qr/has no temporary views/,                 "create_view_sql(temp)");
};

subtest scan_sql => sub {
    like($D->$_(undef, undef), qr/SCHEMA_ID\(\)/, "$_ reads the current schema") for qw/tables_sql fields_sql pk_sql unique_sql fk_sql/;
    like($D->fields_sql(undef, undef), qr/WHEN t\.name = 'timestamp' THEN 'rowversion'/,                      "rowversion is not called timestamp");
    like($D->fields_sql(undef, undef), qr/LEFT JOIN sys\.types\s+st ON st\.user_type_id = c\.system_type_id/, "CLR types, which have no system type row, are kept");
    is($D->bind_attrs({type => $_}), {TYPE => DBI::SQL_WVARCHAR()}, "$_ binds as text") for qw/geography geometry hierarchyid/;
};

done_testing;
