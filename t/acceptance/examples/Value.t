# Test origin: AI
use Test2::Require::AuthorTesting;
# This test runs copies of the code examples in lib/DBIx/QuickORM/Value.pm. Whenever an example
# there changes, change its copy here to match: t/acceptance/Examples.t fails while any example has
# no copy in an example test.
use Test2::V0;

use lib 't/lib';

use DBIx::QuickORM;
use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    $db->connect->do($EXTENDED_SCHEMA);
    my $orm = DBIx::QuickORM->new(connect => sub { $db->connect });

    # SYNOPSIS
    use DBIx::QuickORM::Value qw/raw inflated binary sql/;

    my $ann = $orm->insert(
        users => {
            name    => 'Ann',
            created => sql('now()'),
            prefs   => raw('{"theme":"dark"}'),
        },
    );

    # raw => 1: every value is in database form, except prefs
    $orm->insert(
        users => {
            name    => 'Bo',
            created => '2024-01-02 03:04:05',
            prefs   => inflated({theme => 'light'}),
        },
        raw => 1,
    );

    is($ann->field('prefs'),                                               {theme => 'dark'},  "raw() sends a value as given");
    is($orm->handle('users')->where({name => 'Bo'})->only->field('prefs'), {theme => 'light'}, "inflated() deflates even under raw => 1");

    # kind, value, binds
    {
        my $marker = sql('views + ?', 10);
        is([$marker->kind, $marker->value, $marker->binds], ['sql', 'views + ?', [10]], "the getters");
    }

    # raw
    {
        my $raw = $orm->insert(
            users => {
                name  => 'Cy',
                prefs => raw('{"theme":"dark"}'),
            },
        );

        is($raw->field('prefs'), {theme => 'dark'}, "sent as given");
    }

    # inflated
    {
        $orm->insert(users => {name => 'Long ago', created => '2000-01-01 00:00:00'});

        use DateTime;

        # a where value is sent as given, so mark one to deflate it
        my $cutoff = DateTime->now->subtract(days => 30);
        my @recent = $orm->handle('users')->where({created => {'>=' => inflated($cutoff)}})->all;

        ok(!(grep { $_->field('name') eq 'Long ago' } @recent), "the old row is left out");
        ok(scalar(@recent),                                     "the recent ones are found");
    }

    # binary
    {
        my $bytes = "\x00\xff\x01";
        $orm->insert(files => {name => 'a', data => $bytes});
        $orm->insert(files => {name => 'b', data => "\x02"});

        # a query knows no field types (files.data is a binary field)
        my @same = $orm->handle(\'SELECT * FROM files')->where({data => binary($bytes)})->all;

        is([map { $_->field("id") } @same], [1], "binary() binds as binary");
    }

    # sql
    {
        my $post = $orm->insert(posts => {user_id => $ann->field('id'), title => 'Hi', views => 5});

        $post->update({views => sql('views + ?', 10)});
        my $views = $post->field('views');    # 10 more than before

        my @today = $orm->handle('users')->where({created => {'>=' => sql('CURRENT_DATE')}})->all;

        is($views,                                  15,            "sql() with a bind, in a change: 5 + 10");
        is([sort map { $_->field('name') } @today], ['Ann', 'Cy'], "sql() in a where");
    }
};

done_testing;
