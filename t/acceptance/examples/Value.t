# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/Value.pm. Whenever an example
# there changes, change its copy here to match: t/acceptance/Examples.t fails while any example has
# no copy in an example test.
use Test2::V0;
use lib 't/lib';

use DBIx::QuickORM;
use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    $db->connect->do($SCHEMA);
    $db->connect->do("CREATE TABLE files (id SERIAL PRIMARY KEY, data BYTEA)");
    $db->connect->do("CREATE TABLE labels (id SERIAL PRIMARY KEY, tags TEXT[])");
    my $orm = DBIx::QuickORM->new(connect => sub { $db->connect });

    my $bytes = "\x00\xff\x01";
    $orm->insert(files => {data => $bytes});
    $orm->insert(files => {data => "\x02"});

    use DBIx::QuickORM::Value qw/raw inflated binary sql/;

    my $ann = $orm->insert(
        users => {
            name    => 'Ann',
            created => sql('now()'),
            prefs   => raw('{"theme":"dark"}'),
        },
    );

    # Every value is in database form (raw => 1) except prefs, which still needs deflating.
    $orm->insert(
        users => {
            name    => 'Bo',
            created => '2024-01-02 03:04:05',
            prefs   => inflated({theme => 'light'}),
        },
        raw => 1,
    );

    my @today = $orm->handle('users')->where({created => {'>=' => sql('CURRENT_DATE')}})->all;

    # A query knows no field types, so mark a binary value (files has a BYTEA data column).
    my @same = $orm->handle(\'SELECT * FROM files')->where({data => binary($bytes)})->all;

    is($ann->raw_field('prefs'),                                           '{"theme":"dark"}', "raw() sends a value as given");
    is($orm->handle('users')->where({name => 'Bo'})->only->field('prefs'), {theme => 'light'}, "inflated() deflates even under raw => 1");
    is(scalar(@today),                                                     1,                  "sql() in a where, and in an insert");
    is([map { $_->field("id") } @same],                                    [1],                "binary() binds as binary");

    # raw
    {
        # tags is a TEXT[] column of a labels table
        my $label = $orm->insert(labels => {tags => raw(['perl', 'orm'])});

        is($label->field('tags'), ['perl', 'orm'], "raw() sends an arrayref to a field without a type");
    }

    # sql
    {
        my $post = $orm->insert(posts => {user_id => $ann->field('id'), title => 'Hi', views => 5});

        my @sql;
        my $guard = on_execute { push @sql => $_[0] };

        $post->update({views => sql('views + ?', 10)});
        my $views = $post->field('views');    # 10 more than before

        undef $guard;
        is(scalar(@sql), 1, "one statement");
        like($sql[0], qr/^UPDATE .* RETURNING /, "the update read the value back");

        is($views, 15, "sql() with a bind, in a change: 5 + 10");

        my $given = $orm->insert(posts => {user_id => $ann->field('id'), title => 'As given', views => sql('7')}, as_given => 1);
        ok(!exists $given->row_data->{views}, "as_given leaves an sql() field out");
        is($given->field('views'), 7, "and a read fetches it");
    }

    # inflated
    {
        $orm->insert(users => {name => 'Long ago', created => '2000-01-01 00:00:00'});

        my @bound;
        my $mock = mock 'DBI::st' => (around => [bind_param => sub { my $orig = shift; push @bound => $_[2]; $orig->(@_) }]);

        use DateTime;

        # A where value is sent as given, so mark one to deflate it.
        my $cutoff = DateTime->now->subtract(days => 30);
        my @recent = $orm->handle('users')->where({created => {'>=' => inflated($cutoff)}})->all;

        is(\@bound, [$cutoff->ymd . ' ' . $cutoff->hms], "the cutoff was deflated to the field's database form");

        @bound = ();
        $orm->handle('users')->where({created => {'>=' => $cutoff}})->all;
        is(\@bound, [$cutoff], "unmarked, the DateTime goes as it is");

        undef $mock;
        ok(!(grep { $_->field('name') eq 'Long ago' } @recent), "the old row is left out");
        ok(scalar(@recent), "the recent ones are found");
    }
};

done_testing;
