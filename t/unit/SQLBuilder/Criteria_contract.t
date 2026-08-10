# Test origin: AI
use Test2::V0;

use Sub::Util qw/subname/;
use DBIx::QuickORM::SQLBuilder::Criteria;
use DBIx::QuickORM::SQLBuilder::CriterionBind;
use DBIx::QuickORM::SQLBuilder::EmbeddedBind;

{

    package Local::EmptyBuilder;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::SQLBuilder';
}

{

    package Local::CriteriaRejectingBuilder;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::SQLBuilder';

    sub qorm_select {
        my $self   = shift;
        my %params = @_;
        $self->qorm_assert_no_criteria(\%params);
        return $self->qorm_envelope({statement => 'SELECT 1', bind => [], source => $params{source}});
    }
}

{

    package Local::SelectBuilder;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::SQLBuilder';

    sub qorm_select {
        my $self   = shift;
        my %params = @_;
        return $self->qorm_envelope({
            statement => 'SELECT ?',
            bind      => [{param => 1, value => 1, extra => 'kept'}],
            source    => $params{source},
            extension => 'kept',
        });
    }

    sub _qorm_capability_names { qw/select custom_semantics/ }
}

subtest partial_producers => sub {
    ok(!Local::EmptyBuilder->can('new'), 'the producer role leaves construction to its consumer');

    my $empty = bless {}, 'Local::EmptyBuilder';
    like(dies { $empty->qorm_select(source => 'x') }, qr/Local::EmptyBuilder does not support select/, 'empty producer has stable select diagnostic');
    like(dies { $empty->qorm_upsert(source => 'x') }, qr/Local::EmptyBuilder does not support upsert/, 'empty producer has stable optional-operation diagnostic');
    like(subname($empty->can('qorm_select')),         qr/qorm_select\z/,                               'fallback operation stubs have stable names');

    my $select = bless {}, 'Local::SelectBuilder';
    is($select->qorm_select(source => 'x')->{statement}, 'SELECT ?', 'partial producer implements only its operation');
    like(dies { $select->qorm_delete(source => 'x') }, qr/Local::SelectBuilder does not support delete/, 'other operations retain defaults');
};

subtest capabilities_are_copies => sub {
    my $builder = bless {}, 'Local::SelectBuilder';
    my $caps    = $builder->qorm_capabilities;
    is($caps, {select => 1, custom_semantics => 1}, 'producer reports its semantic capabilities');
    delete $caps->{select};
    ok($builder->qorm_supports('select'),  'mutating returned capabilities does not mutate producer state');
    ok(!$builder->qorm_supports('delete'), 'unsupported capability is false');
};

