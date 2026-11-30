# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/Manual/TempTables.pm. Whenever an
# example there changes, change its copy here to match: t/acceptance/Examples.t fails while any
# example has no copy in an example test.
use Test2::V0;
use lib 't/lib';

use DBIx::QuickORM;
use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    my ($dsn, $user, $pass) = ($db->connect_string, $db->username, $db->password);
    my $dbh = $db->connect;
    $dbh->do($SCHEMA);
    $dbh->do("CREATE VIEW active_users AS SELECT id, name FROM users;");

    my $orm     = DBIx::QuickORM->new(dbh => $dbh);
    my $id      = $orm->insert(users => {name    => 'Alice'})->field('id');
    my $post_id = $orm->insert(posts => {user_id => $id, title => 'Hello'})->field('id');

    # TEMPORARY TABLES
    {
        my $scores = $orm->temp_table(sub {
            my $t = shift;
            $t->add_field(user_id => db_type  => 'integer', primary_key => 1, references => {users => 'id'});
            $t->add_field(score   => db_type  => 'integer');
            $t->add_field(token   => orm_type => 'UUID');                                                       # the type picks the column type
            $t->add_index('score');
        });

        $scores->handle->insert({user_id => $id, score => 10});
        my $user = $orm->follow_fk($scores->name, {user_id => $id}, 'users')->only;

        is($user->field('name'),                                   'Alice', "the map-only foreign key leads to the user");
        is($orm->db_map->field($scores->name, 'token')->{db_type}, 'uuid',  "UUID picked the uuid column type");
        $scores->drop;
    }

    # From a query
    {
        $orm->insert(posts => {user_id => $id, title => 'Popular', views => 500});
        my $busy = $orm->temp_table(
            $orm->handle('posts')->where({views => {'>' => 100}}),
            pk => ['id'],
        );
        my $mine = $orm->temp_table(\['SELECT id, title FROM posts WHERE user_id = ?', $id], name => 'mine');

        my $staged = $orm->temp_table(sub {
            my $t = shift;
            $t->add_field(id    => db_type => 'integer', primary_key => 1);
            $t->add_field(title => db_type => 'text');
            $t->fill($orm->handle('posts')->fields(['id', 'title']));
        });

        is([map { $_->field('title') } $busy->handle->all], ['Popular'], "the busy table holds the popular post");
        is($orm->db_map->pk($busy->name),                   ['id'],      "with the declared key");
        is(scalar($mine->handle->all),                      2,           "the bound SELECT filled mine");
        is(scalar($staged->handle->all),                    2,           "fill filled the declared table");
        $_->drop for $busy, $mine, $staged;
        $orm->handle('posts')->where({title => 'Popular'})->delete;
    }

    # Kept on a handle
    {
        my $h    = $orm->handle('posts')->where({views => 0});
        my $t    = $h->temp_table(pk => ['id']);                 # creates it
        my $same = $h->temp_table;                               # the same object

        $t->drop;
        $t = $h->temp_table->is_live ? $h->temp_table : $h->temp_table(rebuild => 1);

        ok($t->is_live,     "the rebuilt table exists");
        ok(!$same->is_live, "the first one is gone");
        $t->drop;
    }

    # Foreign keys
    {
        my $teams = $orm->temp_table(
            sub {
                my $t = shift;
                $t->add_field(id   => db_type => 'integer', primary_key => 1);
                $t->add_field(name => db_type => 'text');
            },
            name => 'teams'
        );

        my $roster = $orm->temp_table(
            sub {
                my $t = shift;
                $t->add_field(user_id => db_type => 'integer', primary_key => 1, references => {users => 'id'});
                $t->add_field(team_id => db_type => 'integer', references => {teams => 'id'});
            },
            name => 'roster'
        );

        $teams->handle->insert({id => 1, name => 'Blue'});
        $roster->handle->insert({user_id => $id, team_id => 1});

        my $entry  = $orm->find(roster => $id);
        my $member = $entry->follow_fk('users')->only;             # an ordinary table
        my $team   = $entry->follow_fk('teams')->only;             # another temporary table
        my @pairs  = $orm->handle('roster')->join('teams')->all;

        is($member->field('name'),                  'Alice', "the reference to users leads to the user");
        is($team->field('name'),                    'Blue',  "the reference to the temporary teams table leads to the team");
        is(scalar(@pairs),                          1,       "a join follows it too");
        is(scalar($team->follow_fk('roster')->all), 1,       "and the key can be followed back, from the team to its roster entries");
        $_->drop for $roster, $teams;
    }

    # TEMPORARY VIEWS
    {
        my $quiet  = $orm->temp_view($orm->handle('posts')->where({views => 0}));
        my @titles = map { $_->field('title') } $quiet->handle->all;

        my $named = $orm->temp_view(
            \['SELECT id, title FROM posts WHERE user_id = ?', $id],
            name => 'by_author',
            pk   => ['id'],
        );
        my $post = $orm->find(by_author => $post_id);

        is(\@titles,              ['Hello'], "the handle's view reads its rows");
        is($post->field('title'), 'Hello',   "the named view has a key, so find works");
    }

    # LIFETIME
    {
        my $scores = $orm->temp_table(sub { $_[0]->add_field(user_id => db_type => 'integer') });

        my $again = $orm->temp($scores->name);
        $again->drop;

        my @names = $orm->temp_tables;    # what is left, sorted by name

        ok(!$scores->is_live, "temp() gave an object for the same table, which dropped it");
        is(\@names, [sort grep { m/^qorm_tmp_|^by_author$/ } @names], "temp_tables lists what is left");
        $orm->temp($_)->drop for @names;
    }

    # TRANSACTIONS
    {
        my $txn = $orm->txn;
        my $t   = $orm->temp_table(sub { $_[0]->add_field(n => db_type => 'integer') });
        $txn->rollback;
        my $live = $t->is_live;           # false: the rollback removed the table, on every database

        ok(!$live, "the rollback removed the table");
        is([$orm->temp_tables], [], "and nothing is left");
    }

    # VIEWS IN THE SCAN
    {
        my $orm = DBIx::QuickORM->new(
            credentials => {dsn          => $dsn, user => $user, pass => $pass},
            pks         => {active_users => ['id']},
        );

        is($orm->find(active_users => $id)->field('name'), 'Alice', "a scanned view with a declared key works with find");
    }
};

done_testing;
