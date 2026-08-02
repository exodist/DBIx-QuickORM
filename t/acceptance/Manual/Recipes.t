# Test origin: AI
use Test2::V0;
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

{

    package Local::Manual::RecipeSchema;
    use DBIx::QuickORM;

    orm ManualRecipeORM => sub {
        autofill;
    };
}

use DBIx::QuickORM only => [qw/db db_name dialect connect/];

my $dsn = make_sqlite_db(
    recipes => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE widgets (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO widgets (id, name) VALUES (1, 'first')});
    }
);

# Acceptance contract: DBIx::QuickORM::Manual::Recipes / DEFINE DB LATER and SCHEMA WITH NO DATABASE, ADD A CONNECT CALLBACK LATER
Local::Manual::RecipeSchema->import('manual_recipe_qorm');
my $accessor = main->can('manual_recipe_qorm');
ok($accessor, 'the ORM package installs the requested accessor name');

my $orm = $accessor->(orm => 'ManualRecipeORM');
$orm->db(
    db sub {
        dialect 'SQLite';
        db_name 'quickdb';
        connect sub { sqlite_dbh($dsn) };
    },
);

my $con = $accessor->('ManualRecipeORM');
is($con->one(widgets => {id => 1})->field('name'), 'first', 'the later connect callback supplies the live database');

# Acceptance contract: DBIx::QuickORM::Manual::Recipes / RENAMING EXPORTS
{

    package Local::Manual::RenamedDSL;
    DBIx::QuickORM->import(only => ['pass'], rename => {pass => 'password'});
}

ok(Local::Manual::RenamedDSL->can('password'), 'an imported DSL function can be renamed');
ok(!Local::Manual::RenamedDSL->can('pass'),    'the original export name is not installed when renamed');

done_testing;
