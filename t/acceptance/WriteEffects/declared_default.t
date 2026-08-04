# Test origin: AI
use Test2::V0 '!meta', '!pass';

use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;
use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    declared_default => sub {
        my ($dbh) = @_;
        $dbh->do(<<'        SQL');
            CREATE TABLE events (
                id         INTEGER PRIMARY KEY AUTOINCREMENT,
                name       TEXT NOT NULL,
                created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
            )
        SQL
    },
);

db declared_default_db => sub {
    dialect 'SQLite';
    connect sub { sqlite_dbh($dsn) };
};

orm declared_default_orm => sub {
    db 'declared_default_db';
    schema declared_default_schema => sub {
        table events => sub {
            column id => sub {
                primary_key;
                identity;
                affinity 'numeric';
            };
            column name => sub {
                affinity 'string';
            };
            column created_at => sub {
                affinity 'string';
                default \q{CURRENT_TIMESTAMP};
            };
        };
    };
};

my $con = orm('declared_default_orm')->connect;
my $col = $con->schema->table('events')->column('created_at');
ok($col->fills_on_insert, 'the declared server default marks the merged Column fillable on insert');

done_testing;
