# Test origin: AI
use Test2::V0;

use DBI qw/SQL_BLOB/;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::CriterionBind;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

{

    package Local::MalformedDerivedBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::LiteralSQL';

    sub qorm_select {
        my $self   = shift;
        my %params = @_;
        return $self->SUPER::qorm_select(%params)
            if ref($params{source}) eq 'DBIx::QuickORM::Handle';
        return {
            statement => [],
            bind      => [],
            source    => $params{source},
        };
    }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/derived.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE events (id INTEGER PRIMARY KEY, kind TEXT, stamp INTEGER)');
$dbh->do(q{INSERT INTO events VALUES (1, 'view', 10), (2, 'click', 20), (3, 'click', 30)});
$dbh->disconnect;

my $con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
my $native  = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;

ok($literal->qorm_supports('derived_sources'),                  'LiteralSQL reports same-language derived sources');
ok($con->default_sql_builder->qorm_supports('derived_sources'), 'default builder reports same-language derived sources');
ok(!$native->qorm_supports('derived_sources'),                  'pure SQLAbstract does not report derived sources');

subtest literal_nested_queries => sub {
    my $inner = $con->handle('events')->sql_builder($literal)->where(['stamp > ?', 10])->subquery_alias('recent events');
    my $outer = $con->handle($inner)->sql_builder($literal)->where(['kind = ?', 'click'])->order_by('id');

    ok(!$inner->can('source_db_moniker'), 'Handle exposes no rendered source moniker');
    my $sql = $outer->sql_builder->qorm_select(%{$outer->_builder_args});
    like($sql->{statement}, qr/AS "recent events"/, 'consuming LiteralSQL quotes the derived alias');
    is([map { $_->{value} } @{$sql->{bind}}], [10, 'click'], 'inner binds precede outer binds');
    is([map { $_->field('id') } $outer->all], [2,  3],       'LiteralSQL executes a same-language derived query');
};

subtest bind_metadata_survives_sqlabstract_embedding => sub {
    my $marker = DBIx::QuickORM::SQLBuilder::CriterionBind->new(
        value          => 'click',
        representation => 'ordinary',
        bind_args      => [SQL_BLOB],
    );
    my $condition = \['kind = ?', ['kind' => $marker]];
    my $inner     = $con->handle('events')->where($condition);
    my $outer     = $con->handle($inner)->where({id => {'>' => 1}});
    my $sql       = $outer->sql_builder->qorm_select(%{$outer->_builder_args});

    is([map { $_->{value} } @{$sql->{bind}}], ['click', 1], 'nested SQLAbstract bind order is preserved');
    is($sql->{bind}->[0]->{bind_args},        [SQL_BLOB],   'nested DBI bind arguments are preserved');
    is($sql->{bind}->[0]->{field},            'kind',       'nested field association is preserved');
};

subtest incompatible_and_unsupported_builders => sub {
    my $plus       = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
    my $plus_inner = $con->handle('events')->sql_builder($plus)->where({stamp => {'>' => 10}});
    like(
        dies {
            my $outer = $con->handle($plus_inner)->sql_builder($literal);
            $outer->sql_builder->qorm_select(%{$outer->_builder_args});
        },
        qr/cannot embed a derived Handle using incompatible producer/,
        'LiteralSQL rejects a SQLAbstractPlus inner Handle',
    );

    my $literal_inner = $con->handle('events')->sql_builder($literal)->where('stamp > 10');
    like(
        dies {
            my $outer = $con->handle($literal_inner)->sql_builder($plus);
            $outer->sql_builder->qorm_select(%{$outer->_builder_args});
        },
        qr/cannot embed a derived Handle using incompatible producer/,
        'SQLAbstractPlus rejects a LiteralSQL inner Handle',
    );

    my $other_literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
    like(
        dies {
            my $outer = $con->handle($literal_inner)->sql_builder($other_literal);
            $outer->sql_builder->qorm_select(%{$outer->sql_builder_request});
        },
        qr/cannot embed a derived Handle using incompatible producer/,
        'a same-class but different producer instance is incompatible',
    );

    my $other_con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
    my $foreign_inner = $other_con->handle('events')->sql_builder('LiteralSQL')->where(['stamp > ?', 10]);
    like(
        dies {
            my $outer = $con->handle($foreign_inner)->sql_builder($literal);
            $outer->sql_builder->qorm_select(%{$outer->sql_builder_request});
        },
        qr/cannot embed a derived Handle using incompatible producer/,
        'a derived Handle cannot cross connection-owned producer instances',
    );

    like(
        dies {
            my $outer = $con->handle($plus_inner)->sql_builder($native);
            $outer->all;
        },
        qr/supports only table or view sources/,
        'pure SQLAbstract rejects derived Handle sources',
    );

    my $strict    = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, debug => 1);
    my $malformed = Local::MalformedDerivedBuilder->new;
    my $bad_inner = $strict->handle('events')->sql_builder($malformed);
    like(
        dies {
            my $outer = $strict->handle($bad_inner)->sql_builder($malformed);
            $outer->sql_builder->qorm_select(%{$outer->sql_builder_request});
        },
        qr/statement.*plain scalar/,
        'debug centrally rejects a malformed inner producer envelope before embedding',
    );
};

done_testing;
