# Test origin: AI
use Test2::V0 '!meta', '!pass';

# Coverage for direct write-effect DSL surfaces in sub, positional, and
# explicit-false forms.

use DBIx::QuickORM;
use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;
use DBIx::QuickORM::Connection;

ok(!DBIx::QuickORM->can('volatile'),                              'the retired Column DSL marker is absent');
ok(!DBIx::QuickORM->can('no_volatile'),                           'the retired Table DSL assertion is absent');
ok(!DBIx::QuickORM::Schema::Table::Column->can('volatile'),       'the retired Column accessor is absent');
ok(!DBIx::QuickORM::Schema::Table::Column->can('mark_volatile'),  'the retired Column mark helper is absent');
ok(!DBIx::QuickORM::Schema::Table::Column->can('clear_volatile'), 'the retired Column clear helper is absent');
ok(!DBIx::QuickORM::Schema::Table->can('no_volatile'),            'the retired Table assertion accessor is absent');
ok(!DBIx::QuickORM::Schema::Table->can('has_volatile_columns'),   'the retired Table predicate is absent');
ok(!DBIx::QuickORM::Schema->can('volatile_free_tables'),          'the retired Schema listing is absent');
ok(!DBIx::QuickORM::Connection->can('volatile_free_tables'),      'the retired Connection listing is absent');
ok(!DBIx::QuickORM::Schema::Autofill->can('no_volatile'),         'the retired Autofill configuration is absent');
like(
    dies {
        DBIx::QuickORM->quick(connect => sub { }, no_volatile => 1)
    },
    qr/Unknown parameter.*no_volatile/,
    'the quick-interface assertion is removed rather than retained as a compatibility alias',
);

my $schema = schema write_effects_dsl => sub {
    table widgets => sub {
        mutates_on_write;
        column id => sub {
            primary_key;
            affinity 'numeric';
        };
        column touched_at => sub {
            affinity 'string';
            fills_on_insert;
        };
        column note => 'string', 'fills_on_insert';
        column plain => sub {
            affinity 'string';
        };
    };

    table asserted_plain => sub {
        mutates_on_write(0);
        column id => sub {
            primary_key;
            affinity 'numeric';
        };
        column server_value => sub {
            affinity 'string';
            fills_on_insert(0);
        };
    };
};

my $widgets = $schema->table('widgets');
my $plain   = $schema->table('asserted_plain');

is($widgets->mutates_on_write,                      1, 'the table sub-form sets mutates_on_write');
is($widgets->column('touched_at')->fills_on_insert, 1, 'the column sub-form sets fills_on_insert');
is($widgets->column('note')->fills_on_insert,       1, 'the positional form sets fills_on_insert');
ok(!$widgets->column('plain')->fills_on_insert, 'an unmarked column is not fillable');
ok(!$widgets->column('id')->fills_on_insert,    'a plain declared primary key is not assumed fillable');

is($plain->mutates_on_write,                        0, 'the explicit false Table declaration is retained');
is($plain->column('server_value')->fills_on_insert, 0, 'the explicit false Column declaration is retained');

done_testing;
