# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';

use lib 't/lib';
use DBIx::QuickORM;
use DBIx::QuickORM::Test qw/mysql psql quiet_db_guard/;

use constant HAVE_DBD_PG => eval { require DBD::Pg; 1 };
use constant HAVE_DBD_MYSQL => eval { require DBD::mysql; 1 } || eval { require DBD::MariaDB; 1 };

{

    package Local::CatalogStatement;

    sub new {
        my ($class, $dbh, $sql) = @_;
        my @rows = $sql =~ m/current_schemas/ ? (['public']) : ();
        return bless {dbh => $dbh, sql => $sql, rows => \@rows}, $class;
    }

    sub execute {
        my $self = shift;
        push @{$self->{dbh}->{calls}} => {sql => $self->{sql}, binds => [@_]};
        return 1;
    }

    sub fetchrow_array {
        my $self = shift;
        return unless @{$self->{rows}};
        return @{shift @{$self->{rows}}};
    }

    sub fetchrow_hashref  { return }
    sub fetchall_arrayref { [] }
}

{

    package Local::CatalogHandle;

    sub new { bless {calls => []}, shift }

    sub prepare {
        my ($self, $sql) = @_;
        return Local::CatalogStatement->new($self, $sql);
    }

    sub selectall_arrayref {
        my ($self, $sql, $attrs, @binds) = @_;
        push @{$self->{calls}} => {sql => $sql, binds => \@binds};
        return [];
    }
}

subtest postgresql_catalog_queries => sub {
    skip_all 'DBD::Pg is required for the PostgreSQL catalog-query regression'
        unless HAVE_DBD_PG;

    require DBIx::QuickORM::Dialect::PostgreSQL;

    my $dbh     = Local::CatalogHandle->new;
    my $dialect = DBIx::QuickORM::Dialect::PostgreSQL->new(
        dbh     => $dbh,
        db_name => 'quickdb',
    );

    $dialect->table_catalog_from_db;
    $dialect->_fetch_all_columns(['public']);
    $dialect->_query_columns('artists', 'public');

    my @calls = grep { $_->{sql} =~ m/information_schema/ } @{$dbh->{calls}};
    is(scalar(@calls), 3, 'all three database-scoped PostgreSQL catalog queries ran');
    is(
        [map { $_->{binds} } @calls],
        [
            ['public'],
            ['public'],
            ['artists', 'public'],
        ],
        'PostgreSQL catalog binds retain only schema and table selection values',
    );

    for my $call (@calls) {
        like($call->{sql}, qr/table_catalog\s*=\s*current_database\(\)/, 'PostgreSQL catalog query asks the live connection for its database');
        unlike($call->{sql}, qr/table_catalog\s*=\s*\?/, 'PostgreSQL catalog query has no configured-name placeholder');
        ok(!grep { $_ eq 'quickdb' } @{$call->{binds}}, 'configured PostgreSQL db_name is not bound');
    }
};

subtest mysql_catalog_queries => sub {
    skip_all 'DBD::mysql or DBD::MariaDB is required for the MySQL catalog-query regression'
        unless HAVE_DBD_MYSQL;

    require DBIx::QuickORM::Dialect::MySQL;

    my $dbh     = Local::CatalogHandle->new;
    my $dialect = DBIx::QuickORM::Dialect::MySQL->new(
        dbh        => $dbh,
        db_name    => 'quickdb',
        db_vendor  => 'MariaDB',
        dbi_driver => 'DBD::MariaDB',
    );

    $dialect->table_catalog_from_db;
    $dialect->_all_triggers;
    $dialect->_fetch_all_columns;
    $dialect->_query_columns('artists');
    $dialect->_fetch_all_indexes;
    $dialect->_query_indexes('artists');
    $dialect->_fetch_all_keys;
    $dialect->_query_keys('artists');

    my @calls = grep { $_->{sql} =~ m/information_schema/i } @{$dbh->{calls}};
    is(scalar(@calls), 8, 'all eight database-scoped MySQL-family catalog queries ran');
    is(
        [map { $_->{binds} } @calls],
        [
            [],
            [],
            [],
            ['artists'],
            [],
            ['artists'],
            [],
            ['artists'],
        ],
        'MySQL-family catalog binds retain only single-table selection values',
    );

    for my $call (@calls) {
        like($call->{sql}, qr/(?:table|trigger)_schema\s*=\s*DATABASE\(\)/i, 'MySQL-family catalog query asks the live connection for its database');
        unlike($call->{sql}, qr/(?:table|trigger)_schema\s*=\s*\?/i, 'MySQL-family catalog query has no configured-name placeholder');
        ok(!grep { $_ eq 'quickdb' } @{$call->{binds}}, 'configured MySQL-family db_name is not bound');
    }
};

