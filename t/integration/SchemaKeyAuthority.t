# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;
use IPC::Open3 qw/open3/;
use Symbol qw/gensym/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::DB;
use DBIx::QuickORM::Dialect::SQLite;
use DBIx::QuickORM::Link;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/schema_key_authority.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('PRAGMA foreign_keys = ON');
    $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do(
        'CREATE TABLE posts (id INTEGER PRIMARY KEY, user_id INTEGER NOT NULL REFERENCES users(id), body TEXT)',
    );
    $dbh->do('CREATE TABLE notes (id INTEGER PRIMARY KEY, note TEXT)');
    $dbh->do('CREATE TABLE tags (name TEXT PRIMARY KEY, label TEXT)');
    $dbh->disconnect;
}

sub new_db {
    my (%params) = @_;
    my $on_connect = $params{on_connect};
    return DBIx::QuickORM::DB->new(
        dialect => 'DBIx::QuickORM::Dialect::SQLite',
        db_name => $file,
        connect => sub {
            my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
            $dbh->do('PRAGMA foreign_keys = ON');
            $on_connect->($dbh) if $on_connect;
            return $dbh;
        },
    );
}

sub key_column {
    my ($name, $order) = @_;
    return DBIx::QuickORM::Schema::Table::Column->new(
        name     => $name,
        db_name  => $name,
        order    => $order,
        affinity => 'string',
    );
}

# A declared schema whose authoritative Schema key ('zeroish') differs from
# the Table object's own name ('internal_users'), over a relation that is a
# foreign-key target, plus a declared link from that key to posts.
sub divergent_link_schema {
    my $users = DBIx::QuickORM::Schema::Table->new(
        name        => 'internal_users',
        db_name     => 'users',
        columns     => {id => key_column('id', 1)},
        primary_key => ['id'],
    );
    my $posts = DBIx::QuickORM::Schema::Table->new(
        name    => 'posts',
        db_name => 'posts',
        columns => {
            id      => key_column('id',      1),
            user_id => key_column('user_id', 2),
        },
        primary_key => ['id'],
    );

    return DBIx::QuickORM::Schema->new(
        tables => {
            zeroish => $users,
            posts   => $posts,
        },
        _links => [
            [
                [zeroish => ['id'],      'articles'],
                [posts   => ['user_id'], 'author'],
                'declared divergent-key relationship',
            ],
        ],
    );
}

subtest link_collection_uses_schema_keys => sub {
    # Eager autofilled ORM plus a declared Schema whose key diverges from the
    # Table name, over a foreign-key target. Collecting link definitions from
    # the Table object's name used to confess "Cannot find table
    # 'internal_users'" during rebuild.
    my $con;
    ok(
        lives {
            $con = DBIx::QuickORM::ORM->new(
                db       => new_db(),
                schema   => divergent_link_schema(),
                autofill => DBIx::QuickORM::Schema::Autofill->new,
            )->connection;
        },
        'eager connection with a divergent Schema key and a declared link resolves',
    ) or return;

    my $schema = $con->schema;
    my $table  = $schema->table('zeroish');
    is($table->name, 'internal_users', 'Table object retains its independent name');

    my @links = @{$table->links};
    ok(@links >= 1, 'the declared link materialized on the divergent-key table');
    my ($link) = grep {
        grep { $_ eq 'articles' }
            @{$_->aliases}
    } @links;
    ok($link, 'the declared alias survives link rebuilding') or return;
    is($link->local_table, 'zeroish', 'link local endpoint is the authoritative Schema key');
    is($link->other_table, 'posts',   'link other endpoint is the authoritative Schema key');

    my $resolved = $schema->table('zeroish')->resolve_link(alias => 'articles');
    is($resolved->other_table, 'posts', 'resolve_link works through the Schema-key endpoints');
};

