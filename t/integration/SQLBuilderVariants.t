# Test origin: AI
use Test2::V0;

use DBIx::QuickORM::SQLBuilder::Internal;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

{

    package Local::FutureNativeRole;
    use Role::Tiny;

    sub qorm_future_native { 'future-native' }

    around _qorm_capability_names => sub {
        my $orig = shift;
        my $self = shift;
        return ($self->$orig(@_), 'future_native');
    };
}

{

    package Local::FutureNativeSQLAbstract;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
    use Role::Tiny::With qw/with/;
    with 'Local::FutureNativeRole';
}

{

    package Local::TrustedExpression;
    sub new { bless {sql => $_[1]}, $_[0] }
    sub sql { $_[0]->{sql} }
}

{

    package Local::ReusableFeatureBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
    use Role::Tiny::With qw/with/;

    our $FIELDS;

    sub qorm_select {
        my $self   = shift;
        my %params = @_;
        $FIELDS = $params{fields};
        return $self->qorm_envelope({
            statement => 'SELECT 1',
            bind      => [],
            source    => $params{source},
        });
    }

    sub _qorm_trusted_expression {
        my $self = shift;
        return Local::TrustedExpression->new($_[0]);
    }

    with 'DBIx::QuickORM::Role::SQLBuilder::QuickORMExtensions';
}

{

    package Local::JoinFieldSource;
    sub has_field     { 1 }
    sub field_db_name { 'a.id' }
}

my $column = 'DBIx::QuickORM::Schema::Table::Column';
my $source = DBIx::QuickORM::Schema::Table->new(
    name        => 'items',
    columns     => {id => $column->new(name => 'id', order => 1, affinity => 'numeric')},
    primary_key => ['id'],
);

my $native = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;
my $plus   = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;

subtest standalone_where_rejects_pagination => sub {
    for my $case (
        [Internal        => DBIx::QuickORM::SQLBuilder::Internal->new],
        [LiteralSQL      => DBIx::QuickORM::SQLBuilder::LiteralSQL->new],
        [SQLAbstractPlus => $plus],
        )
    {
        my ($name, $builder) = @$case;
        like(
            dies { $builder->qorm_where(source => $source, limit => 1) },
            qr/where\(\).*'limit' clause.*not (?:currently )?supported/,
            "$name qorm_where rejects limit instead of silently dropping it",
        );
        like(
            dies { $builder->qorm_where(source => $source, offset => 1) },
            qr/where\(\).*'offset' clause.*not (?:currently )?supported/,
            "$name qorm_where rejects offset instead of silently dropping it",
        );
    }
};

subtest grouping_clauses_are_never_silently_dropped => sub {
    my @builders = (
        [Internal        => DBIx::QuickORM::SQLBuilder::Internal->new],
        [LiteralSQL      => DBIx::QuickORM::SQLBuilder::LiteralSQL->new],
        [SQLAbstract     => $native],
        [SQLAbstractPlus => $plus],
    );

    my %operation_params = (
        select => {fields => ['id']},
        where  => {where  => {id => 1}},
        insert => {insert => {id => 1}},
        update => {update => {id => 2}},
        delete => {},
    );

    for my $case (@builders) {
        my ($name, $builder) = @$case;
        for my $operation (qw/select where insert update delete/) {
            my $method = "qorm_$operation";
            for my $clause (qw/group_by having/) {
                my @clause_cases = (
                    [structured => $clause eq 'group_by' ? ['id'] : {id => {'>' => 0}}],
                    [falsey     => '0'],
                );
                for my $clause_case (@clause_cases) {
                    my ($kind, $value) = @$clause_case;
                    my $error = dies {
                        $builder->$method(
                            source => $source,
                            %{$operation_params{$operation}},
                            $clause => $value,
                        );
                    };

                    if ($name eq 'SQLAbstract' && ($operation eq 'select' || $operation eq 'where')) {
                        like($error, qr/does not support \Q$clause\E/, "$name $operation rejects $kind $clause in its native guard");
                    }
                    elsif ($name eq 'LiteralSQL') {
                        like($error, qr/\Q${operation}()\E with a '\Q$clause\E' clause is not supported/, "$name $operation rejects $kind $clause");
                    }
                    else {
                        like($error, qr/\Q${operation}()\E with a '\Q$clause\E' clause is not currently supported/, "$name $operation rejects $kind $clause");
                    }
                }
            }
        }
    }

    for my $case (
        [Internal        => DBIx::QuickORM::SQLBuilder::Internal->new],
        [LiteralSQL      => DBIx::QuickORM::SQLBuilder::LiteralSQL->new],
        [SQLAbstractPlus => $plus],
        )
    {
        my ($name, $builder) = @$case;
        for my $operation (qw/count upsert/) {
            my $method = "qorm_$operation";
            my %params = $operation eq 'upsert' ? (insert => {id => 1}) : ();
            for my $clause (qw/group_by having/) {
                my @clause_cases = (
                    [structured => $clause eq 'group_by' ? ['id'] : {id => {'>' => 0}}],
                    [falsey     => '0'],
                );
                for my $clause_case (@clause_cases) {
                    my ($kind, $value) = @$clause_case;
                    like(
                        dies { $builder->$method(source => $source, %params, $clause => $value) },
                        qr/\Q${operation}()\E with a '\Q$clause\E' clause is not currently supported/,
                        "$name $operation rejects $kind $clause at shared-role entry",
                    );
                }
            }
        }
    }
};

