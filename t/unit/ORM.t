# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Schema;

my $schema = DBIx::QuickORM::Schema->new(name => 'app', tables => {});
my $orm    = DBIx::QuickORM::ORM->new(
    schema     => $schema,
    debug      => 0,
    on_connect => ['SET application_name = qorm'],
);

ok(!$orm->debug, 'explicit false debug setting is retained');
isa_ok($orm->_qorm_plugin_factory, ['DBIx::QuickORM::Plugin::Factory'], 'ORM initializes its runtime composition factory');

my $db = bless {}, 'Local::ORMDatabase';
ref_is($orm->db($db), $db, 'database definition can be installed once after construction');
ref_is($orm->db,      $db, 'installed database definition is returned later');
like(dies { $orm->db(bless {}, 'Local::OtherDatabase') }, qr/already been set/, 'database definition cannot be replaced');

my $hooks = $orm->on_connect;
push @$hooks => 'changed';
is($orm->on_connect, ['SET application_name = qorm'], 'ORM hook accessors isolate configured order from callers');
like(
    dies { DBIx::QuickORM::ORM->new(debug => 0) },
    qr/provide the 'schema'.*enable 'autofill'/,
    'ORM requires one schema source strategy',
);

done_testing;
