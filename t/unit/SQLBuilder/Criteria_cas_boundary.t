# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::Criteria;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;

{

    package Local::GuardCaptureBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstractPlus';

    our $DIALECT;

    sub qorm_analyze_guard {
        my $self = shift;
        my ($source, $condition, %context) = @_;
        $DIALECT = $self->dialect;
        return $self->SUPER::qorm_analyze_guard($source, $condition, %context);
    }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/cas-boundary.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE docs (id INTEGER PRIMARY KEY, revision INTEGER, note TEXT)');
$dbh->do(q{INSERT INTO docs VALUES (1, 1, 'one'), (2, 1, 'two')});
$dbh->disconnect;

my $con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $h       = $con->handle('docs');
my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;

subtest sqlabstract_analysis => sub {
    my $builder = $con->default_sql_builder;
    my $facts   = $builder->qorm_analyze_guard(
        $h->source,
        {
            revision => 1,
            -and     => [{note => {'=' => 'one'}}],
            -or      => [{id   => 1}, {id => 2}],
        },
    );

    is(
        $facts->equalities,
        [
            {field => 'note',     value => 'one', representation => 'ordinary'},
            {field => 'revision', value => 1,     representation => 'ordinary'},
        ],
        'only necessarily true SQLAbstract equalities are reported',
    );
};

subtest analyzed_guard_observation_preserves_sql_shape => sub {
    my $builder = $con->default_sql_builder;
    my $where   = {
        revision => 1,
        -and     => [{note => {'=' => 'one'}}],
    };
    my $original = {%$where, -and => [{%{$where->{'-and'}->[0]}}]};
    my $sql      = $builder->qorm_update(
        source                   => $h->source,
        update                   => {note => 'changed'},
        where                    => $where,
        _qorm_guard_observations => {
            note     => {value => 'one', representation => 'ordinary'},
            revision => {value => 1,     representation => 'ordinary'},
        },
    );

    is($where, $original, 'guard-observation marking does not mutate the caller condition');
    is(
        scalar(grep { $_->{guard_observation} } @{$sql->{bind}}),
        2,
        'each necessarily-true equality bind carries exact observation provenance',
    );
    is(
        scalar(() = $sql->{statement} =~ m/\?/g),
        3,
        'observation metadata does not duplicate guard predicates or placeholders',
    );
};

subtest mandatory_identity_stays_outside_guard_or => sub {
    my $criteria = DBIx::QuickORM::SQLBuilder::Criteria->from_hash(
        {id => 1},
        representation => 'raw',
    );
    my $sql = $con->default_sql_builder->qorm_update(
        source   => $h->source,
        update   => {note => 'grouped'},
        criteria => $criteria,
        where    => {-or => [{revision => 1}, {revision => 2}]},
    );

    like(
        $sql->{statement},
        qr/WHERE \(\s*"id" = \?\s+AND\s+\(\s*"revision" = \?\s+OR\s+"revision" = \?\s*\)\s*\)/,
        'generated CAS-shaped SQL keeps mandatory identity outside the complete OR guard',
    );
};

subtest handle_supplies_analysis_dialect => sub {
    my $builder = Local::GuardCaptureBuilder->new(quote_char => '"', name_sep => '.');
    my $row     = $h->by_id(1);

    is(
        warnings { ok($h->sql_builder($builder)->where({note => 'one'})->cas($row, {note => 'captured'}), 'captured guard succeeds') },
        [],
        'advancing the analyzed guard emits no warning',
    );
    ref_is($Local::GuardCaptureBuilder::DIALECT, $con->dialect, 'guard analysis receives the active dialect');
};

subtest expression_selected_builder_analyzes_guard => sub {
    my $builder = Local::GuardCaptureBuilder->new(quote_char => '"', name_sep => '.');
    my $expr    = $builder->literal(sql => '?', binds => ['expression selected']);
    my $row     = $h->by_id(2);
    $Local::GuardCaptureBuilder::DIALECT = undef;

    ok(
        $h->where({note => 'two'})->cas($row, {note => $expr}),
        'a literal expression may select the CAS operation builder',
    );
    ref_is(
        $Local::GuardCaptureBuilder::DIALECT,
        $con->dialect,
        'the builder selected for the update also analyzes its guard language',
    );
};

subtest literal_field_guard => sub {
    my $row = $h->by_id(1);
    my $lh  = $h->sql_builder($literal)->row($row);

    my $warning = warnings { ok($lh->cas('revision', {note => 'still one'}), 'field-list guard works under LiteralSQL') };
    like($warning, [qr/changes do not advance any guard column/], 'known field-list guard still produces the diagnostic');

    is(warnings { ok($lh->cas('revision', {revision => 2}), 'advancing field-list guard works') }, [], 'advancing the guard emits no warning');
    is($row->field('revision'),                                                                    2,  'winning raw guard updates the row facade');
};

subtest literal_opaque_guard => sub {
    my $row = $h->by_id(2);
    my $result;
    my $warning = warnings {
        $result = $h->sql_builder($literal)->where('revision = 1')->cas($row, {note => 'literal win'});
    };

    ok($result, 'opaque LiteralSQL guard is applied atomically with row identity');
    is($warning,            [],            'LiteralSQL does not guess facts or warnings from opaque SQL');
    is($row->field('note'), 'literal win', 'winning opaque guard updates the row facade');
};

done_testing;
