# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/SchemaBuilder/Table.pm and SchemaBuilder/Table/Temp.pm. Whenever an example
# there changes, change its copy here to match: t/acceptance/Examples.t fails while any example has no
# copy in an example test.
use Test2::V0;
use lib 't/lib';

use DBIx::QuickORM;
use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    my $orm = DBIx::QuickORM->new(dbh => $db->connect);

    # SYNOPSIS
    my $t = $orm->temp_table(sub {
        my $t = shift;
        $t->add_column('id',   {type    => 'UUID',         primary_key => 1});
        $t->add_column('name', {db_type => 'varchar(255)', unique      => 1});
        $t->add_column('rank', {db_type => 'integer'});
        $t->add_index('rank');
    });

    my $t2 = $orm->temp_table->add_column('n', {db_type => 'integer'})->build;

    # SchemaBuilder::Table::Temp SYNOPSIS
    my $builder = $orm->temp_table(name => 'staged');
    $builder->add_column('id', {db_type => 'integer', primary_key => 1});
    my $temp = $builder->build;

    is($temp->name, 'staged', "the named builder built its table");

    is($orm->db_map->field($t->name, 'id')->{orm_type}, 'DBIx::QuickORM::Type::UUID', "the block's table has its typed key");
    is($orm->db_map->table($t->name)->{unique},         [['name']],                   "and its unique field");
    ok($orm->db_map->field($t2->name, 'n'), "the chained builder made the other table");
};

# SchemaBuilder::Table's per-dialect index, on a builder alone.
{
    require DBIx::QuickORM::SchemaBuilder::Table;
    my $t = DBIx::QuickORM::SchemaBuilder::Table->new(name => 'posts');
    $t->add_column('body', {db_type => 'text'});
    $t->add_index('body', {name => 'posts_body', dialect => {postgresql => {using => \'gin (body gin_trgm_ops)'}, sqlite => undef}});
    is($t->spec->{indexes}->[0]->{dialect}->{postgresql}, {using => \'gin (body gin_trgm_ops)'}, "add_index takes per-dialect options");
}

done_testing;
