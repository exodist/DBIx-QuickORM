# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Type::JSON;
use DBIx::QuickORM::Type::Raw;
use DBIx::QuickORM::Util::Type qw/assert_column_type/;

subtest valid_column_types => sub {
    is(
        assert_column_type('DBIx::QuickORM::Type::JSON'),
        'DBIx::QuickORM::Type::JSON',
        'a class consuming the type role is returned unchanged',
    );
};

subtest rejects_non_types_and_per_value_types => sub {
    like(
        dies { assert_column_type(undef, 'column type') },
        qr/column type does not implement 'DBIx::QuickORM::Role::Type'/,
        'undef is not a type implementation',
    );
    like(
        dies { assert_column_type('Local::NotAType', 'custom type') },
        qr/custom type does not implement 'DBIx::QuickORM::Role::Type'/,
        'an unrelated class is rejected with the caller label',
    );

    my $raw = DBIx::QuickORM::Type::Raw->new('stored value');
    like(
        dies { assert_column_type($raw, 'raw marker') },
        qr/raw marker is a per-value type and cannot be used as a column type/,
        'a per-value type object is rejected even though it consumes the role',
    );
    like(
        dies { assert_column_type('DBIx::QuickORM::Type::Raw') },
        qr/per-value type.*use raw\(\) or RAW\(\)/,
        'the per-value type class is also rejected',
    );
};

done_testing;
