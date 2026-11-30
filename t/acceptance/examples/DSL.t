# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/DSL.pm. Whenever an example
# there changes, change its copy here to match: t/acceptance/Examples.t fails while any example has
# no copy in an example test.
use Test2::V0 '!check';    # the DSL's :temp has a check keyword
use lib 't/lib';

use File::Path qw/make_path/;
use File::Temp qw/tempdir/;

# The SYNOPSIS modules, written where Perl finds them, since an ORM class finds its table classes on disk.
my $LIB;

BEGIN {
    $LIB = tempdir(CLEANUP => 1);
    my %modules = (
        'My/ORM.pm' => <<'PERL',
package My::ORM;
use DBIx::QuickORM::DSL ':orm';

orm {
    row_class 'My::ORM::Row';
    override(omit => {posts => ['views']});
};

1;
PERL
        'My/ORM/Row.pm' => <<'PERL',
package My::ORM::Row;
use DBIx::QuickORM::DSL ':row';

row {
    parent;
};

sub label { my $self = shift; $self->table . ' ' . $self->field('id') }

1;
PERL
        'My/ORM/Users.pm' => <<'PERL',
package My::ORM::Users;
use DBIx::QuickORM::DSL qw/:table :row/;

table {
    name 'users';
    omit qw/prefs/;
    type created => undef;
};

row {
    parent 'My::ORM::Row';
};

sub display_name { $_[0]->field('name') }

1;
PERL
        'My/ORM/Posts.pm' => <<'PERL',
package My::ORM::Posts;
use DBIx::QuickORM::DSL qw/:table :row/;

table {
    name 'posts';
};

row {
    parent 'My::ORM::Row';
};

no DBIx::QuickORM::DSL;    # every tag, or name them: no DBIx::QuickORM::DSL ':table';

sub name { $_[0]->field('title') }    # a row method named like the keyword

1;
PERL
        'My/ORM/Enums.pm' => <<'PERL',
package My::ORM::Enums;
use DBIx::QuickORM::DSL 'enum';

enum mood   => [qw/happy sad/];
enum status => [qw/open closed/];

1;
PERL
        'My/Shop.pm' => <<'PERL',
package My::Shop;
use DBIx::QuickORM::DSL qw/:orm enum/;

enum status => [qw/open shipped/];

orm { };

1;
PERL
        'My/Shop/Orders.pm' => <<'PERL',
package My::Shop::Orders;
use DBIx::QuickORM::DSL qw/:table :schema/;

table { name 'orders' };

schema {
    column 'id'     => sub { db_type 'integer'; primary_key; identity };
    column 'status' => sub { enum 'status'; not_null; default 'open' };
    column 'total'  => {db_type => 'numeric(10,2)', check => \'total >= 0'};
};

1;
PERL
        'My/Shop/OpenOrders.pm' => <<'PERL',
package My::Shop::OpenOrders;
use DBIx::QuickORM::DSL qw/:view :schema/;

view { name 'open_orders'; pk 'id' };

schema {
    view_sql any => sub { $_[0]->handle('orders')->where({status => 'open'}) }, depends => ['orders'];
};

1;
PERL
    );

    for my $file (sort keys %modules) {
        make_path("$LIB/" . ($file =~ s{/[^/]+$}{}r));
        open(my $fh, '>', "$LIB/$file") or die "Could not write $file: $!";
        print $fh $modules{$file};
        close($fh);
    }
}

use lib $LIB;

