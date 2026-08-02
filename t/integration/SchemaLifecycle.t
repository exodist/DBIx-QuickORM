# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::PluginMixin ();
use DBIx::QuickORM::Row;
use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

{

    package Local::AtomicAutorow::Row;
    use DBIx::QuickORM::PluginMixin;

    inject clash => sub { 'mixin' };

    package Local::AtomicAutorowBase;
    use parent 'DBIx::QuickORM::Row';

    package Local::PendingSchemaAsync;

    sub done { 0 }
}

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/lifecycle.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('PRAGMA foreign_keys = ON');
    $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do(
        'CREATE TABLE posts (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id), body TEXT)',
    );
    $dbh->do('CREATE TABLE audit_log (id INTEGER PRIMARY KEY, event TEXT)');
    $dbh->do(q{INSERT INTO users (id, name) VALUES (1, 'Ada')});
    $dbh->do(q{INSERT INTO posts (id, user_id, body) VALUES (1, 1, 'hello')});
    $dbh->disconnect;
}

sub new_orm {
    my (%params) = @_;
    my $db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            my $dbh = DBI->connect(
                $dsn,
                '',
                '',
                {RaiseError => 1, PrintError => 0},
            );
            $dbh->do('PRAGMA foreign_keys = ON');
            return $dbh;
        },
    );
    return DBIx::QuickORM::ORM->new(
        db       => $db,
        schema   => $params{schema},
        autofill => $params{autofill} // DBIx::QuickORM::Schema::Autofill->new,
        (exists($params{only_tables})    ? (only_tables    => $params{only_tables})    : ()),
        (exists($params{autoload_links}) ? (autoload_links => $params{autoload_links}) : ()),
    );
}

sub names {
    my ($schema) = @_;
    return [sort map { $_->name } $schema->tables];
}

sub declared_link_schema {
    my $column = sub {
        my ($name, $order) = @_;
        return DBIx::QuickORM::Schema::Table::Column->new(
            name     => $name,
            db_name  => $name,
            order    => $order,
            affinity => 'string',
        );
    };
    return DBIx::QuickORM::Schema->new(
        tables => {
            member => DBIx::QuickORM::Schema::Table->new(
                name    => 'member',
                db_name => 'users',
                columns => {
                    id   => $column->('id',   1),
                    name => $column->('name', 2),
                },
                primary_key => ['id'],
            ),
            article => DBIx::QuickORM::Schema::Table->new(
                name    => 'article',
                db_name => 'posts',
                columns => {
                    id      => $column->('id',      1),
                    user_id => $column->('user_id', 2),
                    body    => $column->('body',    3),
                },
                primary_key => ['id'],
            ),
        },
        _links => [
            [
                [member  => ['id'],      'articles'],
                [article => ['user_id'], 'author'],
                'declared lifecycle relationship',
            ],
        ],
    );
}

sub declared_temp_link_schema {
    my $column = sub {
        my ($name, $order) = @_;
        return DBIx::QuickORM::Schema::Table::Column->new(
            name     => $name,
            db_name  => $name,
            order    => $order,
            affinity => 'string',
        );
    };
    return DBIx::QuickORM::Schema->new(
        tables => {
            users => DBIx::QuickORM::Schema::Table->new(
                name        => 'users',
                db_name     => 'users',
                columns     => {id => $column->('id', 1)},
                primary_key => ['id'],
            ),
            session_child => DBIx::QuickORM::Schema::Table->new(
                name    => 'session_child',
                db_name => 'declared_reconnect_temp',
                columns => {
                    id      => $column->('id',      1),
                    user_id => $column->('user_id', 2),
                },
                primary_key => ['id'],
                is_temp     => 1,
            ),
        },
        _links => [
            [
                [users         => ['id'],      'session_children'],
                [session_child => ['user_id'], 'user'],
                'declared temporary relationship',
            ],
        ],
    );
}

