# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Storable qw/dclone/;

use SQL::Abstract;
use DBIx::QuickORM::SQLBuilder::CriterionBind;
use DBIx::QuickORM::SQLBuilder::Internal::Engine;
use DBIx::QuickORM::SQLBuilder::Internal;

my $reference_exact = SQL::Abstract->VERSION eq '2.000001';
note('SQL::Abstract is not 2.000001; exact differential assertions are skipped')
    unless $reference_exact;
is(
    DBIx::QuickORM::SQLBuilder::Internal::Engine->VERSION,
    DBIx::QuickORM::SQLBuilder::Internal->VERSION,
    'the derived engine ships at the distribution version',
);

sub compare_call {
    my ($name, $options, $method, $args) = @_;

    my $internal = DBIx::QuickORM::SQLBuilder::Internal::Engine->new(%$options);
    my $in_args  = dclone($args);
    my @internal = $internal->$method(@$in_args);

    SKIP: {
        skip 'exact differentials require SQL::Abstract 2.000001', 1
            unless $reference_exact;

        my $upstream = SQL::Abstract->new(%$options);
        my $up_args  = dclone($args);

        is(
            \@internal,
            [$upstream->$method(@$up_args)],
            "$name produces the SQL::Abstract 2 result",
        );
    }
    is($in_args, $args, "$name does not mutate its input");
}

my @constructor_cases = (
    [defaults       => {}],
    [lower_case     => {case            => 'lower'}],
    [and_logic      => {logic           => 'and'}],
    [like_compare   => {cmp             => 'like'}],
    [custom_boolean => {sqltrue         => 'TRUE', sqlfalse => 'FALSE'}],
    [conversion     => {convert         => 'upper'}],
    [quoted         => {quote_char      => '`',        name_sep    => '.'}],
    [paired_quotes  => {quote_char      => ['[', ']'], name_sep    => '.'}],
    [escaped_quotes => {quote_char      => '"',        escape_char => '\\'}],
    [column_binds   => {bindtype        => 'columns'}],
    [array_values   => {array_datatypes => 1}],
);

for my $case (@constructor_cases) {
    my ($name, $options) = @$case;
    compare_call(
        "constructor option $name",
        $options,
        where => [{alpha => 1, beta => {-in => [2, 3]}}],
    );
}

compare_call(
    'select with literal and nested condition',
    {quote_char => '`', name_sep => '.'},
    select => [
        'people',
        ['id', 'name'],
        {-or   => [{status => 'active'}, {score => {'>' => 7}}]},
        {-desc => 'name'},
    ],
);
compare_call('insert with returning', {}, insert => ['people', {name => 'A'}, {returning => 'id'}]);
compare_call('update with returning', {}, update => ['people', {name => 'B'}, {id => 4}, {returning => 'id'}]);
compare_call('delete with returning', {}, delete => ['people', {id => 5}, {returning => 'id'}]);
compare_call('bound literal',         {}, where  => [{score => \['coalesce(?, 0)', 9]}]);

compare_call(
    'core projection pair meaning',
    {},
    select => ['t', [[foo => 'bar']]],
);
compare_call(
    'core fourth-argument order meaning',
    {},
    select => ['t', '*', undef, {limit => 10}],
);
compare_call(
    'More-shaped value retains core meaning',
    {},
    where => [{payload => [{dbd_attrs => {pg_type => 3802}}, 'value']}],
);

my $marker = DBIx::QuickORM::SQLBuilder::CriterionBind->new(
    value          => 'raw-id',
    representation => 'raw',
    bind_args      => [12],
);
my $column_engine = DBIx::QuickORM::SQLBuilder::Internal::Engine->new(bindtype => 'columns');
my ($marker_sql, @marker_bind) = $column_engine->where({id => {-value => $marker}});
like($marker_sql, qr/id = \?/, 'blessed -value marker renders as a placeholder');
is($marker_bind[0][0], 'id', 'blessed -value marker retains its column');
ref_is($marker_bind[0][1], $marker, 'blessed -value marker passes through by identity');

my $up_extra = $reference_exact ? SQL::Abstract->new->plugin('+ExtraClauses') : undef;
my $in_extra = DBIx::QuickORM::SQLBuilder::Internal::Engine->new;

