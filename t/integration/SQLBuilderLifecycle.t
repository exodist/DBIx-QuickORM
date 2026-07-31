# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/refaddr/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::Internal;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

{

    package Local::AdvertisedBuilder;

    sub new         { bless {builder => $_[1]}, $_[0] }
    sub sql_builder { $_[0]->{builder} }
}

{

    package Local::NoConflictDialect;
    use parent 'DBIx::QuickORM::Dialect';

    sub dialect_name         { 'NoConflict' }
    sub supports_on_conflict { 0 }
}

{

    package Local::BacktickDialect;
    use parent 'DBIx::QuickORM::Dialect';

    sub dialect_name              { 'Backtick' }
    sub identifier_quote_char     { '`' }
    sub identifier_name_separator { '.' }
}

{

    package Local::RoleOnlyBuilder;
    use Object::HashBase;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder';

    $INC{'Local/RoleOnlyBuilder.pm'} = __FILE__;
}

{

    package Local::FailingRebindBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::LiteralSQL';

    our $FAIL_REBIND = 0;

    sub _qorm_dialect_rebound {
        my $self = shift;
        die "builder rebind failed\n" if $FAIL_REBIND;
        return $self->SUPER::_qorm_dialect_rebound(@_);
    }

    $INC{'Local/FailingRebindBuilder.pm'} = __FILE__;
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/builders.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->disconnect;

my $con = DBIx::QuickORM->quick(
    credentials         => {dsn => $dsn},
    default_sql_builder => 'LiteralSQL',
);
my $base = $con->handle('items');

isa_ok($con->default_sql_builder, 'DBIx::QuickORM::SQLBuilder::LiteralSQL');
ref_is($con->default_sql_builder->dialect, $con->dialect, 'default builder is bound to the connection dialect');

my $short = $base->sql_builder('SQLAbstractPlus')->sql_builder;
my $full  = $base->sql_builder('DBIx::QuickORM::SQLBuilder::SQLAbstractPlus')->sql_builder;
my $plus  = $base->sql_builder('+DBIx::QuickORM::SQLBuilder::SQLAbstractPlus')->sql_builder;
ref_is($short,          $full,         'short and prefixed names resolve to one class-cached instance');
ref_is($short,          $plus,         'leading-plus names resolve to the same class-cached instance');
ref_is($short->dialect, $con->dialect, 'class-cached builder is dialect-bound');
ok(
    $base->sql_builder('+Local::RoleOnlyBuilder')->sql_builder->isa('Local::RoleOnlyBuilder'),
    'Object::HashBase supplies construction for a class-selected partial builder',
);

my ($direct_sqlabstract, @direct_sqlabstract_bind) =
    DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new->where({id => 3});
like($direct_sqlabstract, qr/id = \?/, 'the upstream-backed facade renders direct calls');
is(\@direct_sqlabstract_bind, [3], 'the upstream-backed facade keeps SQL::Abstract flat binds');

my $internal = $base->sql_builder('Internal')->sql_builder;
my $conflict = ['id' => {name => 'updated'}];
my ($conflict_sql, @conflict_bind) = $internal->insert(
    'items',
    {id          => 7,         name      => 'inserted'},
    {on_conflict => $conflict, returning => 'id'},
);
like(
    $conflict_sql,
    qr/INSERT INTO .*items.* ON CONFLICT \(.*id.*\) DO UPDATE SET .*name.* = \? RETURNING .*id/i,
    'Internal renders structured on_conflict before returning',
);
is(\@conflict_bind, [7, 'inserted', 'updated'],    'conflict update binds follow insert binds');
is($conflict,       ['id' => {name => 'updated'}], 'conflict input is not mutated');

my $bad_value       = sub { return };
my $failed_conflict = ['id' => {name => $bad_value}];
ok(
    dies { $internal->insert('items', {id => 10}, {on_conflict => $failed_conflict}) },
    'an unsupported conflict value fails during rendering',
);
is($failed_conflict->[0], 'id', 'a failed conflict render leaves its target unchanged');
ref_is($failed_conflict->[1]->{name}, $bad_value, 'a failed conflict render leaves its value unchanged');

my ($nothing_sql) = $internal->insert('items', {id => 8}, {on_conflict => undef});
like($nothing_sql, qr/ON CONFLICT DO NOTHING/i, 'undef on_conflict renders DO NOTHING');

my $unsupported_dialect = Local::NoConflictDialect->new(dbh => $con->dbh, db_name => 'main');
my $unsupported_builder = DBIx::QuickORM::SQLBuilder::Internal->new(dialect => $unsupported_dialect);
like(
    dies { $unsupported_builder->insert('items', {id => 9}, {on_conflict => undef}) },
    qr/Dialect 'NoConflict' does not support on_conflict/,
    'on_conflict fails before rendering on an unsupported dialect',
);
my $base_dialect = DBIx::QuickORM::Dialect->new(dbh => $con->dbh, db_name => 'main');
ok(!$base_dialect->supports_on_conflict, 'the base dialect capability is conservative');
ok($con->dialect->supports_on_conflict,  'SQLite explicitly reports on_conflict support');

my $backtick_dialect = Local::BacktickDialect->new(dbh => $con->dbh, db_name => 'main');
my $derived_quoting  = DBIx::QuickORM::SQLBuilder::LiteralSQL->new(dialect => $backtick_dialect);
my $quoted_select    = $derived_quoting->qorm_select(
    source => $base->source,
    fields => ['id'],
);
like($quoted_select->{statement}, qr/SELECT `id` FROM `items`/, 'constructor defaults yield to dialect-derived quoting');

my $undefined_quoting = DBIx::QuickORM::SQLBuilder::LiteralSQL->new(
    dialect    => $backtick_dialect,
    quote_char => undef,
    name_sep   => undef,
);
my $undefined_select = $undefined_quoting->qorm_select(
    source => $base->source,
    fields => ['id'],
);
like($undefined_select->{statement}, qr/SELECT `id` FROM `items`/, 'undefined quote options still request dialect defaults');
like(
    dies { DBIx::QuickORM::SQLBuilder::LiteralSQL->new(quote_char => '') },
    qr/quote_char must be a non-empty plain scalar/,
    'an empty quote character is rejected',
);
like(
    dies { DBIx::QuickORM::SQLBuilder::LiteralSQL->new(name_sep => '') },
    qr/name_sep must be a non-empty plain scalar/,
    'an empty identifier separator is rejected',
);

my $explicit = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new(
    quote_char => '`',
    name_sep   => '::',
);
my $explicit_handle = $base->sql_builder($explicit);
ref_is($explicit_handle->sql_builder, $explicit, 'an unbound explicit instance is adopted without cloning');
is($explicit->{quote_char}, '`',  'explicit quote configuration survives adoption');
is($explicit->{name_sep},   '::', 'explicit separator configuration survives adoption');

my $old_dialect = $con->dialect;
$con->reconnect;
isnt($con->dialect, $old_dialect, 'reconnect replaces the dialect object');
ref_is($explicit_handle->sql_builder, $explicit,     'a long-lived handle retains its builder across reconnect');
ref_is($explicit->dialect,            $con->dialect, 'the retained builder is rebound to the replacement dialect');
is($explicit->{quote_char}, '`',  'rebind preserves an explicit quote character');
is($explicit->{name_sep},   '::', 'rebind preserves an explicit name separator');
like(
    dies { $explicit->_qorm_rebind_dialect(undef, $con) },
    qr/dialect must be a DBIx::QuickORM::Dialect object/,
    'dialect rebinding validates its replacement',
);

my $failing_rebind_con = DBIx::QuickORM->quick(
    credentials         => {dsn => $dsn},
    default_sql_builder => '+Local::FailingRebindBuilder',
);
my $failing_rebind_handle = $failing_rebind_con->handle('items');
$Local::FailingRebindBuilder::FAIL_REBIND = 1;
like(
    dies { $failing_rebind_con->reconnect },
    qr/builder rebind failed/,
    'reconnect propagates SQL-builder rebind failure',
);
ok(!$failing_rebind_con->connected, 'builder rebind failure releases the replacement DBH');
is($failing_rebind_con->dialect, undef, 'builder rebind failure quarantines the replacement dialect');
like(
    dies { $failing_rebind_handle->first },
    qr/unavailable because reconnect failed.*builder rebind failed/s,
    'builder rebind failure leaves retained Handles quarantined',
);
$Local::FailingRebindBuilder::FAIL_REBIND = 0;
ok(lives { $failing_rebind_con->reconnect }, 'a later reconnect retries builder rebinding');
ok($failing_rebind_con->dbh->ping,           'the recovered builder Connection is usable');

my $prototype = DBIx::QuickORM::SQLBuilder::LiteralSQL->new(
    quote_char => '`',
    name_sep   => '::',
);
my $prototype_con = DBIx::QuickORM->quick(
    credentials         => {dsn => $dsn},
    default_sql_builder => $prototype,
);
isnt($prototype_con->default_sql_builder, $prototype, 'an ORM-level builder instance is a prototype');
is($prototype_con->default_sql_builder->{quote_char}, '`', 'the connection copy retains prototype configuration');

my $prototype_orm = $prototype_con->orm;
my $parallel_con  = $prototype_orm->connect;
ok(
    refaddr($parallel_con->default_sql_builder) != refaddr($prototype_con->default_sql_builder),
    'two connections receive distinct copies of an ORM-level builder prototype',
);
my $replacement_con = $prototype_orm->reconnect;
ok(
    $replacement_con->default_sql_builder->isa('DBIx::QuickORM::SQLBuilder::LiteralSQL'),
    'ORM reconnect can reuse a blessed default-builder prototype',
);
$parallel_con->disconnect;

my $internal_prototype = DBIx::QuickORM::SQLBuilder::Internal->new;
my $internal_con       = DBIx::QuickORM->quick(
    credentials         => {dsn => $dsn},
    default_sql_builder => $internal_prototype,
);
my $internal_parallel = $internal_con->orm->connect;
my $internal_one      = $internal_con->default_sql_builder;
my $internal_two      = $internal_parallel->default_sql_builder;
isnt(
    refaddr($internal_one->{expand}),
    refaddr($internal_prototype->{expand}),
    'a connection copy owns its nested expander registry',
);
isnt(
    refaddr($internal_one->{expand}),
    refaddr($internal_two->{expand}),
    'parallel connections own independent expander registries',
);
$internal_one->{expand}->{local_probe} = '_local_probe';
ok(!exists($internal_two->{expand}->{local_probe}),       'mutating one private registry cannot affect another connection');
ok(!exists($internal_prototype->{expand}->{local_probe}), 'mutating a connection copy cannot affect its ORM prototype');
$internal_parallel->disconnect;

my $other = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
isa_ok($other->default_sql_builder, 'DBIx::QuickORM::SQLBuilder::Internal');
like(
    dies { my $handle = $other->handle('items')->sql_builder($explicit); return $handle },
    qr/already owned by another connection/,
    'an owned instance cannot cross connections',
);

my $foreign_dialect = DBIx::QuickORM::SQLBuilder::LiteralSQL->new(
    dialect => $other->dialect,
);
like(
    dies { my $handle = $base->sql_builder($foreign_dialect); return $handle },
    qr/already bound to another dialect/,
    'an unowned instance pre-bound to another dialect is rejected',
);

my $advertised = Local::AdvertisedBuilder->new($explicit);
like(
    dies { my $builder = $other->handle('items')->where($advertised)->sql_builder; return $builder },
    qr/already owned by another connection/,
    'an advertised builder follows the same cross-connection ownership rule',
);

my $collected_id;
{
    my $temporary = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
    $collected_id = refaddr($temporary);
    $other->_resolve_sql_builder($temporary);
}
ok(
    exists($other->{sql_builder_instances}->{$collected_id})
        && !defined($other->{sql_builder_instances}->{$collected_id}),
    'the registry exposes a collected weak builder before its next use',
);
$other->_resolve_sql_builder('Internal');
ok(
    exists($other->{sql_builder_instances}->{$collected_id}),
    'a class-cache hit does not sweep the weak instance registry',
);
my $replacement = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
$other->_resolve_sql_builder($replacement);
ok(
    !scalar(grep { !defined($_) } values %{$other->{sql_builder_instances}}),
    'adopting a new builder reaps collected weak registry entries',
);

done_testing;
