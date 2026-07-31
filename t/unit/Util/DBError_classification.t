# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Scalar::Util qw/refaddr/;
use File::Temp qw/tempdir/;

use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect;
use DBIx::QuickORM::Exception::DB;
use DBIx::QuickORM::Util::DBError qw/db_error_category db_error_category_from_message/;

subtest pure_classification_does_not_load_optional_drivers => sub {
    ok(!exists($INC{'DBD/Pg.pm'}),      'PostgreSQL driver is not loaded');
    ok(!exists($INC{'DBD/mysql.pm'}),   'MySQL driver is not loaded');
    ok(!exists($INC{'DBD/MariaDB.pm'}), 'MariaDB driver is not loaded');
    ok(!exists($INC{'DBD/DuckDB.pm'}),  'DuckDB driver is not loaded');

    is(db_error_category('PostgreSQL', sqlstate => '23505'), 'unique_violation',      'unique SQLSTATE');
    is(db_error_category('PostgreSQL', sqlstate => '23503'), 'foreign_key_violation', 'foreign-key SQLSTATE');
    is(db_error_category('PostgreSQL', sqlstate => '23502'), 'not_null_violation',    'not-null SQLSTATE');
    is(db_error_category('PostgreSQL', sqlstate => '23514'), 'check_violation',       'check SQLSTATE');
    is(db_error_category('PostgreSQL', sqlstate => '40001'), 'serialization_failure', 'serialization SQLSTATE');
    is(db_error_category('PostgreSQL', sqlstate => '40p01'), 'deadlock',              'SQLSTATE is case-insensitive');
    is(db_error_category('PostgreSQL', sqlstate => '55P03'), 'lock_timeout',          'lock SQLSTATE');
    is(db_error_category('PostgreSQL', sqlstate => '08006'), 'connection_lost',       'SQLSTATE class 08');
};

subtest sqlite_native_codes => sub {
    my %expected = (
        5    => 'lock_timeout',
        6    => 'lock_timeout',
        261  => 'lock_timeout',
        262  => 'lock_timeout',
        275  => 'check_violation',
        517  => 'lock_timeout',
        518  => 'lock_timeout',
        773  => 'lock_timeout',
        787  => 'foreign_key_violation',
        1299 => 'not_null_violation',
        1555 => 'unique_violation',
        2067 => 'unique_violation',
        2579 => 'unique_violation',
    );

    is(
        {map { $_ => db_error_category('SQLite', dberr => $_) } keys %expected},
        \%expected,
        'SQLite native codes map to portable categories',
    );
    is(
        db_error_category('SQLite', dberr => 5, sqlstate => '23505'),
        'lock_timeout',
        'SQLite native code takes precedence over SQLSTATE',
    );
};

subtest mysql_family_native_codes => sub {
    my %expected = (
        1022 => 'unique_violation',
        1048 => 'not_null_violation',
        1053 => 'connection_lost',
        1062 => 'unique_violation',
        1169 => 'unique_violation',
        1205 => 'lock_timeout',
        1213 => 'deadlock',
        1216 => 'foreign_key_violation',
        1217 => 'foreign_key_violation',
        1364 => 'not_null_violation',
        1451 => 'foreign_key_violation',
        1452 => 'foreign_key_violation',
        1586 => 'unique_violation',
        1927 => 'connection_lost',
        2002 => 'connection_lost',
        2003 => 'connection_lost',
        2006 => 'connection_lost',
        2013 => 'connection_lost',
        3819 => 'check_violation',
        4025 => 'check_violation',
    );

    is(
        {map { $_ => db_error_category('MySQL', dberr => $_) } keys %expected},
        \%expected,
        'MySQL-family native codes map to portable categories',
    );
    is(
        db_error_category('MySQL', dberr => 1213, sqlstate => '40001'),
        'deadlock',
        'MySQL native code distinguishes a deadlock from serialization failure',
    );

    subtest runtime_dialects => sub {
        # This check must remain lazy: the first subtest proves that pure error
        # classification does not load optional database drivers.
        my $mariadb = eval { require DBD::MariaDB; 1 };
        my $mysql   = eval { require DBD::mysql;   1 };
        skip_all 'DBD::MariaDB or DBD::mysql is required for runtime dialect checks'
            unless $mariadb || $mysql;

        require DBIx::QuickORM::Dialect::MySQL::Community;
        require DBIx::QuickORM::Dialect::MySQL::MariaDB;
        require DBIx::QuickORM::Dialect::MySQL::Percona;

        for my $vendor (qw/Community MariaDB Percona/) {
            my $class   = "DBIx::QuickORM::Dialect::MySQL::$vendor";
            my $dialect = bless {} => $class;
            is(
                $dialect->error_category(dberr => 1213, sqlstate => '40001'),
                'deadlock',
                "$vendor runtime dialect uses the MySQL native-code table",
            );
            is(
                $dialect->error_category(dberr => 1062, sqlstate => '23000', message => 'localized driver message'),
                'unique_violation',
                "$vendor constraints do not depend on English driver messages",
            );
            is(
                $dialect->error_category(message => 'CONSTRAINT check_widgets failed'),
                'check_violation',
                "$vendor runtime dialect uses the MySQL message table",
            );
        }
    };
};

