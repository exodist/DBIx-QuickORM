# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::LiteralTenX;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $DEFLATIONS = 0;

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} / 10 : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        $DEFLATIONS++;
        return defined($params{value}) ? $params{value} * 10 : undef;
    }

    sub qorm_affinity { 'numeric' }

    sub qorm_compare {
        my $class = shift;
        my ($left, $right) = @_;
        no warnings 'uninitialized';
        return $left == $right;
    }
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/literal.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, rank INTEGER)');
$dbh->do(q{INSERT INTO items VALUES (1, 'one', 10), (2, 'two', 20), (3, 'three', 30)});
$dbh->disconnect;

my $con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $builder = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
my $items   = $con->handle('items')->sql_builder($builder);

my $column         = 'DBIx::QuickORM::Schema::Table::Column';
my $aliased_source = DBIx::QuickORM::Schema::Table->new(
    name    => 'items_alias',
    db_name => 'items',
    columns => {
        item_id   => $column->new(name => 'item_id',   db_name => 'id',   order => 1, affinity => 'numeric'),
        item_name => $column->new(name => 'item_name', db_name => 'name', order => 2, affinity => 'string'),
        item_rank => $column->new(name => 'item_rank', db_name => 'rank', order => 3, affinity => 'numeric', type => 'My::LiteralTenX'),
    },
    primary_key => ['item_id'],
);
my $aliased = $con->handle($aliased_source)->sql_builder($builder);

subtest trusted_fragments => sub {
    my @rows = $items->where(['rank > ?', 10])->order_by('rank DESC')->data_only->all;
    is([map { $_->{id} } @rows], [3, 2], 'plain ordering and compact bound condition execute as literal SQL');

    my $row = $items->fields([{sql => 'name || ? AS decorated', binds => ['!']}])->where({sql => 'id = ?', binds => [{field => 'id', value => 1}]})->data_only->one;
    is($row, {decorated => 'one!'}, 'explicit fragments work in list and scalar positions');

    like(
        dies { $items->fields([['name || ?', '!']])->data_only->all },
        qr/compact bound fragments are only accepted in scalar positions/,
        'ambiguous compact fragment is rejected in a list position',
    );

    is($items->where(\'id = 1')->data_only->one->{name}, 'one', 'a scalar reference is a bindless fragment');

    like(
        dies { $items->where({sql => 'id = ?', bind => [1]})->all },
        qr/unknown key: 'bind'/,
        'a misspelled fragment key croaks',
    );
    like(
        dies { $items->where({sql => 'id = ?', binds => [{value => 1, filed => 'id'}]})->all },
        qr/unknown key: 'filed'/,
        'a misspelled structured-bind key croaks',
    );
    like(
        dies { $items->where({sql => 'id = ?', binds => {value => 1}})->all },
        qr/'binds' must be an arrayref/,
        'a malformed bind list croaks',
    );
    like(
        dies { $items->where({sql => 'id = ?', binds => [{field => 'id'}]})->all },
        qr/needs a 'value' key/,
        'a structured bind without a value croaks',
    );
};

subtest composition => sub {
    my $condition = $builder->qorm_or(['id = ?', 1], ['id = ?', 3]);
    is($condition->{sql}, '( id = ? ) OR ( id = ? )', 'or parenthesizes each operand');
    my @rows = $items->where($condition)->order_by('id')->data_only->all;
    is([map { $_->{id} } @rows], [1, 3], 'composed bind order is preserved');

    $My::LiteralTenX::DEFLATIONS = 0;
    my $ordinary = $builder->qorm_and(
        {sql => 'rank = ?', binds => [{field => 'item_rank', value => 1}]},
        \'1 = 1',
    );
    is($aliased->where($ordinary)->data_only->one->{item_id}, 1, 'an ordinary typed bind survives composition');
    is($My::LiteralTenX::DEFLATIONS,                          1, 'an ordinary composed typed bind is deflated once');

    $My::LiteralTenX::DEFLATIONS = 0;
    my $raw = $builder->qorm_or(
        {sql => 'rank = ?', binds => [{field => 'item_rank', value => 10, representation => 'raw'}]},
        \'0 = 1',
    );
    is($aliased->where($raw)->data_only->one->{item_id}, 1, 'a raw typed bind survives composition');
    is($My::LiteralTenX::DEFLATIONS,                     0, 'an already-deflated composed bind is not deflated again');

    my @criteria = $aliased->_with_equality_criteria({item_rank => 10}, representation => 'raw')->data_only->all;
    is([map { $_->{item_id} } @criteria], [1], 'a raw typed mandatory criterion executes in database form');
    is($My::LiteralTenX::DEFLATIONS,      0,   'a raw typed mandatory criterion is not deflated again');
};

