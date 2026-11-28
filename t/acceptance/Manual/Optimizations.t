# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/Manual/Optimizations.pm. Whenever an
# example there changes, change its copy here to match: t/acceptance/Examples.t fails while any
# example has no copy in an example test.
use Test2::V0;
use lib 't/lib';

use DBIx::QuickORM;
use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    $db->connect->do($SCHEMA);
    my $connect = sub { $db->connect };
    my $orm     = DBIx::QuickORM->new(connect => $connect);
    my $dbh     = $orm->connection->dbh;

    my $id  = $orm->insert(users => {name => 'Ann', prefs => {theme => 'dark'}, created => '2024-02-03 04:05:06'})->field('id');
    my $bob = $orm->insert(users => {name => 'Bob', prefs => {theme => 'light'}})->field('id');
    $orm->insert(posts => {user_id => $id, title => 'Hello', views => 3});
    my @ids = ($id, $bob);

    subtest reading_many_rows => sub {
        # READING MANY ROWS
        my @rows  = $orm->handle('posts')->all;               # row objects, canonical, in the row cache
        my @fresh = $orm->handle('posts')->no_cache->all;     # row objects, not in the row cache
        my @data  = $orm->handle('posts')->data_only->all;    # hashrefs, still in the row cache
        my @bare  = $orm->handle('posts')->bare->all;         # hashrefs the row cache never sees

        my $views = $bare[0]->{views};

        ok($rows[0]->is_canon,   "default rows are canonical");
        ok(!$fresh[0]->is_canon, "no_cache rows are not");
        is(ref($data[0]), 'HASH', "data_only gives hashrefs");
        ok($orm->is_canon(posts => $data[0]), "that are the row cache's own copies");
        is(ref($bare[0]), 'HASH', "bare gives hashrefs");
        ok(!$orm->is_canon(posts => $bare[0]), "the row cache never sees");
        is($views, 3, "with the row's values");
    };

    subtest reading_fields => sub {
        # READING FIELDS
        my $user  = $orm->find(users => $id);
        my $prefs = $user->field('prefs');                        # a Perl hash, copied on every read
        my $json  = $user->raw_field('prefs');                    # the stored text
        my $year  = substr($user->raw_field('created'), 0, 4);    # no DateTime built

        is($prefs, {theme => 'dark'}, "field inflates JSON");
        $prefs->{theme} = 'light';
        is($user->field('prefs'), {theme => 'dark'}, "a copy: changing it does not change the row");
        like($json, qr/"theme"\s*:\s*"dark"/, "raw_field gives the stored text");
        is($year, '2024', "and the stored date text");
    };

    subtest leaving_fields_out => sub {
        # LEAVING FIELDS OUT
        my $lean = DBIx::QuickORM->new(
            connect   => $connect,
            auto_omit => {types => ['JSON']},    # leave JSON fields out of default selects
        );

        my @names = map { $_->field('name') } $lean->handle('users')->all;    # prefs never fetched

        # asked for up front: no extra query per row
        my @prefs = map { $_->field('prefs') } $lean->handle('users')->fields([qw/name prefs/])->all;

        is([sort @names], ['Ann', 'Bob'], "the names");
        ok(!exists(($lean->handle('users')->all)[0]->row_data->{prefs}), "auto_omit leaves JSON out of default selects");
        is([sort map { $_->{theme} } @prefs], ['dark', 'light'], "fields asks for it up front");

        my $selects = 0;
        my $guard   = on_execute { $selects++ if $_[0] =~ m/^\s*SELECT/i };
        my @asked   = map { $_->field('prefs') } $lean->handle('users')->fields([qw/name prefs/])->all;
        undef $guard;
        is($selects, 1, "one query when fields names it");

        $selects = 0;
        $guard   = on_execute { $selects++ if $_[0] =~ m/^\s*SELECT/i };
        my @slow = map { $_->field('prefs') } $lean->handle('users')->all;
        undef $guard;
        is($selects, 3, "without fields, one query for the rows and one per row for the field left out");
    };

    subtest finding_rows => sub {
        # FINDING ROWS
        my @users = $orm->handle('users')->where({id => {-in => \@ids}})->all;    # one query

        is([sort map { $_->field('name') } @users], ['Ann', 'Bob'], "-in finds every key in one handle");
    };

    subtest aggregates => sub {
        # FOLLOWING KEYS AND JOINS
        my @per_user = $orm->handle('posts')->group_by('user_id')->fields({user_id => 'user_id', n => [count => '*']})->bare->all;

        is(\@per_user, [{user_id => $id, n => 1}], "bare on a grouped handle gives hashrefs");
    };

    subtest writing => sub {
        # WRITING
        # one statement, nothing read back
        $orm->insert_many(posts => [map { {user_id => $id, title => "Post $_"} } 1 .. 100]);

        # one UPDATE changes every matching row
        my $changed = $orm->handle('posts')->where({user_id => $id})->update({views => 0});

        # one transaction around the loop
        $orm->txn(sub { $orm->insert(posts => {user_id => $id, title => "Draft $_"}) for 1 .. 10 });

        is($changed,                                                                       101, "the handle's update changed every post of the user");
        is($dbh->selectrow_array("SELECT count(*) FROM posts WHERE title LIKE 'Draft %'"), 10,  "the transaction's inserts are in");
        is($dbh->selectrow_array("SELECT count(*) FROM posts WHERE views <> 0"),           0,   "every post was updated");
    };

    subtest startup => sub {
        # STARTUP
        my $quick = DBIx::QuickORM->new(connect => $connect, autotype => undef);    # no types loaded, nothing inflated

        like($quick->find(users => $id)->field('prefs'), qr/"theme"/, "with autotype off a JSON field comes back as stored");
    };
};

done_testing;
