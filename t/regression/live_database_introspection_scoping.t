# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use File::Temp qw/tempdir/;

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
    my $selected_name = exists($params{selected_name}) ? $params{selected_name} : 'quickdb';

    db $params{db_key} => sub {
        dialect $params{dialect};
        db_name($params{asserted_name} // 'quickdb');
        on_connect($params{on_connect}) if $params{on_connect};
        connect sub {
            return $params{database}->connect(
                $selected_name,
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

sub _selection_hook {
    my ($sql, $purposes, $fork_marker) = @_;
    return sub {
        my ($dbh, $context) = @_;
        my ($selected) = $dbh->selectrow_array($sql);
        die "selection validation did not precede the $context->{purpose} hook\n"
            unless defined($selected) && $selected eq 'quickdb';
        push @$purposes => $context->{purpose};

        return unless $context->{purpose} eq 'fork' && defined $fork_marker;

        open(my $marker_fh, '>', $fork_marker)
            or die "Could not write fork selection-hook marker '$fork_marker': $!\n";
        print {$marker_fh} "fork:$selected\n"
            or die "Could not record fork selection-hook marker '$fork_marker': $!\n";
        close($marker_fh)
            or die "Could not close fork selection-hook marker '$fork_marker': $!\n";
        return;
    };
}

sub _exercise_public_and_reconnect_lifecycle {
    my ($connection, $table, $expected, $label, $fork_marker) = @_;

    my $aside = $connection->aside($table => (where => {id => 1}))->one;
    is($aside->field('name'), $expected, "$label public aside query uses the selected real database");

    my $fork = $connection->forked($table => (where => {id => 1}))->one;
    is($fork->field('name'), $expected, "$label public fork query uses the selected real database");
    my $marker;
    if (-e $fork_marker) {
        open(my $marker_fh, '<', $fork_marker)
            or die "Could not read fork selection-hook marker '$fork_marker': $!\n";
        $marker = <$marker_fh>;
        close($marker_fh)
            or die "Could not close fork selection-hook marker '$fork_marker': $!\n";
    }
    is($marker, "fork:quickdb\n", "$label child selection hook recorded fork only after observing the asserted database");

    $connection->reconnect;
    return;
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

    my @purposes;
    my $fork_marker = tempdir(CLEANUP => 1) . '/fork-selection-hook';
    my $connection  = _live_connection(
        database   => $database,
        dialect    => 'PostgreSQL',
        db_key     => 'live_scope_pg_db',
        orm_key    => 'live_scope_pg_orm',
        schema_key => 'live_scope_pg_schema',
        on_connect => _selection_hook('SELECT current_database()', \@purposes, $fork_marker),
    );
    _check_live_merge($connection, 'PostgreSQL');
    _exercise_public_and_reconnect_lifecycle($connection, 'artists', 'nirvana', 'PostgreSQL', $fork_marker);
    is(
        \@purposes,
        [qw/primary aside reconnect/],
        'PostgreSQL validates parent-observable primary, public aside, and reconnect selections before hooks; the public fork query completed through its child hook',
    );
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

    my @purposes;
    my $fork_marker = tempdir(CLEANUP => 1) . '/fork-selection-hook';
    my $connection  = _live_connection(
        database   => $database,
        dialect    => 'MySQL',
        db_key     => 'live_scope_mysql_db',
        orm_key    => 'live_scope_mysql_orm',
        schema_key => 'live_scope_mysql_schema',
        on_connect => _selection_hook('SELECT DATABASE()', \@purposes, $fork_marker),
    );
    _check_live_merge($connection, 'MySQL family');
    _exercise_public_and_reconnect_lifecycle($connection, 'artists', 'nirvana', 'MySQL family', $fork_marker);
    is(
        \@purposes,
        [qw/primary aside reconnect/],
        'MySQL validates parent-observable primary, public aside, and reconnect selections before hooks; the public fork query completed through its child hook',
    );
    $connection->disconnect;
};

subtest live_selected_database_mismatches => sub {
    my $postgres = HAVE_DBD_PG ? psql() : undef;
    if ($postgres) {
        my $cleanup = quiet_db_guard($postgres);
        my $hooks   = 0;
        like(
            dies {
                _live_connection(
                    database      => $postgres,
                    dialect       => 'PostgreSQL',
                    asserted_name => 'postgres',
                    selected_name => 'quickdb',
                    db_key        => 'mismatch_scope_pg_db',
                    orm_key       => 'mismatch_scope_pg_orm',
                    schema_key    => 'mismatch_scope_pg_schema',
                    on_connect    => sub { $hooks++ },
                );
            },
            qr/PostgreSQL selected database 'quickdb'.*asserted db_name 'postgres'/,
            'PostgreSQL rejects a selected database different from the assertion',
        );
        is($hooks, 0, 'the PostgreSQL mismatch croaks before application connect hooks');
    }
    else {
        note 'PostgreSQL mismatch leg skipped: DBD::Pg or a provisioned server is unavailable';
    }

    my $mysql = HAVE_DBD_MYSQL ? mysql() : undef;
    if ($mysql) {
        my $cleanup = quiet_db_guard($mysql);
        my $hooks   = 0;
        like(
            dies {
                _live_connection(
                    database      => $mysql,
                    dialect       => 'MySQL',
                    asserted_name => 'quickdb',
                    selected_name => 'mysql',
                    db_key        => 'mismatch_scope_mysql_db',
                    orm_key       => 'mismatch_scope_mysql_orm',
                    schema_key    => 'mismatch_scope_mysql_schema',
                    on_connect    => sub { $hooks++ },
                );
            },
            qr/MySQL selected database 'mysql'.*asserted db_name 'quickdb'.*set db_name to the spelling returned by DATABASE\(\)/,
            'MySQL rejects a selected database different from the assertion',
        );
        is($hooks, 0, 'the MySQL mismatch croaks before application connect hooks');
    }
    else {
        note 'MySQL mismatch leg skipped: a driver or provisioned server is unavailable';
    }

    skip_all 'No optional PostgreSQL or MySQL-family mismatch backend was available'
        unless $postgres || $mysql;
};

subtest live_mysql_no_selection_recovery => sub {
    skip_all 'DBD::mysql or DBD::MariaDB is required for MySQL selection recovery'
        unless HAVE_DBD_MYSQL;

    my $database = mysql() or skip_all 'Could not provision a MySQL-family database';
    my $cleanup  = quiet_db_guard($database);

    _install_live_schema(
        $database,
        [
            'CREATE TABLE selection_items (id INTEGER PRIMARY KEY, name VARCHAR(255))',
            q{INSERT INTO selection_items (id, name) VALUES (1, 'selected')},
        ],
    );

    my @purposes;
    my $fork_marker = tempdir(CLEANUP => 1) . '/fork-selection-hook';
    my $names       = ['quickdb', 'friendly_mysql'];
    my $connection  = DBIx::QuickORM->quick(
        dialect => 'MySQL',
        db_name => $names,
        connect => sub {
            return $database->connect(
                '',
                RaiseError => 1,
                PrintError => 0,
                AutoCommit => 1,
            );
        },
        on_connect => _selection_hook('SELECT DATABASE()', \@purposes, $fork_marker),
    );
    $names->[0] = 'changed_real';
    $names->[1] = 'changed_alias';

    is($connection->orm->db->db_name,                                         'quickdb',        'Quick copied the asserted real name before caller mutation');
    is($connection->orm->db->name,                                            'friendly_mysql', 'Quick copied the diagnostic alias before caller mutation');
    is($connection->handle('selection_items')->one({id => 1})->field('name'), 'selected',       'introspection and DML use the selected real database');

    my $public_aside = $connection->aside_dbh;
    is(
        scalar($public_aside->selectrow_array('SELECT DATABASE()')),
        'quickdb',
        'public aside_dbh selects and verifies the asserted real database',
    );
    $public_aside->disconnect;
    is(\@purposes, ['primary'], 'public aside_dbh database selection runs no application connect hooks');

    _exercise_public_and_reconnect_lifecycle($connection, 'selection_items', 'selected', 'Quick MySQL', $fork_marker);
    is(
        \@purposes,
        [qw/primary aside reconnect/],
        'parent-observable MySQL lifecycle hooks see the real database; the public fork query completed through its child hook',
    );
    $connection->disconnect;

    my $synthetic_hooks = 0;
    like(
        dies {
            DBIx::QuickORM->quick(
                dialect => 'MySQL',
                connect => sub {
                    return $database->connect(
                        '',
                        RaiseError => 1,
                        PrintError => 0,
                        AutoCommit => 1,
                    );
                },
                on_connect => sub { $synthetic_hooks++ },
            );
        },
        qr/no selected database and no asserted db_name/,
        'the synthetic Quick fallback cannot select a physical MySQL database',
    );
    is($synthetic_hooks, 0, 'the unasserted MySQL handle is rejected before hooks');

    my ($connects, $failed_aside, $aside_hooks) = (0, undef, 0);
    db live_scope_public_aside_db => sub {
        dialect 'MySQL';
        db_name 'quickdb';
        on_connect sub { $aside_hooks++ };
        connect sub {
            my $selected = $connects++ ? 'mysql' : 'quickdb';
            my $dbh      = $database->connect(
                $selected,
                RaiseError => 1,
                PrintError => 0,
                AutoCommit => 1,
            );
            $failed_aside = $dbh if $selected eq 'mysql';
            return $dbh;
        };
    };
    orm live_scope_public_aside_orm => sub {
        db 'live_scope_public_aside_db';
        autofill;
    };
    my $aside_connection = orm('live_scope_public_aside_orm')->connect;
    like(
        dies { $aside_connection->aside_dbh },
        qr/MySQL selected database 'mysql'.*asserted db_name 'quickdb'.*set db_name to the spelling returned by DATABASE\(\)/,
        'public aside_dbh rejects a different selected database',
    );
    is($aside_hooks, 1, 'a rejected public aside_dbh runs no application connect hook');
    ok(!$failed_aside->{Active}, 'a rejected public aside_dbh is disconnected before the error returns');
    $aside_connection->disconnect;
};

done_testing;
