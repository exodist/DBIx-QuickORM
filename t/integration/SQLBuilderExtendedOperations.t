# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

{

    package Local::AliasCountBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::LiteralSQL';

    sub qorm_count {
        my $self   = shift;
        my %params = @_;
        delete $params{count_identity};
        $params{fields}   = [$self->_qorm_trusted_expression('COUNT(*) AS "tally"')];
        $params{distinct} = undef;
        my $envelope = $self->qorm_select(%params);
        return $self->_qorm_extend_envelope($envelope, result_name => 'tally');
    }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/operations.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE parents (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->do('CREATE TABLE children (id INTEGER PRIMARY KEY, parent_id INTEGER REFERENCES parents(id), name TEXT)');
$dbh->do(q{INSERT INTO parents VALUES (1, 'one'), (2, 'two')});
$dbh->do(q{INSERT INTO children VALUES (10, 1, 'a'), (11, 1, 'b')});
$dbh->disconnect;

my $con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
my $native  = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;

subtest extension_roles => sub {
    ok($literal->DOES('DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions'),                  'LiteralSQL consumes the extension umbrella');
    ok($con->default_sql_builder->DOES('DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions'), 'default builder consumes the extension umbrella');
    ok(!$native->DOES('DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions'),                  'pure SQLAbstract adopts no extension umbrella');
};

subtest literal_count => sub {
    my $parents = $con->handle('parents')->sql_builder($literal);
    is($parents->count,                  2, 'LiteralSQL counts an ordinary table');
    is($parents->where('id = 1')->count, 1, 'LiteralSQL count retains its opaque condition');

    my $joined = $parents->left_join('children');
    is($joined->count, 2, 'LiteralSQL counts distinct primary identities over a join');
    ok($literal->qorm_supports('count'), 'LiteralSQL reports reusable count support');

    like(
        dies { $con->handle('parents')->sql_builder($native)->count },
        qr/DBIx::QuickORM::SQLBuilder::SQLAbstract does not support count/,
        'pure SQLAbstract has a stable unsupported count error',
    );

    my $custom = Local::AliasCountBuilder->new;
    is(
        $con->handle('parents')->sql_builder($custom)->count,
        2,
        'Handle reads the count result name declared by the selected producer',
    );
};

subtest dotted_physical_count_identity => sub {
    my $column = 'DBIx::QuickORM::Schema::Table::Column';
    my $source = DBIx::QuickORM::Schema::Table->new(
        name        => 'dotted_identity',
        columns     => {identity => $column->new(name => 'identity', db_name => 'part.with.dot', order => 1)},
        primary_key => ['identity'],
    );
    my $sql = $literal->qorm_count(
        source         => $source,
        fields         => ['identity'],
        count_identity => {source => $source, qualifier => 'q', fields => ['identity']},
    );
    like(
        $sql->{statement},
        qr/COUNT\(DISTINCT "q"\."part\.with\.dot"\)/,
        'count quotes the qualifier and a dotted physical column separately',
    );
};

subtest literal_upsert => sub {
    my $parents  = $con->handle('parents')->sql_builder($literal);
    my $inserted = $parents->upsert({id => 3, name => 'three'});
    is($inserted->field('name'), 'three', 'LiteralSQL upsert inserts a missing row');

    my $updated = $parents->upsert({id => 3, name => 'THREE'});
    is($updated->field('name'),          'THREE', 'LiteralSQL upsert updates a conflicting row');
    is($parents->where('id = 3')->count, 1,       'LiteralSQL upsert does not duplicate the row');
    ok($literal->qorm_supports('upsert'), 'LiteralSQL reports reusable upsert support');

    like(
        dies { $con->handle('parents')->sql_builder($native)->upsert({id => 4, name => 'four'}) },
        qr/DBIx::QuickORM::SQLBuilder::SQLAbstract does not support upsert/,
        'pure SQLAbstract has a stable unsupported upsert error',
    );
};

subtest structural_internal_upsert => sub {
    my $handle  = $con->handle('parents')->sql_builder('Internal');
    my $builder = $handle->sql_builder;
    my $sql     = $builder->qorm_upsert(
        source    => $handle->source,
        insert    => {id => 5, name => 'five'},
        returning => [qw/id name/],
    );

    like(
        $sql->{statement},
        qr/\AINSERT .* ON CONFLICT .* DO UPDATE SET .* RETURNING .*\z/i,
        'Internal renders conflict and returning clauses in one structural statement',
    );
    is(() = $sql->{statement} =~ m/\bRETURNING\b/gi, 1, 'Internal emits exactly one RETURNING clause');
    is(
        [map { $_->{value} } @{$sql->{bind}}],
        [5, 'five', 'five'],
        'Internal preserves insert binds before structural conflict-update binds',
    );

    my $plus     = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new(dialect => $con->dialect);
    my $plus_sql = $plus->qorm_upsert(
        source    => $handle->source,
        insert    => {id => 6, name => 'six'},
        returning => 'id',
    );
    like($plus_sql->{statement}, qr/RETURNING .*id/i, 'the reusable upsert role accepts one scalar returning field');
};

done_testing;