subtest autoload_finds_divergent_key_source => sub {
    # A restricted schema loading only the divergent-key declaration must be
    # able to autoload the pending link's other endpoint. Deriving the source
    # spelling from the Table object's name made the pending-link lookup miss
    # and autoload silently return nothing.
    my $con = DBIx::QuickORM::ORM->new(
        db             => new_db(),
        schema         => divergent_link_schema(),
        autofill       => DBIx::QuickORM::Schema::Autofill->new,
        only_tables    => ['zeroish'],
        autoload_links => 1,
    )->connection;
    my $schema = $con->schema;

    ok($schema->table_is_deferred('posts'), 'the link target starts deferred');

    my $source = $schema->table('zeroish');
    my $link;
    ok(
        lives { $link = $source->resolve_link(table => 'posts', connection => $con) },
        'resolving the pending link autoloads the known endpoint',
    ) or return;
    is($link->other_table, 'posts', 'the autoloaded link resolves to the Schema key');
    ok($schema->maybe_table('posts'), 'the endpoint is now loaded');
};

subtest reconnect_retires_by_schema_key => sub {
    # A declared temporary relation whose Schema key ('0') diverges from the
    # Table object's name. Reconnect retirement must identify the declaration
    # by its key: retiring under the Table name left the Schema holding key
    # '0' pointing at a retired source that load_tables('0') could not repair.
    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            0 => DBIx::QuickORM::Schema::Table->new(
                name    => 'internal_temp',
                db_name => 'temp_x',
                is_temp => 1,
            ),
        },
    );
    my $con = DBIx::QuickORM::ORM->new(
        db => new_db(
            on_connect => sub {
                my ($dbh) = @_;
                $dbh->do('CREATE TEMP TABLE temp_x (id INTEGER PRIMARY KEY, value TEXT)');
            },
        ),
        schema      => $declared,
        autofill    => DBIx::QuickORM::Schema::Autofill->new,
        only_tables => ['0'],
    )->connection;
    my $schema = $con->schema;

    my $before = $schema->table('0');
    is($before->name, 'internal_temp', 'divergent-key temporary declaration loaded');

    $con->reconnect;

    ok($before->retired_reason, 'the old source object is retired');
    like($before->retired_reason, qr/'0'/, 'the retirement reason names the Schema key');
    is($schema->maybe_table('0'), undef, 'the authoritative key is no longer loaded');
    ok($schema->table_is_deferred('0'), 'the authoritative key is reported deferred');
    is($schema->maybe_table('internal_temp'), undef, 'the Table name was not substituted as a Schema key');

    ok(lives { $con->load_tables('0') }, 'the recreated relation loads back under its key')
        or return;
    my $after = $schema->table('0');
    is($after->name, 'internal_temp', 'the reloaded declaration retains its independent name');
    ok(!$after->retired_reason, 'the reloaded source is live');
};

subtest volatile_free_tables_reports_schema_keys => sub {
    # The tags table has a TEXT primary key, so nothing about it is volatile.
    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            zeroish => DBIx::QuickORM::Schema::Table->new(
                name    => 'internal_tags',
                db_name => 'tags',
            ),
        },
    );
    my $con = DBIx::QuickORM::ORM->new(
        db          => new_db(),
        schema      => $declared,
        autofill    => DBIx::QuickORM::Schema::Autofill->new,
        only_tables => ['zeroish'],
    )->connection;
    my $schema = $con->schema;

    my @names = $schema->volatile_free_tables;
    ok((grep { $_ eq 'zeroish' } @names),                    'volatile_free_tables reports the authoritative Schema key');
    ok(!(grep { $_ eq 'internal_tags' } @names),             'volatile_free_tables does not report the Table name');
    ok((grep { $schema->maybe_table($_) } @names) == @names, 'every reported name feeds back into Schema lookup');
};