my @extra_cases = (
    [
        'nested CTE and set operation',
        select => [{
            with => [
                seed => {
                    -select => {
                        select => '*',
                        from   => 'source',
                        where  => {marker => 'cte-marker'},
                    }
                }
            ],
            select    => '*',
            from      => 'seed',
            where     => {marker => 'outer-marker'},
            union_all => {
                -select => {
                    select => '*',
                    from   => 'other',
                    where  => {marker => 'union-marker'},
                }
            },
        }],
        [qw/cte-marker outer-marker union-marker/],
    ],
    [
        'intersect boundary',
        select => [{
            select    => '*',
            from      => 'left_source',
            where     => {marker => 'left-marker'},
            intersect => {
                -select => {
                    select => '*',
                    from   => 'right_source',
                    where  => {marker => 'intersect-marker'},
                }
            },
        }],
        [qw/left-marker intersect-marker/],
    ],
    [
        'except boundary',
        select => [{
            select => '*',
            from   => 'left_source',
            where  => {marker => 'left-marker'},
            except => {
                -select => {
                    select => '*',
                    from   => 'right_source',
                    where  => {marker => 'except-marker'},
                }
            },
        }],
        [qw/left-marker except-marker/],
    ],
    [
        'where-position subquery boundary',
        select => [{
            select => '*',
            from   => 'outer_source',
            where  => {
                -and => [
                    {marker => 'outer-before'},
                    {
                        id => {
                            -in => {
                                -select => {
                                    select => 'id',
                                    from   => 'inner_source',
                                    where  => {marker => 'inner-marker'},
                                }
                            }
                        }
                    },
                    {other_marker => 'outer-after'},
                ],
            },
        }],
        [qw/outer-before inner-marker outer-after/],
    ],
    [
        'insert-select boundary',
        insert => [{
            into   => 'target',
            fields => ['value'],
            select => {
                select => 'value',
                from   => 'source',
                where  => {marker => 'insert-select-marker'},
            },
        }],
        ['insert-select-marker'],
    ],
    [
        'update-from boundary',
        update => [{
            update => 'target',
            set    => {value => 'set-marker'},
            from   => 'source',
            where  => {'source.id' => 'where-marker'},
        }],
        [qw/set-marker where-marker/],
    ],
    [
        'delete-using boundary',
        delete => [{
            from  => 'target',
            using => 'source',
            where => {'source.marker' => 'delete-marker'},
        }],
        ['delete-marker'],
    ],
);