subtest sibling_classes => sub {
    ok(!$native->isa('DBIx::QuickORM::SQLBuilder::SQLAbstractPlus'),     'native builder is not a Plus subclass');
    ok(!$plus->isa('DBIx::QuickORM::SQLBuilder::SQLAbstract'),           'Plus builder is not a native-builder subclass');
    ok($native->isa('DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter'), 'native builder uses the shared adapter');
    ok($plus->isa('DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter'),   'Plus builder uses the shared adapter');
};

subtest future_native_capability_is_independent => sub {
    my $future = Local::FutureNativeSQLAbstract->new;
    is($future->qorm_future_native, 'future-native', 'a future native capability can be adopted by the narrow sibling');
    ok($future->qorm_supports('future_native'), 'the narrow derivative reports its adopted native capability');
    ok(!$plus->can('qorm_future_native'),       'the overlapping Plus language does not change');
    ok(!$plus->qorm_supports('future_native'),  'Plus capability reporting remains unchanged');
};

subtest reusable_role_contracts => sub {
    for my $role (qw/Count DerivedSources StructuralSources Upsert QuickORMExtensions/) {
        my $package = "Local::Synopsis::$role";
        my $loaded  = eval qq{
            package $package;
            use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
            use Role::Tiny::With qw/with/;
            with 'DBIx::QuickORM::Role::SQLBuilder::$role';
            package main;
            $package->new;
            1;
        };
        ok($loaded, "$role synopsis composes and constructs verbatim")
            or diag $@;
    }

    my $reusable = Local::ReusableFeatureBuilder->new;
    my $count    = $reusable->qorm_count(source => $source);
    isa_ok(
        $Local::ReusableFeatureBuilder::FIELDS->[0],
        ['Local::TrustedExpression'],
        'Count embeds generated SQL through the consumer-neutral trusted-expression hook',
    );
    is($count->{result_name}, 'count', 'the reusable Count role extends its envelope structurally');

    my $fields = $reusable->_qorm_render_join_fields(
        bless({}, 'Local::JoinFieldSource'),
        ['a.id'],
    );
    isa_ok(
        $fields->[0],
        ['Local::TrustedExpression'],
        'StructuralSources embeds generated fields through the same consumer hook',
    );
};

subtest native_ceiling => sub {
    my $ordinary = $native->qorm_select(source => $source, fields => ['id'], where => {id => 1}, order_by => 'id');
    like($ordinary->{statement},                                                         qr/SELECT .* FROM .*items.* WHERE/s, 'native builder handles single-table SQL::Abstract queries');
    like(dies { $native->qorm_select(source => $source, fields => ['id'], limit => 1) }, qr/does not support limit/,          'native builder rejects QuickORM pagination');
    like(dies { $native->qorm_count(source => $source) },                                qr/does not support count/,          'native builder rejects QuickORM count');
    like(dies { $native->qorm_upsert(source => $source, insert => {id => 1}) },          qr/does not support upsert/,         'native builder rejects QuickORM upsert');
    for my $clause (qw/group_by having/) {
        like(
            dies { $native->qorm_count(source => $source, $clause => 'id') },
            qr/does not support count/,
            "native builder rejects count before inspecting $clause",
        );
        like(
            dies { $native->qorm_upsert(source => $source, insert => {id => 1}, $clause => 'id') },
            qr/does not support upsert/,
            "native builder rejects upsert before inspecting $clause",
        );
    }

    my $where = $native->qorm_where(source => $source, where => {id => 1});
    like($where->{statement}, qr/WHERE.*id.*=/, 'native qorm_where accepts a blessed source');
    like(dies { $native->qorm_where(source => $source, where => {id => 1}, limit    => 1) }, qr/does not support limit/,    'native qorm_where rejects limit');
    like(dies { $native->qorm_where(source => $source, where => {id => 1}, offset   => 1) }, qr/does not support offset/,   'native qorm_where rejects offset');
    like(dies { $native->qorm_where(source => $source, where => {id => 1}, distinct => 1) }, qr/does not support distinct/, 'native qorm_where rejects distinct');

    my $insert = $native->qorm_insert(source => $source, insert => {id => 1});
    like($insert->{statement}, qr/INSERT INTO items \(id\) VALUES \(\?\)/, 'native writes retain SQL::Abstract value semantics');
    like(
        dies { $native->qorm_insert(source => $source, insert => {id => \'DEFAULT'}) },
        qr/does not support literal write values/,
        'native writes reject the QuickORM literal-write extension',
    );
    like(
        dies { $native->qorm_insert(source => $source, insert => {id => [\'COALESCE(?, 0)', 1]}) },
        qr/does not support literal write values/,
        'native writes reject the QuickORM bound-literal extension',
    );
};

subtest plus_extensions => sub {
    my $sql = $plus->qorm_select(source => $source, fields => ['id'], limit => 1, distinct => 1);
    like($sql->{statement}, qr/SELECT DISTINCT .* LIMIT \?/, 'Plus builder preserves pagination and distinct');
    ok($plus->qorm_supports('upsert'),    'Plus reports upsert');
    ok(!$native->qorm_supports('upsert'), 'native builder does not report upsert');
};

done_testing;
