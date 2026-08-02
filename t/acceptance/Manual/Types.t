# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;
use DBIx::QuickORM::Type::JSON;
use DBIx::QuickORM::Type::UUID;
use DBIx::QuickORM::Util qw/masked/;

{

    package Local::Manual::CSVType;
    use DBIx::QuickORM::Util qw/parse_conflate_args/;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_affinity { 'string' }

    sub qorm_value_type {
        my $class  = shift;
        my $params = parse_conflate_args(class => $class, @_);
        return 'inflated' if ref($params->{value}) eq 'ARRAY';
        return 'raw' unless ref($params->{value});
        return undef;
    }

    sub qorm_inflate {
        my $class  = shift;
        my $params = parse_conflate_args(class => $class, @_);
        my $value  = $params->{value};
        return undef unless defined $value;
        return $value if ref($value) eq 'ARRAY';
        return [split m/,/, $value];
    }

    sub qorm_deflate {
        my $class  = shift;
        my $params = parse_conflate_args(class => $class, @_);
        my $value  = $params->{value};
        return undef  unless defined $value;
        return $value unless ref($value);
        return join ',' => @$value;
    }

    sub qorm_compare {
        my $class = shift;
        my ($left, $right) = @_;
        $left  = $class->qorm_inflate(value => $left);
        $right = $class->qorm_inflate(value => $right);
        return join(',', @{$left // []}) eq join(',', @{$right // []});
    }

    sub qorm_register_type {
        my $self = shift;
        my ($types, $affinities) = @_;
        my $class = ref($self) || $self;

        $types->{csv} //= $class;
        push @{$affinities->{string}} => sub {
            my %params = @_;
            return $class if defined($params{name})    && $params{name}    =~ m/tags?/i;
            return $class if defined($params{db_name}) && $params{db_name} =~ m/tags?/i;
            return;
        };
    }

    $INC{'Local/Manual/CSVType.pm'} = __FILE__;
}

# Acceptance contract: DBIx::QuickORM::Manual::Types / BUILT-IN TYPES / JSON
my $json = {answer => 42, nested => [qw{a b}]};
my $raw  = DBIx::QuickORM::Type::JSON->qorm_deflate(value => $json);

is(DBIx::QuickORM::Type::JSON->qorm_inflate(value => $raw), $json, 'JSON deflates and inflates losslessly');
ok(
    DBIx::QuickORM::Type::JSON->qorm_compare($raw, {nested => [qw{a b}], answer => 42}),
    'JSON comparison is structural and independent of key order',
);
is(DBIx::QuickORM::Type::JSON->qorm_value_type(value => {}),   'inflated', 'a JSON reference is classified as inflated');
is(DBIx::QuickORM::Type::JSON->qorm_value_type(value => '42'), undef,      'a JSON scalar remains representation-ambiguous');

# Acceptance contract: DBIx::QuickORM::Manual::Types / BUILT-IN TYPES / UUID
my $uuid   = DBIx::QuickORM::Type::UUID->new;
my $packed = DBIx::QuickORM::Type::UUID->qorm_deflate(value => $uuid, affinity => 'binary');

like($uuid, qr/^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$/, 'UUID new returns canonical hyphenated text');
is(length($packed), 16, 'binary UUID deflation produces sixteen bytes');
is(
    DBIx::QuickORM::Type::UUID->qorm_inflate(value => $packed),
    $uuid,
    'binary UUID inflates to the canonical string',
);

# Acceptance contract: DBIx::QuickORM::Manual::Types / APPLYING A TYPE TO A COLUMN
subtest 'explicit type names follow the documented DSL contract' => sub {
    is(type('JSON'),                    'DBIx::QuickORM::Type::JSON', 'a bare type name resolves below DBIx::QuickORM::Type');
    is(type('+Local::Manual::CSVType'), 'Local::Manual::CSVType',     'a leading plus preserves a fully-qualified type name');

    my $instance = bless({}, 'Local::Manual::CSVType');
    like(
        dies { type($instance) },
        qr/cannot use a blessed instance of the type/,
        'an already-built type object is rejected',
    );
    like(
        dies { type('+Local::Manual::CSVType', answer => 42) },
        qr/Too many arguments/,
        'type accepts exactly one argument',
    );
};

my $dsn = make_sqlite_db(
    types => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE events (id INTEGER PRIMARY KEY, created DATETIME NOT NULL, tags TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO events (id, created, tags) VALUES (1, '2020-01-02 03:04:05', 'perl,db')});
    }
);

my $con = DBIx::QuickORM->quick(
    credentials => {dsn => $dsn},
    auto_types  => ['DateTime', '+Local::Manual::CSVType'],
);

# Acceptance contract: DBIx::QuickORM::Manual::Types / BUILT-IN TYPES / DATETIME
subtest 'DateTime stays lazy until object behavior is used' => sub {
    my $created = $con->by_id(events => 1)->field('created');

    ok(masked($created),              'an introspected DATETIME column inflates to a lazy mask');
    ok(!$created->qorm_mask_inflated, 'the DateTime has not been built after the field read');
    is("$created", '2020-01-02 03:04:05', 'stringification returns the original database string');
    ok(!$created->qorm_mask_inflated, 'stringification does not build the DateTime');
    is($created->year, 2020, 'object behavior builds and delegates to DateTime');
    ok($created->qorm_mask_inflated, 'the DateTime is built after object behavior is used');
};

# Acceptance contract: DBIx::QuickORM::Manual::Types / WRITING A CUSTOM TYPE and Making it work with autotype
subtest 'a custom Role::Type participates in autotype and row conversion' => sub {
    my $event = $con->by_id(events => 1);
    is($event->field('tags'),     [qw/perl db/], 'the custom type inflates an automatically matched column');
    is($event->raw_field('tags'), 'perl,db',     'the raw database representation remains available');

    my $inserted = $con->insert(
        events => {
            id      => 2,
            created => '2021-06-07 08:09:10',
            tags    => [qw/orm test/],
        },
    );
    is($inserted->field('tags'), [qw/orm test/], 'the custom type accepts an inflated assignment');

    my $stored = $con->dbh->selectrow_array('SELECT tags FROM events WHERE id = 2');
    is($stored, 'orm,test', 'the custom type deflates the assignment before the database write');
};

done_testing;
