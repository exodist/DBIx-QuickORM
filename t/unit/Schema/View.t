# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Schema::View;
use DBIx::QuickORM::Schema::Table::Column;

my $view = DBIx::QuickORM::Schema::View->new(
    name    => 'active_people',
    columns => {
        id => DBIx::QuickORM::Schema::Table::Column->new(name => 'id', order => 1, affinity => 'numeric'),
    },
);

isa_ok($view, ['DBIx::QuickORM::Schema::Table'], 'view specializes table metadata');
ok($view->is_view,     'view specialization identifies its source kind');
ok($view->is_writable, 'view retains the source write path for dialect policy to decide');
is($view->source_orm_name, 'active_people', 'view retains ordinary table naming behavior');

done_testing;