subtest envelope_validation => sub {
    my $builder = bless {}, 'Local::SelectBuilder';
    my $out     = $builder->qorm_select(source => 'x');
    ref_is(
        $builder->qorm_validate_envelope($out),
        $out,
        'explicit validation accepts and returns the exact extended envelope',
    );
    is($out->{extension},          'kept', 'validation preserves unknown envelope keys');
    is($out->{bind}->[0]->{extra}, 'kept', 'validation preserves unknown bind keys');

    like(
        dies { $builder->qorm_validate_envelope({bind => [], source => 'x'}) },
        qr/has no 'statement'/,
        'a missing statement is rejected',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => 'SELECT 1', source => 'x'}) },
        qr/'bind' must be an arrayref/,
        'a missing bind list is rejected',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => 'SELECT 1', bind => []}) },
        qr/has no 'source'/,
        'a missing source is rejected',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => [], bind => [], source => 'x'}) },
        qr/statement.*plain scalar/,
        'malformed statement is rejected',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => 'SELECT 1', bind => {}, source => 'x'}) },
        qr/bind.*arrayref/,
        'malformed bind container is rejected',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => 'SELECT ?', bind => [{param => 0}], source => 'x'}) },
        qr/positive integer 'param'/,
        'malformed bind position is rejected',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => 'SELECT ?, ?', bind => [{param => 1}, {param => 1}], source => 'x'}) },
        qr/repeats parameter '1'/,
        'duplicate bind positions are rejected before DBI execution',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => 'SELECT ?', bind => [{param => 1, bind_args => {}}], source => 'x'}) },
        qr/'bind_args' must be an arrayref/,
        'malformed DBI bind arguments are rejected',
    );
    like(
        dies { $builder->qorm_validate_envelope({statement => 'SELECT ?', bind => [{param => 1, sent_value => 1}], source => 'x'}) },
        qr/reserved 'sent_value'/,
        'producer envelopes cannot claim the executor-owned sent-value field',
    );
    ok(
        lives {
            $builder->qorm_validate_envelope({
                statement => 'UPDATE x SET name = ?',
                bind      => [{param => 1, field => 'name', type => 'field', write_assignment => 1}],
                source    => 'x',
            });
        },
        'a complete plain field assignment may identify itself explicitly',
    );
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'UPDATE x SET name = ?',
                bind      => [{param => 1, field => 'name', type => 'field', write_assignment => 0}],
                source    => 'x',
            });
        },
        qr/'write_assignment' must be exactly 1/,
        'the write-assignment marker has one unambiguous true value',
    );
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'UPDATE x SET name = ?',
                bind      => [{param => 1, type => 'field', write_assignment => 1}],
                source    => 'x',
            });
        },
        qr/with 'write_assignment' needs a field bind/,
        'a write assignment must identify its field',
    );
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'UPDATE x SET name = ?',
                bind      => [{param => 1, field => 'name', type => 'untyped', write_assignment => 1}],
                source    => 'x',
            });
        },
        qr/with 'write_assignment' needs a field bind/,
        'an untyped expression bind cannot claim write-assignment provenance',
    );
    ok(
        lives {
            $builder->qorm_validate_envelope({
                statement => 'UPDATE x SET name = ? WHERE id = ?',
                bind      => [{param => 1}, {param => 2, field => 'id', type => 'field', guard_observation => 1}],
                source    => 'x',
            });
        },
        'an exact field predicate may identify itself as a guard observation',
    );
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'UPDATE x SET name = ? WHERE id = ?',
                bind      => [{param => 1}, {param => 2, field => 'id', type => 'field', guard_observation => 0}],
                source    => 'x',
            });
        },
        qr/'guard_observation' must be exactly 1/,
        'the guard-observation marker has one unambiguous true value',
    );
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'UPDATE x SET name = ? WHERE id = ?',
                bind      => [{param => 1}, {param => 2, type => 'untyped', guard_observation => 1}],
                source    => 'x',
            });
        },
        qr/with 'guard_observation' needs a field bind/,
        'an untyped predicate cannot claim guard-observation provenance',
    );

    my $opaque    = {shared => 1};
    my $bind_args = [4];
    my $bind      = [{param => 1, value => 1, bind_args => $bind_args, opaque => $opaque}];
    my $envelope  = {
        statement => 'SELECT ?',
        bind      => $bind,
        source    => 'x',
        opaque    => $opaque,
    };
    my $structured = $builder->qorm_envelope($envelope);
    ref_is($structured,                           $envelope,  'normal-mode envelope handling returns the producer envelope itself');
    ref_is($structured->{bind},                   $bind,      'normal-mode envelope handling does not copy the bind list');
    ref_is($structured->{bind}->[0]->{bind_args}, $bind_args, 'normal-mode envelope handling does not copy bind arguments');
    ref_is($structured->{opaque},                 $opaque,    'unknown envelope extension values remain opaque');
    ref_is($structured->{bind}->[0]->{opaque},    $opaque,    'unknown bind extension values remain opaque');
    ref_is(
        $builder->qorm_validate_envelope($structured),
        $structured,
        'explicit validation is observational and returns the exact envelope',
    );
};