subtest falsey_keys_work_in_links => sub {
    ok(
        lives {
            DBIx::QuickORM::Link->new(
                local_table   => '0',
                local_columns => ['id'],
                other_table   => '0',
                other_columns => ['sibling_id'],
                unique        => 0,
            );
        },
        'falsey Schema keys are valid link endpoints',
    );

    my $declared = DBIx::QuickORM::Schema->new(
        tables => {
            0 => DBIx::QuickORM::Schema::Table->new(
                name        => 'internal_users',
                db_name     => 'users',
                columns     => {id => key_column('id', 1)},
                primary_key => ['id'],
            ),
            posts => DBIx::QuickORM::Schema::Table->new(
                name    => 'posts',
                db_name => 'posts',
                columns => {
                    id      => key_column('id',      1),
                    user_id => key_column('user_id', 2),
                },
                primary_key => ['id'],
            ),
        },
        _links => [
            [
                ['0'   => ['id'],      'articles'],
                [posts => ['user_id'], 'author'],
                'falsey-key relationship',
            ],
        ],
    );

    my $con = DBIx::QuickORM::ORM->new(
        db       => new_db(),
        schema   => $declared,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    my $schema = $con->schema;

    my $zero = $schema->table('0');
    ok(@{$zero->links} >= 1, 'the falsey-key table materialized its link');

    my $by_table = $zero->resolve_link(table => 'posts');
    is($by_table->local_table, '0', 'lookup by table works from a falsey-key source');

    my $posts   = $schema->table('posts');
    my $by_zero = $posts->resolve_link(table => '0');
    is($by_zero->other_table, '0', 'lookup by a falsey table key finds the link');
};

subtest join_addressing_uses_schema_keys => sub {
    my $declared = divergent_link_schema();
    my $con      = DBIx::QuickORM::ORM->new(
        db       => new_db(),
        schema   => $declared,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;
    my $schema = $con->schema;

    # Linked join whose link endpoints are Schema keys must resolve even when
    # the key differs from the Table object's name.
    my $handle;
    ok(
        lives { $handle = $con->handle('zeroish')->join('articles') },
        'a linked join from a divergent-key primary source resolves',
    ) or return;

    my $join = $handle->source;
    ref_is($join->from('zeroish'), $schema->table('zeroish'), 'join components resolve by the Schema key');
    like(
        dies { $join->from('internal_users') },
        qr/Unable to resolve 'internal_users'/,
        'the non-authoritative Table name is not a join component address',
    );

    # A cross join accepts a falsey Schema key as its table spelling.
    my $falsey_schema = DBIx::QuickORM::Schema->new(
        tables => {
            0 => DBIx::QuickORM::Schema::Table->new(
                name        => 'internal_users',
                db_name     => 'users',
                columns     => {id => key_column('id', 1)},
                primary_key => ['id'],
            ),
            posts => DBIx::QuickORM::Schema::Table->new(
                name    => 'posts',
                db_name => 'posts',
                columns => {
                    id      => key_column('id',      1),
                    user_id => key_column('user_id', 2),
                },
                primary_key => ['id'],
            ),
        },
    );
    my $falsey_con = DBIx::QuickORM::ORM->new(
        db       => new_db(),
        schema   => $falsey_schema,
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;

    my $cross;
    ok(
        lives { $cross = $falsey_con->handle('posts')->cross_join(table => '0') },
        'cross_join accepts a falsey Schema key',
    ) or return;
    ref_is(
        $cross->source->from('0'),
        $falsey_con->schema->table('0'),
        'the falsey key addresses its join component',
    );
};

subtest crossed_table_namespaces_are_rejected => sub {
    like(
        dies {
            DBIx::QuickORM::Schema->new(
                tables => {
                    alpha => DBIx::QuickORM::Schema::Table->new(
                        name    => 'alpha',
                        db_name => 'beta',
                    ),
                    beta => DBIx::QuickORM::Schema::Table->new(
                        name    => 'beta',
                        db_name => 'gamma',
                    ),
                },
            );
        },
        qr/ORM names and physical names of different tables may not cross/,
        'a Schema key equal to another declaration\'s physical name croaks',
    );

    ok(
        lives {
            DBIx::QuickORM::Schema->new(
                tables => {
                    alpha => DBIx::QuickORM::Schema::Table->new(
                        name    => 'alpha',
                        db_name => 'alpha',
                    ),
                    beta => DBIx::QuickORM::Schema::Table->new(
                        name    => 'other',
                        db_name => 'beta_things',
                    ),
                },
            );
        },
        'non-crossing declarations are unaffected',
    );
};

subtest raw_values_on_untyped_columns => sub {
    # A raw-value wrapper staged into an untyped column must reach the
    # database as the wrapped value. Classifying the wrapper as plain data
    # used to stringify the object into the column.
    my $con = DBIx::QuickORM->quick(
        connect => sub {
            my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
            return $dbh;
        },
    );

    my $row = $con->vivify(notes => {});
    $row->field(note => $row->RAW('hello raw'));
    $row->insert;

    my $check = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($stored) = $check->selectrow_array('SELECT note FROM notes WHERE id = ?', undef, $row->field('id'));
    is($stored, 'hello raw', 'an untyped column stores the raw value, not a stringified wrapper');

    # The explicit raw accessor with an already-wrapped value must not gain a
    # second wrapper either.
    my $row2 = $con->vivify(notes => {});
    $row2->raw_field(note => $row2->RAW('double wrapped'));
    $row2->insert;
    my ($stored2) = $check->selectrow_array('SELECT note FROM notes WHERE id = ?', undef, $row2->field('id'));
    is($stored2, 'double wrapped', 'raw_field with a wrapped value stores the plain value');

    $check->disconnect;
};

subtest iterator_class_p_loads_factory => sub {
    # Iterator->P() must work for a caller that loads only the Iterator
    # module, which is the documented way to name an application Iterator
    # base class.
    require DBIx::QuickORM::Iterator;
    my $libdir = $INC{'DBIx/QuickORM/Iterator.pm'};
    $libdir =~ s{DBIx/QuickORM/Iterator\.pm\z}{};

    my $err = gensym;
    my $pid = open3(
        undef, my $out,     $err,
        $^X,   "-I$libdir", '-e',
        'require DBIx::QuickORM::Iterator; my $class = DBIx::QuickORM::Iterator->P("No::Such::Plugin::Prefix")',
    );
    waitpid($pid, 0);
    my $stderr = do { local $/; <$err> // '' };

    unlike(
        $stderr,
        qr/Can't locate object method "compose"/,
        'P() does not fail from an unloaded factory',
    );
    like(
        $stderr,
        qr/No::Such::Plugin::Prefix/,
        'P() reaches the factory\'s own plugin diagnostic',
    );
};

subtest row_bound_guards_run_in_uniform_order => sub {
    # Process/async guards run before the Row-bound identity preflight for
    # every operation, so identical misuse yields identical diagnostics. A
    # quarantined connection must report its quarantine for delete() exactly
    # as it does for update(), not the identity preflight.
    my $attempt = 0;
    my $con     = DBIx::QuickORM::ORM->new(
        db => DBIx::QuickORM::DB->new(
            dialect => 'DBIx::QuickORM::Dialect::SQLite',
            db_name => $file,
            connect => sub {
                $attempt++;
                die "refusing to reconnect\n" if $attempt > 1;
                my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
                return $dbh;
            },
        ),
        autofill => DBIx::QuickORM::Schema::Autofill->new,
    )->connection;

    my $stored   = $con->insert(notes => {note => 'stored'});
    my $detached = $stored->snapshot;
    my $handle   = $con->handle('notes')->row($detached);

    my $reconnect_error = dies { $con->reconnect };
    like($reconnect_error, qr/refusing to reconnect/, 'reconnect failure quarantines the connection');

    my $update_error = dies { $handle->update({note => 'x'}) };
    my $delete_error = dies { $handle->delete };
    like($update_error, qr/refusing to reconnect/, 'update reports the quarantine, not the identity preflight');
    like($delete_error, qr/refusing to reconnect/, 'delete reports the quarantine, not the identity preflight');
};

done_testing;
