# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Scalar::Util qw/refaddr/;

{

    package Local::RawValueFactoryProbe;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::RawValueFactory';
}

my $probe = bless {}, 'Local::RawValueFactoryProbe';
my $raw   = $probe->RAW(0);

isa_ok($raw, ['DBIx::QuickORM::Type::Raw'], 'role creates a raw database-value wrapper');
is($$raw,                      0,             'role preserves a falsey scalar exactly');
is(refaddr($probe->RAW($raw)), refaddr($raw), 'role preserves an existing wrapper by identity');
like(dies { $probe->RAW },       qr/requires exactly one value/, 'role enforces the single-value contract');
like(dies { $probe->RAW(1, 2) }, qr/requires exactly one value/, 'role rejects ambiguous extra values');

done_testing;