subtest explicit_growth => sub {
    my $con = new_orm(
        only_tables    => ['posts'],
        autoload_links => 0,
    )->connection;

    my $users = $con->load_tables('users');
    is($users->name,                                   'users',           'exact load returns the new source');
    is(names($con->schema),                            [qw/posts users/], 'exact load grows the visible schema');
    is(scalar(@{$con->schema->table('posts')->links}), 1,                 'loading completes the pending forward link');
    is(scalar(@{$con->schema->table('users')->links}), 1,                 'loading completes the pending mirror');
    is($con->load_tables('users'),                     undef,             'an already loaded exact source is an idempotent no-op');

    my $batch = new_orm(only_tables => [])->connection;
    my @batch = $batch->load_tables(qw/users posts/);
    is([map { $_->name } @batch], [qw/posts users/], 'multiple exact sources are introspected and installed as one batch');

    my @pattern = $con->load_tables(qr/^audit/);
    is([map { $_->name } @pattern], ['audit_log'], 'pattern growth uses the retained snapshot');

    $con->dbh->do('CREATE TABLE late_table (id INTEGER PRIMARY KEY, value TEXT)');
    $con->dbh->do('CREATE TEMP VIEW late_view AS SELECT id, value FROM late_table');
    is([$con->load_tables(qr/^late/)],        [],           'patterns do not discover post-snapshot relations');
    is($con->load_tables('late_table')->name, 'late_table', 'exact growth discovers a new permanent table');
    ok($con->load_tables('late_view')->is_view, 'exact growth discovers a new temporary view');

    $con->load_all;
    ok(!$con->schema->restricted, 'load_all clears restricted state after strict validation');
    is(names($con->schema), [qw/audit_log late_table late_view posts users/], 'load_all reaches eager-equivalent initial coverage plus explicit discoveries');

    my $renaming = DBIx::QuickORM::Schema::Autofill->new(
        hooks => {
            post_table => [
                sub {
                    my %hook = @_;
                    $hook{table}->{name} = 'events'
                        if $hook{table}->{db_name} eq 'audit_log';
                    return;
                },
            ],
        },
    );
    my $renamed = new_orm(
        autofill    => $renaming,
        only_tables => [],
    )->connection->load_tables('audit_log');
    is($renamed->name, 'events', 'exact loading locates a renamed introspection result by db_name');

    like(
        dies {
            DBIx::QuickORM::Schema->new(
                tables => {
                    first_users => DBIx::QuickORM::Schema::Table->new(
                        name    => 'first_users',
                        db_name => 'users',
                    ),
                    second_users => DBIx::QuickORM::Schema::Table->new(
                        name    => 'second_users',
                        db_name => 'users',
                    ),
                },
            );
        },
        qr/Tables 'first_users' and 'second_users' both map to database relation 'users'/,
        'a physical relation has only one ORM Table declaration',
    );

    my $unique_schema = DBIx::QuickORM::Schema->new(
        tables => {
            first_users => DBIx::QuickORM::Schema::Table->new(
                name    => 'first_users',
                db_name => 'users',
            ),
        },
    );
    like(
        dies {
            $unique_schema->add_table(
                second_users => DBIx::QuickORM::Schema::Table->new(
                    name    => 'second_users',
                    db_name => 'users',
                ),
            );
        },
        qr/Tables 'first_users' and 'second_users' both map to database relation 'users'/,
        'later Schema mutation preserves unique physical relation ownership',
    );

    my $aliased_keys = DBIx::QuickORM::Schema->new(
        tables => {
            first_key => DBIx::QuickORM::Schema::Table->new(
                name    => 'shared_internal_name',
                db_name => 'users',
            ),
        },
    );
    like(
        dies {
            $aliased_keys->add_table(
                second_key => DBIx::QuickORM::Schema::Table->new(
                    name    => 'shared_internal_name',
                    db_name => 'users',
                ),
            );
        },
        qr/Tables 'first_key' and 'second_key' both map to database relation 'users'/,
        'physical ownership is checked by Schema keys rather than Table names',
    );

    like(
        dies {
            DBIx::QuickORM::Schema->new(
                tables => {
                    0 => DBIx::QuickORM::Schema::Table->new(
                        name    => 'falsey_key',
                        db_name => 'users',
                    ),
                    second_key => DBIx::QuickORM::Schema::Table->new(
                        name    => 'second_key',
                        db_name => 'users',
                    ),
                },
            );
        },
        qr/Tables '0' and 'second_key' both map to database relation 'users'/,
        'a falsey Schema key cannot bypass physical relation ownership',
    );
};

