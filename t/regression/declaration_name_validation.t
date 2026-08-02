# Test origin: AI
use Test2::V0 '!meta', '!pass';

# Table and Column names default from each other, so validating only 'name'
# lets an explicitly bad 'db_name' (or a reference in either slot) through. The
# rule is the same for both spellings: a defined, nonempty, non-reference
# string, where '0' is valid. Because the two default from each other, the
# diagnostic must name the spelling the caller actually supplied and must not
# call either one "required".

use DBIx::QuickORM;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

sub make_column {
    my (%params) = @_;
    return DBIx::QuickORM::Schema::Table::Column->new(order => 1, %params);
}

subtest column_names => sub {
    like(dies { make_column(name    => 'v', db_name => '') },  qr/db_name/, "an explicitly empty db_name is rejected");
    like(dies { make_column(db_name => 'v', name    => '') },  qr/name/,    "an explicitly empty name is rejected");
    like(dies { make_column(name    => 'v', db_name => {}) },  qr/db_name/, "a reference db_name is rejected");
    like(dies { make_column(name    => [],  db_name => 'v') }, qr/name/,    "a reference name is rejected");
    like(dies { make_column() }, qr/name/, "a column with neither spelling is rejected");

    like(
        dies { make_column(db_name => {}) },
        qr/The 'db_name' attribute must be a defined, nonempty, non-reference string/,
        "an invalid db_name alone is reported against db_name, not the defaulted name",
    );
    unlike(dies { make_column(db_name => {}) }, qr/required/, "neither spelling is described as required");
    like(
        dies { make_column(name => {}) },
        qr/The 'name' attribute must be a defined, nonempty, non-reference string/,
        "an invalid name alone is reported against name",
    );

    my $zero = make_column(name => '0');
    is($zero->name,    '0', "a column named '0' is valid");
    is($zero->db_name, '0', "and its db_name defaults from it");

    my $zero_db = make_column(db_name => '0');
    is($zero_db->name, '0', "a column whose db_name is '0' is valid");
};

subtest table_names => sub {
    my %cols = (id => make_column(name => 'id'));

    like(dies { DBIx::QuickORM::Schema::Table->new(name => 't', db_name => '',   columns => {%cols}) }, qr/db_name/, "an explicitly empty db_name is rejected");
    like(dies { DBIx::QuickORM::Schema::Table->new(name => '',  db_name => 't',  columns => {%cols}) }, qr/name/,    "an explicitly empty name is rejected");
    like(dies { DBIx::QuickORM::Schema::Table->new(name => 't', db_name => \'t', columns => {%cols}) }, qr/db_name/, "a reference db_name is rejected");
    like(dies { DBIx::QuickORM::Schema::Table->new(name => {},  db_name => 't',  columns => {%cols}) }, qr/name/,    "a reference name is rejected");
    like(dies { DBIx::QuickORM::Schema::Table->new(columns => {%cols}) }, qr/name/, "a table with neither spelling is rejected");

    like(
        dies { DBIx::QuickORM::Schema::Table->new(db_name => \'t', columns => {%cols}) },
        qr/The 'db_name' attribute must be a defined, nonempty, non-reference string/,
        "an invalid db_name alone is reported against db_name, not the defaulted name",
    );
    unlike(
        dies { DBIx::QuickORM::Schema::Table->new(db_name => \'t', columns => {%cols}) },
        qr/required/,
        "neither spelling is described as required",
    );

    my $zero = DBIx::QuickORM::Schema::Table->new(name => '0', columns => {%cols});
    is($zero->name,    '0', "a table named '0' is valid");
    is($zero->db_name, '0', "and its db_name defaults from it");
};

subtest type_misuse_croaks_without_warnings => sub {
    my $error;
    my $warnings = warns {
        $error = dies { DBIx::QuickORM->type([]) };
    };

    like($error, qr/Type must be a scalar reference/, "a reference type argument is rejected");
    is($warnings, 0, "the rejection emits no warnings");
};

done_testing;
