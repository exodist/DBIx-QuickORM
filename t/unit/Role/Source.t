# Test origin: AI
use strict;
use warnings;

use Test2::V0;

{

    package Local::SourceRoleProbe;
    use Role::Tiny::With qw/with/;

    sub new                { bless {primary_key => $_[1]}, $_[0] }
    sub source_orm_name    { 'probe' }
    sub row_class          { 'Local::Row' }
    sub primary_key        { $_[0]->{primary_key} }
    sub field_type         { }
    sub field_affinity     { 'string' }
    sub has_field          { 0 }
    sub field_db_name      { $_[1] }
    sub field_orm_name     { $_[1] }
    sub field_is_generated { 0 }
    sub source_has_aliases { 0 }
    sub fields_to_fetch    { ['*'] }
    sub fields_to_omit     { [] }
    sub fields_list_all    { ['*'] }

    with 'DBIx::QuickORM::Role::Source';
}

my $keyed = Local::SourceRoleProbe->new(['id']);
ok($keyed->cachable,    'source with a primary key is cacheable');
ok($keyed->is_writable, 'ordinary source is writable by default');
ref_is($keyed->row_source, $keyed, 'ordinary source materializes rows from itself');
is($keyed->retired_reason,       undef, 'ordinary source is active by default');
is($keyed->field_sql_type('id'), undef, 'the source role provides honest-unknown SQL-type metadata');

my $opaque = $keyed->_projection([qw/id expression/], undef);
ok(!$opaque->is_complete,                         'default source projection records an opaque result shape');
ok(!Local::SourceRoleProbe->new(undef)->cachable, 'source without a primary key is not cacheable');

done_testing;
