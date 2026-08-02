# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBIx::QuickORM::Type::Raw;
use DBIx::QuickORM::Type::DateTime;
use DBIx::QuickORM::Type::JSON;
use DBIx::QuickORM::Type::UUID;

is(DBIx::QuickORM::Type::Raw->qorm_value_type(value => 'anything'), undef, 'the type-role default is unclassified');

is(DBIx::QuickORM::Type::JSON->qorm_value_type(value => {a => 1}), 'inflated', 'a JSON hash is inflated');
is(DBIx::QuickORM::Type::JSON->qorm_value_type(value => [1, 2]),   'inflated', 'a JSON array is inflated');
is(DBIx::QuickORM::Type::JSON->qorm_value_type(value => 'null'),   undef,      'a JSON scalar is ambiguous');

is(DBIx::QuickORM::Type::DateTime->qorm_value_type(value => '2026-07-19 12:34:56'), 'raw', 'a DateTime scalar is raw');
is(DBIx::QuickORM::Type::DateTime->qorm_value_type(value => []),                    undef, 'an unblessed DateTime reference is unclassified');

my $uuid = '018f47a2-4b1c-7def-8123-123456789abc';
my $bin  = DBIx::QuickORM::Type::UUID->qorm_deflate(value => $uuid, affinity => 'binary');

is(DBIx::QuickORM::Type::UUID->qorm_value_type(value => $uuid,        affinity => 'string'), 'inflated', 'a UUID string is inflated');
is(DBIx::QuickORM::Type::UUID->qorm_value_type(value => $uuid,        affinity => 'binary'), 'inflated', 'a UUID string is inflated for binary storage');
is(DBIx::QuickORM::Type::UUID->qorm_value_type(value => $bin,         affinity => 'binary'), 'raw',      'a packed UUID is raw for binary storage');
is(DBIx::QuickORM::Type::UUID->qorm_value_type(value => 'not-a-uuid', affinity => 'string'), undef,      'an invalid UUID is unclassified');

done_testing;
