#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only benchmark driver. Runs every scenario on one database and prints one JSON line per
# implementation. Usage: perl -Ilib agent_scripts/bench/bench.pl --db NAME [--iters N] [--only NAME,...], NAME one of
# BenchLib's db_names (mariadb-12.3, mariadb-13.1, mysql-8.4, mysql-26.10, pg, sqlite).

use FindBin;
use lib "$FindBin::Bin";
use Getopt::Long;
use Cpanel::JSON::XS ();
use List::Util qw/sum0/;
use BenchLib qw/context measure db_info/;
use DBIx::QuickORM;

GetOptions('db=s' => \my $DB, 'iters=i' => \(my $ITERS = 7), 'only=s' => \my $ONLY, 'pass=i' => \(my $PASS = 1)) or die "bad options\n";
die "--db is required\n" unless $DB;
my $FAMILY = db_info($DB)->{family};
my %ONLY   = map { $_ => 1 } split m/,/, $ONLY // '';

my $JSON = Cpanel::JSON::XS->new->canonical;
my $ctx  = context($DB);
my $mk   = $ctx->{dbh_sub};

# One connection per player, so no player shares statement handles or session state with another.
my $orm = DBIx::QuickORM->new(connect => $mk, types => {users => {prefs => 'JSON'}, docs => {body => 'JSON'}});

# The opt-in to leave JSON out of default selects, and the same ORM with debug => 1 (recording who makes row data
# stop being canonical), to show what each costs on the operations it touches.
my $orm_ao  = DBIx::QuickORM->new(connect => $mk, types => {users => {prefs => 'JSON'}, docs => {body => 'JSON'}}, auto_omit => {types => ['JSON']});
my $orm_dbg = DBIx::QuickORM->new(connect => $mk, types => {users => {prefs => 'JSON'}, docs => {body => 'JSON'}}, debug => 1);
my $schema  = BenchDBIC->connect($mk, {auto_savepoint => 1, quote_names => 1});
my $dbh     = $mk->();
my $rs_u    = $schema->resultset('User');
my $rs_p    = $schema->resultset('Post');
my $rs_d    = $schema->resultset('Doc');

my $CREATED = '2026-06-15 08:00:00';
my @IDS     = map { 1 + ($_ * 7) % 1000 } 0 .. 499;    # 500 user ids, spread out
my $counter = 0;

my %dt_parse = (
    sqlite  => sub { require DateTime::Format::SQLite; DateTime::Format::SQLite->parse_datetime($_[0]) },
    pg      => sub { require DateTime::Format::Pg;     DateTime::Format::Pg->parse_timestamp($_[0]) },
    mariadb => sub { require DateTime::Format::MySQL;  DateTime::Format::MySQL->parse_datetime($_[0]) },
    mysql   => sub { require DateTime::Format::MySQL;  DateTime::Format::MySQL->parse_datetime($_[0]) },
);
my $parse_dt = $dt_parse{$FAMILY};

sub cleanup_posts { $dbh->do("DELETE FROM posts WHERE id > 10000") }

# A row's own key for insert_many to return rows on MySQL, which cannot return the keys it generates. Above 10000,
# so cleanup_posts removes it.
my $ROW_KEY = $FAMILY eq 'mysql' ? sub { [id => 20000 + $_[0]] } : sub { [] };
sub post_count { scalar $dbh->selectrow_array("SELECT COUNT(*) FROM posts") }

