# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

my $column = 'DBIx::QuickORM::Schema::Table::Column';
my $table  = DBIx::QuickORM::Schema::Table->new(
    name    => 'people',
    db_name => 'person_records',
    columns => {
        id     => $column->new(name => 'id',     db_name => 'person_id', order    => 1,        affinity  => 'numeric'),
        secret => $column->new(name => 'secret', order   => 2,           affinity => 'string', omit      => 1),
        label  => $column->new(name => 'label',  order   => 3,           affinity => 'string', generated => 1),
    },
    primary_key => ['id'],
);

is($table->source_db_moniker,           'person_records', 'table exposes its physical source moniker');
is($table->source_orm_name,             'people',         'table exposes its schema-facing source name');
is($table->field_db_name('id'),         'person_id',      'table maps ORM fields to physical columns');
is($table->field_orm_name('person_id'), 'id',             'table maps physical columns back to ORM fields');
is($table->fields_to_fetch,             [qw/id label/],   'default fetch returns ORM fields in declared order while omitting configured fields');
is($table->fields_to_omit,              ['secret'],       'table records fields omitted from ordinary fetches');
ok($table->field_is_generated('label'), 'table identifies database-generated fields');
ok($table->mutates_on_write,            'a generated column makes the table mutating');
ok($table->cachable,                    'table with a primary key satisfies the source cache contract');

my $asserted = $table->clone(mutates_on_write => 0);
ok(!$asserted->mutates_on_write, 'an explicit false mutation assertion wins over generated metadata');
$asserted->mark_has_triggers;
ok($asserted->has_triggers,      'trigger presence remains factual under the assertion');
ok(!$asserted->mutates_on_write, 'trigger detection preserves the explicit false assertion');

done_testing;
