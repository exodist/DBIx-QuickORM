# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::Internal;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

{

    package Local::MinimalBindBuilder;
    use Object::HashBase;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder';

    sub qorm_select {
        my $self   = shift;
        my %params = @_;
        return $self->qorm_envelope({
            statement => 'SELECT ? AS id',
            bind      => [{param => 1, value => 77}],
            source    => $params{source},
        });
    }

    sub _qorm_capability_names { qw/select/ }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/conformance.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->do(q{INSERT INTO items VALUES (1, 'seed'), (2, 'other')});
$dbh->disconnect;

my $con      = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my @builders = (
    {
        name    => 'Internal',
        builder => DBIx::QuickORM::SQLBuilder::Internal->new,
        where   => sub { my ($field, $value) = @_; return {$field => $value} },
        caps    => [qw{
            condition_composition count delete derived_sources distinct guard_analysis
            generated_select_projections insert internal_sql_builder join_sources literal_expressions literal_sources
            literal_writes mandatory_criteria pagination select single_table_sources sqlabstract_native
            sqlabstract_plus stable_result_labels structural_sources update upsert where
        }],
    },
    {
        name    => 'LiteralSQL',
        builder => DBIx::QuickORM::SQLBuilder::LiteralSQL->new,
        where   => sub { my ($field, $value) = @_; return ["$field = ?", $value] },
        caps    => [qw{
            condition_composition count delete derived_sources distinct insert
            join_sources literal_expressions literal_sources literal_sql literal_writes mandatory_criteria
            pagination select single_table_sources structural_sources update upsert where
        }],
    },
    {
        name    => 'SQLAbstract',
        builder => DBIx::QuickORM::SQLBuilder::SQLAbstract->new,
        where   => sub { my ($field, $value) = @_; return {$field => $value} },
        caps    => [qw{
            condition_composition delete guard_analysis insert mandatory_criteria
            select single_table_sources sqlabstract_native update where
        }],
    },
    {
        name    => 'SQLAbstractPlus',
        builder => DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new,
        where   => sub { my ($field, $value) = @_; return {$field => $value} },
        caps    => [qw{
            condition_composition count delete derived_sources distinct guard_analysis
            generated_select_projections insert join_sources literal_expressions literal_sources literal_writes mandatory_criteria pagination
            select single_table_sources sqlabstract_native sqlabstract_plus structural_sources
            stable_result_labels update upsert where
        }],
    },
);

subtest capability_matrix => sub {
    for my $case (@builders) {
        is(
            [sort keys %{$case->{builder}->qorm_capabilities}],
            [sort @{$case->{caps}}],
            "$case->{name} reports exactly its implemented semantic capabilities",
        );
    }
};

subtest common_table_crud => sub {
    my $id = 10;
    for my $case (@builders) {
        my $builder = $case->{builder};
        my $handle  = $con->handle('items')->sql_builder($builder);

        is(
            $handle->where($case->{where}->('name', 'seed'))->data_only->one->{id},
            1,
            "$case->{name} executes its own condition language",
        );
        is($handle->by_id(1)->field('name'), 'seed', "$case->{name} applies producer-independent identity criteria");

        my $row = $handle->insert({id => $id, name => "$case->{name} insert"});
        is($row->field('id'), $id, "$case->{name} inserts structural data");

        $handle->where($case->{where}->('id', $id))->update({name => "$case->{name} update"});
        is($con->handle('items')->by_id($id)->field('name'), "$case->{name} update", "$case->{name} updates through its condition language");

        $handle->where($case->{where}->('id', $id))->delete;
        is($con->handle('items')->by_id($id), undef, "$case->{name} deletes through its condition language");
        $id++;
    }
};

subtest internal_extension_dispatch => sub {
    my $handle = $con->handle('items')->sql_builder('Internal');
    is($handle->count, 2, 'Internal dispatches semantic count through its extension role');
    my $row = $handle->upsert({id => 1, name => 'Internal upsert'});
    is($row->field('name'), 'Internal upsert', 'Internal dispatches upsert through its extension role');
    $handle->where({id => 1})->update({name => 'seed'});
};

subtest envelope_contract => sub {
    for my $case (@builders) {
        my $envelope = $case->{builder}->qorm_select(
            source => $con->handle('items')->source,
            fields => ['id'],
            where  => $case->{where}->('id', 1),
        );
        is(ref($envelope->{statement}), '', "$case->{name} returns a statement scalar");
        ref_ok($envelope->{bind}, 'ARRAY', "$case->{name} returns structured binds");
        ref_is($envelope->{source}, $con->handle('items')->source, "$case->{name} retains the source");
    }
};

subtest write_assignment_provenance => sub {
    for my $case (@builders) {
        my $envelope = $case->{builder}->qorm_update(
            source => $con->handle('items')->source,
            update => {name => 'changed'},
            where  => $case->{where}->('id', 1),
        );
        my @assignments = grep { $_->{write_assignment} } @{$envelope->{bind}};
        is(scalar(@assignments),     1,      "$case->{name} marks exactly one complete write assignment");
        is($assignments[0]->{field}, 'name', "$case->{name} marks the assigned field");

        my @predicates = grep { !exists $_->{write_assignment} } @{$envelope->{bind}};
        ok(@predicates, "$case->{name} retains the predicate bind");
        is(
            scalar(grep { $_->{write_assignment} } @predicates),
            0,
            "$case->{name} does not mark a predicate bind as an assignment",
        );
    }
};

subtest fresh_transport_containers => sub {
    for my $case (@builders) {
        my %params = (
            source => $con->handle('items')->source,
            fields => ['id'],
            where  => $case->{where}->('id', 1),
        );
        my $first  = $case->{builder}->qorm_select(%params);
        my $second = $case->{builder}->qorm_select(%params);

        ref_is_not($first,            $second,            "$case->{name} returns a fresh envelope per invocation");
        ref_is_not($first->{bind},    $second->{bind},    "$case->{name} returns a fresh bind list per invocation");
        ref_is_not($first->{bind}[0], $second->{bind}[0], "$case->{name} returns fresh bind specifications per invocation");
        $first->{bind}[0]{sent_value} = 'executor bookkeeping';
        ok(
            lives { $case->{builder}->qorm_validate_envelope($second) },
            "$case->{name} does not leak mutations from a prior envelope",
        );
    }
};

subtest minimal_custom_bind => sub {
    my $builder = Local::MinimalBindBuilder->new;
    my (@warnings, $row);
    {
        local $SIG{__WARN__} = sub { push @warnings => @_ };
        $row = $con->handle('items')->sql_builder($builder)->fields(['id'])->data_only->one;
    }
    is($row,       {id => 77}, 'a custom envelope may use a bind without a type');
    is(\@warnings, [],         'a missing optional bind type emits no warning');
};

subtest pure_sqlabstract_reference_values => sub {
    my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;
    my $value   = ['one', 'two'];
    my (@warnings, $envelope);
    {
        local $SIG{__WARN__} = sub { push @warnings => @_ };
        $envelope = $builder->qorm_insert(
            source => $con->handle('items')->source,
            insert => {id => 90, name => $value},
        );
    }

    my ($name_bind) = grep { ($_->{field} // '') eq 'name' } @{$envelope->{bind}};
    ref_is($name_bind->{value}, $value, 'pure SQLAbstract keeps an array-valued column as one bind');
    is(\@warnings, [], 'pure SQLAbstract does not reinterpret reference-valued write data');
};

done_testing;
