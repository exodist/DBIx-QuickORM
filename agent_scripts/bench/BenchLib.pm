package BenchLib;
use strict;
use warnings;

# Agent Note: dev-only benchmark support. Not shipped (dist.ini excludes agent_scripts/).

use Carp qw/croak/;
use DBI;
use File::Temp qw/tempdir/;
use Time::HiRes qw/time/;
use List::Util qw/sum/;

use Exporter 'import';
our @EXPORT_OK = qw/context measure/;

my %BIN = (
    pg      => "$ENV{HOME}/dbs/postgresql-18/bin",
    mariadb => "$ENV{HOME}/dbs/mariadb-12.3/bin",
);

my $USERS = 1000;
my $POSTS = 10;     # per user

# A database with the benchmark schema and seed data: {db => $name, dbh_sub => sub { new dbh }, quickdb => $guard, server => $version}
sub context {
    my ($name) = @_;
    my %ctx = (db => $name);

    if ($name eq 'sqlite') {
        my $dir  = tempdir(CLEANUP => 1);
        my $file = "$dir/bench.sqlite";
        $ctx{dbh_sub} = sub {
            my $dbh = DBI->connect("dbi:SQLite:dbname=$file", '', '', {RaiseError => 1, PrintError => 0, AutoCommit => 1});
            $dbh->do('PRAGMA foreign_keys = ON');
            return $dbh;
        };
    }
    else {
        local $ENV{PATH} = "$BIN{$name}:$ENV{PATH}";
        require DBIx::QuickDB;
        my %spec = (driver => $name eq 'pg' ? 'PostgreSQL' : 'MariaDB', fast_destroy => 1);
        $spec{dbd_driver} = 'DBD::MariaDB' if $name eq 'mariadb';
        my $db = DBIx::QuickDB->build_db("bench_$name" => \%spec);
        $ctx{quickdb} = $db;
        $ctx{dbh_sub} = sub { $db->connect };
    }

    my $dbh = $ctx{dbh_sub}->();
    $ctx{server} = server_version($name, $dbh);
    create_schema($name, $dbh);
    seed($dbh);
    $dbh->disconnect;
    return \%ctx;
}

sub server_version {
    my ($name, $dbh) = @_;
    return 'SQLite ' . $dbh->{sqlite_version}                           if $name eq 'sqlite';
    return 'PostgreSQL ' . $dbh->selectrow_array('SHOW server_version') if $name eq 'pg';
    return 'MariaDB ' . $dbh->selectrow_array('SELECT VERSION()');
}

sub create_schema {
    my ($name, $dbh) = @_;
    my $pk = {sqlite => 'INTEGER PRIMARY KEY', pg => 'SERIAL PRIMARY KEY', mariadb => 'INTEGER AUTO_INCREMENT PRIMARY KEY'}->{$name};
    my $ts = $name eq 'mariadb' ? 'DATETIME' : 'TIMESTAMP';
    $dbh->do("CREATE TABLE users (id $pk, name VARCHAR(100) NOT NULL, email VARCHAR(100), prefs JSON, created $ts NOT NULL)");
    $dbh->do("CREATE TABLE posts (id $pk, user_id INTEGER NOT NULL, title VARCHAR(200) NOT NULL, views INTEGER NOT NULL DEFAULT 0, created $ts NOT NULL," . " FOREIGN KEY (user_id) REFERENCES users(id))");
    $dbh->do("CREATE INDEX posts_user ON posts (user_id)");
    $dbh->do("CREATE TABLE docs (id $pk, title VARCHAR(100) NOT NULL, body JSON NOT NULL)");
}

sub seed {
    my ($dbh) = @_;
    $dbh->begin_work;
    my $u   = $dbh->prepare("INSERT INTO users (id, name, email, prefs, created) VALUES (?, ?, ?, ?, ?)");
    my $p   = $dbh->prepare("INSERT INTO posts (id, user_id, title, views, created) VALUES (?, ?, ?, ?, ?)");
    my $pid = 0;
    for my $id (1 .. $USERS) {
        $u->execute($id, "user$id", "user$id\@example.com", qq/{"theme":"dark","n":$id}/, sprintf('2026-%02d-%02d 10:20:30', ($id % 12) + 1, ($id % 28) + 1));
        for my $n (1 .. $POSTS) {
            $pid++;
            $p->execute($pid, $id, "post $pid", $pid % 50, '2026-06-15 08:00:00');
        }
    }
    # About 8 KB of JSON per document.
    my $d = $dbh->prepare("INSERT INTO docs (id, title, body) VALUES (?, ?, ?)");
    for my $id (1 .. 1000) {
        my $items = join ',' => map { qq/{"k":$_,"label":"item $_ of document $id","tags":["a","b","c"],"score":$_.5}/ } 1 .. 80;
        $d->execute($id, "doc $id", qq/{"id":$id,"items":[$items]}/);
    }
    $dbh->commit;
    # Serial sequences must follow the explicit ids.
    if ($dbh->{Driver}->{Name} eq 'Pg') {
        $dbh->do("SELECT setval('users_id_seq', (SELECT MAX(id) FROM users))");
        $dbh->do("SELECT setval('posts_id_seq', (SELECT MAX(id) FROM posts))");
        $dbh->do("SELECT setval('docs_id_seq', (SELECT MAX(id) FROM docs))");
    }
    $dbh->do($dbh->{Driver}->{Name} eq 'Pg' ? 'ANALYZE' : $dbh->{Driver}->{Name} eq 'SQLite' ? 'ANALYZE' : 'ANALYZE TABLE users, posts, docs');
}