my @SCENARIOS = (
    {
        name   => 'find_pk',
        what   => 'find 500 users by primary key, read name',
        ops    => 500,
        expect => 500,
        impl   => [
            qorm => {
                setup => sub { $orm->clear_cache },
                code  => sub {
                    sum0 map { defined($orm->find(users => $_)->field('name')) ? 1 : 0 } @IDS;
                }
            },
            (
                qorm_debug => {
                    setup => sub { $orm_dbg->clear_cache },
                    code  => sub {
                        sum0 map { defined($orm_dbg->find(users => $_)->field('name')) ? 1 : 0 } @IDS;
                    }
                }
            ),
            qorm_hit => {
                setup => sub { [map { $orm->find(users => $_) } @IDS] },
                code  => sub {
                    sum0 map { defined($orm->find(users => $_)->field('name')) ? 1 : 0 } @IDS;
                },
            },
            dbic => {
                code => sub {
                    sum0 map { defined($rs_u->find($_)->name) ? 1 : 0 } @IDS;
                }
            },
            dbi => {
                code => sub {
                    my $s = $dbh->prepare_cached("SELECT * FROM users WHERE id = ?");
                    sum0 map { $s->execute($_); my $r = $s->fetchrow_hashref; $s->finish; defined($r->{name}) ? 1 : 0 } @IDS;
                }
            },
        ],
    },
    {
        name   => 'fetch_all',
        what   => 'fetch 1000 posts as objects, read views',
        ops    => 1000,
        expect => 'views',
        impl   => [
            qorm => {
                code => sub {
                    sum0 map { $_->field('views') } $orm->handle('posts')->where({id => {'<=' => 1000}})->all;
                }
            },
            qorm_data_only => {
                code => sub {
                    sum0 map { $_->{views} } $orm->handle('posts')->where({id => {'<=' => 1000}})->data_only->all;
                }
            },
            # The row cache's own hashes, uncopied. Before data_only() handed out copies it gave these, so master runs the plain form.
            qorm_data_only_canon => {
                code => sub {
                    my $h = $orm->handle('posts')->where({id => {'<=' => 1000}});
                    $h = eval { $h->data_only(canonical => 1) } // $h->data_only;
                    sum0 map { $_->{views} } $h->all;
                }
            },
            (
                qorm_bare => {
                    code => sub {
                        sum0 map { $_->{views} } $orm->handle('posts')->where({id => {'<=' => 1000}})->bare->all;
                    }
                }
            ),
            qorm_no_cache => {
                code => sub {
                    sum0 map { $_->field('views') } $orm->handle('posts')->where({id => {'<=' => 1000}})->no_cache->all;
                }
            },
            dbic => {
                code => sub {
                    sum0 map { $_->views } $rs_p->search({id => {'<=' => 1000}})->all;
                }
            },
            dbic_hri => {
                code => sub {
                    sum0 map { $_->{views} } $rs_p->search({id => {'<=' => 1000}}, {result_class => 'DBIx::Class::ResultClass::HashRefInflator'})->all;
                }
            },
            dbi => {
                code => sub {
                    sum0 map { $_->{views} } @{$dbh->selectall_arrayref("SELECT * FROM posts WHERE id <= ?", {Slice => {}}, 1000)};
                }
            },
        ],
    },
    {
        name   => 'iterate',
        what   => 'walk 1000 posts one at a time, read views',
        ops    => 1000,
        expect => 'views',
        impl   => [
            qorm => {
                code => sub {
                    my $h = $orm->handle('posts')->where({id => {'<=' => 1000}});
                    my $t = 0;
                    while (my $r = $h->next) { $t += $r->field('views') }
                    $t;
                }
            },
            dbic => {
                code => sub {
                    my $c = $rs_p->search({id => {'<=' => 1000}});
                    my $t = 0;
                    while (my $r = $c->next) { $t += $r->views }
                    $t;
                }
            },
            dbi => {
                code => sub {
                    my $s = $dbh->prepare_cached("SELECT * FROM posts WHERE id <= ?");
                    $s->execute(1000);
                    my $t = 0;
                    while (my $r = $s->fetchrow_hashref) { $t += $r->{views} }
                    $t;
                }
            },
        ],
    },
    {
        name   => 'fk_forward',
        what   => 'from 500 posts, follow the key to each author, read name',
        ops    => 500,
        expect => 500,
        impl   => [
            qorm => {
                setup => sub { $orm->clear_cache; [$orm->handle('posts')->where({id => {'<=' => 500}})->all] },
                code  => sub {
                    sum0 map { defined($_->follow_fk('users')->only->field('name')) ? 1 : 0 } @{$_[0]};
                }
            },
            dbic => {
                setup => sub { [$rs_p->search({id => {'<=' => 500}})->all] },
                code  => sub {
                    sum0 map { defined($_->user->name) ? 1 : 0 } @{$_[0]};
                }
            },
            dbi => {
                setup => sub { $dbh->selectall_arrayref("SELECT * FROM posts WHERE id <= 500", {Slice => {}}) },
                code  => sub {
                    my $s = $dbh->prepare_cached("SELECT * FROM users WHERE id = ?");
                    sum0 map { $s->execute($_->{user_id}); my $r = $s->fetchrow_hashref; $s->finish; defined($r->{name}) ? 1 : 0 } @{$_[0]};
                },
            },
        ],
    },
    {
        name   => 'fk_reverse',
        what   => 'from 100 users, follow the key back to their posts (1000 rows), read views',
        ops    => 100,
        expect => 'views100',
        impl   => [
            qorm => {
                setup => sub { $orm->clear_cache; [$orm->handle('users')->where({id => {'<=' => 100}})->all] },
                code  => sub {
                    sum0 map {
                        sum0 map { $_->field('views') }
                            $_->follow_fk('posts')->all
                    } @{$_[0]};
                }
            },
            dbic => {
                setup => sub { [$rs_u->search({id => {'<=' => 100}})->all] },
                code  => sub {
                    sum0 map {
                        sum0 map { $_->views }
                            $_->posts->all
                    } @{$_[0]};
                }
            },
            dbi => {
                setup => sub { $dbh->selectall_arrayref("SELECT * FROM users WHERE id <= 100", {Slice => {}}) },
                code  => sub {
                    my $s = $dbh->prepare_cached("SELECT * FROM posts WHERE user_id = ?");
                    sum0 map {
                        $s->execute($_->{id});
                        sum0 map { $_->{views} } @{$s->fetchall_arrayref({})}
                    } @{$_[0]};
                },
            },
        ],
    },
    {
        name   => 'update_rows',
        what   => 'update 500 fetched posts one at a time (views)',
        ops    => 500,
        expect => 500,
        impl   => [
            qorm => {setup => sub { $orm->clear_cache; [++$counter, $orm->handle('posts')->where({id => {'<=' => 500}})->all] }, code => sub { my ($v, @r) = @{$_[0]}; $_->update({views => $v}) for @r; scalar @r }},
            (qorm_debug => {setup => sub { $orm_dbg->clear_cache; [++$counter, $orm_dbg->handle('posts')->where({id => {'<=' => 500}})->all] }, code => sub { my ($v, @r) = @{$_[0]}; $_->update({views => $v}) for @r; scalar @r }}),
            dbic => {setup => sub { [++$counter, $rs_p->search({id => {'<=' => 500}})->all] }, code => sub { my ($v, @r) = @{$_[0]}; $_->update({views => $v}) for @r; scalar @r }},
            dbi  => {
                setup => sub { [++$counter, @{$dbh->selectall_arrayref("SELECT * FROM posts WHERE id <= 500", {Slice => {}})}] },
                code  => sub { my ($v, @r) = @{$_[0]}; my $s = $dbh->prepare_cached("UPDATE posts SET views = ? WHERE id = ?"); $s->execute($v, $_->{id}) for @r; scalar @r },
            },
        ],
    },
    {
        name   => 'bulk_update',
        what   => 'one UPDATE of 1000 posts (user_id <= 100)',
        ops    => 1,
        expect => 1000,
        impl   => [
            qorm => {code => sub { 0 + $orm->handle('posts')->where({user_id => {'<=' => 100}})->update({views => ++$counter}) }},
            dbic => {code => sub { 0 + $rs_p->search({user_id => {'<=' => 100}})->update({views => ++$counter}) }},
            dbi  => {code => sub { 0 + $dbh->do("UPDATE posts SET views = ? WHERE user_id <= ?", undef, ++$counter, 100) }},
        ],
    },
    {
        name     => 'insert_rows',
        what     => 'insert 500 posts one at a time, getting each row back',
        ops      => 500,
        expect   => 500,
        teardown => \&cleanup_posts,
        impl     => [
            qorm => {
                code => sub {
                    scalar grep { $_->field('id') } map { $orm->insert(posts => {user_id => 1, title => "new $_", created => $CREATED}) } 1 .. 500;
                }
            },
            (
                qorm_debug => {
                    code => sub {
                        scalar grep { $_->field('id') } map { $orm_dbg->insert(posts => {user_id => 1, title => "new $_", created => $CREATED}) } 1 .. 500;
                    }
                }
            ),
            dbic => {
                code => sub {
                    scalar grep { $_->id } map { $rs_p->create({user_id => 1, title => "new $_", views => 0, created => $CREATED}) } 1 .. 500;
                }
            },
            dbi => {
                code => sub {
                    my $s = $dbh->prepare_cached("INSERT INTO posts (user_id, title, created) VALUES (?, ?, ?)");
                    scalar grep { $s->execute(1, "new $_", $CREATED) && $dbh->last_insert_id(undef, undef, 'posts', 'id') } 1 .. 500;
                }
            },
        ],
    },
    {
        name     => 'bulk_insert',
        what     => 'insert 1000 posts in one call. On MySQL, which cannot return the keys it generates, qorm_rows gives each row its key',
        ops      => 1000,
        expect   => 1000,
        teardown => sub { my $n = post_count(); cleanup_posts(); die "bulk insert left $n posts\n" unless $n == 11000 },
        impl     => [
            qorm_void => {
                code => sub {
                    $orm->insert_many(posts => [map { {user_id => 1, title => "new $_", views => 0, created => $CREATED} } 1 .. 1000]);
                    1000;
                }
            },
            qorm_rows => {
                code => sub {
                    scalar @{$orm->insert_many(posts => [map { { @{$ROW_KEY->($_)}, user_id => 1, title => "new $_", views => 0, created => $CREATED } } 1 .. 1000])};
                }
            },
            dbic_void => {
                code => sub {
                    $rs_p->populate([map { {user_id => 1, title => "new $_", views => 0, created => $CREATED} } 1 .. 1000]);
                    1000;
                }
            },
            dbic_rows => {
                code => sub {
                    my @o = $rs_p->populate([map { {user_id => 1, title => "new $_", views => 0, created => $CREATED} } 1 .. 1000]);
                    scalar @o;
                }
            },
            dbi => {
                code => sub {
                    $dbh->begin_work;
                    my $s = $dbh->prepare_cached("INSERT INTO posts (user_id, title, views, created) VALUES (?, ?, ?, ?)");
                    $s->execute(1, "new $_", 0, $CREATED) for 1 .. 1000;
                    $dbh->commit;
                    1000;
                }
            },
        ],
    },
    {
        name     => 'transactions',
        what     => '200 transactions, each inserting one post and committing',
        ops      => 200,
        expect   => 200,
        teardown => \&cleanup_posts,
        impl     => [
            qorm => {
                code => sub {
                    scalar grep {
                        $orm->txn(sub { $orm->insert(posts => {user_id => 1, title => 't', created => $CREATED}) })
                    } 1 .. 200;
                }
            },
            dbic => {
                code => sub {
                    scalar grep {
                        $schema->txn_do(sub { $rs_p->create({user_id => 1, title => 't', views => 0, created => $CREATED}) })
                    } 1 .. 200;
                }
            },
            dbi => {
                code => sub {
                    my $s = $dbh->prepare_cached("INSERT INTO posts (user_id, title, created) VALUES (?, ?, ?)");
                    for (1 .. 200) { $dbh->begin_work; $s->execute(1, 't', $CREATED); $dbh->commit }
                    200;
                }
            },
        ],
    },
    {
        name     => 'savepoints',
        what     => 'one transaction holding 200 nested savepoints, each inserting one post',
        ops      => 200,
        expect   => 200,
        teardown => \&cleanup_posts,
        impl     => [
            qorm => {
                code => sub {
                    my $n = 0;
                    $orm->txn(sub {
                        for (1 .. 200) {
                            $orm->txn(sub { $orm->insert(posts => {user_id => 1, title => 's', created => $CREATED}) });
                            $n++;
                        }
                    });
                    $n;
                }
            },
            dbic => {
                code => sub {
                    my $n = 0;
                    $schema->txn_do(sub {
                        for (1 .. 200) {
                            $schema->txn_do(sub { $rs_p->create({user_id => 1, title => 's', views => 0, created => $CREATED}) });
                            $n++;
                        }
                    });
                    $n;
                }
            },
            dbi => {
                code => sub {
                    my $s = $dbh->prepare_cached("INSERT INTO posts (user_id, title, created) VALUES (?, ?, ?)");
                    $dbh->begin_work;
                    for (1 .. 200) { $dbh->do("SAVEPOINT sp"); $s->execute(1, 's', $CREATED); $dbh->do("RELEASE SAVEPOINT sp") }
                    $dbh->commit;
                    200;
                }
            },
        ],
    },
    {
        name   => 'aggregate',
        what   => 'GROUP BY user_id with COUNT and SUM over 10000 posts (1000 groups)',
        ops    => 1,
        expect => 10000,
        impl   => [
            qorm => {
                code => sub {
                    sum0 map { $_->field('n') } $orm->handle('posts')->group_by('user_id')->fields({user_id => 'user_id', n => [count => '*'], total => [sum => 'views']})->all;
                }
            },
            dbic => {
                code => sub {
                    sum0 map { $_->get_column('n') } $rs_p->search(undef, {select => ['user_id', {count => '*'}, {sum => 'views'}], as => [qw/user_id n total/], group_by => ['user_id']})->all;
                }
            },
            dbi => {
                code => sub {
                    sum0 map { $_->{n} } @{$dbh->selectall_arrayref("SELECT user_id, COUNT(*) AS n, SUM(views) AS total FROM posts GROUP BY user_id", {Slice => {}})};
                }
            },
        ],
    },
    {
        name   => 'join',
        what   => 'join 1000 posts to their authors, read a field from each side',
        ops    => 1000,
        expect => 1000,
        impl   => [
            qorm => {
                code => sub {
                    scalar grep { defined($_->row('posts')->field('title')) && defined($_->row('users')->field('name')) } $orm->handle('posts')->join('users')->where({'posts.id' => {'<=' => 1000}})->all;
                }
            },
            dbic => {
                code => sub {
                    scalar grep { defined($_->title) && defined($_->user->name) } $rs_p->search({'me.id' => {'<=' => 1000}}, {prefetch => 'user'})->all;
                }
            },
            dbi => {
                code => sub {
                    scalar grep { defined($_->{title}) && defined($_->{name}) } @{$dbh->selectall_arrayref("SELECT p.*, u.name FROM posts p JOIN users u ON u.id = p.user_id WHERE p.id <= ?", {Slice => {}}, 1000)};
                }
            },
        ],
    },
    {
        name   => 'inflate_datetime',
        what   => 'fetch 1000 users and read created as a DateTime (year). _raw reads the stored text',
        ops    => 1000,
        expect => 'years',
        impl   => [
            qorm => {
                code => sub {
                    sum0 map { $_->field('created')->datetime_ref->year } $orm->handle('users')->all;
                }
            },
            qorm_raw => {
                code => sub {
                    sum0 map { substr($_->raw_field('created'), 0, 4) } $orm->handle('users')->all;
                }
            },
            dbic => {
                code => sub {
                    sum0 map { $_->created->year } $rs_u->search->all;
                }
            },
            dbic_raw => {
                code => sub {
                    sum0 map { substr($_->get_column('created'), 0, 4) } $rs_u->search->all;
                }
            },
            dbi => {
                code => sub {
                    sum0 map { $parse_dt->($_->{created})->year } @{$dbh->selectall_arrayref("SELECT * FROM users", {Slice => {}})};
                }
            },
        ],
    },
    {
        name   => 'inflate_json',
        what   => 'fetch 1000 users and read a key from the JSON prefs. _raw reads the stored text',
        ops    => 1000,
        expect => 'json',
        impl   => [
            qorm => {
                code => sub {
                    sum0 map { $_->field('prefs')->{n} } $orm->handle('users')->all;
                }
            },
            qorm_fields => {
                code => sub {
                    sum0 map { $_->field('prefs')->{n} } $orm->handle('users')->fields([qw/id name email prefs created/])->all;
                }
            },
            qorm_raw => {
                code => sub {
                    sum0 map { $_->raw_field('prefs') =~ m/"n":\s*(\d+)/ ? $1 : 0 } $orm->handle('users')->all;
                }
            },
            (
                qorm_auto_omit => {
                    code => sub {
                        sum0 map { $_->field('prefs')->{n} } $orm_ao->handle('users')->all;
                    }
                }
            ),
            dbic => {
                code => sub {
                    sum0 map { $_->prefs->{n} } $rs_u->search->all;
                }
            },
            dbic_raw => {
                code => sub {
                    sum0 map { $_->get_column('prefs') =~ m/"n":\s*(\d+)/ ? $1 : 0 } $rs_u->search->all;
                }
            },
            dbi => {
                code => sub {
                    sum0 map { $JSON->decode($_->{prefs})->{n} } @{$dbh->selectall_arrayref("SELECT * FROM users", {Slice => {}})};
                }
            },
        ],
    },
    {
        name   => 'users_skip_json',
        what   => 'fetch 1000 users and read name only. The JSON prefs is never read',
        ops    => 1000,
        expect => 1000,
        impl   => [
            qorm => {
                code => sub {
                    scalar grep { defined $_->field('name') } $orm->handle('users')->all;
                }
            },
            (
                qorm_auto_omit => {
                    code => sub {
                        scalar grep { defined $_->field('name') } $orm_ao->handle('users')->all;
                    }
                }
            ),
            dbic => {
                code => sub {
                    scalar grep { defined $_->name } $rs_u->search->all;
                }
            },
            dbic_columns => {
                code => sub {
                    scalar grep { defined $_->name } $rs_u->search(undef, {columns => [qw/id name email created/]})->all;
                }
            },
            dbi => {
                code => sub {
                    scalar grep { defined $_->{name} } @{$dbh->selectall_arrayref("SELECT * FROM users", {Slice => {}})};
                }
            },
        ],
    },
    {
        name   => 'docs_skip_json',
        what   => 'fetch 1000 documents (about 6 KB of JSON each) and read the title only',
        ops    => 1000,
        expect => 1000,
        impl   => [
            qorm => {
                code => sub {
                    scalar grep { defined $_->field('title') } $orm->handle('docs')->all;
                }
            },
            (
                qorm_auto_omit => {
                    code => sub {
                        scalar grep { defined $_->field('title') } $orm_ao->handle('docs')->all;
                    }
                }
            ),
            dbic => {
                code => sub {
                    scalar grep { defined $_->title } $rs_d->search->all;
                }
            },
            dbic_columns => {
                code => sub {
                    scalar grep { defined $_->title } $rs_d->search(undef, {columns => [qw/id title/]})->all;
                }
            },
            dbi => {
                code => sub {
                    scalar grep { defined $_->{title} } @{$dbh->selectall_arrayref("SELECT * FROM docs", {Slice => {}})};
                }
            },
        ],
    },
    {
        name   => 'docs_read_json',
        what   => 'fetch 1000 documents and read a value from each JSON body. _fields asks for the body up front',
        ops    => 1000,
        expect => 'docs',
        impl   => [
            qorm => {
                code => sub {
                    sum0 map { $_->field('body')->{id} } $orm->handle('docs')->all;
                }
            },
            qorm_fields => {
                code => sub {
                    sum0 map { $_->field('body')->{id} } $orm->handle('docs')->fields([qw/id title body/])->all;
                }
            },
            (
                qorm_auto_omit => {
                    code => sub {
                        sum0 map { $_->field('body')->{id} } $orm_ao->handle('docs')->all;
                    }
                },
                qorm_auto_omit_fields => {
                    code => sub {
                        sum0 map { $_->field('body')->{id} } $orm_ao->handle('docs')->fields([qw/id title body/])->all;
                    }
                }
            ),
            dbic => {
                code => sub {
                    sum0 map { $_->body->{id} } $rs_d->search->all;
                }
            },
            dbi => {
                code => sub {
                    sum0 map { $JSON->decode($_->{body})->{id} } @{$dbh->selectall_arrayref("SELECT * FROM docs", {Slice => {}})};
                }
            },
        ],
    },
    {
        name   => 'count',
        what   => '200 COUNT(*) queries over posts',
        ops    => 200,
        expect => 2000000,
        impl   => [
            qorm => {
                code => sub {
                    sum0 map { $orm->handle('posts')->count } 1 .. 200;
                }
            },
            dbic => {
                code => sub {
                    sum0 map { $rs_p->count } 1 .. 200;
                }
            },
            dbi => {
                code => sub {
                    sum0 map { scalar $dbh->selectrow_array("SELECT COUNT(*) FROM posts") } 1 .. 200;
                }
            },
        ],
    },
    {
        name   => 'rebuild_in_process',
        what   => 'in a running process, build a fresh ORM or schema and run one find (not like for like). QuickORM reuses this process\'s scan of the database (_rescan scans again), DBIx::Class clones its already-compiled Result classes. Startup in a fresh process is the boot benchmark',
        ops    => 1,
        expect => 1,
        impl   => [
            qorm => {code => sub { my $o = DBIx::QuickORM->new(connect => $mk); $o->find(users => 1) ? 1 : 0 }},
            (qorm_rescan => {code => sub { my $o = DBIx::QuickORM->new(connect => $mk, rescan => 1); $o->find(users => 1) ? 1 : 0 }}),
            dbic => {code => sub { my $s = BenchDBIC->connect($mk, {quote_names => 1}); $s->resultset('User')->find(1) ? 1 : 0 }},
        ],
    },
);

