# Test origin: AI
use strict;
use warnings;

use Test2::V0;

BEGIN {

    package DBD::DuckDB;
    sub import { }
    $INC{'DBD/DuckDB.pm'} = __FILE__;
}

require DBIx::QuickORM::Dialect::DuckDB;
require DBIx::QuickORM::Schema::Autofill;

my $dialect  = bless {} => 'DBIx::QuickORM::Dialect::DuckDB';
my $autofill = DBIx::QuickORM::Schema::Autofill->new(
    types => {}, affinities => {}, hooks => {}, skip => {},
);
my $columns = $dialect->build_columns_from_db(
    'items',
    autofill    => $autofill,
    generated   => {},
    column_rows => [
        {
            cid        => 0,
            name       => 'amount',
            type       => 'DECIMAL(10,2)',
            notnull    => 0,
            dflt_value => undef,
            pk         => 0,
        },
    ],
);
is($columns->{amount}->sql_type, 'DECIMAL(10,2)', 'DuckDB preserves the unstripped declaration');
is(${$columns->{amount}->type},  'DECIMAL',       'DuckDB keeps normalized Type lookup metadata separately');

done_testing;
