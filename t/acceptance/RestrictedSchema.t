# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;
use DBIx::QuickORM::Util::TableSelector qw/normalize_table_selector/;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/restricted.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('PRAGMA foreign_keys = ON');
    $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do(
        'CREATE TABLE posts (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id), body TEXT)',
    );
    $dbh->do('CREATE TABLE audit_log (id INTEGER PRIMARY KEY, event TEXT)');
    $dbh->do('CREATE VIEW user_names AS SELECT id, name FROM users');
    $dbh->disconnect;
}

sub new_db {
    my (%params) = @_;
    return DBIx::QuickORM::DB->new(
        dialect => $params{dialect} // 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            my $dbh = DBI->connect(
                $dsn,
                '',
                '',
                {RaiseError => 1, PrintError => 0},
            );
            $dbh->do('PRAGMA foreign_keys = ON');
            $dbh->do('CREATE TEMP TABLE session_items (id INTEGER PRIMARY KEY, value TEXT)');
            $dbh->do('CREATE TEMP VIEW session_item_names AS SELECT id, value FROM session_items');
            return $dbh;
        },
    );
}

sub declared_schema {
    return DBIx::QuickORM::Schema->new(
        tables => {
            member => DBIx::QuickORM::Schema::Table->new(
                name    => 'member',
                db_name => 'users',
            ),
        },
    );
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
    my $member = DBIx::QuickORM::Schema::Table->new(
        name        => 'member',
        db_name     => 'users',
        columns     => {id => $column->('id', 1)},
        primary_key => ['id'],
    );
    my $article = DBIx::QuickORM::Schema::Table->new(
        name    => 'article',
        db_name => 'posts',
        columns => {
            id      => $column->('id',      1),
            user_id => $column->('user_id', 2),
        },
        primary_key => ['id'],
    );

    return DBIx::QuickORM::Schema->new(
        tables => {
            member  => $member,
            article => $article,
        },
        _links => [
            [
                [member  => ['id'],      'articles'],
                [article => ['user_id'], 'author'],
                'declared test relationship',
            ],
        ],
    );
}

sub new_orm {
    my (%params) = @_;
    return DBIx::QuickORM::ORM->new(
        db       => $params{db} // new_db(),
        schema   => $params{schema},
        autofill => $params{autofill} // DBIx::QuickORM::Schema::Autofill->new,
        (exists($params{only_tables})    ? (only_tables    => $params{only_tables})    : ()),
        (exists($params{autoload_links}) ? (autoload_links => $params{autoload_links}) : ()),
    );
}

sub table_names {
    my ($schema) = @_;
    return [sort map { $_->name } $schema->tables];
}

subtest normalization => sub {
    is(normalize_table_selector(undef), undef, 'sole undef is unrestricted');
    is(normalize_table_selector('*'),   undef, 'sole star is unrestricted');
    is(normalize_table_selector([]),    [],    'an empty list means no tables');
    is(normalize_table_selector('0'),   ['0'], 'a false-looking table name is retained');
    like(
        dies { normalize_table_selector(['users', '*']) },
        qr/cannot mix '\*'/,
        'star cannot be mixed with names',
    );
    like(
        dies { normalize_table_selector([['users']]) },
        qr/nonempty table names or qr\/\/ patterns/,
        'nested selector lists are rejected',
    );

    my $declared = declared_schema();
    ok(
        lives {
            DBIx::QuickORM::ORM->new(
                db          => new_db(),
                schema      => $declared,
                only_tables => undef,
            );
        },
        'unrestricted normalization happens before the autofill requirement',
    );
    like(
        dies {
            DBIx::QuickORM::ORM->new(
                db          => new_db(),
                schema      => $declared,
                only_tables => [],
            );
        },
        qr/only_tables.*requires an autofilled ORM/,
        'a real restriction requires autofill',
    );
};