use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    my ($dsn, $user, $pass) = ($db->connect_string, $db->username, $db->password);
    $db->connect->do($SCHEMA);

    use My::ORM;

    my $orm = My::ORM->new(
        credentials => {
            dsn  => $dsn,
            user => $user,
            pass => $pass,
        },
    );

    my $bob  = $orm->insert(users => {name => 'Bob'});
    my $name = $bob->display_name;                       # a method from My::ORM::Users

    my $post = $orm->insert(
        posts => {
            user_id => $bob->field('id'),
            title   => 'Hi',
        },
    );

    my $what = $post->label;                             # a method from My::ORM::Row
    my $hi   = $post->name;                              # a method from My::ORM::Posts

    is($name, 'Bob',     "the table class is the row class of its table");
    is($what, 'posts 1', "a row class can inherit from the ORM's row class");
    is($hi,   'Hi',      "and have a method named like a keyword, after no");
    ok(!My::ORM::Posts->can($_), "no leaves no '$_' behind") for qw/row parent with_role omit/;
    is($orm->db_map->table('users')->{default_fields}, [qw/created email id name referred_by/], "the table class omits a field");
    is($orm->db_map->table('posts')->{default_fields}, [qw/id title user_id/],                  "and override omits another");
    ok(!ref($bob->field('created')), "type undef leaves a field untyped");

    # Schema building: the tables do not exist yet, so deploy creates them before the scan.
    # Identity columns need PostgreSQL 10.
    if ($db->connect->{pg_server_version} >= 100000) {
        require My::Shop;

        my $sql = My::Shop->build_sql(dialect => 'postgresql', pretty => 1);                                # or qorm-generate-sql --pretty --dialect postgresql My::Shop
        my $orm = My::Shop->new(credentials => {dsn => $dsn, user => $user, pass => $pass}, deploy => 1);

        like($sql, qr/CREATE TYPE "status" AS ENUM \('open', 'shipped'\);\n\nCREATE TABLE "orders" \(\n    "id"\s+integer.*\n\nCREATE VIEW "open_orders" AS SELECT .* FROM "orders" WHERE .*'open'/s, "build_sql gives the enum, the table, and the view built from a handle");
        $orm->insert(orders => {total => 5});
        is($orm->handle('open_orders')->count, 1, "deploy built them, and the view reads the order");
    }

    # Renaming a keyword
    {

        package My::Renamed;
        use DBIx::QuickORM::DSL ':table', type => {-as => 'col_type'};

        table {
            name 'posts';
            col_type title => 'JSON';
        };

        sub type { 'a method named like a keyword' }

        package main;

        is(DBIx::QuickORM::DSL->table_spec('My::Renamed')->{types}, {title => 'JSON'},               "a renamed keyword works");
        is(My::Renamed->type,                                       'a method named like a keyword', "and frees its name for a method");
    }

    # An enum module under the ORM's namespace defines enums for it.
    is([DBIx::QuickORM::DSL->enum_values(undef, {namespace => 'My::ORM', name => 'mood'}, 'test')], ['mood', ['happy', 'sad']], "My::ORM::Enums defined My::ORM's mood");

    # Columns
    {

        package My::ColumnsExample;
        use DBIx::QuickORM::DSL qw/:table :schema/;

        table { name 'people' };

        schema {
            column 'id'    => sub { db_type 'integer'; primary_key; identity };
            column 'email' => {db_type => 'citext',  not_null   => 1, unique => 1};
            column 'org'   => {db_type => 'integer', references => ['orgs', 'id', {on_delete => 'cascade'}]};
            column 'note'  => \'text COLLATE "C" NOT NULL';
        };

        package main;

        my $columns = DBIx::QuickORM::DSL->table_schema('My::ColumnsExample')->{spec}->{columns};
        is([map { $_->{name} } @$columns], [qw/id email org note/],                                   "the columns, in order");
        is($columns->[2]->{references},    {table => 'orgs', column => 'id', on_delete => 'cascade'}, "the hashref form takes references as an arrayref");
        is($columns->[3]->{sql},           \'text COLLATE "C" NOT NULL',                              "a column given as SQL");
    }

    # :temp
    {
        use DBIx::QuickORM::DSL ':temp';

        my $titles = $orm->temp_table(sub {
            column 'id'    => sub { db_type 'integer'; primary_key; references 'posts', 'id' };
            column 'title' => {db_type => 'text', not_null => 1};
            add_index 'title';
            $orm->handle('posts')->fields(['id', 'title']);
        });

        no DBIx::QuickORM::DSL;

        is([map { $_->field('title') } $titles->handle->all], ['Hi'], "the returned handle filled the temporary table");
        ok(!main->can('column'), "no removed the keywords");

        my $ranked = My::App::Reports->ranked($orm);
        ok($orm->db_map->field($ranked->name, 'rank'), "a :temp keyword after the package's blocks");
        is(DBIx::QuickORM::DSL->table_spec('My::App::Reports')->{name}, 'reports', "and the blocks before it ran");
        ok(!My::App::Reports->can($_), "no leaves no '$_' behind") for qw/column table schema/;
    }
};

# Runs at compile time, so its blocks have run before the tests above use it.
BEGIN {

    package My::App::Reports;
    use DBIx::QuickORM::DSL qw/:table :schema/;

    table { name 'reports' };
    schema {
        column 'id' => sub { db_type 'integer'; primary_key }
    };

    use DBIx::QuickORM::DSL ':temp';

    sub ranked {
        my ($self, $orm) = @_;
        return $orm->temp_table(sub { column 'rank' => {db_type => 'integer'} });
    }

    no DBIx::QuickORM::DSL;
}

done_testing;
