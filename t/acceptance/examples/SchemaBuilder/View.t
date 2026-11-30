# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/SchemaBuilder/View.pm. Whenever an example
# there changes, change its copy here to match: t/acceptance/Examples.t fails while any example has no
# copy in an example test.
use Test2::V0;

use DBIx::QuickORM::SchemaBuilder::View;

my $view = DBIx::QuickORM::SchemaBuilder::View->new(name => 'active_users');
$view->add_sql(postgresql => 'SELECT id, name FROM users WHERE active', any_mysql => 'SELECT id, name FROM users WHERE active = 1', depends => ['users']);
$view->add_sql(sqlite     => undef);                                                                                                                         # no view on SQLite

is(
    $view->spec,
    {
        entries => [
            {sql => {postgresql => 'SELECT id, name FROM users WHERE active', any_mysql => 'SELECT id, name FROM users WHERE active = 1'}, depends => ['users'], columns => {}},
            {sql => {sqlite     => undef},                                                                                                 depends => [],        columns => {}},
        ],
    },
    "The view's description, one entry per call",
);

done_testing;