subtest exact_alias_and_pending_links => sub {
    my $con = new_orm(
        schema      => declared_schema(),
        only_tables => ['posts'],
    )->connection;
    my $schema = $con->schema;

    ok($schema->restricted, 'schema records its restricted scope');
    is(table_names($schema), ['posts'], 'only the exact selected table is visible');
    ok($schema->table_is_deferred('member'), 'declared ORM spelling is known but deferred');
    ok($schema->table_is_deferred('users'),  'physical spelling reaches the same deferred table');
    like(
        dies { $schema->table('member') },
        qr/known but is not loaded.*load_tables/,
        'schema lookup distinguishes a known unloaded table',
    );
    like(
        dies { $con->handle('users') },
        qr/known but is not loaded.*load_tables/,
        'connection lookup preserves the restricted diagnostic',
    );
    like(
        dies { $con->handle('missing_table') },
        qr/missing_table is not a recognized handle-attribute or table name/,
        'a true typo retains the ordinary unknown-table diagnostic',
    );
    is($schema->table('posts')->links,    [], 'link to an unloaded endpoint remains invisible');
    is(scalar(@{$schema->pending_links}), 1,  'unresolved direct link is retained');
    is(
        scalar(@{$schema->pending_links_by_endpoint->{member}}),
        1,
        'pending-link endpoint index uses the canonical ORM spelling',
    );
    ok($schema->table_catalog->{users},              'physical catalog snapshot is retained');
    ok($schema->table_catalog->{user_names},         'views are represented in the snapshot');
    ok($schema->table_catalog->{session_items},      'temporary tables are represented in the snapshot');
    ok($schema->table_catalog->{session_item_names}, 'temporary views are represented in the snapshot');
};

subtest schema_key_is_the_declared_orm_name => sub {
    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            0 => DBIx::QuickORM::Schema::Table->new(
                name    => 'internal_users',
                db_name => 'users',
            ),
        },
    );
    my $con = new_orm(
        schema      => $declared,
        only_tables => ['0'],
    )->connection;
    my $schema = $con->schema;

    my $table = $schema->table('0');
    is($table->name,                           'internal_users', 'the Table object retains its independent name attribute');
    is($table->db_name,                        'users',          'the selected declaration retains its physical name');
    is($schema->maybe_table('internal_users'), undef,            'the Table name does not replace the authoritative Schema key');
    ref_is($con->source('users'), $table, 'the unique physical spelling resolves to the Schema-keyed declaration');
};

subtest patterns_views_and_temporary_relations => sub {
    my $by_orm = new_orm(
        schema      => declared_schema(),
        only_tables => [qr/^mem/],
    )->connection;
    is(table_names($by_orm->schema), ['member'], 'patterns match declared ORM names');

    my $by_physical = new_orm(
        schema      => declared_schema(),
        only_tables => [qr/^user/],
    )->connection;
    is(
        table_names($by_physical->schema),
        [qw/member user_names/],
        'patterns match the union of physical and declared spellings',
    );

    my $temporary = new_orm(
        only_tables => [qw/session_items session_item_names/],
    )->connection;
    is(
        table_names($temporary->schema),
        [qw/session_item_names session_items/],
        'temporary tables and views can be selected exactly',
    );
    ok($temporary->schema->table('session_items')->is_temp,      'temporary table retains its marker');
    ok($temporary->schema->table('session_item_names')->is_view, 'temporary view retains its source kind');

    my $none = new_orm(only_tables => [qr/^does_not_match/])->connection;
    is(table_names($none->schema), [], 'a zero-match pattern is valid');
};

subtest loaded_and_declared_link_boundaries => sub {
    my $both = new_orm(only_tables => [qw/posts users/])->connection;
    is(
        scalar(@{$both->schema->table('posts')->links}),
        1,
        'a direct link resolves normally when both restricted endpoints are loaded',
    );
    is(
        scalar(@{$both->schema->table('users')->links}),
        1,
        'restricted direct-link resolution still creates the mirror',
    );

    my $declared = new_orm(
        schema      => declared_link_schema(),
        only_tables => ['member'],
    )->connection;
    is(table_names($declared->schema),            ['member'], 'declared alias selects and merges its physical table');
    is($declared->schema->table('member')->links, [],         'declared link to an unloaded table is hidden');
    is(
        scalar(@{$declared->schema->pending_links_by_endpoint->{article}}),
        1,
        'declared concrete link is retained under the deferred ORM endpoint',
    );
};

subtest a_declaration_may_not_shadow_another_relation => sub {
    # A Schema key that is a different physical relation's name overwrites that
    # relation's own spelling, so every selector and lookup would resolve the
    # shadowed name to this declaration and the relation itself would never be
    # loadable. Eager introspection already rejects the configuration.
    my $crossed = sub {
        return DBIx::QuickORM::Schema->new(
            tables => {
                users => DBIx::QuickORM::Schema::Table->new(name => 'users', db_name => 'posts'),
            },
        );
    };

    # The eager path names whichever colliding relation it reaches first, so the
    # shared expectation stops before that name.
    my $shared     = qr/Cannot map declared table 'users' onto database table/;
    my $restricted = qr/Cannot map declared table 'users' onto database table 'posts'/;
    like(dies { new_orm(schema => $crossed->(), only_tables => ['users'])->connection },   $restricted, 'an exact restricted selection rejects the crossed spelling');
    like(dies { new_orm(schema => $crossed->(), only_tables => [qr/^user/])->connection }, $restricted, 'a pattern selection rejects it as well');
    like(dies { new_orm(schema => $crossed->(), only_tables => [])->connection },          $restricted, 'selecting no tables at all rejects it too');
    like(dies { new_orm(schema => $crossed->())->connection }, $shared, 'and the unrestricted path rejects the same configuration');

    ok(
        lives { new_orm(schema => declared_schema(), only_tables => ['member'])->connection },
        'a declaration renaming a relation under a name no other relation carries still loads',
    ) or note $@;
};