subtest immutable_criteria => sub {
    my $bind_args = [4];
    my $nested    = {ids => [1, 2]};
    my $criteria  = DBIx::QuickORM::SQLBuilder::Criteria->new(
        equalities => [{field => 'id', value => $nested, representation => 'raw', bind_args => $bind_args}],
    );
    $bind_args->[0] = 9;
    $nested->{ids}->[0] = 9;

    my $first = $criteria->equalities;
    is(
        $first,
        [{field => 'id', value => {ids => [1, 2]}, representation => 'raw', bind_args => [4]}],
        'constructor copied nested caller data',
    );
    $first->[0]->{field}             = 'changed';
    $first->[0]->{value}->{ids}->[0] = 10;
    $first->[0]->{bind_args}->[0]    = 10;
    is(
        $criteria->equalities,
        [{field => 'id', value => {ids => [1, 2]}, representation => 'raw', bind_args => [4]}],
        'accessor returns a structurally independent copy',
    );

    like(
        dies { DBIx::QuickORM::SQLBuilder::Criteria->new(equalities => [{field => 'id', representation => 'other'}]) },
        qr/ordinary.*raw/,
        'unknown representation is rejected',
    );
    is(
        DBIx::QuickORM::SQLBuilder::Criteria->from_hash({a => 1, b => 2}, fields => [qw/b a/])->equalities,
        [
            {field => 'b', value => 2, representation => 'ordinary'},
            {field => 'a', value => 1, representation => 'ordinary'},
        ],
        'from_hash can preserve a caller-specified identity-field order',
    );
    like(
        dies { DBIx::QuickORM::SQLBuilder::Criteria->from_hash({a => 1}, fields => [qw/a b/]) },
        qr/field 'b' is absent/,
        'from_hash rejects a selected field missing from the values hash',
    );

    my $rejecting = bless {}, 'Local::CriteriaRejectingBuilder';
    like(
        dies { $rejecting->qorm_select(source => 'x', criteria => $criteria) },
        qr/does not support mandatory criteria/,
        'a criteria-unaware producer has a uniform fail-fast helper',
    );
    ok(
        lives { $rejecting->qorm_select(source => 'x', criteria => DBIx::QuickORM::SQLBuilder::Criteria->new) },
        'empty mandatory criteria are harmless for a partial producer',
    );
};

subtest immutable_bind_markers => sub {
    my $value     = {nested => [1]};
    my $bind_args = [4];
    my $criterion = DBIx::QuickORM::SQLBuilder::CriterionBind->new(
        value             => $value,
        representation    => 'raw',
        bind_args         => $bind_args,
        guard_observation => 1,
    );
    ref_is($criterion->value,     $value,     'private criterion marker retains its trusted value');
    ref_is($criterion->bind_args, $bind_args, 'private criterion marker retains its trusted bind arguments');
    is($criterion->guard_observation, 1, 'private criterion marker retains guard-observation provenance');

    my $spec     = {value => {nested => [1]}, bind_args => [4]};
    my $embedded = DBIx::QuickORM::SQLBuilder::EmbeddedBind->new($spec);
    ref_is($embedded->spec, $spec, 'private embedded marker retains its trusted specification');
};

subtest fetched_key_collision => sub {
    my $builder = bless {}, 'Local::EmptyBuilder';
    my $source  = bless {}, 'Local::AliasedSource';
    is($builder->qorm_row_to_orm($source, {id_db => 2, extra => 3}), {id => 2, extra => 3}, 'known database keys translate and unknown keys pass through');
    like(
        dies { $builder->qorm_row_to_orm($source, {id_db => 2, id => 3}) },
        qr/both map to ORM field 'id'/,
        'translation collision croaks instead of overwriting a value',
    );
};

{

    package Local::AliasedSource;
    sub field_orm_name { $_[1] eq 'id_db' ? 'id' : $_[1] }
}

done_testing;