subtest load_all_completion_is_strict => sub {
    my $missing = new_orm(only_tables => [])->connection;
    $missing->dbh->do('DROP TABLE audit_log');
    like(
        dies { $missing->load_all },
        qr/Unknown database relation.*audit_log/,
        'load_all reports a retained catalog relation which disappeared',
    );
    ok($missing->schema->restricted, 'failed completion retains the restricted catalog for retry');
    $missing->dbh->do('CREATE TABLE audit_log (id INTEGER PRIMARY KEY, event TEXT)');
    ok(lives { $missing->load_all },  'completion can be retried after the relation is restored');
    ok(!$missing->schema->restricted, 'successful retry completes the schema');

    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            events => DBIx::QuickORM::Schema::Table->new(
                name    => 'events',
                db_name => 'audit_log',
            ),
        },
    );
    my $autofill = DBIx::QuickORM::Schema::Autofill->new(
        skip => {table => {events => 1}},
    );
    my $skipped = new_orm(
        autofill    => $autofill,
        only_tables => [],
        schema      => $declared,
    )->connection;
    ok(lives { $skipped->load_all },             'load_all honors autoskip under a declared ORM table name');
    ok(!$skipped->schema->maybe_table('events'), 'the autoskipped declared alias remains absent');
    ok(!$skipped->schema->restricted,            'omitting the autoskipped alias still completes the schema');
};

subtest autorow_growth_is_atomic => sub {
    my $autofill = DBIx::QuickORM::Schema::Autofill->new;
    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            map {
                $_ => DBIx::QuickORM::Schema::Table->new(
                    name               => $_,
                    db_name            => $_,
                    row_class          => 'Local::AtomicAutorowBase',
                    row_class_autofill => $autofill,
                )
            } qw/atomic_load/
        },
    );
    my $con = new_orm(
        autofill    => $autofill,
        only_tables => [],
        schema      => $declared,
    )->connection;
    my $generated = Local::AtomicAutorowBase->P('+Local::AtomicAutorow');
    ok($generated->can('clash'), 'the generated descendant publishes the colliding method');

    $con->dbh->do('CREATE TEMP TABLE atomic_load (id INTEGER PRIMARY KEY, clash TEXT)');
    like(
        dies { $con->load_tables('atomic_load') },
        qr/Cannot install autorow column 'clash'/,
        'late loading rejects a generated-descendant autorow collision',
    );
    ok(!$con->schema->maybe_table('atomic_load'), 'failed autorow preflight installs no source');
    like(
        dies { $con->load_tables('atomic_load') },
        qr/Cannot install autorow column 'clash'/,
        'retry does not turn a prior partial installation into an idempotent success',
    );
    ok(!$con->schema->maybe_table('atomic_load'), 'failed retry still leaves the Schema unchanged');

};

subtest bounded_traversal_autoload => sub {
    my $con  = new_orm(only_tables => ['posts'])->connection;
    my $join = $con->handle('posts')->join('users');
    isa_ok($join, ['DBIx::QuickORM::Handle'], 'a direct traversal loads one known target');
    ok($con->schema->maybe_table('users'), 'the traversed target remains loaded');

    my $off = new_orm(
        only_tables    => ['posts'],
        autoload_links => 0,
    )->connection;
    like(
        dies { my $unused = $off->handle('posts')->join('users') },
        qr/Could not resolve link/,
        'the explicit opt-out preserves an unresolved traversal error',
    );
    ok(!$off->schema->maybe_table('users'), 'opt-out performs no schema growth');

    my $declared = new_orm(
        schema      => declared_link_schema(),
        only_tables => ['article'],
    )->connection;
    my $declared_join = $declared->handle('article')->join('member');
    isa_ok($declared_join, ['DBIx::QuickORM::Handle'], 'declared ORM naming still permits bounded traversal');
    ok($declared->schema->maybe_table('member'), 'declared traversal installs the catalog-known physical endpoint');
};