sub _live_connection {
    my (%params) = @_;

    db $params{db_key} => sub {
        dialect $params{dialect};
        db_name 'quickdb';
        connect sub {
            return $params{database}->connect(
                'quickdb',
                RaiseError => 1,
                PrintError => 0,
                AutoCommit => 1,
            );
        };
    };

    orm $params{orm_key} => sub {
        db $params{db_key};
        autofill;
        schema $params{schema_key} => sub {
            table artists => sub { };
        };
    };

    return orm($params{orm_key})->connect;
}

sub _install_live_schema {
    my ($database, $statements) = @_;

    my $dbh = $database->connect(
        'quickdb',
        RaiseError => 1,
        PrintError => 0,
        AutoCommit => 1,
    );
    $dbh->do($_) for @$statements;
    $dbh->disconnect;
}

sub _check_live_merge {
    my ($connection, $label) = @_;

    is($connection->dialect->db_name, 'quickdb', "$label test uses the asserted live database name");
    isnt($connection->orm->db->name, 'quickdb', "$label keeps the database's ORM alias separate from its real name");

    my $artists = $connection->schema->table('artists');
    is([sort $artists->column_names], [qw/id name/], "$label retained introspected columns under an empty declaration");
    is($artists->primary_key,         ['id'],        "$label retained the introspected primary key");

    my ($to_cds) = grep { $_->other_table eq 'cds' } @{$artists->links};
    ok($to_cds, "$label retained the introspected reverse link");

    my ($cds_index) = grep { $_->{name} eq 'cds_artist_idx' } @{$connection->schema->table('cds')->indexes};
    ok($cds_index, "$label retained introspected index metadata");

    $connection->handle('artists')->insert({id => 1, name => 'nirvana'});
    my $row = $connection->handle('artists')->one({id => 1});
    is($row->field('name'), 'nirvana', "$label round-tripped through the merged schema");
}

subtest live_postgresql_matching_name => sub {
    skip_all 'DBD::Pg is required for the live PostgreSQL regression'
        unless HAVE_DBD_PG;

    my $database = psql() or skip_all 'Could not provision a PostgreSQL database';
    my $cleanup  = quiet_db_guard($database);

    _install_live_schema(
        $database,
        [
            'CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT)',
            'CREATE TABLE cds (id INTEGER PRIMARY KEY, artist_id INTEGER REFERENCES artists(id))',
            'CREATE INDEX cds_artist_idx ON cds(artist_id)',
        ],
    );

    my $connection = _live_connection(
        database   => $database,
        dialect    => 'PostgreSQL',
        db_key     => 'live_scope_pg_db',
        orm_key    => 'live_scope_pg_orm',
        schema_key => 'live_scope_pg_schema',
    );
    _check_live_merge($connection, 'PostgreSQL');
    $connection->disconnect;
};

subtest live_mysql_family_matching_name => sub {
    skip_all 'DBD::mysql or DBD::MariaDB is required for the live MySQL-family regression'
        unless HAVE_DBD_MYSQL;

    my $database = mysql() or skip_all 'Could not provision a MySQL-family database';
    my $cleanup  = quiet_db_guard($database);

    _install_live_schema(
        $database,
        [
            'CREATE TABLE artists (id INTEGER PRIMARY KEY, name VARCHAR(255))',
            'CREATE TABLE cds (id INTEGER PRIMARY KEY, artist_id INTEGER, FOREIGN KEY (artist_id) REFERENCES artists(id))',
            'CREATE INDEX cds_artist_idx ON cds(artist_id)',
        ],
    );

    my $connection = _live_connection(
        database   => $database,
        dialect    => 'MySQL',
        db_key     => 'live_scope_mysql_db',
        orm_key    => 'live_scope_mysql_orm',
        schema_key => 'live_scope_mysql_schema',
    );
    _check_live_merge($connection, 'MySQL family');
    $connection->disconnect;
};

done_testing;