for my $case (@extra_cases) {
    my ($name, $method, $args, $expected_bind) = @$case;
    my @internal = $in_extra->$method(@{dclone($args)});
    SKIP: {
        skip 'exact differentials require SQL::Abstract 2.000001', 1
            unless $reference_exact;
        my @upstream = $up_extra->$method(@{dclone($args)});
        is(\@internal, \@upstream, "$name matches ExtraClauses");
    }
    is([@internal[1 .. $#internal]], $expected_bind, "$name preserves nested bind order");
}

{

    package Local::LegacyHooks;
    use parent 'DBIx::QuickORM::SQLBuilder::Internal::Engine';

    sub _table               { 'BROKEN TABLE' }
    sub _order_by            { 'BROKEN ORDER' }
    sub _select_fields       { 'BROKEN FIELDS' }
    sub _where_field_IN      { 'BROKEN IN' }
    sub _where_field_BETWEEN { 'BROKEN BETWEEN' }
    sub _insert_returning    { 'BROKEN INSERT' }
    sub _update_returning    { 'BROKEN UPDATE' }
    sub _delete_returning    { 'BROKEN DELETE' }
}

my $base        = DBIx::QuickORM::SQLBuilder::Internal::Engine->new;
my $legacy      = Local::LegacyHooks->new;
my $second_base = DBIx::QuickORM::SQLBuilder::Internal::Engine->new;
ok(!$base->can('install_extra_clauses'), 'ExtraClauses installation is not a public engine method');
ref_is(
    $base->{expand}->{select},
    $second_base->{expand}->{select},
    'static ExtraClauses dispatch is shared between engine instances',
);
ok(!$base->can('expander'),   'dispatch registry mutation is not public');
ok(!$base->can('renderer'),   'render registry mutation is not public');
ok(!$base->can('clauses_of'), 'statement clause mutation is not public');
$second_base->_install_extra_clauses;
is(
    [$second_base->_qorm_engine_clauses_of('select')],
    [$base->_qorm_engine_clauses_of('select')],
    'the private ExtraClauses installation is idempotent',
);

my @empty_select = $base->select('thing', [], {id => 1});
is(
    \@empty_select,
    ['FROM thing WHERE id = ?', 1],
    'an empty select list retains the generic empty-render guard',
);
my @legacy_calls = (
    [select => ['thing', ['id'], {id => {-in => [1, 2]}}, {-asc => 'id'}]],
    [where  => [{id => {-between => [1, 2]}}, {-asc => 'id'}]],
    [insert => ['thing', {id => 1}, {returning => 'id'}]],
    [update => ['thing', {id => 2}, {id => 1}, {returning => 'id'}]],
    [delete => ['thing', {id => 2}, {returning => 'id'}]],
);

for my $call (@legacy_calls) {
    my ($method, $args) = @$call;
    is(
        [$legacy->$method(@{dclone($args)})],
        [$base->$method(@{dclone($args)})],
        "legacy $method hooks do not rewire Internal",
    );
}

like(
    dies { DBIx::QuickORM::SQLBuilder::Internal::Engine->new(lazy_join_sql_parts => 1) },
    qr/\Q[DBIx::QuickORM::SQLBuilder::Internal::Engine::new] Fatal:\E.*lazy_join_sql_parts is not supported by the Internal SQL builder/,
    'lazy statement parts fail with a stable diagnostic',
);
ok(
    lives { DBIx::QuickORM::SQLBuilder::Internal::Engine->new(lazy_join_sql_parts => 0) },
    'an explicitly disabled lazy statement-part option remains a no-op',
);
like(
    dies { $base->plugin('+Anything') },
    qr/Internal SQL builder does not support external SQL::Abstract plugins/,
    'external plugin loading fails with a stable diagnostic',
);

like(
    dies { $base->not_a_documented_method('value') },
    qr/AUTOLOAD invoked for method name not_a_documented_method and allow_autoload option not set/,
    'AUTOLOAD is disabled by default',
);
is(
    [$base->generate('update', {name => 'Ada'})],
    ['UPDATE SET name = ?', 'Ada'],
    'generate renders its documented statement fragments',
);
my $autoload = DBIx::QuickORM::SQLBuilder::Internal::Engine->new(allow_autoload => 1);
is(
    [$autoload->custom_clause({name => 'Ada'})],
    [$autoload->generate('custom_clause', {name => 'Ada'})],
    'enabled AUTOLOAD delegates to generate',
);
is($autoload->DESTROY, 1, 'DESTROY is a harmless no-op');

my $clone = $base->clone;
isa_ok($clone, 'DBIx::QuickORM::SQLBuilder::Internal::Engine');
my $instance_new = $base->new(case => 'lower');
isa_ok($instance_new, 'DBIx::QuickORM::SQLBuilder::Internal::Engine');

my $facade = DBIx::QuickORM::SQLBuilder::Internal->new;
isa_ok($facade, 'DBIx::QuickORM::SQLBuilder::Internal::Engine');
ok($facade->DOES('DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration'), 'facade consumes shared integration');
ok($facade->DOES('DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions'),     'facade consumes extension umbrella');
ref_is(
    $facade->can('qorm_select'),
    DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration->can('qorm_select'),
    'the integration role owns qorm_select after role composition',
);
ref_is(
    $facade->can('qorm_count'),
    DBIx::QuickORM::Role::SQLBuilder::Count->can('qorm_count'),
    'the extension role owns qorm_count after role composition',
);

my ($facade_where, @facade_bind) = $facade->where({alpha => 1, beta => 2});
like($facade_where, qr/alpha = \?.*beta = \?/, 'the facade renders a direct where expression');
is(\@facade_bind, [1, 2], 'the facade defaults to SQL::Abstract flat binds');

my $qorm_select = $facade->qorm_select(
    source   => 'thing',
    fields   => ['id'],
    where    => {kind => 'where-marker'},
    distinct => 1,
    limit    => 10,
    offset   => 5,
);
like(
    $qorm_select->{statement},
    qr/^SELECT DISTINCT id FROM thing WHERE kind = \? LIMIT \? OFFSET \?$/i,
    'Internal renders QuickORM select clauses structurally',
);
is(
    [map { $_->{value} } @{$qorm_select->{bind}}],
    ['where-marker', 10, 5],
    'the structural select preserves bind order',
);
is(
    [map { $_->{type} } @{$qorm_select->{bind}}],
    [qw/field limit offset/],
    'qorm calls retain structured bind types',
);

{

    package Local::InternalExports;
    DBIx::QuickORM::SQLBuilder::Internal->import(qw/is_plain_value is_literal_value is_undef_value/);
}
ok(Local::InternalExports::is_plain_value('value'),    'facade exports is_plain_value');
ok(Local::InternalExports::is_literal_value(\'NOW()'), 'facade exports is_literal_value');
ok(Local::InternalExports::is_undef_value(undef),      'facade exports is_undef_value');

done_testing;