subtest crud => sub {
    my $inserted = $items->insert({id => 4, name => 'four', rank => 40});
    is($inserted->field('name'), 'four', 'insert binds structural write data');

    $items->where(['id = ?', 4])->update({name => 'FOUR'});
    is($items->where(['id = ?', 4])->data_only->one->{name}, 'FOUR', 'update uses literal condition and structural write data');

    $items->where(['id = ?', 4])->delete;
    is($items->where(['id = ?', 4])->data_only->one, undef, 'delete uses literal condition');

    like(
        dies { $builder->qorm_insert(source => $items->source, insert => {id => 5}, limit => 1) },
        qr/insert\(\) with a 'limit' clause is not supported/,
        'insert rejects write refinements instead of ignoring them',
    );
};

subtest contract => sub {
    ok($builder->qorm_supports('literal_sql'), 'builder reports its language');
    ok($builder->qorm_supports('pagination'),  'builder reports mechanical pagination');
    ok($builder->qorm_supports('upsert'),      'builder reports dialect-assisted upsert');

    my $source = $items->source;
    my $sql    = $builder->qorm_select(
        source => $source,
        fields => ['id'],
        where  => {
            sql   => 'id = ?',
            binds => [{field => 'id', value => 1, representation => 'raw', bind_args => [4]}],
        },
    );
    is(
        $sql->{bind},
        [{field => 'id', value => 1, type => 'raw', bind_args => [4], param => 1}],
        'structured raw bind metadata is copied into the envelope',
    );

    my $ordered = $builder->qorm_where(
        source => $source,
        where  => {
            sql   => '? < ?',
            binds => [11, 22],
        },
    );
    is(
        [map { $_->{value} } @{$ordered->{bind}}],
        [11, 22],
        'distinct literal values prove placeholder bind order',
    );

    is(
        $items->where({
            sql   => '? IS NOT NULL AND id = 1',
            binds => [{field => 'computed_value', value => 'present', representation => 'raw'}],
        })->data_only->one->{name},
        'one',
        'a raw bind associated with an unknown computed field executes as untyped string data',
    );

    my $escaped_source = DBIx::QuickORM::Schema::Table->new(
        name    => 'escaped',
        db_name => q{ta"ble},
        columns => {
            orm_name => $column->new(
                name    => 'orm_name',
                db_name => q{co"lumn},
                order   => 1,
            ),
        },
        primary_key => ['orm_name'],
    );
    my $escaped = $builder->qorm_select(
        source => $escaped_source,
        fields => ['orm_name'],
    );
    like($escaped->{statement}, qr/"ta""ble"/,  'generated table identifiers escape quote characters');
    like($escaped->{statement}, qr/"co""lumn"/, 'generated column identifiers escape quote characters');
    unlike($escaped->{statement}, qr/orm_name/, 'generated SQL does not leak the ORM-only field name');

    my $abstract = $con->handle($escaped_source)->sql_builder('SQLAbstract')->sql_builder;
    my $remapped = $abstract->qorm_select(
        source => $escaped_source,
        fields => ['orm_name'],
        where  => {orm_name => 1},
    );
    like($remapped->{statement}, qr/"co""lumn"/, 'SQLAbstract quotes the remapped physical field name');
    unlike($remapped->{statement}, qr/orm_name/, 'SQLAbstract SQL does not leak the ORM-only field name');
};

subtest result_materialization => sub {
    my @default = $aliased->order_by('id')->data_only->all;
    is(
        [map { $_->{item_name} } @default],
        [qw/one two three/],
        'default fields translate ORM names to quoted database identifiers',
    );

    my $managed = $aliased->fields(['id', 'name'])->where('id = 1')->one;
    ok(!$managed->_detached, 'a physical primary-key result becomes a managed row');
    is($managed->field('item_id'),   1,     'known physical result keys translate to ORM names');
    is($managed->field('item_name'), 'one', 'translated non-key data is retained');

    my $detached = $aliased->fields(['name AS display'])->where('id = 1')->one;
    ok($detached->_detached, 'a renamed or omitted primary key produces a detached row');
    is($detached->stored_data->{display}, 'one', 'an unknown explicit alias remains unchanged');

    my $claimed = $aliased->fields(['rank AS id', 'name'])->where('id = 1')->one;
    ok($claimed->_detached, 'an opaque alias matching a physical key does not claim canonical identity');
    is($claimed->field('item_id'), 10, 'the opaque physical alias still receives ORM key semantics');

    like(
        dies { $aliased->fields(['id', 'rank AS item_id'])->where('id = 1')->data_only->one },
        qr/both map to ORM field 'item_id'/,
        'physical-to-ORM result-key collisions croak',
    );
};

done_testing;