subtest database_message_fallback => sub {
    my @cases = (
        [DuckDB => 'Duplicate key "id: 1" violates primary key constraint'              => 'unique_violation'],
        [DuckDB => 'Violates foreign key constraint because key "id: 2" does not exist' => 'foreign_key_violation'],
        [DuckDB => 'NOT NULL constraint failed: people.name'                            => 'not_null_violation'],
        [DuckDB => 'CHECK constraint failed on table people'                            => 'check_violation'],
        [SQLite => 'database is locked'                                                 => 'lock_timeout'],
        [MySQL  => 'Deadlock found when trying to get lock'                             => 'deadlock'],
    );

    for my $case (@cases) {
        my ($dialect, $message, $category) = @$case;
        is(db_error_category_from_message($dialect, $message), $category, "$dialect message maps to $category");
    }

    is(
        db_error_category('PostgreSQL', sqlstate => '23505', message => 'deadlock detected'),
        'unique_violation',
        'SQLSTATE takes precedence over a conflicting message',
    );
    is(db_error_category('DuckDB', message => 'Parser Error: syntax error'), 'unknown', 'unmapped error is unknown');
};

subtest dialect_factory_and_throw_helper => sub {
    my $dialect   = DBIx::QuickORM::Dialect->new(dbh => {}, db_name => 'test');
    my $exception = $dialect->db_exception(
        message     => "duplicate at Example.pm line 7.\n",
        sqlstate    => '23505',
        dberr       => 99,
        operation   => 'execute',
        statement   => 'INSERT INTO people (id) VALUES (1)',
        source_name => 'people',
    );

    isa_ok($exception, ['DBIx::QuickORM::Exception::DB']);
    ok($exception->is_unique_violation, 'factory classifies captured metadata');
    is($exception->message,     'duplicate',                          'factory preserves message');
    is($exception->location,    " at Example.pm line 7.\n",           'factory preserves location');
    is($exception->operation,   'execute',                            'factory preserves operation');
    is($exception->statement,   'INSERT INTO people (id) VALUES (1)', 'factory preserves statement');
    is($exception->source_name, 'people',                             'factory preserves source display name');
    for my $field (qw/message location category sqlstate dberr operation dbi_method statement source_name transaction_never_began retry_count context/) {
        ok(!ref($exception->$field), "$field metadata retains no live database or ORM object");
    }

    my $thrown = dies {
        $dialect->throw_db_exception(
            "UNIQUE constraint failed: people.id\n",
            operation => 'execute',
        );
    };
    isa_ok($thrown, ['DBIx::QuickORM::Exception::DB']);
    ok($thrown->is_unique_violation, 'throw helper classifies a plain database error');

    $thrown = dies {
        $dialect->throw_db_exception(
            "real driver failure\n",
            message  => 'caller-supplied replacement',
            sqlstate => '23505',
        );
    };
    is($thrown->message, "real driver failure\n", 'throw helper does not let metadata replace the driver message');

    my $foreign = bless({} => 'Local::ForeignError');
    my $same    = dies { $dialect->throw_db_exception($foreign, operation => 'execute') };
    is(refaddr($same), refaddr($foreign), 'throw helper preserves a reference exception');
};

