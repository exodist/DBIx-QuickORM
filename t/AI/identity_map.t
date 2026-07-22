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

    my $bytes    = "\xE9";
    my $upgraded = $bytes;
    utf8::upgrade($upgraded);
    is(
        $map->identity_key($source, [$bytes]),
        $map->identity_key($source, [$upgraded]),
        'equivalent scalar values have one key regardless of the UTF8 flag',
    );

    my $unicode = "\N{LATIN SMALL LETTER E WITH ACUTE}";
    utf8::encode(my $encoded = $unicode);
    isnt(
        $map->identity_key($source, [$unicode]),
        $map->identity_key($source, [$encoded]),
        'a character value remains distinct from its multi-byte encoding',
    );
};

subtest utf8_flag_dedup_both_directions => sub {
    my $bytes    = "\xE9";
    my $upgraded = $bytes;
    utf8::upgrade($upgraded);

    for my $values ([$bytes, $upgraded], [$upgraded, $bytes]) {
        my $map = DBIx::QuickORM::IdentityMap->new(epoch => 1);
        my $row = Local::IdentityRow->new;
        $map->install($source, [$values->[0]], $row);
        ref_is($map->lookup($source, [$values->[1]]), $row, 'lookup normalizes either flag direction');
    }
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

subtest guarded_remove_and_collected_replacement => sub {
    my $map         = DBIx::QuickORM::IdentityMap->new(epoch => 1);
    my $row         = Local::IdentityRow->new;
    my $other       = Local::IdentityRow->new;
    my $replacement = Local::IdentityRow->new;
    $map->install($source, [1], $row);

    ok(!$map->remove($source, [1], $other), 'a different facade cannot remove a live identity');
    ref_is($map->lookup($source, [1]), $row, 'refused removal leaves the identity intact');

    undef $row;
    ref_is($map->install($source, [1], $replacement), $replacement, 'installation replaces a collected weak slot');
};

subtest amortized_dead_entry_sweep => sub {
    my $map   = DBIx::QuickORM::IdentityMap->new(epoch => 1);
    my $count = 2_000;
    for my $id (1 .. $count) {
        my $row = Local::IdentityRow->new;
        $map->install($source, [$id], $row);
    }

    my $summary = $map->_diagnostic_summary;
    is($summary->{live}, 0, 'the map retains no facade strongly');
    ok($summary->{dead} < $count / 4, 'the operation tick keeps dead slots bounded') or diag explain $summary;
};

subtest deferred_swap_and_preflight_copy => sub {
    my $map   = DBIx::QuickORM::IdentityMap->new(epoch => 1);
    my $row_a = Local::IdentityRow->new;
    my $row_b = Local::IdentityRow->new;
    $map->install($source, [1], $row_a);
    $map->install($source, [2], $row_b);

    $map->_move_deferred($source, [1], [2], $row_a);
    $map->_move_deferred($source, [2], [1], $row_b);
    ref_is($map->lookup($source, [1]), $row_b, 'deferred swap installs the second facade at the first key');
    ref_is($map->lookup($source, [2]), $row_a, 'deferred swap installs the first facade at the second key');

    my $copy = $map->_copy_for_preflight;
    $copy->tombstone($source, [1], $row_b);
    is($copy->lookup($source, [1]), undef, 'preflight copy can be mutated independently');
    ref_is($map->lookup($source, [1]), $row_b, 'preflight mutation does not alter the original map');
};

done_testing;
