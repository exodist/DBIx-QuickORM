# Test origin: AI
use strict;
use warnings;

use Test2::V0;

{

    package Local::RowRoleSource;
    sub new             { bless {}, shift }
    sub primary_key     { ['id'] }
    sub source_orm_name { 'people' }
    sub has_field       { $_[1] eq 'id' || $_[1] eq 'name' }
    sub field_affinity  { $_[1] eq 'id' ? 'numeric' : 'string' }
}

{

    package Local::RowRoleConnection;
    sub new     { bless {dialect => bless({}, 'Local::RowRoleDialect')}, shift }
    sub dialect { $_[0]->{dialect} }
}

{

    package Local::RowRoleProbe;
    use Role::Tiny::With qw/with/;

    sub new                { bless {source => Local::RowRoleSource->new, connection => Local::RowRoleConnection->new, stored => {id => 7}}, shift }
    sub source             { $_[0]->{source} }
    sub connection         { $_[0]->{connection} }
    sub is_invalid         { 0 }
    sub is_valid           { 1 }
    sub in_storage         { 1 }
    sub is_desynced        { 0 }
    sub has_pending        { 0 }
    sub check_sync         { $_[0] }
    sub force_sync         { $_[0] }
    sub refresh            { $_[0] }
    sub discard            { $_[0] }
    sub update             { $_[0] }
    sub field              { }
    sub inflated_field     { }
    sub raw_field          { }
    sub literal_field      { }
    sub fields             { {} }
    sub raw_fields         { {} }
    sub stored_field       { }
    sub pending_field      { }
    sub raw_stored_field   { $_[0]->{stored}->{$_[1]} }
    sub raw_pending_field  { }
    sub stored_fields      { { %{$_[0]->{stored}} } }
    sub pending_fields     { {} }
    sub raw_stored_fields  { { %{$_[0]->{stored}} } }
    sub raw_pending_fields { {} }
    sub field_is_desynced  { 0 }
    sub _state             { }

    with 'DBIx::QuickORM::Role::Row';
}

my $row = Local::RowRoleProbe->new;
ok($row->is_stored, 'role derives stored status from the consumer storage predicate');
is($row->primary_key_hashref, {id => 7},   'role builds primary-key coordinates from raw stored values');
is($row->display,             'people(7)', 'role builds a stable source-and-primary-key display value');
ok($row->has_field('name'), 'role delegates field existence to the source');
is($row->field_affinity('name'), 'string', 'role delegates affinity with the active dialect');

done_testing;
