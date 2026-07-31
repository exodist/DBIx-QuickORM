# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::LiteralSource;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/structural.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->do('CREATE TABLE posts (id INTEGER PRIMARY KEY, user_id INTEGER REFERENCES users(id), title TEXT)');
$dbh->do('CREATE TABLE dot_users ("user.id" INTEGER PRIMARY KEY)');
$dbh->do('CREATE TABLE dot_posts ("post.id" INTEGER PRIMARY KEY, "owner.id" INTEGER REFERENCES dot_users("user.id"))');
$dbh->do(q{INSERT INTO users VALUES (1, 'one'), (2, 'two')});
$dbh->do(q{INSERT INTO posts VALUES (10, 1, 'first'), (11, 1, 'second')});
$dbh->disconnect;

my $con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
my $native  = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;

ok($literal->qorm_supports('structural_sources'),            'LiteralSQL reports its structural-source feature role');
ok($con->default_sql_builder->qorm_supports('join_sources'), 'default builder reports join-source support');
ok(!$native->qorm_supports('structural_sources'),            'pure SQLAbstract does not report structural sources');

subtest join_structure => sub {
    my $h = $con->handle('users')->left_join('posts')->order_by('a.id, b.id');
    ok(!$h->source->can('source_db_moniker'), 'Join exposes no rendered moniker');
    is($h->source->fields_to_fetch, [qw/a.id a.name b.id b.user_id b.title/], 'Join exposes structural fields');

    my @rows = $h->sql_builder($literal)->data_only->all;
    is(
        [map { [$_->{'a.name'}, $_->{'b.title'}] } @rows],
        [['one', 'first'], ['one', 'second'], ['two', undef]],
        'LiteralSQL mechanically renders a structural left join',
    );

    like(
        dies { $h->sql_builder($native)->all },
        qr/supports only table or view sources/,
        'pure SQLAbstract rejects Join sources',
    );
};

subtest literal_structure => sub {
    my $source = DBIx::QuickORM::LiteralSource->new(
        q{SELECT id, name FROM users WHERE id = 1},
        complete_statement => 1,
        alias              => 'selected users',
    );
    ok(!$source->can('source_db_moniker'), 'LiteralSource exposes no rendered moniker');
    is($source->sql,   q{SELECT id, name FROM users WHERE id = 1}, 'raw SQL remains separate');
    is($source->alias, 'selected users',                           'alias remains separate');

    is(
        $con->handle($source)->sql_builder($literal)->data_only->one,
        {id => 1, name => 'one'},
        'LiteralSQL wraps and quotes a complete literal source',
    );
    like(
        dies { $con->handle($source)->sql_builder($native)->all },
        qr/supports only table or view sources/,
        'pure SQLAbstract rejects LiteralSource',
    );
};

subtest bare_plus_quotes_generated_identifiers => sub {
    my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
    my $source  = DBIx::QuickORM::LiteralSource->new(
        q{SELECT id FROM users},
        complete_statement => 1,
        alias              => q{unsafe" AS exposed; --},
    );
    my $sql = $builder->qorm_select(source => $source, fields => ['id']);

    like(
        $sql->{statement},
        qr/AS "unsafe"" AS exposed; --"/,
        'a bare SQLAbstractPlus builder quotes generated aliases',
    );
};

subtest standard_outer_join_spelling => sub {
    my $handle = $con->handle('users')->join('posts', type => 'LEFT OUTER JOIN');
    is($handle->source->components->{b}->{type}, 'LEFT', 'LEFT OUTER JOIN normalizes to LEFT');
    is(scalar($handle->data_only->all),          3,      'the normalized outer join executes');
};

subtest dotted_column_names_remain_single_identifiers => sub {
    my $handle = $con->handle('dot_users')->left_join('dot_posts');
    for my $name (qw/Internal LiteralSQL/) {
        my $selected = $handle->sql_builder($name);
        my $sql      = $selected->sql_builder->qorm_select(
            source => $handle->source,
            fields => $handle->source->fields_to_fetch,
        );
        like(
            $sql->{statement},
            qr/"a"\."user\.id"/,
            "$name quotes a dotted join column as one identifier",
        );
        unlike(
            $sql->{statement},
            qr/"user"\."id"/,
            "$name does not split a dotted join column",
        );
    }
};

done_testing;
