# Test origin: AI
use Test2::V0;

use DBIx::QuickORM::Affinity;

use constant HAVE_DBD_DUCKDB => eval { require DBD::DuckDB; 1 };
use constant HAVE_DBD_MYSQL => eval { require DBD::MariaDB; 1 } || eval { require DBD::mysql; 1 };

# Acceptance contract: DBIx::QuickORM::Manual::Concepts / DIALECTS
for my $dialect (qw{PostgreSQL SQLite DuckDB MySQL MySQL::MariaDB MySQL::Percona MySQL::Community}) {
    my $module = "DBIx::QuickORM::Dialect::$dialect";
    my $file   = "$module.pm";
    $file =~ s{::}{/}g;

    SKIP: {
        skip 'DBD::DuckDB is required for the DuckDB dialect' if $dialect eq 'DuckDB' && !HAVE_DBD_DUCKDB;
        skip 'DBD::MariaDB or DBD::mysql is required for MySQL dialects'
            if $dialect =~ m/^MySQL/ && !HAVE_DBD_MYSQL;

        ok(lives { require $file }, "$module is available");
    }
}

# Acceptance contract: DBIx::QuickORM::Manual::Concepts / AFFINITY
is(
    [valid_affinities()],
    [qw{binary boolean numeric string}],
    'the documented affinity vocabulary is complete',
);

is(affinity_from_type('VARCHAR(255)'), 'string',  'VARCHAR has string affinity');
is(affinity_from_type('BIGINT'),       'numeric', 'BIGINT has numeric affinity');
is(affinity_from_type('BLOB'),         'binary',  'BLOB has binary affinity');
is(affinity_from_type('BOOLEAN'),      'boolean', 'BOOLEAN has boolean affinity');

done_testing;
