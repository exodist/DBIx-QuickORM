# Test origin: AI
use Test2::V0;

use DBI;
use File::Temp qw/tempdir/;
use DBIx::QuickORM::Role::SQLBuilder ();

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

{

    package Local::SelectionBuilder;
    use Role::Tiny::With;

    sub new { bless {name => $_[1]}, $_[0] }

    sub qorm_and {
        my $self = shift;
        my ($left, $right) = @_;
        return Local::SelectionCondition->new($self, and => [$left, $right]);
    }

    sub qorm_or {
        my $self = shift;
        my ($left, $right) = @_;
        return Local::SelectionCondition->new($self, or => [$left, $right]);
    }

    with 'DBIx::QuickORM::Role::SQLBuilder';
}

{

    package Local::SelectionCondition;

    our $SQL_BUILDER_CALLS = 0;

    sub new {
        my $class = shift;
        my ($builder, $kind, $content) = @_;
        return bless {builder => $builder, kind => $kind, content => $content}, $class;
    }

    sub sql_builder {
        my $self = shift;
        $SQL_BUILDER_CALLS++;
        return $self->{builder};
    }

    sub kind { $_[0]->{kind} }
}

{

    package Local::MalformedBuilder;
    use Role::Tiny::With;
    sub qorm_select { return {statement => [], bind => [], source => $_[2]} }
    with 'DBIx::QuickORM::Role::SQLBuilder';
}

{

    package Local::NoBuilderAdvertisement;

    sub new         { bless {}, shift }
    sub sql_builder { undef }
}

{

    package Local::CaptureBuilder;
    use Role::Tiny::With;

    our $LAST;
    our $CAPABILITY_DIALECT;
    our $ENVELOPE_DIALECT;
    our $RESULT_DIALECT;

    sub qorm_select {
        my $self   = shift;
        my %params = @_;
        $LAST = {%params};
        return $self->qorm_envelope(
            {statement => 'SELECT 1', bind => [], source => $params{source}},
            dialect => $params{dialect},
        );
    }

    sub qorm_envelope {
        my $self = shift;
        my ($envelope, %context) = @_;
        $ENVELOPE_DIALECT = $self->dialect;
        return DBIx::QuickORM::Role::SQLBuilder::qorm_envelope($self, $envelope, %context);
    }

    sub qorm_row_to_orm {
        my $self = shift;
        my ($source, $row, %context) = @_;
        $RESULT_DIALECT = $self->dialect;
        return DBIx::QuickORM::Role::SQLBuilder::qorm_row_to_orm($self, $source, $row, %context);
    }

    sub _qorm_capability_names {
        my $self = shift;
        $CAPABILITY_DIALECT = $self->dialect;
        return 'select';
    }

    with 'DBIx::QuickORM::Role::SQLBuilder';
}

{

    package Local::OpaqueLanguageValue;
    sub new { bless {name => $_[1]}, $_[0] }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/selection.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY)');
$dbh->disconnect;

my $con           = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $base          = $con->handle('items');
my $one           = Local::SelectionBuilder->new('one');
my $two           = Local::SelectionBuilder->new('two');
my $one_condition = Local::SelectionCondition->new($one, leaf => []);
my $two_condition = Local::SelectionCondition->new($two, leaf => []);

subtest precedence => sub {
    is($base->sql_builder,                                           $con->default_sql_builder, 'connection builder is the fallback');
    is($base->where($one_condition)->sql_builder,                    $one,                      'a top-level language value advertises its builder');
    is($base->where($one_condition)->sql_builder($two)->sql_builder, $two,                      'an explicit builder wins over an advertised builder');
    is($base->order_by($one_condition)->sql_builder,                 $one,                      'a top-level ordering value may advertise its builder');
    is($base->where({nested => $one_condition})->sql_builder,        $con->default_sql_builder, 'selection does not inspect nested condition data');
    is($base->fields($one_condition)->sql_builder,                   $one,                      'a top-level field-language value may advertise its builder');
    is(
        $base->where(Local::NoBuilderAdvertisement->new)->sql_builder,
        $con->default_sql_builder,
        'an undefined builder advertisement is treated as no advertisement',
    );

    like(
        dies { my $builder = $base->where($one_condition)->order_by($two_condition)->sql_builder; return $builder },
        qr/language values advertise different SQL builders/,
        'different top-level language positions cannot advertise conflicting builders',
    );

    my $cached = $base->where($one_condition);
    $Local::SelectionCondition::SQL_BUILDER_CALLS = 0;
    is($cached->sql_builder, $one, 'the advertised builder may be cached');
    is(
        $cached->_operation_sql_builder({}),
        $one,
        'operation selection reuses the advertised builder',
    );
    is(
        $Local::SelectionCondition::SQL_BUILDER_CALLS,
        1,
        'operation selection reuses the cached builder and its cached origin',
    );
    is($cached->where($two_condition)->sql_builder, $two, 'changing language state invalidates the cached selection');
};

subtest composition => sub {
    my $from_right = $base->where({plain => 1})->and($one_condition);
    is($from_right->where->kind, 'and', 'the sole advertised builder composes the conditions');
    is($from_right->sql_builder, $one,  'the composed language value continues advertising its builder');
    ref_is($one->dialect, $con->dialect, 'and composition uses the builder-bound dialect');

    like(
        dies { my $combined = $base->where($one_condition)->and($two_condition); return $combined },
        qr/advertise different SQL builders/,
        'different advertised builders are ambiguous',
    );

    my $explicit = $base->where($one_condition)->sql_builder($two)->or($one_condition);
    is($explicit->where->kind, 'or', 'explicit builder is authoritative during composition');
    is($explicit->sql_builder, $two, 'explicit builder remains selected on the clone');
    ref_is($two->dialect, $con->dialect, 'or composition uses the builder-bound dialect');
};

subtest handle_validates_envelopes => sub {
    my $strict    = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, debug => 1);
    my $malformed = bless {}, 'Local::MalformedBuilder';
    like(
        dies { $strict->handle('items')->sql_builder($malformed)->data_only->all },
        qr/statement.*plain scalar/,
        'debug rejects malformed producer output before DBI prepare',
    );
};

subtest opaque_values_reach_the_producer => sub {
    my $capture = bless {}, 'Local::CaptureBuilder';
    my $where   = Local::OpaqueLanguageValue->new('where');
    my $order   = Local::OpaqueLanguageValue->new('order');
    my $fields  = Local::OpaqueLanguageValue->new('fields');

    $base->sql_builder($capture)->where($where)->order_by($order)->fields($fields)->data_only->all;
    ref_is($Local::CaptureBuilder::LAST->{where},        $where,        'where reaches the producer unchanged');
    ref_is($Local::CaptureBuilder::LAST->{order_by},     $order,        'order_by reaches the producer unchanged');
    ref_is($Local::CaptureBuilder::LAST->{fields}->[-1], $fields,       'a fields element survives Handle list normalization unchanged');
    ref_is($Local::CaptureBuilder::ENVELOPE_DIALECT,     $con->dialect, 'final envelope normalization reads the bound dialect');
    ref_is($Local::CaptureBuilder::RESULT_DIALECT,       $con->dialect, 'result-name normalization reads the bound dialect');

    ok($capture->qorm_supports('select'), 'capability inspection uses the connection-owned builder');
    ref_is($Local::CaptureBuilder::CAPABILITY_DIALECT, $con->dialect, 'capability reporting reads the bound dialect');
};

done_testing;
