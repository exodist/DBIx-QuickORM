# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/SchemaBuilder/ORM.pm. Whenever an example
# there changes, change its copy here to match: t/acceptance/Examples.t fails while any example has no
# copy in an example test.
use Test2::V0;

use DBIx::QuickORM::SchemaBuilder::ORM;

my $builder = DBIx::QuickORM::SchemaBuilder::ORM->new;
$builder->setting(search_path => 'app');
$builder->extension('pgcrypto');
$builder->schema_sql(postgresql => 'CREATE FUNCTION ...', after => 1);

is(
    $builder->spec,
    {settings => [['search_path', 'app']], extensions => ['pgcrypto'], sql => [{sql => {postgresql => 'CREATE FUNCTION ...'}, after => 1}]},
    "The builder's description",
);

done_testing;