# Check values every implementation of a scenario must agree on, computed once from the seed data.
my %EXPECT = (
    views    => scalar $dbh->selectrow_array("SELECT SUM(views) FROM posts WHERE id <= 1000"),
    views100 => scalar $dbh->selectrow_array("SELECT SUM(views) FROM posts WHERE user_id <= 100"),
    years    => scalar(1000 * 2026),
    json     => scalar(1000 * 1001 / 2),
    docs     => scalar(1000 * 1001 / 2),
);

for my $sc (@SCENARIOS) {
    next if %ONLY && !$ONLY{$sc->{name}};
    my @impl = @{$sc->{impl}};

    # Rotate who goes first each pass, so table state left by earlier players (dead tuples, page state) is spread evenly.
    my $shift = ($PASS - 1) % (@impl / 2);
    push @impl => splice(@impl, 0, 2 * $shift);
    while (my ($label, $i) = splice(@impl, 0, 2)) {
        # Updates change views, so the views checks are recomputed before each scenario that reads them.
        $EXPECT{views}    = $dbh->selectrow_array("SELECT SUM(views) FROM posts WHERE id <= 1000");
        $EXPECT{views100} = $dbh->selectrow_array("SELECT SUM(views) FROM posts WHERE user_id <= 100");
        my $expect = exists $EXPECT{$sc->{expect}} ? $EXPECT{$sc->{expect}} : $sc->{expect};
        my $load   = (
            split ' ',
            do { local (@ARGV, $/) = '/proc/loadavg'; <> }
        )[0];
        my $r = measure(code => $i->{code}, setup => $i->{setup}, teardown => $sc->{teardown}, iters => $ITERS, ops => $sc->{ops}, expect => $expect);
        print $JSON->encode({db => $DB, server => $ctx->{server}, scenario => $sc->{name}, what => $sc->{what}, impl => $label, load => $load, %$r}), "\n";
    }
}
