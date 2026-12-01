# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/SQLBuilder/SQLAbstract.pm. Whenever
# an example there changes, change its copy here to match: t/acceptance/Examples.t fails while any
# example has no copy in an example test.
use Test2::V0;
use lib 't/lib';

use DBIx::QuickORM;
use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    $db->connect->do($SCHEMA);
    my %credentials = (dsn => $db->connect_string, user => $db->username, pass => $db->password);

    # SYNOPSIS
    my $orm = DBIx::QuickORM->new(
        credentials => \%credentials,
        sql_builder => 'DBIx::QuickORM::SQLBuilder::SQLAbstract',    # the default
    );

    my $builder = $orm->sql_builder;
    my $users   = $orm->handle('users')->source;
    my $dialect = $orm->connection->dialect;

    my ($sql, $binds) = $builder->select(
        $users,
        $dialect,
        where => {name => 'bob'},
        limit => 10,
    );
    # $sql:   SELECT * FROM "users" WHERE ( "name" = ? ) LIMIT 10
    # $binds: [['name', 'bob']]

    {

        isa_ok($builder, ['DBIx::QuickORM::SQLBuilder::SQLAbstract'], "the ORM built the named class");
        is($sql,   'SELECT * FROM "users" WHERE ( "name" = ? ) LIMIT 10', "SYNOPSIS: the SQL");
        is($binds, [['name', 'bob']],                                     "SYNOPSIS: the binds");
    }

    # select
    {
        my $posts = $orm->handle('posts')->source;

        my ($sql, $binds) = $builder->select(
            $posts,
            $dialect,
            fields => {
                user_id => 'user_id',
                posts   => ['count', 'id'],
            },
            group_by => ['user_id'],
            having   => {posts => {'>' => 1}},
            order_by => {-desc => 'posts'},
            offset   => 5,
        );
        # $sql: SELECT count("id") AS "posts", "user_id" AS "user_id" FROM "posts"
        #       GROUP BY "user_id" HAVING ( count("id") > ? ) ORDER BY "posts" DESC
        #       LIMIT 9223372036854775807 OFFSET 5
        # $binds: [['posts', 1]]
        # the LIMIT: an offset without a limit gets the largest 64-bit integer,
        # since some databases take an OFFSET only after a LIMIT

        is(
            $sql,
            'SELECT count("id") AS "posts", "user_id" AS "user_id" FROM "posts" GROUP BY "user_id" HAVING ( count("id") > ? ) ORDER BY "posts" DESC LIMIT 9223372036854775807 OFFSET 5',
            "select: computed columns, grouping, having, order, and offset",
        );
        is($binds, [['posts', 1]], "select: the having's bind");
    }

    # count / delete
    {
        my ($count_sql, $count_binds) = $builder->count($users, $dialect, where => {name => 'bob'});
        # SELECT COUNT(*) AS count FROM "users" WHERE ( "name" = ? )
        # [['name', 'bob']]

        my ($delete_sql, $delete_binds) = $builder->delete($users, $dialect, where => {name => 'bob'});
        # DELETE FROM "users" WHERE ( "name" = ? )
        # [['name', 'bob']]

        is($count_sql,    'SELECT COUNT(*) AS count FROM "users" WHERE ( "name" = ? )', "count: the SQL");
        is($count_binds,  [['name', 'bob']],                                            "count: the binds");
        is($delete_sql,   'DELETE FROM "users" WHERE ( "name" = ? )',                   "delete: the SQL");
        is($delete_binds, [['name', 'bob']],                                            "delete: the binds");
    }

    # update
    {
        use DBIx::QuickORM::Value qw/sql/;

        my ($sql, $binds) = $builder->update(
            $orm->handle('posts')->source,
            $dialect,
            {views => sql('views + ?', 1)},
            where => {id => 7},
        );
        # $sql:   UPDATE "posts" SET "views" = views + ? WHERE ( "id" = ? )
        # $binds: [[undef, 1], ['id', 7]]

        is($sql,   'UPDATE "posts" SET "views" = views + ? WHERE ( "id" = ? )', "update: the SQL");
        is($binds, [[undef, 1], ['id', 7]],                                     "update: the binds");

        use DBIx::QuickORM::Value qw/binary/;
        is(
            [$builder->update($orm->handle('posts')->source, $dialect, {title => binary('x')})]->[1],
            [['title', binary('x')]],
            "a binary marker keeps its field name",
        );

        like(
            dies { $builder->update($orm->handle('posts')->source, $dialect, {}) },
            qr/update\(\) needs a hashref of at least one value/,
            "update: croaks without a value",
        );
    }

    # combine_where
    {
        my $both = $builder->combine_where(
            op    => 'and',
            left  => {name => 'Bob'},
            right => 'id > 10 OR id < 5',
        );
        # {-and => [{name => 'Bob'}, \['( id > 10 OR id < 5 )']]}

        my $any = $builder->combine_where(
            op    => 'or',
            left  => {name => 'Bob'},
            right => {},
        );
        # {}: an empty side matches every row

        is($both, {-and => [{name => 'Bob'}, \['( id > 10 OR id < 5 )']]}, "combine_where: a string side is grouped");
        is($any,  {},                                                       "combine_where: an empty side under or");

        is($builder->combine_where(op => 'and', left => {}, right => {name => 'Bob'}), {name => 'Bob'}, "an empty side under and gives the other side");
        like(dies { $builder->combine_where(op => 'xor', left => {}, right => {}) }, qr/takes op 'and' or 'or'/, "combine_where: croaks on another op");
    }

    # convert_where
    {
        use DBIx::QuickORM::Value qw/sql inflated raw/;

        my $where = $builder->convert_where({
            name  => sql('= lower(?)', 'BOB'),
            email => inflated(undef),
            id    => raw(5),
        });
        # {
        #     name  => \['= lower(?)', [undef, 'BOB']],
        #     email => undef,
        #     id    => {-value => raw(5)},
        # }

        is(
            $where,
            {
                name  => \['= lower(?)', [undef, 'BOB']],
                email => undef,
                id    => {-value => raw(5)},
            },
            "convert_where: markers in SQL::Abstract's forms",
        );

        my ($sql, @binds) = $builder->sqla($dialect)->where($where);
        is($sql,    ' WHERE ( ( "email" IS NULL AND "id" = ? AND "name" = lower(?) ) )', "the sql marker supplies its own operator");
        is(\@binds, [['id', raw(5)], [undef, 'BOB']],                                   "the raw marker is bound as its field, the sql bind as no field");

        $orm->insert(users => {name => 'bob'});
        is($orm->handle('users')->where({name => sql('= lower(?)', 'BOB')})->count, 1, "a handle where with the marker matches");
    }

    like(dies { $builder->count($users, $dialect, limit => 1) }, qr/Unknown request key\(s\) for count\(\): limit/, "an unknown request key croaks");
};

done_testing;
