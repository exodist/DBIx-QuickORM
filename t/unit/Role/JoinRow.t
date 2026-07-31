# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Scalar::Util qw/refaddr/;
use DBIx::QuickORM::Join::Row;
use DBIx::QuickORM::Type::Raw qw/raw/;

my $row = bless {}, 'DBIx::QuickORM::Join::Row';
ok($row->DOES('DBIx::QuickORM::Role::JoinRow'), 'joined facade carries the joined-row contract');
ok(!$row->DOES('DBIx::QuickORM::Role::Row'),    'joined facade is distinct from a canonical Row facade');

my $raw = $row->RAW('database-form');
isa_ok($raw, ['DBIx::QuickORM::Type::Raw'], 'joined-row role includes the raw-value factory');
is($$raw,                    'database-form', 'raw-value factory preserves the database-form scalar');
is(refaddr($row->RAW($raw)), refaddr($raw),   'an existing raw wrapper is returned unchanged');

done_testing;
