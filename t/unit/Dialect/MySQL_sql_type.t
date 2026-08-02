# Test origin: AI
use strict;
use warnings;

use Test2::V0;

BEGIN {

    package DBD::mysql;
    sub import { }
    $INC{'DBD/mysql.pm'} = __FILE__;
}

require DBIx::QuickORM::Dialect::MySQL;
require DBIx::QuickORM::Schema::Autofill;

my $dialect  = bless {dbi_driver => 'DBD::mysql'} => 'DBIx::QuickORM::Dialect::MySQL';
my $autofill = DBIx::QuickORM::Schema::Autofill->new(
    types => {}, affinities => {}, hooks => {}, skip => {},
);

my $columns = $dialect->build_columns_from_db(
    'items',
    autofill    => $autofill,
    column_rows => [
        {
            COLUMN_NAME           => 'token',
            ORDINAL_POSITION      => 1,
            DATA_TYPE             => 'binary',
            COLUMN_TYPE           => 'binary(16)',
            IS_NULLABLE           => 'YES',
            EXTRA                 => '',
            GENERATION_EXPRESSION => '',
            COLUMN_DEFAULT        => undef,
        },
    ],
);
is($columns->{token}->sql_type, 'binary(16)', 'MySQL prefers COLUMN_TYPE for the full declaration');
is(${$columns->{token}->type},  'binary',     'MySQL retains DATA_TYPE for normalized type matching');

my $fallback = $dialect->build_columns_from_db(
    'items',
    autofill    => $autofill,
    column_rows => [
        {
            COLUMN_NAME           => 'label',
            ORDINAL_POSITION      => 1,
            DATA_TYPE             => 'text',
            IS_NULLABLE           => 'YES',
            EXTRA                 => '',
            GENERATION_EXPRESSION => '',
            COLUMN_DEFAULT        => undef,
        },
    ],
);
is($fallback->{label}->sql_type, 'text', 'MySQL falls back to DATA_TYPE when COLUMN_TYPE is absent');

done_testing;
