#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only benchmark driver. Runs every scenario on one database and prints one JSON line per
# implementation. Usage: perl -Ilib agent_scripts/bench/bench.pl --db NAME [--iters N] [--only NAME,...] [--lookup CLASS]
# [--read-back ENTRY,...] [--main-only] [--trace-sql] [--list], NAME a database BenchLib knows (mariadb-12.3,
# mariadb-13.1, mysql-8.4, mysql-26.10, pg, sqlite). README.md says what each option does.

use FindBin;
use lib "$FindBin::Bin";
use Getopt::Long;
use Cpanel::JSON::XS ();
use List::Util qw/sum0 min/;
use BenchLib qw/context measure db_info/;
use DBIx::QuickORM;

GetOptions(
    'db=s'        => \my $DB,
    'iters=i'     => \(my $ITERS = 7),
    'only=s'      => \my $ONLY,
    'pass=i'      => \(my $PASS = 1),
    'lookup=s'    => \my $LOOKUP,
    'read-back=s' => \my $READ_BACK,
    'main-only'   => \my $MAIN_ONLY,
    'trace-sql'   => \my $TRACE,
    'list'        => \my $LIST,
) or die "bad options\n";
die "--db is required\n" unless $DB;
my @LOOKUP    = defined($LOOKUP) ? (lookup => $LOOKUP) : ();    # one of Identity (the default), Scoped, Unchecked
my @READ_BACK = split m/,/, $READ_BACK // '';                   # read_back entries to compare: each write scenario's players run once per entry
my $FAMILY    = db_info($DB)->{family};
my %ONLY      = map { $_ => 1 } split m/,/, $ONLY // '';

my $JSON = Cpanel::JSON::XS->new->canonical;
my $ctx  = context($DB);

# With --trace-sql every connection logs the statements it sends while $TRACING is on.
my (@SQL, $TRACING, $LAST_DO);
my $mk = $TRACE ? sub { trace_dbh($ctx->{dbh_sub}->()) } : $ctx->{dbh_sub};

# One connection per player, so no player shares statement handles or session state with another.
my $ORM = DBIx::QuickORM->new(@LOOKUP, connect => $mk, types => {users => {prefs => 'JSON'}, docs => {body => 'JSON'}});
# The ORM the qorm players use. A read_back player points it at its own ORM while it runs.
my $orm = $ORM;

# The opt-in to leave JSON out of default selects, and the same ORM with debug => 1 (recording who makes row data
# stop being canonical), to show what each costs on the operations it touches.
my $orm_ao  = DBIx::QuickORM->new(@LOOKUP, connect => $mk, types => {users => {prefs => 'JSON'}, docs => {body => 'JSON'}}, auto_omit => {types => ['JSON']});
my $orm_dbg = DBIx::QuickORM->new(@LOOKUP, connect => $mk, types => {users => {prefs => 'JSON'}, docs => {body => 'JSON'}}, debug     => 1);
my %orm_rb  = map { $_ => DBIx::QuickORM->new(@LOOKUP, connect => $mk, types => {users => {prefs => 'JSON'}, docs => {body => 'JSON'}}, read_back => [$_]) } @READ_BACK;
die "read_back 'batch' asked for, but the batch is off on this connection: " . $orm_rb{batch}->connection->_batch_error . "\n" if $orm_rb{batch} && $orm_rb{batch}->connection->_batch_error;
my $DIALECT = $ORM->connection->dialect;
my $schema  = BenchDBIC->connect($mk, {auto_savepoint => 1, quote_names => 1});
my $dbh     = $mk->();
my $rs_u    = $schema->resultset('User');
my $rs_p    = $schema->resultset('Post');
my $rs_d    = $schema->resultset('Doc');

# DBIx::Class's form of read_back 'returning' for inserts. Only PostgreSQL sends RETURNING for it (BenchLib).
my $rs_p_ret = $FAMILY eq 'pg' ? BenchDBICReturning->connect($mk, {auto_savepoint => 1, quote_names => 1})->resultset('Post') : undef;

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

# Adds $n posts above 10000 for the delete scenarios to remove, outside the timed part.
sub add_posts {
    my ($n) = @_;
    $dbh->begin_work;
    my $s = $dbh->prepare_cached("INSERT INTO posts (user_id, title, created) VALUES (?, ?, ?)");
    $s->execute(1, "gone $_", $CREATED) for 1 .. $n;
    $dbh->commit;
    return;
}

