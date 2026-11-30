# Test origin: AI
use Test2::V0;
use lib 't/lib';

use Config;
use POSIX();
use DateTime;
use DBIx::QuickORM;
use DBIx::QuickORM::Test;

my $FILE = __FILE__;

do_for_all_dbs {
    my ($db, $set) = @_;
    my $family = $set->{family};
    my $mysql  = $family =~ m/^(?:MySQL|MariaDB)$/;

    my $dbh = $db->connect;
    $dbh->do("CREATE TABLE users (id INTEGER NOT NULL PRIMARY KEY, name VARCHAR(20))");
    $dbh->do("INSERT INTO users (id, name) VALUES (1, 'bob')");

    my $orm        = DBIx::QuickORM->new(dbh => $dbh, row_class => undef);
    my $conn       = $orm->connection;
    my $dialect    = $conn->dialect;
    my $savepoints = $dialect->supports_savepoints;
    my $identity   = !($family eq 'PostgreSQL' && $dialect->server_version < 100000);

    # Whether the database itself has the table, read on the ORM's own session. Outside a transaction only: a
    # failing statement inside one marks it failed.
    my $in_db = sub {
        my $q = $dialect->quote_identifier($_[0]);
        eval { $dbh->selectall_arrayref("SELECT * FROM $q"); 1 } ? 1 : 0;
    };

    my $simple = sub {
        my ($name) = @_;
        $orm->temp_table(sub { $_[0]->add_field(id => db_type => 'integer', primary_key => 1)->add_field(n => db_type => 'integer') }, $name ? (name => $name) : ());
    };

    subtest forms => sub {
        my $t = $simple->();
        isa_ok($t, ['DBIx::QuickORM::Source::Table::Temp'], "A block builds the table and returns it");
        like($t->name, qr/^qorm_tmp_\d+_[0-9a-f]{8}\z/, "with a made-up name");
        is($t->kind, 'table', "a table");
        ok($orm->db_map->table($t->name)->{temp}, "It is in the map, marked temporary");
        is($orm->db_map->pk($t->name), ['id'], "with the primary key the database reports");

        my $builder = $orm->temp_table(name => 'chained');
        isa_ok($builder, ['DBIx::QuickORM::SchemaBuilder::Table::Temp'], "Without a block the builder is returned");
        my $c = $builder->add_field(id => db_type => 'integer', primary_key => 1)->build;
        is($c->name, 'chained', "and build() creates it under the given name");
        like(dies { $builder->build },                                qr/was built already/,                            "A builder builds once");
        like(dies { $builder->add_field(x => db_type => 'integer') }, qr/cannot change a table that was built already/, "and cannot change after");
        like(
            dies {
                $orm->temp_table(sub { $_[0]->add_field(id => db_type => 'integer') }, name => 'users')
            },
            qr/'users' is already a table or view in the database map/,
            "A name in the map croaks"
        );

        my $q   = $dialect->quote_identifier('from_sql');
        my $raw = $orm->temp_table(\"CREATE TEMPORARY TABLE $q (id INTEGER NOT NULL PRIMARY KEY, label VARCHAR(10))", name => 'from_sql');
        is([sort keys %{$orm->db_map->table('from_sql')->{fields}}], ['id', 'label'], "SQL creates it, and the database reports its fields");
        ok($raw->handle->insert({id => 1, label => 'x'}), "and it takes rows");

        is([$orm->temp_tables],         [sort $t->name, 'chained', 'from_sql'], "temp_tables lists them");
        is($orm->temp('chained')->name, 'chained',                              "temp() gives one back by name");
        like(dies { $orm->temp('users') }, qr/'users' is not a temporary table or view of the current connection/, "but not a scanned table");

        my $rc = $orm->temp_table(sub { $_[0]->add_field(id => db_type => 'integer', primary_key => 1)->row_class('DBIx::QuickORM::Row') });
        isa_ok($rc->handle->insert({id => 1}), ['DBIx::QuickORM::Row'], "row_class() gives the table its row class");
        $rc->drop;

        $_->drop for $t, $c, $raw;
        is([$orm->temp_tables], [], "Dropped, they are gone");
    };

    subtest rows_and_types => sub {
        my $t = $orm->temp_table(sub {
            my $t = shift;
            $t->add_field(id      => orm_type => 'UUID', primary_key => 1);
            $t->add_field(prefs   => orm_type => 'JSON');
            $t->add_field(at      => orm_type => 'DateTime');
            $t->add_field(code    => db_type  => {postgresql => 'text', mysql => 'varchar(20)', sqlite => 'text', duckdb => 'varchar'}, unique => 1);
            $t->add_field(user_id => db_type  => 'integer', references => {users => 'id'});
            $t->add_index('user_id');
        });
        my $map = $orm->db_map->table($t->name);
        is({map { $_ => $map->{fields}->{$_}->{orm_type} } qw/id prefs at/}, {id => 'DBIx::QuickORM::Type::UUID', prefs => 'DBIx::QuickORM::Type::JSON', at => 'DBIx::QuickORM::Type::DateTime'}, "Each type gives the column type for $family");
        is($map->{unique},                                                   [['code']],                                                                                                          "A unique field is a unique key");
        is($map->{fk},                                                       {users => [{user_id => 'id'}]},                                                                                      "references adds a foreign key to the map");

        my $id  = '0190a6e8-1d2c-7c3b-9f00-123456789abc';
        my $row = $t->handle->insert({id => $id, prefs => {a => [1]}, at => DateTime->new(year => 2024, month => 1, day => 2, time_zone => 'UTC'), code => 'c1', user_id => 1});
        $orm->clear_cache;
        my $row_class = 'DBIx::QuickORM::Row';
        my $got       = $orm->find($t->name => $id, row_class => $row_class);
        is($got->field('id'),    $id,        "A typed key round-trips");
        is($got->field('prefs'), {a => [1]}, "and so do other typed fields");
        ok($orm->is_canon($t->name => $got), "Its rows are canonical");
        is($got->follow_fk('users')->only->{name}, 'bob', "The map-only foreign key can be followed");

        $got->update({code => 'c2'});
        is($orm->find($t->name => $id, cache => 0, row_class => $row_class)->field('code'), 'c2', "Rows update");
        ok($got->delete, "and delete");

        like(
            dies {
                $orm->temp_table(sub { $_[0]->add_field(x => db_type => {mariadb => 'int'}) })
            },
            qr/The field 'x' has no column type for/,
            "A hash without this database's key croaks"
        ) unless $family eq 'MariaDB';
        $t->drop;
    };

    subtest mariadb_reads_mysql => sub {
        skip_all "MariaDB only" unless $family eq 'MariaDB';
        my $t = $orm->temp_table(sub { $_[0]->add_field(x => db_type => {mysql => 'smallint'}) });
        is($orm->db_map->field($t->name, 'x')->{type}, 'smallint', "MariaDB uses a field's mysql column type when it has no mariadb one");
        $t->drop;
    };

    subtest identity => sub {
        skip_all "identity columns need PostgreSQL 10" unless $identity;
        my $t   = $orm->temp_table(sub { $_[0]->add_field(id => db_type => 'integer', primary_key => 1, identity => 1)->add_field(n => db_type => 'integer') });
        my $row = $t->handle->insert({n => 5});
        ok($row->{id},                                      "The database numbers an identity column");
        ok($orm->db_map->field($t->name, 'id')->{db_fills}, "and the map knows it fills it");
        $t->drop;
    };

    subtest transactions => sub {
        my $t;
        is(
            dies {
                $orm->txn(sub { $t = $simple->('rolled'); die "undo\n" })
            },
            "undo\n",
            "A block that throws rolls back"
        );
        ok(!$orm->db_map->table('rolled'), "A table created in a transaction that rolls back leaves the map");
        ok(!$in_db->('rolled'),            "and the database, on $family too");
        like(dies { $t->handle },             qr/The temporary table 'rolled' no longer exists: rolled back/,                                                   "Its object says why");
        like(dies { $orm->handle('rolled') }, qr/The table 'rolled' is not in the database map \(it was a temporary table or view, which ended: rolled back\)/, "So does a handle");
        ok(lives { $simple->('rolled')->drop }, "The name can be used again");

        $orm->txn(sub { $t = $simple->('kept') });
        ok($t->is_live && $in_db->('kept'), "A table created in a committed transaction stays");

        $orm->txn(sub { $t->handle->insert({id => 1, n => 1}) });
        my $txn = $orm->txn;
        $t->drop;
        ok(!$orm->db_map->table('kept'), "Dropped in a transaction, it leaves the map at once");
        like(dies { $simple->('kept') }, qr/The temporary table 'kept' was dropped in a transaction still open/, "and its name cannot be reused until the transaction ends");
        $txn->rollback;
        ok($t->is_live, "A rollback brings it back");
        is([map { $_->{id} } $t->handle->all], [1], "with its rows");

        $orm->txn(sub { $t->drop });
        ok(!$t->is_live && !$in_db->('kept'), "Dropped in a committed transaction, it is gone");
        like(dies { $t->drop }, qr/no longer exists: dropped/, "and cannot be dropped again");
    };

    subtest savepoints => sub {
        skip_all "the backend has no savepoints" unless $savepoints;
        my $outer = $orm->txn;
        my $keep  = $simple->('outer_t');
        my $sp    = $orm->txn;
        my $gone  = $simple->('inner_t');
        $keep->drop;
        $sp->rollback;
        ok(!$gone->is_live, "A savepoint rollback ends what it created");
        ok($keep->is_live,  "and undoes what it dropped");

        $sp = $orm->txn;
        $keep->drop;
        $sp->commit;
        ok(!$keep->is_live, "A savepoint commit keeps its drop");
        $outer->rollback;
        ok(!$keep->is_live,                              "until the outer rollback ends the table that was created inside it");
        ok(!$in_db->('inner_t') && !$in_db->('outer_t'), "Neither is left in the database");
    };

    subtest name_reuse => sub {
        my $a = $orm->temp_table(sub { $_[0]->add_field(id => db_type => 'integer', primary_key => 1)->add_field(n => db_type => 'integer') }, name => 'again');
        $a->handle->insert({id => 1, n => 1});
        $a->drop;
        my $b = $orm->temp_table(sub { $_[0]->add_field(key => db_type => 'integer', primary_key => 1)->add_field(label => db_type => 'varchar(10)') }, name => 'again');
        $b->handle->insert({key => 2, label => 'x'});
        is($orm->find(again => 2, cache => 0), {key => 2, label => 'x'}, "A name reused for another table gets its own statements and fields");
        ok(!$a->is_live, "The first table's object stays gone though its name is in use");
        like(dies { $a->drop }, qr/no longer exists: it was replaced by another temporary table or view of the same name/, "so it cannot drop the new one");
        ok($b->is_live, "which is still there");
        $b->drop;
    };

    subtest from_a_query => sub {
        $dbh->do("INSERT INTO users (id, name) VALUES (2, 'ann'), (3, 'cy')") unless $orm->find(users => 2);
        my $t = $orm->temp_table($orm->handle('users')->where({id => {'>' => 1}}), pk => ['id']);
        is([map { $_->{name} } $t->handle->order_by('id')->all], ['ann', 'cy'], "A handle's rows fill a table made from its query");
        is($orm->db_map->pk($t->name),                           ['id'],        "pk declares the key the database did not copy");
        ok($orm->is_canon($t->name => $orm->find($t->name => 2)), "so its rows are cached");

        my $b = $orm->temp_table(\["SELECT id, name FROM users WHERE name = ?", 'cy'], name => 'only_cy');
        is([map { $_->{id} } $b->handle->all], [3],   "A SELECT with binds does too, its binds bound");
        is($orm->db_map->pk('only_cy'),        undef, "and without pk the table has no key");

        my $rc = $orm->temp_table($orm->handle('users')->row_class('DBIx::QuickORM::Row'));
        isa_ok($rc->handle->first, ['DBIx::QuickORM::Row'], "A row class the handle set becomes the table's");

        like(dies { $orm->temp_table($orm->handle('users')->forked) }, qr/cannot use a handle with the forked mode; call ->sync/, "A background mode croaks")
            if $orm->handle('users')->can_forked;
        ok(lives { $orm->temp_table($orm->handle('users')->maybe_async->sync)->drop }, "sync clears it");
        is($orm->handle('users')->async->sync->mode, undef, "sync gives a handle with no background mode") if $orm->handle('users')->can_async;

        $_->drop for $t, $b, $rc;
    };

    subtest fill => sub {
        my $t = $orm->temp_table(sub {
            my $t = shift;
            $t->add_field(id   => db_type => 'integer', primary_key => 1);
            $t->add_field(name => db_type => 'varchar(20)');
            $t->fill($orm->handle('users')->fields(['id', 'name'])->where({id => 1}));
        });
        is($orm->find($t->name => 1, cache => 0), {id => 1, name => 'bob'}, "fill() fills a declared table from a handle, keeping its key");
        $t->drop;

        my $b = $orm->temp_table(sub { $_[0]->add_field(n => db_type => 'integer')->fill(\["SELECT id FROM users WHERE id = ?", 1]) });
        is([map { $_->{n} } $b->handle->all], [1], "or from a SELECT with binds");
        $b->drop;
    };

    subtest handle_kept => sub {
        my $h = $orm->handle('users')->where({id => 1});
        my $t = $h->temp_table(name => 'kept_h', pk => ['id']);
        ref_is($h->temp_table, $t, "Without arguments the handle gives back the table it keeps");
        like(dies { $h->temp_table(name => 'other') },                 qr/already keeps the temporary table 'kept_h', which still exists/, "Arguments croak while it exists");
        like(dies { $h->temp_table(rebuild => 1) },                    qr/the temporary table 'kept_h' still exists/,                      "and so does rebuild");
        like(dies { $orm->handle('users')->temp_table(rebuild => 1) }, qr/this handle has no temporary table to rebuild/,                  "rebuild needs a kept table");
        like(dies { $h->temp_table(rebuild => 1, name => 'x') },       qr/takes no 'name' or 'pk'/,                                        "and takes no other options");

        my $clone = $h->order_by('id');
        isnt($clone->temp_table->name, 'kept_h', "A clone builds its own");
        $clone->temp_table->drop;
        $h->clear;
        ref_is($h->temp_table, $t, "clear leaves the kept table");

        $t->drop;
        ref_is($h->temp_table, $t, "Once it is gone, the handle still gives back the same object");
        like(dies { $h->temp_table->handle }, qr/no longer exists: dropped\. For a new one, call temp_table\(rebuild => 1\) on its handle/, "whose errors say how to get a new one");
        my $again = $h->temp_table->is_live ? $h->temp_table : $h->temp_table(rebuild => 1);
        ok($again != $t && $again->is_live, "rebuild makes a new one");
        is([$again->name, $orm->db_map->pk('kept_h')], ['kept_h', ['id']], "with the first call's name and pk");
        $again->drop;

        my $fresh = $h->temp_table(name => 'kept_h2');
        is($fresh->name, 'kept_h2', "Arguments are allowed once the kept table is gone");
        ref_is($h->temp_table, $fresh, "and the new table is kept");
        $fresh->drop;
    };

    subtest options => sub {
        like(dies { $orm->temp_table('positional') },                            qr/takes a name as name => \$name/,         "The name is a named option");
        like(dies { $orm->temp_table(name => undef) },                           qr/'name' must be a non-empty string/,      "and must be a string");
        like(dies { $orm->temp_table(\"CREATE TEMPORARY TABLE x (a INTEGER)") }, qr/needs the 'name' the statement creates/, "CREATE SQL needs its name");
        like(
            dies {
                $orm->temp_table(sub { $_[0]->add_field(a => db_type => 'integer') }, pk => ['a'])
            },
            qr/takes 'pk' only with a handle or a SELECT/,
            "A builder declares its own key"
        );
        like(dies { $orm->temp_table(nope => 1, name => 'x') }, qr/got unknown option\(s\): nope/, "Unknown options croak");
    };

    subtest stale_handles => sub {
        my $t = $simple->('stale');
        my $h = $t->handle;
        my $j = $orm->handle('users')->join($t->name, via => {id => 'id'});
        $t->drop;
        like(dies { $h->all }, qr/The temporary table 'stale' no longer exists: dropped/, "A handle made before its table ended croaks clearly");
        like(dies { $j->all }, qr/The temporary table or view 'stale' this join was made for no longer exists/,   "and so does a join");

        my $new = $simple->('stale');
        like(dies { $h->all }, qr/The temporary table 'stale' no longer exists: it was replaced by another temporary table or view of the same name/, "It never reads a newer table that took the name");
        ok(lives { $new->handle->all }, "while a new handle reads the new one");
        $new->drop;
    };

    subtest index_types => sub {
        my $build = sub {
            $orm->temp_table(sub { $_[0]->add_field(n => db_type => 'integer')->add_index(['n'], using => 'btree') });
        };
        if ($family =~ m/^(?:PostgreSQL|MySQL|MariaDB)$/) {
            ok(lives { $build->()->drop }, "using picks the index type on $family") or diag $@;
        }
        else {
            like(dies { $build->() }, qr/dialect has no index types, so add_index\(\) cannot take 'using'/, "$family has no index types");
        }
    };

    subtest fill_by_name => sub {
        my $t = $orm->temp_table(sub {
            my $t = shift;
            $t->add_field(name => db_type => 'varchar(20)');
            $t->add_field(id   => db_type => 'integer', primary_key => 1);
            $t->fill($orm->handle('users')->fields(['id', 'name'])->where({id => 1}));
        });
        is($orm->find($t->name => 1, cache => 0), {id => 1, name => 'bob'}, "A handle's fill matches columns by name, whatever their order");
        $t->drop;

        like(
            dies {
                $orm->temp_table(sub { $_[0]->add_field(name => db_type => 'varchar(20)')->fill($orm->handle('users')->fields(['name'])) })
            },
            qr/fill\(\): the handle selects 'id', which the temporary table does not have/,
            "A selected field the table lacks croaks, the key included"
        );
        like(
            dies {
                $orm->temp_table(sub { $_[0]->add_field(id => db_type => 'integer')->fill($orm->handle('users')->join('users', as => 'u2', via => {id => 'id'})) })
            },
            qr/fill\(\) cannot name a join's columns/,
            "A join croaks"
        );
    };

    subtest second_connection => sub {
        skip_all "no second connection reaches this database" unless $dialect->supports_second_connection($dbh);
        my $other = DBIx::QuickORM->new(connect => sub { $db->connect }, row_class => undef);
        my $t     = $other->temp_table(sub { $_[0]->add_field(id => db_type => 'integer', primary_key => 1) });
        like(dies { $t->handle->forked }, qr/exists only on this connection, so the second connection forked\(\) needs cannot read it/, "A forked query cannot read a temporary table");

        skip_all "fork is emulated with threads on Windows" if $Config{d_pseudofork};
        my $pid = fork // die "Could not fork: $!";
        unless ($pid) {
            my $ok = !$other->db_map->table($t->name) && !eval { $t->handle; 1 } && $@ =~ m/connection the ORM has since replaced/;
            POSIX::_exit($ok ? 0 : 1);
        }
        waitpid($pid, 0);
        is($?, 0, "A forked child's new connection has none of the parent's temporary tables");
        ok($t->is_live, "while the parent keeps it");
    };
};

done_testing;