subtest unload_and_later_load => sub {
    my $con        = new_orm()->connection;
    my $old_source = $con->schema->table('users');
    my $old_handle = $con->handle('users');
    my $old_row    = $old_handle->by_id(1);

    $con->unload_tables('users');
    like(dies { $old_row->field('name') }, qr/source unloaded/, 'retained Row reports the unload reason');
    like(dies { $old_row->refresh },       qr/source unloaded/, 'retired Row refresh reports the structural retirement reason');
    like(dies { $old_row->delete },        qr/source unloaded/, 'retired Row delete reports the structural retirement reason');
    like(dies { $old_handle->first },      qr/source unloaded/, 'retained Handle cannot query a retired source');
    is(
        $con->_base_row_scope->_diagnostic_summary->{identity}->{sources},
        0,
        'structural unload releases the identity map source reference',
    );
    ok($con->schema->table_is_deferred('users'), 'the unloaded relation remains known');

    my $fresh = $con->load_tables('users');
    isnt($fresh, $old_source, 'a later exact load constructs a fresh source');
    is($con->handle('users')->by_id(1)->field('name'), 'Ada', 'fresh handles use the newly loaded source');
    is(scalar(@{$con->schema->table('posts')->links}), 1,     'fresh loading restores links removed with the source');

    my $atomic       = new_orm()->connection;
    my $atomic_users = $atomic->schema->table('users');
    like(
        dies { $atomic->unload_tables('users', 'not_there') },
        qr/not currently loaded/,
        'a bad later unload name rejects the complete batch',
    );
    ref_is($atomic->schema->table('users'), $atomic_users, 'failed batch unload leaves earlier sources installed');
    like(
        dies { $atomic->unload_tables('users', 'users') },
        qr/specified more than once/,
        'duplicate canonical unload names are rejected before mutation',
    );
    ref_is($atomic->schema->table('users'), $atomic_users, 'duplicate unload leaves the source installed');

    my $preflight       = new_orm()->connection;
    my $preflight_users = $preflight->schema->table('users');
    my $rebuild         = DBIx::QuickORM::Schema->can('_rebuild_links');
    my $calls           = 0;
    {
        no warnings 'redefine';
        local *DBIx::QuickORM::Schema::_rebuild_links = sub {
            my $schema = shift;
            $calls++;
            die "retirement preflight failed\n" if $calls == 2;
            return $rebuild->($schema, @_);
        };
        like(
            dies { $preflight->unload_tables('users') },
            qr/retirement preflight failed/,
            'retirement validation failure is reported before publication',
        );
    }
    ref_is(
        $preflight->schema->table('users'),
        $preflight_users,
        'retirement preflight failure leaves the live source installed',
    );
    ok(!defined($preflight_users->retired_reason), 'retirement preflight failure leaves the live source active');
};

subtest schema_key_survives_unload_and_reload => sub {
    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            0 => DBIx::QuickORM::Schema::Table->new(
                name    => 'internal_users',
                db_name => 'users',
            ),
        },
    );
    my $con = new_orm(
        schema         => $declared,
        only_tables    => ['0'],
        autoload_links => 0,
    )->connection;

    is($con->schema->table('0')->name, 'internal_users', 'the eager schema starts under its declared falsey key');
    $con->unload_tables('0');
    ok($con->schema->table_is_deferred('0'), 'unload retains the declaration under its original Schema key');

    my $fresh = $con->load_tables('0');
    is($fresh->name, 'internal_users', 'reload merges the pristine declaration into the fresh Table');
    ref_is($con->schema->table('0'), $fresh, 'reload reinstalls the Table under its original Schema key');
    is($con->schema->maybe_table('internal_users'), undef, 'reload does not substitute Table->name for the Schema key');
    ref_is($con->source('users'), $fresh, 'the physical spelling still resolves to the reloaded declaration');
};

