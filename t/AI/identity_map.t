use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::IdentityMap;

{

    package Local::IdentitySource;
    use Object::HashBase;
}

{

    package Local::IdentityRow;
    use Object::HashBase;
}

my $source = Local::IdentitySource->new;

subtest collision_safe_keys => sub {
    my $map = DBIx::QuickORM::IdentityMap->new(epoch => 7);

    isnt(
        $map->identity_key($source, ["a\0b", 'c']),
        $map->identity_key($source, ['a',    "b\0c"]),
        'component boundaries cannot collide',
    );

    isnt(
        $map->identity_key($source, ['1',  '23']),
        $map->identity_key($source, ['12', '3']),
        'composite scalar boundaries cannot collide',
    );

    my $other_source = Local::IdentitySource->new;
    isnt(
        $map->identity_key($source,       [1]),
        $map->identity_key($other_source, [1]),
        'source object identity participates in the key',
    );

    my $other_epoch = DBIx::QuickORM::IdentityMap->new(epoch => 8);
    isnt(
        $map->identity_key($source, [1]),
        $other_epoch->identity_key($source, [1]),
        'connection epoch participates in the key',
    );

    my $unicode = "\N{LATIN SMALL LETTER E WITH ACUTE}";
    utf8::encode(my $bytes = $unicode);
    is(
        $map->identity_key($source, [$unicode]),
        $map->identity_key($source, [$bytes]),
        'equivalent Unicode and UTF-8 byte values have one raw key',
    );
};

subtest weak_entries_and_tombstones => sub {
    my $map = DBIx::QuickORM::IdentityMap->new(epoch => 1);
    my $row = Local::IdentityRow->new;
    $map->install($source, [10], $row);

    ref_is($map->lookup($source, [10]), $row, 'a live facade is found');
    is($map->entry_status($source, [10]), 'live', 'live status is reported');

    undef $row;
    is($map->entry_status($source, [10]), 'dead',    'a collected weak entry is distinguishable');
    is($map->lookup($source, [10]),       undef,     'a collected entry does not resolve');
    is($map->entry_status($source, [10]), 'missing', 'lookup removes the dead slot');

    $map->tombstone($source, [10]);
    is($map->entry_status($source, [10]), 'tombstone', 'a tombstone remains explicit');
    is($map->lookup($source, [10]),       undef,       'a tombstone does not resolve');

    my $replacement = Local::IdentityRow->new;
    like(
        dies { $map->install($source, [10], $replacement) },
        qr/tombstoned database identity/,
        'ordinary installation cannot silently erase a tombstone',
    );
    ref_is($map->install($source, [10], $replacement, revive => 1), $replacement, 'explicit revival installs the facade');
};

subtest collision_and_rekey_guards => sub {
    my $map   = DBIx::QuickORM::IdentityMap->new(epoch => 1);
    my $first = Local::IdentityRow->new;
    my $other = Local::IdentityRow->new;
    $map->install($source, [1], $first);
    $map->install($source, [2], $other);

    like(
        dies { $map->install($source, [1], $other) },
        qr/different live row facade/,
        'two facades cannot claim one identity',
    );
    like(
        dies { $map->move($source, [1], [2], $first) },
        qr/new database identity belongs/,
        'rekey validates its destination before changing either key',
    );
    ref_is($map->lookup($source, [1]), $first, 'failed rekey leaves the old identity intact');
    ref_is($map->lookup($source, [2]), $other, 'failed rekey leaves the destination intact');

    $map->remove($source, [2], $other);
    ref_is($map->move($source, [1], [2], $first), $first, 'rekey succeeds after validation');
    is($map->entry_status($source, [1]), 'tombstone', 'old identity is tombstoned');
    ref_is($map->lookup($source, [2]), $first, 'new identity resolves the facade');

    ref_is($map->move($source, [2], [2], $first), $first, 'moving to the same identity is a no-op');
    ref_is($map->lookup($source, [2]),            $first, 'same-identity move retains the facade');
};

done_testing;
