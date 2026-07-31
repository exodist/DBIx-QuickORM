# Test origin: AI
use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package Local::RawTestType;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} / 10 : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} * 10 : undef;
    }

    sub qorm_affinity { 'numeric' }
    sub qorm_sql_type { 'INTEGER' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        return 1 unless defined($left) || defined($right);
        return 0 unless defined($left) && defined($right);
        return $left == $right;
    }

    sub qorm_register_type {
        my $class = shift;
        my ($types) = @_;
        $types->{raw_test} = $class;
        return;
    }

    $INC{'Local/RawTestType.pm'} = __FILE__;
}

use DBIx::QuickORM;
use DBIx::QuickORM::Connection;
use DBIx::QuickORM::Handle;
use DBIx::QuickORM::Join::Row;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::Row;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Schema::Table::Column;
use DBIx::QuickORM::Type::Raw qw/raw/;

subtest factories => sub {
    my $undef = raw(undef);
    isa_ok($undef, ['DBIx::QuickORM::Type::Raw']);
    ok(!defined($undef->qorm_deflate), 'undef is wrapped exactly');

    my $zero = raw(0);
    is($zero->qorm_deflate, 0, 'a false scalar is preserved');

    my $ref     = [];
    my $wrapped = raw($ref);
    ref_is($wrapped->qorm_deflate, $ref,     'a reference is preserved');
    ref_is(raw($wrapped),          $wrapped, 'raw() is idempotent');

    like(dies { raw() },     qr/requires exactly one value/, 'raw() rejects no value');
    like(dies { raw(1, 2) }, qr/requires exactly one value/, 'raw() rejects extra values');

    for my $class (
        qw{
            DBIx::QuickORM::ORM
            DBIx::QuickORM::Connection
            DBIx::QuickORM::Handle
            DBIx::QuickORM::Row
            DBIx::QuickORM::Join::Row
        }
        )
    {
        ref_is($class->RAW($wrapped), $wrapped, "$class RAW() is idempotent");
        like(dies { $class->RAW() },     qr/requires exactly one value/, "$class RAW() rejects no value");
        like(dies { $class->RAW(1, 2) }, qr/requires exactly one value/, "$class RAW() rejects extra values");
    }

    my $factory_value = bless({}, 'Local::RawValueFactoryConsumer');
    Role::Tiny->apply_roles_to_package(
        'Local::RawValueFactoryConsumer',
        'DBIx::QuickORM::Role::RawValueFactory',
    );
    ref_is(
        raw($factory_value)->qorm_deflate,
        $factory_value,
        'raw() treats a RawValueFactory consumer as a value rather than guessing call style',
    );
};

subtest column_type_capability => sub {
    my $custom = DBIx::QuickORM::Schema::Table::Column->new(
        name  => 'custom',
        order => 1,
        type  => 'Local::RawTestType',
    );
    is($custom->type, 'Local::RawTestType', 'a type in an application namespace is accepted');

    my $sql = DBIx::QuickORM::Schema::Table::Column->new(
        name  => 'sql',
        order => 1,
        type  => \'INTEGER',
    );
    is($sql->type, \'INTEGER', 'a pure SQL scalar-reference type remains valid');

    my $raw = raw('stored');
    for my $type ('DBIx::QuickORM::Type::Raw', $raw) {
        like(
            dies {
                DBIx::QuickORM::Schema::Table::Column->new(
                    name  => 'invalid',
                    order => 1,
                    type  => $type,
                )
            },
            qr/cannot be used as a column type.*raw\(\).*RAW\(\)/,
            'Type::Raw is rejected by direct column construction',
        );
    }

    like(
        dies {
            DBIx::QuickORM::Schema::Autofill->new(
                types      => {raw => $raw},
                affinities => {},
                hooks      => {},
                skip       => {},
            )
        },
        qr/cannot be used as a column type.*raw\(\).*RAW\(\)/,
        'a direct autofill type map rejects Type::Raw',
    );

    like(
        dies {
            DBIx::QuickORM::Schema::Table::Column->new(
                name  => 'invalid',
                order => 1,
                type  => '+Test2::API',
            )
        },
        qr/does not implement 'DBIx::QuickORM::Role::Type'/,
        'a loadable non-type receives the role diagnostic',
    );
};

subtest dsl_type_paths => sub {
    schema raw_type_paths => sub {
        table typed => sub {
            column valid => sub { type 'Local::RawTestType' };
            column sql   => sub { type \'INTEGER' };

            like(
                dies { column invalid => raw('x') },
                qr/cannot be used as a column type.*raw\(\).*RAW\(\)/,
                'a blessed Raw is rejected by the positional column path',
            );
            like(
                dies { column invalid => 'Raw' },
                qr/cannot be used as a column type.*raw\(\).*RAW\(\)/,
                'the Raw class is rejected by the positional column path',
            );
            like(
                dies { type 'Raw' },
                qr/cannot be used as a column type.*raw\(\).*RAW\(\)/,
                'the Raw class is rejected by the type keyword',
            );
            like(
                dies { type '+Test2::API' },
                qr/does not implement 'DBIx::QuickORM::Role::Type'/,
                'type() gives a role diagnostic for a loadable non-type',
            );
        };
    };

    orm raw_autotype_orm => sub {
        db raw_type_db => sub {
            dialect 'SQLite';
            db_name 'main';
            dsn 'dbi:SQLite:dbname=:memory:';
        };
        autofill sub {
            autotype '+Local::RawTestType';
            like(
                dies { autotype 'Raw' },
                qr/cannot be used as a column type.*raw\(\).*RAW\(\)/,
                'autotype rejects Type::Raw through its capability',
            );
        };
    };

    like(
        dies {
            DBIx::QuickORM->quick(
                credentials => {dsn => 'dbi:SQLite:dbname=:memory:'},
                auto_types  => ['Raw'],
            )
        },
        qr/cannot be used as a column type.*raw\(\).*RAW\(\)/,
        'quick auto_types rejects Type::Raw through its capability',
    );
};

subtest bind_passthrough => sub {
    my $dir = tempdir(CLEANUP => 1);
    my $dsn = "dbi:SQLite:dbname=$dir/raw.sqlite";

    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE raw_values (id INTEGER PRIMARY KEY, value INTEGER)');
    $dbh->disconnect;

    db raw_bind_db => sub {
        dialect 'SQLite';
        db_name 'main';
        connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
    };

    orm raw_bind_orm => sub {
        db 'raw_bind_db';
        autofill sub { };
        schema raw_bind_schema => sub {
            table raw_values => sub {
                column id    => sub { primary_key; affinity 'numeric' };
                column value => sub { type 'Local::RawTestType' };
            };
        };
    };

    my $handle = orm('raw_bind_orm')->connect->handle('raw_values');
    $handle->insert({id => 1, value => 7});
    $handle->insert({id => 2, value => $handle->RAW(7)});

    $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    is(
        $dbh->selectall_arrayref('SELECT id, value FROM raw_values ORDER BY id'),
        [[1, 70], [2, 7]],
        'Type::Raw bypasses the column type deflator exactly once',
    );
    $dbh->disconnect;
};

subtest old_package_absent => sub {
    local @INC = ('lib');
    my $ok = eval { require DBIx::QuickORM::Raw; 1 };
    ok(!$ok, 'the old DBIx::QuickORM::Raw package is absent');
    like($@, qr/Can't locate DBIx\/QuickORM\/Raw\.pm/, 'the old package has no compatibility file');
};

done_testing;
