# Test origin: AI
use strict;
use warnings;

use Test2::V0;

BEGIN {

    package DBD::Pg;
    sub import { }
    $INC{'DBD/Pg.pm'} = __FILE__;
}

require DBIx::QuickORM::Dialect::PostgreSQL;
require DBIx::QuickORM::Schema::Autofill;

my $dialect  = bless {} => 'DBIx::QuickORM::Dialect::PostgreSQL';
my $autofill = DBIx::QuickORM::Schema::Autofill->new(
    types => {}, affinities => {}, hooks => {}, skip => {},
);
my $columns = $dialect->build_columns_from_db(
    'events',
    autofill    => $autofill,
    column_rows => [
        {
            column_name      => 'starts_at',
            ordinal_position => 1,
            udt_name         => 'timetz',
            data_type        => 'time with time zone',
            is_nullable      => 'YES',
            is_identity      => 'NO',
            column_default   => undef,
            is_generated     => 'NEVER',
        },
    ],
);
is($columns->{starts_at}->sql_type, 'timetz', 'PostgreSQL preserves the concrete udt_name spelling');
is(${$columns->{starts_at}->type},  'timetz', 'PostgreSQL uses the same spelling for Type matching');

done_testing;