subtest reconnect_cleanup => sub {
    my $con = new_orm()->connection;
    $con->dbh->do('CREATE TEMP TABLE reconnect_temp (id INTEGER PRIMARY KEY)');
    my $temp = $con->load_tables('reconnect_temp');
    ok($con->schema->maybe_table('reconnect_temp'), 'eager schemas can add a post-connect temporary table exactly');
    ok(!$con->schema->restricted,                   'additive exact discovery does not make an eager schema restricted');

    $con->reconnect;
    ok(!$con->schema->maybe_table('reconnect_temp'), 'reconnect removes connection-local discovered metadata');
    like(
        dies { $temp->source_db_moniker },
        qr/reconnect/,
        'the old connection-local source reports reconnect retirement',
    );
    ok($con->schema->maybe_table('users'), 'ordinary initial permanent metadata survives in-place reconnect');
    ok(!$con->schema->restricted,          'internal reconnect cleanup does not change an eager Schema to restricted');

    my $restricted = new_orm(only_tables => ['posts'])->connection;
    $restricted->load_tables('users');
    $restricted->unload_tables('users');
    $restricted->load_tables('users');
    $restricted->reconnect;
    ok($restricted->schema->maybe_table('users'), 'a loaded snapshot-known relation survives restricted reconnect');

    my $temp_db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            my $dbh = DBI->connect(
                $dsn,
                '',
                '',
                {RaiseError => 1, PrintError => 0},
            );
            $dbh->do('CREATE TEMP TABLE reconnect_callback_temp (id INTEGER PRIMARY KEY)');
            return $dbh;
        },
    );
    my $eager_temp = DBIx::QuickORM::ORM->new(
        db       => $temp_db,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    ok($eager_temp->schema->maybe_table('reconnect_callback_temp'),  'initial eager introspection sees a callback-created temporary table');
    ok(lives { $eager_temp->reconnect },                             'reconnect safely retires temporary metadata from an unrestricted schema');
    ok(!$eager_temp->schema->maybe_table('reconnect_callback_temp'), 'the old temporary source is no longer installed after reconnect');
    ok($eager_temp->load_tables('reconnect_callback_temp')->is_temp, 'the recreated temporary table can be loaded additively');

    my $linked_db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            my $dbh = DBI->connect(
                $dsn,
                '',
                '',
                {RaiseError => 1, PrintError => 0},
            );
            $dbh->do(
                'CREATE TEMP TABLE declared_reconnect_temp (id INTEGER PRIMARY KEY, user_id INTEGER)',
            );
            return $dbh;
        },
    );
    my $linked = DBIx::QuickORM::ORM->new(
        db       => $linked_db,
        schema   => declared_temp_link_schema(),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    my $linked_handle = $linked->handle('session_child');
    ok(lives { $linked->reconnect },                        'reconnect defers a declared relationship to a retired temporary source');
    ok(!$linked->schema->maybe_table('session_child'),      'reconnect removes the old temporary source metadata');
    ok($linked->schema->restricted,                         'a surviving declared relationship makes the missing endpoint explicitly deferred');
    ok($linked->schema->table_is_deferred('session_child'), 'the declared temporary endpoint remains known');
    like(dies { $linked_handle->first }, qr/reconnect/, 'the old Handle still reports source retirement');
    is(
        $linked->load_tables('session_child')->db_name,
        'declared_reconnect_temp',
        'the recreated temporary source is loaded explicitly through its declared name',
    );
};

