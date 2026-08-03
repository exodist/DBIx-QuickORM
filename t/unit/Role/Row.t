# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Util qw/parse_conflate_args/;

{

    package Local::RowRoleSource;
    our $SQL_TYPE_CALLS;
    sub new             { bless {}, shift }
    sub primary_key     { ['id'] }
    sub source_orm_name { 'people' }
    sub has_field       { $_[1] eq 'id' || $_[1] eq 'name' }
    sub field_affinity  { $_[1] eq 'id' ? 'numeric' : 'string' }

    sub field_sql_type {
        my $self = shift;
        my ($field) = @_;
        $SQL_TYPE_CALLS++;
        return 'INTEGER'     if $field eq 'id';
        return 'VARCHAR(80)' if $field eq 'name';
        return undef;
    }
}

{

    package Local::PartialRowRoleSource;
    sub new            { bless {}, shift }
    sub field_affinity { 'string' }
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

{

    package Local::PartialRowRoleProbe;
    use parent -norequire, 'Local::RowRoleProbe';

    sub new {
        my $class = shift;
        my $self  = $class->SUPER::new(@_);
        $self->{source} = Local::PartialRowRoleSource->new;
        return $self;
    }
}

{

    package Local::LegacyConflateRow;
    use parent -norequire, 'Local::RowRoleProbe';

    sub conflate_args {
        my $self = shift;
        my ($field, $value) = @_;

        return (
            field    => $field,
            value    => $value,
            source   => $self->source,
            dialect  => $self->dialect,
            affinity => $self->field_affinity($field),
        );
    }
}

{

    package Local::PostRemappedConflateRow;
    use parent -norequire, 'Local::RowRoleProbe';

    sub conflate_args {
        my $self = shift;
        my (undef, $value) = @_;
        my %args = $self->SUPER::conflate_args('name', $value);
        $args{field}    = 'unknown';
        $args{sql_type} = undef;
        return %args;
    }
}

{

    package Local::UndefinedConflateRow;
    use parent -norequire, 'Local::LegacyConflateRow';

    sub conflate_args {
        my $self = shift;
        return ($self->SUPER::conflate_args(@_), sql_type => undef);
    }
}

{

    package Local::RemappedConflateRow;
    use parent -norequire, 'Local::RowRoleProbe';

    sub conflate_args {
        my $self = shift;
        my (undef, $value) = @_;
        return $self->SUPER::conflate_args('unknown', $value);
    }
}

{

    package Local::RowRoleType;
    use Role::Tiny::With qw/with/;
    use DBIx::QuickORM::Util qw/parse_conflate_args/;
    with 'DBIx::QuickORM::Role::Type';

    our ($ARGS, $PARAMS, $DELEGATED_PARAMS);
    sub new { bless {}, shift }

    sub qorm_deflate {
        my $self = shift;
        $ARGS             = {@_};
        $PARAMS           = parse_conflate_args($self, @_);
        $DELEGATED_PARAMS = parse_conflate_args(
            value    => $ARGS->{value},
            field    => $ARGS->{field},
            source   => $ARGS->{source},
            dialect  => $ARGS->{dialect},
            affinity => $ARGS->{affinity},
        );
        return 'deflated';
    }
}

my $row = Local::RowRoleProbe->new;
ok($row->is_stored, 'role derives stored status from the consumer storage predicate');
is($row->primary_key_hashref, {id => 7},   'role builds primary-key coordinates from raw stored values');
is($row->display,             'people(7)', 'role builds a stable source-and-primary-key display value');
ok($row->has_field('name'), 'role delegates field existence to the source');
is($row->field_affinity('name'), 'string', 'role delegates affinity with the active dialect');
is(
    {$row->conflate_args('name', 'Ada')},
    {
        field    => 'name',
        value    => 'Ada',
        source   => $row->source,
        dialect  => $row->dialect,
        affinity => 'string',
        sql_type => 'VARCHAR(80)',
    },
    'row conflation context includes concrete SQL type',
);

$Local::RowRoleSource::SQL_TYPE_CALLS = 0;
$row->_invoke_type_method(Local::RowRoleType->new, 'qorm_deflate', 'name', 'value');
is($Local::RowRoleSource::SQL_TYPE_CALLS, 1, 'row Type delegation does not repeat a known concrete SQL-type probe');
is(
    $Local::RowRoleType::DELEGATED_PARAMS->{sql_type},
    'VARCHAR(80)',
    'row Type delegation restores known concrete SQL metadata when it is not forwarded',
);

$Local::RowRoleSource::SQL_TYPE_CALLS = 0;
my $deflated = $row->_invoke_type_method(Local::RowRoleType->new, 'qorm_deflate', 'unknown', 'value');
is($deflated,                             'deflated', 'row Type dispatch returns the callback result');
is($Local::RowRoleSource::SQL_TYPE_CALLS, 1,          'row Type dispatch probes an unknown concrete SQL type once');
ok(!defined($Local::RowRoleType::PARAMS->{sql_type}),           'unknown concrete SQL metadata remains undefined');
ok(!defined($Local::RowRoleType::DELEGATED_PARAMS->{sql_type}), 'delegated unknown concrete SQL metadata remains undefined');
ok(!grep(m/^_/, keys %{$Local::RowRoleType::ARGS}),             'row Type callbacks receive no private resolution arguments');

my $legacy = Local::LegacyConflateRow->new;
$Local::RowRoleSource::SQL_TYPE_CALLS = 0;
$legacy->_invoke_type_method(Local::RowRoleType->new, 'qorm_deflate', 'name', 'value');
is($Local::RowRoleSource::SQL_TYPE_CALLS,             1,             'a legacy conflation override derives concrete SQL type once');
is($Local::RowRoleType::PARAMS->{sql_type},           'VARCHAR(80)', 'a legacy conflation override retains concrete SQL metadata');
is($Local::RowRoleType::DELEGATED_PARAMS->{sql_type}, 'VARCHAR(80)', 'legacy Type delegation reuses the derived SQL metadata');
ok(!grep(m/^_/, keys %{$Local::RowRoleType::ARGS}), 'legacy conflation overrides expose no private callback arguments');

my $undefined = Local::UndefinedConflateRow->new;
$Local::RowRoleSource::SQL_TYPE_CALLS = 0;
$undefined->_invoke_type_method(Local::RowRoleType->new, 'qorm_deflate', 'name', 'value');
is($Local::RowRoleSource::SQL_TYPE_CALLS,             1,             'an explicit-undef conflation override derives SQL type once');
is($Local::RowRoleType::PARAMS->{sql_type},           'VARCHAR(80)', 'an explicit-undef conflation override derives SQL metadata');
is($Local::RowRoleType::DELEGATED_PARAMS->{sql_type}, 'VARCHAR(80)', 'explicit-undef Type delegation reuses derived SQL metadata');

my $remapped = Local::RemappedConflateRow->new;
$Local::RowRoleSource::SQL_TYPE_CALLS = 0;
$remapped->_invoke_type_method(Local::RowRoleType->new, 'qorm_deflate', 'alias', 'value');
is($Local::RowRoleSource::SQL_TYPE_CALLS, 1, 'resolvedness follows the field returned by an overriding conflation method');
ok(!defined($Local::RowRoleType::PARAMS->{sql_type}), 'remapped unknown concrete SQL metadata remains undefined');

my $post_remapped = Local::PostRemappedConflateRow->new;
$Local::RowRoleSource::SQL_TYPE_CALLS = 0;
$post_remapped->_invoke_type_method(Local::RowRoleType->new, 'qorm_deflate', 'alias', 'value');
is($Local::RowRoleSource::SQL_TYPE_CALLS, 2, 'post-probe field remapping resolves each distinct field only once');
ok(!defined($Local::RowRoleType::PARAMS->{sql_type}),           'post-probe remapped unknown SQL metadata remains undefined');
ok(!defined($Local::RowRoleType::DELEGATED_PARAMS->{sql_type}), 'post-probe remapped delegation reuses unknown SQL metadata');

my $partial = Local::PartialRowRoleProbe->new;
my %partial_args;
ok(
    lives { %partial_args = $partial->conflate_args('name', 'value') },
    'row conflation accepts a partial source without concrete SQL-type metadata support',
);
ok(!defined($partial_args{sql_type}), 'a partial source leaves concrete SQL metadata undefined');
is(
    $partial->_invoke_type_method(Local::RowRoleType->new, 'qorm_deflate', 'name', 'value'),
    'deflated',
    'Type dispatch accepts a partial source without concrete SQL-type metadata support',
);
ok(!defined($Local::RowRoleType::DELEGATED_PARAMS->{sql_type}), 'partial-source Type delegation retains unknown SQL metadata');

done_testing;
