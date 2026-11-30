# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/Command/GenerateSQL.pm. Whenever an example
# there changes, change its copy here to match: t/acceptance/Examples.t fails while any example has no
# copy in an example test.
use Test2::V0;

use DBIx::QuickORM::Command::GenerateSQL;

{

    package My::App::Things;
    use DBIx::QuickORM::DSL qw/:table :schema/;
    table { name 'things' };
    schema { column 'id' => {db_type => 'integer', primary_key => 1} };

    package My::App;
    use DBIx::QuickORM::DSL qw/:orm/;
    orm { tables ['My::App::Things'] };
}

# The shell form, as text:
my $SHELL = <<'SH';
qorm-generate-sql -I lib --pretty --dialect postgresql My::App > schema.sql
SH

my $out = '';
{
    local *STDOUT;
    open(STDOUT, '>', \$out) or die;

    # From Perl
    my $exit = DBIx::QuickORM::Command::GenerateSQL->run('--dialect', 'sqlite', 'My::App');

    is($exit, 0, "run() returns the exit status");
}
is($out, qq{CREATE TABLE "things" ("id" integer, PRIMARY KEY ("id"));\n}, "and prints the SQL");

done_testing;
