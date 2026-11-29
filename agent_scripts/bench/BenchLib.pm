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
our @EXPORT_OK = qw/context measure db_names db_info summarize/;

# The databases the benchmarks run on, in report order (MariaDB first). A family groups the servers that share SQL
# (column types, date parsing). MySQL and MariaDB both connect through DBD::MariaDB, as the test suite does.
my @DBS = qw/mariadb-12.3 mariadb-13.1 mysql-8.4 mysql-26.10 pg sqlite/;
my %DB  = (
    'mariadb-12.3' => {family => 'mariadb', label => 'MariaDB 12.3',  driver => 'MariaDB',    bin => "$ENV{HOME}/dbs/mariadb-12.3/bin"},
    'mariadb-13.1' => {family => 'mariadb', label => 'MariaDB 13.1',  driver => 'MariaDB',    bin => "$ENV{HOME}/dbs/mariadb-13.1/bin"},
    'mysql-8.4'    => {family => 'mysql',   label => 'MySQL 8.4',     driver => 'MySQLCom',   bin => "$ENV{HOME}/dbs/mysql-8.4/bin"},
    'mysql-26.10'  => {family => 'mysql',   label => 'MySQL 26.10',   driver => 'MySQLCom',   bin => "$ENV{HOME}/dbs/mysql-26.10/bin"},
    'pg'           => {family => 'pg',      label => 'PostgreSQL 18', driver => 'PostgreSQL', bin => "$ENV{HOME}/dbs/postgresql-18/bin"},
    'sqlite'       => {family => 'sqlite',  label => 'SQLite'},
);

# A run_all results directory summarized once, for every report: {env, dbs => {db => server}, order => [scenario
# names], scenarios => {name => {what, order => [impls], impls => {impl => {db => {per_op, spread, passes, load}}}}}}.
# per_op is the median of the passes' medians, so one disturbed pass does not move it. spread is max/min - 1.
sub summarize {
    my ($dir) = @_;
    require Cpanel::JSON::XS;
    my (%sc, %server, @order);
    for my $file (sort glob "$dir/pass*-*.jsonl") {
        open my $fh, '<', $file or croak "$file: $!";
        while (<$fh>) {
            next unless m/^\{/;
            my $d = Cpanel::JSON::XS::decode_json($_);
            my $s = $sc{$d->{scenario}} //= do { push @order => $d->{scenario}; {what => $d->{what}, order => [], impls => {}} };
            push @{$s->{order}}                           => $d->{impl} unless $s->{impls}->{$d->{impl}};
            push @{$s->{impls}->{$d->{impl}}->{$d->{db}}} => $d;
            $server{$d->{db}} = $d->{server};
        }
    }
    for my $s (values %sc) {
        for my $per_db (values %{$s->{impls}}) {
            for my $db (keys %$per_db) {
                my @runs = @{$per_db->{$db}};
                my @m    = sort { $a <=> $b } map { $_->{per_op} } @runs;
                my $med  = @m % 2 ? $m[$#m / 2] : ($m[@m / 2 - 1] + $m[@m / 2]) / 2;
                my $load = 0;
                $load = $_->{load} > $load ? $_->{load} : $load for grep { defined $_->{load} } @runs;
                $per_db->{$db} = {per_op => $med, spread => @m > 1 ? $m[-1] / $m[0] - 1 : 0, passes => scalar(@m), load => $load};
            }
        }
    }
    my $env = do { local (@ARGV, $/) = ("$dir/env.txt"); -e "$dir/env.txt" ? <> : '' };
    return {env => $env // '', dbs => \%server, order => \@order, scenarios => \%sc};
}

# The database names in report order, and one database's record ({family, label, driver, bin}).
sub db_names { @DBS }
sub db_info  { $DB{$_[0]} // croak "Unknown database '" . ($_[0] // '') . "', one of: @DBS" }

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
        my $info = db_info($name);
        local $ENV{PATH} = "$info->{bin}:$ENV{PATH}";
        require DBIx::QuickDB;
        my %spec = (driver => $info->{driver}, fast_destroy => 1);
        $spec{dbd_driver} = 'DBD::MariaDB' if $info->{family} =~ m/^(?:mariadb|mysql)$/;
        (my $tag = $name) =~ s/\W/_/g;
        my $db = DBIx::QuickDB->build_db("bench_$tag" => \%spec);
        $ctx{quickdb} = $db;
        $ctx{dbh_sub} = sub { $db->connect };
    }

    my $dbh = $ctx{dbh_sub}->();
    $ctx{server} = server_version($name, $dbh);
    create_schema(db_info($name)->{family}, $dbh);
    seed($dbh);
    $dbh->disconnect;
    return \%ctx;
}

sub server_version {
    my ($name, $dbh) = @_;
    my $family = db_info($name)->{family};
    return 'SQLite ' . $dbh->{sqlite_version}                           if $family eq 'sqlite';
    return 'PostgreSQL ' . $dbh->selectrow_array('SHOW server_version') if $family eq 'pg';
    (my $v = $dbh->selectrow_array('SELECT VERSION()')) =~ s/-.*//;
    return ($family eq 'mysql' ? 'MySQL ' : 'MariaDB ') . $v;
}

sub create_schema {
    my ($family, $dbh) = @_;
    my $pk = {sqlite => 'INTEGER PRIMARY KEY', pg => 'SERIAL PRIMARY KEY', mariadb => 'INTEGER AUTO_INCREMENT PRIMARY KEY', mysql => 'INTEGER AUTO_INCREMENT PRIMARY KEY'}->{$family};
    my $ts = $family =~ m/^(?:mariadb|mysql)$/ ? 'DATETIME' : 'TIMESTAMP';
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
    # About 6 KB of JSON per document.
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