subtest reconnect_cleanup_failure_is_quarantined => sub {
    my @dbhs;
    my $db = DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            my $dbh = DBI->connect(
                $dsn,
                '',
                '',
                {RaiseError => 1, PrintError => 0},
            );
            $dbh->do('CREATE TEMP TABLE reconnect_failure_temp (id INTEGER PRIMARY KEY)');
            push @dbhs => $dbh;
            return $dbh;
        },
    );
    my $con = DBIx::QuickORM::ORM->new(
        db       => $db,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    my $row = $con->handle('users')->by_id(1);
    ok($con->schema->maybe_table('reconnect_failure_temp'), 'initial schema includes the connection-local source');

    {
        no warnings 'redefine';
        local *DBIx::QuickORM::Schema::_rebuild_links = sub {
            die "reconnect retirement preflight failed\n";
        };
        like(
            dies { $con->reconnect },
            qr/reconnect retirement preflight failed/,
            'reconnect propagates schema-retirement preflight failure',
        );
    }

    ok(!$con->connected,     'failed reconnect cleanup releases the replacement primary handle');
    ok(!$dbhs[-1]->{Active}, 'the replacement DBH is inactive after cleanup failure');
    is($con->dialect, undef, 'failed reconnect cleanup removes the partially adopted dialect');
    like(
        dies { $con->dbh },
        qr/unavailable because reconnect failed.*reconnect retirement preflight failed/s,
        'failed reconnect cleanup quarantines the Connection with its primary error',
    );
    like(
        dies { $row->refresh },
        qr/unavailable because reconnect failed.*reconnect retirement preflight failed/s,
        'failed reconnect cleanup invalidates Rows from the old epoch',
    );

    ok(lives { $con->reconnect },                            'a later reconnect retries schema cleanup successfully');
    ok($con->dbh->ping,                                      'the recovered Connection has a usable DBH');
    ok(!$con->schema->maybe_table('reconnect_failure_temp'), 'successful retry retires the stale temporary source');
    ok($con->load_tables('reconnect_failure_temp')->is_temp, 'the replacement-session temporary source can be loaded');
};

subtest schema_growth_guards => sub {
    my $con = new_orm(only_tables => [])->connection;
    {
        local $con->{pid} = $$ + 1;
        like(
            dies { $con->load_tables('users') },
            qr/cannot be used across multiple processes/,
            'load_tables rejects an inherited Connection before introspection',
        );
        like(
            dies { $con->load_all },
            qr/cannot be used across multiple processes/,
            'load_all rejects an inherited Connection before introspection',
        );
    }

    {
        local $con->{in_async} = bless({}, 'Local::PendingSchemaAsync');
        like(
            dies { $con->load_tables('users') },
            qr/async query running/,
            'load_tables rejects schema introspection during an async query',
        );
        like(
            dies { $con->load_all },
            qr/async query running/,
            'load_all rejects schema introspection during an async query',
        );
    }

    $con->dbh->do('CREATE TEMP TABLE rollback_only_growth (id INTEGER PRIMARY KEY)');
    ok(
        lives {
            $con->txn(sub {
                my $txn = shift;
                $con->load_tables('rollback_only_growth');
                $con->_current_row_scope->doom('test structural retirement');
                $txn->rollback;
            });
        },
        'transaction rollback retires newly loaded metadata from a rollback-only RowScope',
    );
    ok(!$con->schema->maybe_table('rollback_only_growth'), 'rollback-only retirement removes the transaction-local source');
};

subtest retained_catalog_requires_current_existence => sub {
    my $setup = new_orm()->connection;
    $setup->dbh->do('CREATE TABLE doomed_catalog_entry (id INTEGER PRIMARY KEY)');

    my $con = new_orm(only_tables => [])->connection;
    $con->dbh->do('DROP TABLE doomed_catalog_entry');
    like(
        dies { $con->load_tables('doomed_catalog_entry') },
        qr/Unknown database relation/,
        'a retained catalog name is reconciled against current database existence',
    );
    ok(!$con->schema->maybe_table('doomed_catalog_entry'), 'a vanished retained relation cannot become a phantom source');
};

