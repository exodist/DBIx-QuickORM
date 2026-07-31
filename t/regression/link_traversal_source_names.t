# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

# Relationship traversal must address the target relation the same way a caller
# does for a digit-only Schema key: by name, never positionally, where a
# digit-only string is always a limit. A link alias of '0' must also survive the
# siblings() argument guard.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/link-names.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE "2024" (id INTEGER PRIMARY KEY, label TEXT)');
    $dbh->do('CREATE TABLE "0" (id INTEGER PRIMARY KEY, grp INTEGER, label TEXT)');
    $dbh->do('CREATE TABLE kid (id INTEGER PRIMARY KEY, year_id INTEGER REFERENCES "2024"(id), grp INTEGER, tag TEXT)');
    $dbh->do(q{INSERT INTO "2024" (id, label) VALUES (1, 'the year')});
    $dbh->do(q{INSERT INTO "0" (id, grp, label) VALUES (1, 7, 'zero-a'), (2, 7, 'zero-b')});
    $dbh->do(q{INSERT INTO kid (id, year_id, grp, tag) VALUES (1, 1, 7, 'a'), (2, 1, 7, 'b'), (3, 99, 8, 'c')});
    $dbh->disconnect;
}

db link_names_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm link_names_orm => sub {
    db 'link_names_db';

    autofill sub {
        autorow 'DBIx::QuickORM::Test::LinkNames';

        # A digit-only relation name is not a legal Perl method name, so the
        # documented escape renames the generated relationship accessor.
        autoname link_accessor => sub {
            my %params = @_;
            my $name   = $params{name};
            return $name unless defined($name) && $name =~ m/^[0-9]+$/;
            return "rel_$name";
        };
    };

    schema link_names_schema => sub {
        table kid => sub { };
        table '0' => sub { };

        link(
            {table => 'kid', columns => ['grp'], alias => '0'},
            {table => '0',   columns => ['grp'], alias => 'zero_kids'},
        );
    };
};

my $con = orm('link_names_orm')->connect;

subtest follow_and_obtain => sub {
    my $kid = $con->one(kid => {id => 1});

    my @years = $kid->follow('2024')->all;
    is(scalar(@years),            1,          "follow() traverses into a relation with a digit-only Schema key");
    is($years[0]->field('label'), 'the year', "the followed row came from the digit-named relation");

    my $year = $kid->obtain('2024');
    is($year->field('label'), 'the year', "obtain() traverses into a digit-named relation");

    my $link = $con->source('kid')->resolve_link('2024', connection => $con);
    is(scalar($kid->follow($link)->all), 1, "a resolved Link object traverses the same way");

    my @zeroes = sort map { $_->field('label') } $kid->follow('0')->all;
    is(\@zeroes, ['zero-a', 'zero-b'], "follow() traverses into the relation named '0'");
};

subtest insert_related => sub {
    my $kid = $con->one(kid => {id => 3});

    my $made = $kid->insert_related('0' => {label => 'made'});
    is($made->field('grp'),   8,      "insert_related() filled the linking column from the source row");
    is($made->field('label'), 'made', "insert_related() inserted into the relation named '0'");
};

subtest generated_link_accessor => sub {
    my $kid = $con->one(kid => {id => 2});

    ok($kid->can('rel_2024'), "the renamed relationship accessor was generated") or return;
    my $year = $kid->rel_2024;
    is($year->field('label'), 'the year', "the generated accessor traverses into the digit-named relation");
};

subtest siblings_falsey_link_alias => sub {
    my $kid = $con->one(kid => {id => 1});

    my @by_alias  = sort map { $_->field('tag') } $kid->siblings('0')->all;
    my @by_fields = sort map { $_->field('tag') } $kid->siblings(['grp'])->all;

    is(\@by_alias, ['a', 'b'],  "siblings() accepts a link alias of '0'");
    is(\@by_alias, \@by_fields, "the alias form produces the same criteria as the field-array form");

    like(
        dies { $kid->siblings() },
        qr/You must specify a link or arrayref of fields/,
        "a missing link argument is still rejected",
    );
    like(
        dies { $kid->siblings('') },
        qr/You must specify a link or arrayref of fields/,
        "an empty link argument is still rejected",
    );
};

done_testing;