# How a write scenario runs its writes, given the ORM's transaction call ($txn), one write ($one), and what to write.
# Each returns how many writes returned true.
my %RUN = (
    autocommit => sub {
        my ($txn, $one, @items) = @_;
        scalar grep { $one->($_) } @items;
    },
    txn => sub {
        my ($txn, $one, @items) = @_;
        $txn->(sub {
            scalar grep { $one->($_) } @items;
        });
    },
    own_txn => sub {
        my ($txn, $one, @items) = @_;
        scalar grep {
            my $x = $_;
            $txn->(sub { $one->($x) })
        } @items;
    },
    own_savepoint => sub {
        my ($txn, $one, @items) = @_;
        $txn->(sub {
            scalar grep {
                my $x = $_;
                $txn->(sub { $one->($x) })
            } @items;
        });
    },
);

my @SCENARIOS = (
    {
        name   => 'find_pk',
        label  => 'find one by key',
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
        label  => 'fetch all',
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
        label  => 'iterate',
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
        label  => 'follow a key to one row',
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
        name   => 'fk_forward_held',
        label  => 'follow a key to one held row',
        what   => 'from 500 posts, follow the key to each author while the authors are held (DBIx::Class has no row cache), read name',
        ops    => 500,
        expect => 500,
        impl   => [
            qorm => {
                setup => sub {
                    $orm->clear_cache;
                    my $posts = [$orm->handle('posts')->where({id => {'<=' => 500}})->all];
                    my %ids   = map { ($_->field('user_id') => 1) } @$posts;
                    [$posts, [$orm->handle('users')->where({id => [keys %ids]})->all]];    # the authors stay held while the code runs
                },
                code => sub {
                    sum0 map { defined($_->follow_fk('users')->only->field('name')) ? 1 : 0 } @{$_[0]->[0]};
                }
            },
            dbic => {
                setup => sub { [$rs_p->search({id => {'<=' => 500}})->all] },
                code  => sub {
                    sum0 map { defined($_->user->name) ? 1 : 0 } @{$_[0]};
                }
            },
        ],
    },
    {
        name   => 'fk_reverse',
        label  => 'follow a key back to many rows',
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
    write_scenario(
        name    => 'insert_rows',
        what    => 'insert 500 posts one at a time, getting each row back',
        op      => 'insert',
        context => 'autocommit',
        ops     => 500,
        extra   => [
            qorm_debug => {
                code => sub {
                    scalar grep { $_->field('id') } map { $orm_dbg->insert(posts => {user_id => 1, title => "new $_", created => $CREATED}) } 1 .. 500;
                }
            },
            dbi => {
                code => sub {
                    my $s = $dbh->prepare_cached("INSERT INTO posts (user_id, title, created) VALUES (?, ?, ?)");
                    scalar grep { $s->execute(1, "new $_", $CREATED) && $dbh->last_insert_id(undef, undef, 'posts', 'id') } 1 .. 500;
                }
            },
        ],
    ),
    write_scenario(
        name    => 'insert_rows_txn',
        what    => 'one transaction inserting 500 posts one at a time, getting each row back',
        op      => 'insert',
        context => 'txn',
        ops     => 500,
    ),
    write_scenario(
        name    => 'transactions',
        what    => '200 transactions, each inserting one post and committing',
        op      => 'insert',
        context => 'own_txn',
        ops     => 200,
        extra   => [
            dbi => {
                code => sub {
                    my $s = $dbh->prepare_cached("INSERT INTO posts (user_id, title, created) VALUES (?, ?, ?)");
                    for (1 .. 200) { $dbh->begin_work; $s->execute(1, 't', $CREATED); $dbh->commit }
                    200;
                }
            },
        ],
    ),
    write_scenario(
        name    => 'savepoints',
        what    => 'one transaction holding 200 savepoints in turn, each inserting one post',
        op      => 'insert',
        context => 'own_savepoint',
        ops     => 200,
        extra   => [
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
    ),
    {
        name     => 'bulk_insert',
        label    => 'insert many (1000)',
        main     => [qw/qorm_void dbic_void/],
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
    write_scenario(
        name    => 'update_rows',
        what    => 'update 500 fetched posts one at a time (views)',
        op      => 'update',
        context => 'autocommit',
        ops     => 500,
        extra   => [
            qorm_debug => {setup => sub { $orm_dbg->clear_cache; [++$counter, $orm_dbg->handle('posts')->where({id => {'<=' => 500}})->all] }, code => sub { my ($v, @r) = @{$_[0]}; $_->update({views => $v}) for @r; scalar @r }},
            dbi        => {
                setup => sub { [++$counter, @{$dbh->selectall_arrayref("SELECT * FROM posts WHERE id <= 500", {Slice => {}})}] },
                code  => sub { my ($v, @r) = @{$_[0]}; my $s = $dbh->prepare_cached("UPDATE posts SET views = ? WHERE id = ?"); $s->execute($v, $_->{id}) for @r; scalar @r },
            },
        ],
    ),
    write_scenario(
        name    => 'update_rows_txn',
        what    => 'one transaction updating 500 fetched posts one at a time (views). The rows are fetched before it, so QuickORM passes enforce_canon => 0',
        op      => 'update',
        context => 'txn',
        ops     => 500,
    ),
    {
        name   => 'bulk_update',
        label  => 'bulk update (1000)',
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
        name     => 'delete_rows',
        label    => 'delete one',
        what     => 'delete 500 fetched posts one at a time',
        ops      => 500,
        expect   => 500,
        teardown => \&cleanup_posts,
        impl     => [
            qorm => {
                setup => sub { add_posts(500); $orm->clear_cache; [$orm->handle('posts')->where({id => {'>' => 10000}})->all] },
                code => sub { $_->delete for @{$_[0]}; scalar @{$_[0]} },
            },
            dbic => {
                setup => sub { add_posts(500);          [$rs_p->search({id => {'>' => 10000}})->all] },
                code  => sub { $_->delete for @{$_[0]}; scalar @{$_[0]} },
            },
            dbi => {
                setup => sub { add_posts(500); $dbh->selectcol_arrayref("SELECT id FROM posts WHERE id > 10000") },
                code => sub { my $s = $dbh->prepare_cached("DELETE FROM posts WHERE id = ?"); $s->execute($_) for @{$_[0]}; scalar @{$_[0]} },
            },
        ],
    },
    {
        name     => 'bulk_delete',
        label    => 'bulk delete (1000)',
        what     => 'one DELETE of 1000 posts',
        ops      => 1,
        expect   => 1000,
        teardown => \&cleanup_posts,
        impl     => [
            qorm => {setup => sub { add_posts(1000) }, code => sub { 0 + $orm->handle('posts')->where({id => {'>' => 10000}})->delete }},
            dbic => {setup => sub { add_posts(1000) }, code => sub { 0 + $rs_p->search({id => {'>' => 10000}})->delete }},
            dbi  => {setup => sub { add_posts(1000) }, code => sub { 0 + $dbh->do("DELETE FROM posts WHERE id > ?", undef, 10000) }},
        ],
    },
    {
        name   => 'aggregate',
        label  => 'aggregate',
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
        label  => 'join',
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
        label  => 'read a DateTime',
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
        label  => 'read JSON',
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
        label  => 'fetch users without reading JSON',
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
        label  => 'fetch documents without reading JSON',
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
        label  => 'fetch documents and read JSON',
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
        label  => 'count',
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
        label  => 'rebuild in process (not like for like)',
        what   => 'in a running process, build a fresh ORM or schema and run one find (not like for like). QuickORM reuses this process\'s scan of the database (_rescan scans again), DBIx::Class clones its already-compiled Result classes. Startup in a fresh process is the boot benchmark',
        ops    => 1,
        expect => 1,
        impl   => [
            qorm => {code => sub { my $o = DBIx::QuickORM->new(@LOOKUP, connect => $mk); $o->find(users => 1) ? 1 : 0 }},
            (qorm_rescan => {code => sub { my $o = DBIx::QuickORM->new(@LOOKUP, connect => $mk, rescan => 1); $o->find(users => 1) ? 1 : 0 }}),
            dbic => {code => sub { my $s = BenchDBIC->connect($mk, {quote_names => 1}); $s->resultset('User')->find(1) ? 1 : 0 }},
        ],
    },
);

# With --list, print the scenario names in run order and stop. compare-tables.sh runs each scenario in its own process.
if ($LIST) {
    print "$_->{name}\n" for @SCENARIOS;
    exit 0;
}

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
    my @players = players($sc);

    # Rotate who goes first each pass, so table state left by earlier players (dead tuples, page state) is spread evenly.
    my $shift = ($PASS - 1) % @players;
    push @players => splice(@players, 0, $shift);
    for my $p (@players) {
        my ($label, $i, $side, $entry) = @$p;
        $orm = $ORM;

        # Updates change views, so the views checks are recomputed before each scenario that reads them.
        $EXPECT{views}    = $dbh->selectrow_array("SELECT SUM(views) FROM posts WHERE id <= 1000");
        $EXPECT{views100} = $dbh->selectrow_array("SELECT SUM(views) FROM posts WHERE user_id <= 100");
        my $expect = exists $EXPECT{$sc->{expect}} ? $EXPECT{$sc->{expect}} : $sc->{expect};
        if ($TRACE) { trace_player($sc, $label, $i); next }

        my $load = (
            split ' ',
            do { local (@ARGV, $/) = '/proc/loadavg'; <> }
        )[0];
        my $r   = measure(code => $i->{code}, setup => $i->{setup}, teardown => $sc->{teardown}, iters => $ITERS, ops => $sc->{ops}, expect => $expect);
        my %row = (
            db       => $DB,
            server   => $ctx->{server},
            scenario => $sc->{name},
            label    => $sc->{label},
            what     => $sc->{what},
            impl     => $label,
            lookup   => $LOOKUP // 'Identity',
            load     => $load,
            %$r,
        );
        $row{side}    = $side          if $side;
        $row{entry}   = $entry         if $entry;
        $row{context} = $sc->{context} if $sc->{context};
        print $JSON->encode(\%row), "\n";
    }
}

# A write scenario that takes read_back: $args{op} ('insert' or 'update') one post at a time, $args{ops} of them, in
# $args{context} (a key of %RUN). It has the qorm and dbic players, then $args{extra}. With --read-back, players()
# replaces them with one per entry, from $sc->{qorm} and $sc->{dbic_rb}.
sub write_scenario {
    my (%args) = @_;
    my ($op, $context, $n) = @args{qw/op context ops/};
    my $run    = $RUN{$context};
    my $in_txn = $context ne 'autocommit';
    my $q_txn  = sub { $orm->txn($_[0]) };
    my $d_txn  = sub { $schema->txn_do($_[0]) };
    my (%qorm, %dbic_rb);

    if ($op eq 'insert') {
        %qorm = (
            code => sub {
                $run->($q_txn, sub { $orm->insert(posts => {user_id => 1, title => "new $_[0]", created => $CREATED})->field('id') }, 1 .. $n);
            }
        );
        for my $entry (dbic_entries($op)) {
            # DBIx::Class retrieves only the columns given no plain value, so its 'returning' leaves views to the default
            # and gets it back, as QuickORM's insert does.
            my $one =
                $entry eq 'returning'
                ? dbic_write($entry, $in_txn, sub { $rs_p_ret->create({user_id => 1, title => "new $_[0]", created => $CREATED}) })
                : dbic_write($entry, $in_txn, sub { $rs_p->create({user_id => 1, title => "new $_[0]", views => 0, created => $CREATED}) });
            $dbic_rb{$entry} = {code => sub { $run->($d_txn, $one, 1 .. $n) }};
        }
    }
    else {
        # Rows fetched before the transaction are not canonical inside it, so the in-txn update passes enforce_canon => 0.
        my @canon = $in_txn ? (enforce_canon => 0) : ();
        %qorm = (
            setup => sub { $orm->clear_cache; [++$counter, $orm->handle('posts')->where({id => {'<=' => $n}})->all] },
            code  => sub {
                my ($v, @r) = @{$_[0]};
                $run->($q_txn, sub { $_[0]->update({views => $v}, @canon); 1 }, @r);
            },
        );
        for my $entry (dbic_entries($op)) {
            $dbic_rb{$entry} = {
                setup => sub { [++$counter, $rs_p->search({id => {'<=' => $n}})->all] },
                code  => sub {
                    my ($v, @r) = @{$_[0]};
                    $run->($d_txn, dbic_write($entry, $in_txn, sub { $_[0]->update({views => $v}) }), @r);
                },
            };
        }
    }

    return {
        name      => $args{name},
        label     => "$op one",
        what      => $args{what},
        context   => $context,
        ops       => $n,
        expect    => $n,
        read_back => $op,
        ($op eq 'insert' ? (teardown => \&cleanup_posts) : ()),
        qorm    => \%qorm,
        dbic_rb => \%dbic_rb,
        impl    => [qorm => \%qorm, dbic => $dbic_rb{as_given}, @{$args{extra} // []}],
    };
}

# The read_back entries DBIx::Class has a form of, for an insert or an update. It has no UPDATE ... RETURNING and no
# batch, and sends INSERT ... RETURNING for retrieve_on_insert only on PostgreSQL.
sub dbic_entries {
    my ($op) = @_;
    return (qw/as_given load load_txn/, ($op eq 'insert' && $FAMILY eq 'pg' ? ('returning') : ()));
}

# One DBIx::Class write in the form of a read_back entry. $write does the write and returns the row. 'load' reads the
# row again after it. 'load_txn' reads it with FOR UPDATE in the write's transaction: its own txn_do in autocommit, else
# the transaction already open, since a nested txn_do would add a savepoint (auto_savepoint).
sub dbic_write {
    my ($entry, $in_txn, $write) = @_;
    return $write if $entry eq 'as_given' || $entry eq 'returning';
    return sub { my $r = $write->($_[0]); $r->discard_changes; $r }
        if $entry eq 'load';
    my $one = sub { my $r = $write->($_[0]); $r->discard_changes({for => 'update'}); $r };
    return $one if $in_txn;
    return sub {
        my $x = $_[0];
        $schema->txn_do(sub { $one->($x) });
    };
}

# Whether a read_back entry applies to an insert or update on this database. A configured entry that does not apply
# falls back to as_given, which would measure as_given under another name.
sub entry_applies {
    my ($op, $entry) = @_;
    return $op eq 'insert' ? $DIALECT->supports_returning_insert : $DIALECT->supports_returning_update if $entry eq 'returning';
    return $DIALECT->supports_write_read_batch                                                         if $entry eq 'batch';
    return 1;
}

# The players of a scenario to run, as [label, player, side, entry]. side is 'qorm' or 'dbic' for the scenario's main
# QuickORM and DBIx::Class players (qorm and dbic, or the pair in $sc->{main}), which the comparison tables use.
# --main-only runs only those. With --read-back, a write scenario's main players become one per entry that applies:
# qorm_ENTRY using an ORM whose read_back is that entry alone, and dbic_ENTRY where DBIx::Class has a form of the
# entry. Its other qorm_ players, which compare other settings, are left out.
sub players {
    my ($sc) = @_;
    my ($q_main, $d_main) = @{$sc->{main} // [qw/qorm dbic/]};
    my $rb   = @READ_BACK && $sc->{read_back};
    my @impl = @{$sc->{impl}};
    my @out;
    while (my ($label, $i) = splice(@impl, 0, 2)) {
        my $side = $label eq $q_main ? 'qorm' : $label eq $d_main ? 'dbic' : undef;
        next if ($MAIN_ONLY || $rb) && !$side && $label =~ m/^qorm_/;
        next if $MAIN_ONLY && !$side;
        unless ($rb && $side) { push @out => [$label, $i, $side]; next }
        for my $entry (grep { entry_applies($sc->{read_back}, $_) } @READ_BACK) {
            if ($side eq 'dbic') {
                my $d = $sc->{dbic_rb}->{$entry} or next;
                push @out => ["dbic_$entry", $d, 'dbic', $entry];
                next;
            }
            my ($setup, $code) = @{$sc->{qorm}}{qw/setup code/};
            push @out => [
                "qorm_$entry",
                {
                    setup => sub { $orm = $orm_rb{$entry}; $setup ? $setup->() : undef },
                    code  => sub { $orm = $orm_rb{$entry}; $code->(@_) },
                },
                'qorm',
                $entry,
            ];
        }
    }
    return @out;
}

# --trace-sql: logs every statement a connection sends while $TRACING is on. DBI's own do() runs prepare() and
# execute(), so an execute() of the statement do() just logged is not logged again.
sub trace_dbh {
    my ($d) = @_;
    my $log = sub { my ($sql, $from_do) = @_; return unless $TRACING; push @SQL => $sql; $LAST_DO = $from_do ? $sql : undef };
    my %cb  = (
        do             => sub { $log->($_[1], 1);   return },
        begin_work     => sub { $log->('BEGIN');    return },
        commit         => sub { $log->('COMMIT');   return },
        rollback       => sub { $log->('ROLLBACK'); return },
        ChildCallbacks => {
            execute => sub {
                my $sql = $_[0]->{Statement};
                if (defined($LAST_DO) && $LAST_DO eq $sql) { $LAST_DO = undef; return }
                $log->($sql);
                return;
            },
        },
    );
    for my $m (qw/pg_savepoint pg_release pg_rollback_to/) {
        $cb{$m} = sub { $log->(uc($m) . " $_[1]"); return };
    }
    $d->{Callbacks} = \%cb;
    return $d;
}

# Runs a player once untraced (first-use work stays out of the log), then once traced, and prints how many statements
# it sent per operation and the statements of the first operations.
sub trace_player {
    my ($sc, $label, $i) = @_;
    for my $traced (0, 1) {
        my $state = $i->{setup} ? $i->{setup}->() : undef;
        @SQL     = ();
        $TRACING = $traced;
        $i->{code}->($state);
        $TRACING = 0;
        $sc->{teardown}->($state) if $sc->{teardown};
    }
    my $per  = @SQL / $sc->{ops};
    my $show = min(scalar(@SQL), 12, int($per + 0.999) + 2);
    s/\s+/ /g for @SQL;
    printf "%s %s: %.2f statements per op\n%s\n", $sc->{name}, $label, $per, join('', map { "    $_\n" } @SQL[0 .. $show - 1]);
}