subtest transaction_local_loading => sub {
    my $con = new_orm(only_tables => [])->connection;
    my ($row, $handle);
    $con->txn(sub {
        $con->dbh->do('CREATE TEMP TABLE txn_temp (id INTEGER PRIMARY KEY, value TEXT)');
        $con->load_tables('txn_temp');
        $con->dbh->do(q{INSERT INTO txn_temp (id, value) VALUES (1, 'inside')});
        $handle = $con->handle('txn_temp');
        $row    = $handle->by_id(1);
        is($row->field('value'), 'inside', 'an exact transaction-local source is immediately usable');
    });
    ok(!$con->schema->maybe_table('txn_temp'), 'explicit transaction-local metadata unloads after commit');
    like(dies { $row->field('value') }, qr/transaction-local source/, 'retained transaction-local Row reports retirement');
    like(dies { $handle->first },       qr/transaction-local source/, 'retained transaction-local Handle reports retirement');

    my $linked_handle;
    ok(
        lives {
            $con->txn(sub {
                $con->dbh->do(
                    'CREATE TEMP TABLE txn_linked (id INTEGER PRIMARY KEY, user_id INTEGER REFERENCES users(id))',
                );
                $con->load_tables('txn_linked');
                $linked_handle = $con->handle('txn_linked');
            });
        },
        'committing a transaction-local source with a discovered relationship completes cleanly',
    );
    ok(!$con->schema->maybe_table('txn_linked'),      'committed transaction-local linked metadata is retired');
    ok($con->schema->restricted,                      'the surviving relationship moves the eager schema into explicit restricted state');
    ok($con->schema->table_is_deferred('txn_linked'), 'the committed relationship endpoint remains deferred');
    like(
        dies { $linked_handle->first },
        qr/transaction-local source/,
        'a Handle retained across linked-source retirement reports the retirement reason',
    );
    ok($con->load_tables('txn_linked'), 'the committed temporary source can be loaded again explicitly');

    $con->txn(sub {
        $con->dbh->do('CREATE TEMP TABLE nested_temp (id INTEGER PRIMARY KEY)');
        $con->txn(sub {
            $con->load_tables('nested_temp');
            ok($con->schema->maybe_table('nested_temp'), 'nested exact loading is immediately visible');
        });
        ok($con->schema->maybe_table('nested_temp'), 'savepoint commit promotes explicit ownership');
    });
    ok(!$con->schema->maybe_table('nested_temp'), 'outer completion unloads a promoted explicit source');

    my ($rolled_row, $rolled_handle);
    like(
        dies {
            $con->txn(sub {
                $con->dbh->do('CREATE TEMP TABLE rolled_temp (id INTEGER PRIMARY KEY, value TEXT)');
                $con->load_tables('rolled_temp');
                $con->dbh->do(q{INSERT INTO rolled_temp (id, value) VALUES (1, 'rolled')});
                $rolled_handle = $con->handle('rolled_temp');
                $rolled_row    = $rolled_handle->by_id(1);
                die "roll back explicit source\n";
            });
        },
        qr/roll back explicit source/,
        'the explicit transaction requests rollback',
    );
    ok(!$con->schema->maybe_table('rolled_temp'),       'outer rollback unloads an explicit transaction-local source');
    ok(!$con->schema->table_is_deferred('rolled_temp'), 'rollback does not retain a post-snapshot discovery fact');
    like(dies { $rolled_row->field('value') }, qr/rollback/, 'a retained Row reports rollback retirement');
    like(dies { $rolled_handle->first },       qr/rollback/, 'a retained Handle reports rollback retirement');

    $con->txn(sub {
        like(
            dies {
                $con->txn(sub {
                    $con->dbh->do('CREATE TEMP TABLE nested_rolled (id INTEGER PRIMARY KEY)');
                    $con->load_tables('nested_rolled');
                    die "roll back savepoint source\n";
                });
            },
            qr/roll back savepoint source/,
            'the nested transaction requests rollback',
        );
        ok(!$con->schema->maybe_table('nested_rolled'), 'savepoint rollback unloads its additive source immediately');
    });

    like(
        dies {
            $con->txn(sub {
                $con->dbh->do('CREATE TEMP TABLE unloaded_rolled (id INTEGER PRIMARY KEY)');
                $con->load_tables('unloaded_rolled');
                $con->unload_tables('unloaded_rolled');
                die "roll back unloaded source\n";
            });
        },
        qr/roll back unloaded source/,
        'an explicitly unloaded transaction-local source can still roll back',
    );
    ok(!$con->schema->maybe_table('unloaded_rolled'),       'rollback leaves an explicitly unloaded source absent');
    ok(!$con->schema->table_is_deferred('unloaded_rolled'), 'rollback removes unloaded-source discovery provenance');

    my $abandoned = new_orm(only_tables => [])->connection;
    my $root      = $abandoned->txn;
    $abandoned->dbh->do('CREATE TEMP TABLE abandoned_temp (id INTEGER PRIMARY KEY)');
    $abandoned->load_tables('abandoned_temp');
    my $child = $abandoned->txn;
    my @warnings;
    {
        local $SIG{__WARN__} = sub { push @warnings => @_ };
        undef $root;
        $child->rollback;
    }
    my @deferred = grep { m/Transaction started at .* fell out of scope and will be rolled back after its nested transaction finishes/s } @warnings;
    is(scalar(@deferred), 1, 'the abandoned outer boundary reports its deferred rollback once');
    like(
        $deferred[0],
        qr/Transaction started at .* fell out of scope and will be rolled back after its nested transaction finishes/s,
        'the abandoned outer boundary describes its deferred rollback',
    );
    ok(!$abandoned->schema->maybe_table('abandoned_temp'),       'unwinding an abandoned outer boundary retires its local source');
    ok(!$abandoned->schema->table_is_deferred('abandoned_temp'), 'abandoned rollback removes discovery provenance');
};