subtest classifier_failure_preserves_original => sub {
    my $dialect = Local::BrokenClassifier->new(dbh => {}, db_name => 'test');
    my $error;
    my $warning = warnings {
        $error = dies { $dialect->throw_db_exception("original database failure\n") };
    };

    is($error, "original database failure\n", 'classifier failure does not replace the database error');
    like(join('' => @$warning), qr/Failed to classify database error.*classifier broke/s, 'classifier failure is warned');
};

subtest rollback_probe_cannot_replace_failure_metadata => sub {
    my $dbh     = Local::ChangingErrorHandle->new;
    my $dialect = Local::MetadataProbeDialect->new(
        dbh     => $dbh,
        db_name => 'test',
    );

    my $error = dies {
        $dialect->_dbi_call(
            target                 => $dbh,
            dbh                    => $dbh,
            method                 => 'fail',
            operation              => 'execute',
            transaction_connection => {},
        );
    };

    isa_ok($error, ['DBIx::QuickORM::Exception::DB']);
    is($error->sqlstate, '40001',                 'the failing call supplies SQLSTATE');
    is($error->dberr,    5,                       'the failing call supplies the native error');
    is($error->category, 'serialization_failure', 'classification uses the failure-point snapshot');
};

subtest sqlite_extended_result_codes_default => sub {
    require DBIx::QuickORM::Dialect::SQLite;

    my $dir = tempdir(CLEANUP => 1);
    my $dsn = "dbi:SQLite:dbname=$dir/classify.sqlite";

    my $default = DBIx::QuickORM::DB->new(
        dialect    => 'DBIx::QuickORM::Dialect::SQLite',
        db_name    => 'main',
        dsn        => $dsn,
        attributes => {PrintError => 0},
    );
    my $dbh = $default->new_dbh;
    is($dbh->{sqlite_extended_result_codes}, 1, 'SQLite extended result codes default on');
    $dbh->do('CREATE TABLE people (id INTEGER PRIMARY KEY, email TEXT UNIQUE)');
    $dbh->do(q{INSERT INTO people (id, email) VALUES (1, 'a@example.com')});
    my $extended_message = dies { $dbh->do(q{INSERT INTO people (id, email) VALUES (2, 'a@example.com')}) };
    ok($extended_message, 'extended-code constraint failure throws');
    is($dbh->err, 2067, 'default SQLite handle reports an extended unique code');
    $dbh->disconnect;

    my $coarse = DBIx::QuickORM::DB->new(
        dialect    => 'DBIx::QuickORM::Dialect::SQLite',
        db_name    => 'main',
        dsn        => $dsn,
        attributes => {PrintError => 0, sqlite_extended_result_codes => 0},
    );
    my $coarse_dbh = $coarse->new_dbh;
    is($coarse_dbh->{sqlite_extended_result_codes}, 0, 'explicit SQLite setting overrides the default');
    my $message = dies { $coarse_dbh->do(q{INSERT INTO people (id, email) VALUES (3, 'a@example.com')}) };
    is($coarse_dbh->err, 19, 'explicitly disabled SQLite handle reports the coarse constraint code');
    is(
        db_error_category('SQLite', dberr => $coarse_dbh->err, message => "$message"),
        'unique_violation',
        'coarse SQLite constraint code falls back to the driver message',
    );
    $coarse_dbh->disconnect;
};

done_testing;

package Local::BrokenClassifier;

our @ISA;
BEGIN { @ISA = ('DBIx::QuickORM::Dialect') }

sub db_exception {
    my $self = shift;
    die "classifier broke\n";
}

package Local::ChangingErrorHandle;

sub new {
    my $class = shift;
    return bless {} => $class;
}

sub fail {
    my $self = shift;
    $self->{state} = '40001';
    $self->{err}   = 5;
    die "original serialization failure\n";
}

sub replace_error_metadata {
    my $self = shift;
    $self->{state} = '23505';
    $self->{err}   = 19;
    return;
}

sub state {
    my $self = shift;
    return $self->{state};
}

sub err {
    my $self = shift;
    return $self->{err};
}

package Local::MetadataProbeDialect;

our @ISA;
BEGIN { @ISA = ('DBIx::QuickORM::Dialect') }

sub failed_call_ended_transaction_by_rollback {
    my $self   = shift;
    my %params = @_;
    $params{dbh}->replace_error_metadata;
    return 0;
}