# Runs $code (one warmup, then $iters timed runs). $code returns a check value; every run must return $expect.
# $setup runs before each run, untimed. Returns {median, min, max, per_op} in seconds.
sub measure {
    my (%args) = @_;
    my ($code, $iters, $ops, $expect, $setup, $teardown) = @args{qw/code iters ops expect setup teardown/};
    my @t;
    for my $i (0 .. $iters) {
        my $state = $setup ? $setup->() : undef;
        my $start = time;
        my $got   = $code->($state);
        my $took  = time - $start;
        $teardown->($state)                                                       if $teardown;
        croak "check failed: expected '$expect', got '" . ($got // 'undef') . "'" if defined($expect) && ($got // '') ne $expect;
        push @t => $took if $i;    # run 0 is the warmup
    }
    @t = sort { $a <=> $b } @t;
    my $median = @t % 2 ? $t[$#t / 2] : ($t[@t / 2 - 1] + $t[@t / 2]) / 2;
    return {median => $median, min => $t[0], max => $t[-1], per_op => $median / $ops, ops => $ops, iters => $iters};
}

# The DBIx::Class schema for the same tables: DateTime and JSON inflation on, so inflation compares fairly.
{

    package BenchDBIC::Result::User;
    use base 'DBIx::Class::Core';
    use Cpanel::JSON::XS ();
    my $JSON = Cpanel::JSON::XS->new->canonical;
    __PACKAGE__->load_components('InflateColumn::DateTime');
    __PACKAGE__->table('users');
    __PACKAGE__->add_columns(
        id      => {data_type => 'integer', is_auto_increment => 1},
        name    => {data_type => 'varchar'},
        email   => {data_type => 'varchar', is_nullable => 1},
        prefs   => {data_type => 'text',    is_nullable => 1},
        created => {data_type => 'timestamp'},
    );
    __PACKAGE__->set_primary_key('id');
    __PACKAGE__->has_many(posts => 'BenchDBIC::Result::Post', 'user_id');
    __PACKAGE__->inflate_column(prefs => {inflate => sub { $JSON->decode($_[0]) }, deflate => sub { $JSON->encode($_[0]) }});

    package BenchDBIC::Result::Post;
    use base 'DBIx::Class::Core';
    __PACKAGE__->load_components('InflateColumn::DateTime');
    __PACKAGE__->table('posts');
    __PACKAGE__->add_columns(
        id      => {data_type => 'integer', is_auto_increment => 1},
        user_id => {data_type => 'integer'},
        title   => {data_type => 'varchar'},
        views   => {data_type => 'integer'},
        created => {data_type => 'timestamp'},
    );
    __PACKAGE__->set_primary_key('id');
    __PACKAGE__->belongs_to(user => 'BenchDBIC::Result::User', 'user_id');

    package BenchDBIC::Result::Doc;
    use base 'DBIx::Class::Core';
    __PACKAGE__->table('docs');
    __PACKAGE__->add_columns(
        id    => {data_type => 'integer', is_auto_increment => 1},
        title => {data_type => 'varchar'},
        body  => {data_type => 'text'},
    );
    __PACKAGE__->set_primary_key('id');
    __PACKAGE__->inflate_column(body => {inflate => sub { $JSON->decode($_[0]) }, deflate => sub { $JSON->encode($_[0]) }});

    package BenchDBIC;
    use base 'DBIx::Class::Schema';
    __PACKAGE__->register_class(User => 'BenchDBIC::Result::User');
    __PACKAGE__->register_class(Post => 'BenchDBIC::Result::Post');
    __PACKAGE__->register_class(Doc  => 'BenchDBIC::Result::Doc');
}

1;