subtest transaction_traversal_policy => sub {
    my $commit = new_orm(only_tables => ['posts'])->connection;
    my ($commit_handle, $commit_row);
    $commit->txn(sub {
        my $unused = $commit->handle('posts')->join('users');
        $commit_handle = $commit->handle('users');
        $commit_row    = $commit_handle->by_id(1);
    });
    ok($commit->schema->maybe_table('users'), 'traversal-loaded metadata survives an outer commit');
    is($commit_row->field('name'), 'Ada', 'a Row obtained through committed traversal remains valid');
    ref_is(
        $commit_handle->by_id(1)->row_identity,
        $commit_row->row_identity,
        'a Handle obtained through committed traversal retains the same Row identity',
    );

    my $rollback = new_orm(only_tables => ['posts'])->connection;
    my ($rollback_handle, $rollback_row);
    like(
        dies {
            $rollback->txn(sub {
                my $unused = $rollback->handle('posts')->join('users');
                $rollback_handle = $rollback->handle('users');
                $rollback_row    = $rollback_handle->by_id(1);
                die "rollback requested\n";
            });
        },
        qr/rollback requested/,
        'the traversal transaction requests rollback',
    );
    ok(!$rollback->schema->maybe_table('users'), 'traversal-loaded metadata unloads after rollback');
    like(dies { $rollback_row->field('name') }, qr/rollback/, 'rolled-back traversal retires a retained Row');
    like(dies { $rollback_handle->first },      qr/rollback/, 'rolled-back traversal retires a retained Handle');

    my $nested_commit = new_orm(only_tables => ['posts'])->connection;
    $nested_commit->txn(sub {
        $nested_commit->txn(sub {
            my $unused = $nested_commit->handle('posts')->join('users');
        });
        ok($nested_commit->schema->maybe_table('users'), 'savepoint commit promotes traversal ownership');
    });
    ok($nested_commit->schema->maybe_table('users'), 'promoted traversal survives outer commit');

    my $nested_rollback = new_orm(only_tables => ['posts'])->connection;
    $nested_rollback->txn(sub {
        like(
            dies {
                $nested_rollback->txn(sub {
                    my $unused = $nested_rollback->handle('posts')->join('users');
                    die "roll back nested traversal\n";
                });
            },
            qr/roll back nested traversal/,
            'the nested traversal requests rollback',
        );
        ok(!$nested_rollback->schema->maybe_table('users'), 'savepoint rollback unloads traversal metadata');
    });

    my $explicit_first = new_orm(only_tables => ['posts'])->connection;
    $explicit_first->txn(sub {
        $explicit_first->load_tables('users');
        my $unused = $explicit_first->handle('posts')->join('users');
    });
    ok(
        !$explicit_first->schema->maybe_table('users'),
        'traversal does not change a source first introduced with explicit completion policy',
    );

    my $guards = new_orm(only_tables => ['posts'])->connection;
    $guards->txn(sub {
        like(
            dies { my @unused = $guards->load_tables(qr/^user/) },
            qr/Pattern-based.*cannot run/,
            'pattern growth is prohibited in a managed transaction',
        );
        like(dies { $guards->load_all }, qr/cannot run/, 'load_all is prohibited in a managed transaction');
        like(
            dies { $guards->unload_tables('posts') },
            qr/Cannot unload pre-existing/,
            'pre-existing metadata cannot be unloaded in a managed transaction',
        );
    });
};

done_testing;
