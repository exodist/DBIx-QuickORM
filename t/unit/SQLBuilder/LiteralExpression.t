# Test origin: AI
use Test2::V0;

use DBI qw/:sql_types/;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/literal-expression.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, n INTEGER, note TEXT)');
$dbh->do(q{INSERT INTO items VALUES (1, 10, 'seed')});
$dbh->disconnect;

my $con      = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $base     = $con->handle('items');
my $internal = $base->sql_builder('Internal');
my $builder  = $internal->sql_builder;

subtest construction_and_binds => sub {
    my $structured = {
        field          => 'n',
        value          => 4,
        representation => 'ordinary',
        bind_args      => [SQL_INTEGER => 1],
    };
    my $binds = [$structured, 3];
    my $expr  = $builder->literal(
        sql   => \q{coalesce(?, 0) + ?},
        binds => $binds,
    );

    $structured->{value} = 99;
    $structured->{bind_args}->[0] = SQL_VARCHAR;
    push @$binds => 100;

    is($expr->sql, 'coalesce(?, 0) + ?', 'a scalar-reference SQL value is normalized');
    is(
        $expr->binds,
        [
            {
                field          => 'n',
                value          => 4,
                representation => 'ordinary',
                bind_args      => [SQL_INTEGER => 1],
            },
            {value => 3},
        ],
        'constructor input and nested bind arguments are copied',
    );
    my $copy = $expr->binds;
    $copy->[0]->{value} = 200;
    is($expr->binds->[0]->{value}, 4, 'bind access returns a fresh copy');
    ref_is($expr->sql_builder, $builder, 'the expression advertises its exact producer');

    my $nested_value = {numbers => [1, 2]};
    my $nested_expr  = $builder->literal(
        sql   => '?',
        binds => [{value => $nested_value}],
    );
    $nested_value->{numbers}->[0] = 9;
    is(
        $nested_expr->binds->[0]->{value},
        {numbers => [1, 2]},
        'constructor input cannot mutate a nested reference-valued bind',
    );
    my $nested_copy = $nested_expr->binds;
    $nested_copy->[0]->{value}->{numbers}->[0] = 8;
    is(
        $nested_expr->binds->[0]->{value},
        {numbers => [1, 2]},
        'an accessor result cannot mutate a nested reference-valued bind',
    );

    my $envelope = $builder->qorm_update(
        source => $base->source,
        update => {n  => $expr},
        where  => {id => 1},
    );
    is(
        [map { $_->{value} } @{$envelope->{bind}}],
        [4, 3, 1],
        'structured, untyped, and condition binds retain SQL placeholder order',
    );
    is($envelope->{bind}->[0]->{type}, 'field',   'a field bind retains affinity');
    is($envelope->{bind}->[1]->{type}, 'untyped', 'a plain bind remains untyped');
    is(
        scalar(grep { exists $_->{write_assignment} } @{$envelope->{bind}}),
        0,
        'expression and predicate binds do not claim complete write-assignment provenance',
    );
};

subtest handle_and_row_writes => sub {
    my $expr = $builder->literal(sql => '? + ?', binds => [4, 3]);
    $internal->where({id => 1})->update({n => $expr});
    is($base->by_id(1)->field('n'), 7, 'an explicit Internal Handle executes its expression');

    my $row      = $base->by_id(1);
    my $row_expr = $builder->literal(sql => 'n + ?', binds => [5]);
    ref_is($row->literal_field(n => $row_expr), $row_expr, 'literal_field accepts the blessed expression');
    $row->save;
    is($row->field('n'), 12, 'row save selects the expression producer and refreshes the value');

    like(
        dies { $row->literal_field(n => $row_expr, 1) },
        qr/already contains its binds/,
        'literal_field rejects duplicate external binds',
    );
};

subtest producer_boundaries => sub {
    my $expr = $builder->literal(sql => '?', binds => [20]);
    like(
        dies { $base->sql_builder('SQLAbstractPlus')->where({id => 1})->update({n => $expr}) },
        qr/different explicitly selected SQL builder/,
        'an explicit different producer rejects the expression',
    );

    my $other = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    like(
        dies { $other->handle('items')->where({id => 1})->update({n => $expr}) },
        qr/already owned by another connection/,
        'an expression cannot carry its builder across connections',
    );

    my $pure = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;
    ok(!$pure->can('literal'), 'the pure SQLAbstract builder does not gain the extension');

    my $orphan = do {
        my $temporary = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
        $temporary->literal(sql => '1');
    };
    isa_ok(
        $orphan->sql_builder,
        ['DBIx::QuickORM::SQLBuilder::LiteralSQL'],
        'a staged expression retains the exact builder needed to render it',
    );
};

subtest reconnect_and_other_builders => sub {
    my $expr        = $builder->literal(sql => 'n + ?', binds => [1]);
    my $old_builder = $builder;
    $con->reconnect;
    ref_is($internal->sql_builder, $old_builder, 'reconnect retains and rebinds the builder instance');
    $internal->where({id => 1})->update({n => $expr});

    for my $name (qw/SQLAbstractPlus LiteralSQL/) {
        my $handle = $base->sql_builder($name);
        my $owned  = $handle->sql_builder;
        my $value  = $owned->literal(sql => '? + ?', binds => [30, 2]);
        my $where  = $name eq 'LiteralSQL' ? ['id = ?', 1] : {id => 1};
        $handle->where($where)->update({n => $value});
        is($base->by_id(1)->field('n'), 32, "$name executes its structured literal expression");
    }
};

done_testing;