subtest misses_autoskip_and_constructor_overrides => sub {
    like(
        dies { new_orm(only_tables => [qw/not_here also_missing/])->connection },
        qr/Unknown table name.*'not_here'.*'also_missing'/,
        'all exact initial catalog misses are reported together',
    );

    my $autofill = DBIx::QuickORM::Schema::Autofill->new(
        skip => {table => {audit_log => 1}},
    );
    like(
        dies {
            new_orm(
                autofill    => $autofill,
                only_tables => ['audit_log'],
            )->connection;
        },
        qr/excluded by autoskip/,
        'an exact autoskipped table is rejected explicitly',
    );
    my $pattern = new_orm(
        autofill    => $autofill,
        only_tables => [qr/^audit/],
    )->connection;
    is(table_names($pattern->schema), [], 'a pattern silently respects autoskip');

    my $orm        = new_orm();
    my $restricted = $orm->connect(only_tables => ['audit_log']);
    is(table_names($restricted->schema), ['audit_log'], 'connect() can override the initial scope');
    is(
        scalar($orm->connection->schema->tables),
        6,
        'an independent connect() restriction does not mutate the ORM default',
    );

    my $quick = DBIx::QuickORM->quick(
        credentials    => {dsn => $dsn, attrs => {PrintError => 0}},
        only_tables    => ['users'],
        autoload_links => 0,
    );
    is(table_names($quick->schema), ['users'], 'quick() accepts only_tables');
    ok(!$quick->autoload_links, 'quick() accepts autoload_links');

    my $autoload_default = new_orm(only_tables => ['posts']);
    ok($autoload_default->connection->autoload_links, 'restricted connections enable bounded traversal by default');
    ok(
        !$autoload_default->connect(autoload_links => 0)->autoload_links,
        'connect() can override the traversal default without mutating the ORM',
    );
};

{

    package Local::Restricted::CountingDialect;
    use parent 'DBIx::QuickORM::Dialect::SQLite';
    $INC{'Local/Restricted/CountingDialect.pm'} = __FILE__;

    our $CATALOG_CALLS = 0;

    sub table_catalog_from_db {
        my $self = shift;
        $CATALOG_CALLS++;
        return $self->SUPER::table_catalog_from_db(@_);
    }
}

subtest one_catalog_and_filtered_construction => sub {
    my @built;
    my $autofill = DBIx::QuickORM::Schema::Autofill->new(
        hooks => {
            pre_table => [
                sub {
                    my %params = @_;
                    push @built => $params{table}->{db_name};
                    return;
                },
            ],
        },
    );
    local $Local::Restricted::CountingDialect::CATALOG_CALLS = 0;
    my $con = new_orm(
        db          => new_db(dialect => 'Local::Restricted::CountingDialect'),
        autofill    => $autofill,
        only_tables => ['posts'],
    )->connection;

    is($Local::Restricted::CountingDialect::CATALOG_CALLS, 1,         'restricted construction enumerates the catalog once');
    is(\@built,                                            ['posts'], 'filtering happens before Table construction and autofill hooks');
    is(table_names($con->schema),                          ['posts'], 'selected subset still builds normally');
};

{

    package Local::Restricted::DSL;
    use DBIx::QuickORM;

    db restricted => sub {
        dialect 'SQLite';
        dsn $dsn;
        db_name $file;
    };

    orm empty => sub {
        db 'restricted';
        autofill;
        no_tables;
        autoload_links 0;
    };
}

subtest dsl_contract => sub {
    my $empty = Local::Restricted::DSL->can('orm')->('empty')->connection;
    is(table_names($empty->schema), [], 'no_tables is the unambiguous empty DSL scope');
    ok(!$empty->autoload_links, 'autoload_links is available in the ORM DSL');
    like(
        dies { Local::Restricted::DSL->can('only_tables')->() },
        qr/requires at least one.*use no_tables/,
        'only_tables() without arguments points to no_tables()',
    );
    like(
        dies { Local::Restricted::DSL->can('no_tables')->('users') },
        qr/does not accept arguments/,
        'no_tables rejects arguments',
    );
};

done_testing;
