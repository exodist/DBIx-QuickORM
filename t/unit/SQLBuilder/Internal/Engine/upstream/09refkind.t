# Test origin: human
# Derived from the SQL::Abstract 2.000001 test suite; mechanically renamed on 2026-07-22.
# Original authorship and license terms are preserved by the distribution.
use lib q{t/lib};
use strict;
use warnings;
use Test2::V0;
use DBIx::QuickORM::SQLBuilder::Internal::Engine;

my $obj = bless {}, "Foo::Bar";

is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(undef), 'UNDEF', 'UNDEF');

is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind({}), 'HASHREF',  'HASHREF');
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind([]), 'ARRAYREF', 'ARRAYREF');

is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\{}), 'HASHREFREF',  'HASHREFREF');
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\[]), 'ARRAYREFREF', 'ARRAYREFREF');

is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\\{}), 'HASHREFREFREF',  'HASHREFREFREF');
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\\[]), 'ARRAYREFREFREF', 'ARRAYREFREFREF');

is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind("foo"),   'SCALAR',       'SCALAR');
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\"foo"),  'SCALARREF',    'SCALARREF');
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\\"foo"), 'SCALARREFREF', 'SCALARREFREF');

# objects are treated like scalars
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind($obj),   'SCALAR',       'SCALAR');
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\$obj),  'SCALARREF',    'SCALARREF');
is(DBIx::QuickORM::SQLBuilder::Internal::Engine->_refkind(\\$obj), 'SCALARREFREF', 'SCALARREFREF');

done_testing;
