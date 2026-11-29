#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only startup benchmark. For each database and schema size, creates the schema, generates
# QuickORM and DBIx::Class class trees for it, then times fresh perl processes (boot_one.pl) per configuration.
# Usage: perl -Ilib agent_scripts/bench/boot/boot.pl --db NAME [--sizes 10,100,1000] [--runs 5] [--only cfg,cfg], NAME one of
# BenchLib's db_names (mariadb-12.3, mariadb-13.1, mysql-8.4, mysql-26.10, pg, sqlite).

use FindBin;
use lib "$FindBin::Bin/..";
use BenchLib qw/db_info/;
use Getopt::Long;
use File::Path qw/make_path/;
use File::Temp qw/tempdir/;
use Time::HiRes qw/time/;
use Cpanel::JSON::XS ();
use DBI;

GetOptions('db=s' => \my $DB, 'sizes=s' => \(my $SIZES = '10,100,1000'), 'runs=i' => \(my $RUNS = 5), 'only=s' => \my $ONLY) or die "bad options\n";
die "--db is required\n" unless $DB;
my $INFO   = db_info($DB);
my $FAMILY = $INFO->{family};
my %ONLY   = map { $_ => 1 } split m/,/, $ONLY // '';

my $JSON = Cpanel::JSON::XS->new->canonical;
my $TMP  = tempdir(CLEANUP => 1);

my ($server, $make_dsn, $user, $pass);
if ($FAMILY eq 'sqlite') {
    ($user, $pass) = ('', '');
    $make_dsn = sub { "dbi:SQLite:dbname=$TMP/boot_$_[0].sqlite" };
}
else {
    $ENV{PATH} = "$INFO->{bin}:$ENV{PATH}";
    require DBIx::QuickDB;
    my %spec = (driver => $INFO->{driver}, fast_destroy => 1);
    $spec{dbd_driver} = 'DBD::MariaDB' if $FAMILY =~ m/^(?:mariadb|mysql)$/;
    (my $tag = $DB) =~ s/\W/_/g;
    $server   = DBIx::QuickDB->build_db("boot_$tag" => \%spec);
    $make_dsn = sub { $server->connect_string($_[0]) };
    ($user, $pass) = ($server->username, $server->password);
}

# Column types per dialect.
my %T = (
    sqlite  => {autopk => 'INTEGER PRIMARY KEY',                ts => 'TIMESTAMP', uuid => 'CHAR(36)', binuuid => 'BLOB',       bool => 'BOOLEAN'},
    pg      => {autopk => 'SERIAL PRIMARY KEY',                 ts => 'TIMESTAMP', uuid => 'UUID',     binuuid => 'BYTEA',      bool => 'BOOLEAN'},
    mariadb => {autopk => 'INTEGER AUTO_INCREMENT PRIMARY KEY', ts => 'DATETIME',  uuid => 'CHAR(36)', binuuid => 'BINARY(16)', bool => 'BOOLEAN'},
);
$T{mysql} = $T{mariadb};
my $t = $T{$FAMILY};

# Four table shapes in turn: an entity, its child, a link table with a compound key, and a UUID-keyed table.
# Each FK points at the nearest earlier entity (and child) table. Returns [name, kind, \@columns, ddl].
sub tables_for {
    my ($n) = @_;
    my @out;
    for my $i (1 .. $n) {
        my $name = sprintf 't%04d', $i;
        my $ent  = sprintf 't%04d', 4 * int(($i - 1) / 4) + 1;
        my $kid  = sprintf 't%04d', 4 * int(($i - 1) / 4) + 2;
        my $kind = (qw/entity child link keyed/)[($i - 1) % 4];
        my ($ddl, @cols);
        if ($kind eq 'entity') {
            @cols = (
                [id => 'integer', 'pk_auto'], [name => 'varchar', 100], [email => 'varchar', 200], [ext_id => 'uuid'], [created => 'datetime'],
                [updated => 'datetime'],      [active => 'boolean'],    [score => 'numeric'],      [data => 'json'],
            );
            $ddl = "CREATE TABLE $name (id $t->{autopk}, name VARCHAR(100) NOT NULL, email VARCHAR(200), ext_id $t->{uuid}, created $t->{ts}, updated $t->{ts}," . " active $t->{bool}, score NUMERIC(10,2), data JSON, UNIQUE (email), UNIQUE (ext_id))";
        }
        elsif ($kind eq 'child') {
            @cols = ([id => 'integer', 'pk_auto'], [parent_id => 'integer'], [title => 'varchar', 200], [body => 'text'], [published => 'date'], [token => 'binary'], [meta => 'json'], [created => 'datetime']);
            $ddl  = "CREATE TABLE $name (id $t->{autopk}, parent_id INTEGER NOT NULL, title VARCHAR(200), body TEXT, published DATE, token $t->{binuuid}, meta JSON, created $t->{ts}," . " FOREIGN KEY (parent_id) REFERENCES $ent(id))";
        }
        elsif ($kind eq 'link') {
            @cols = ([a_id => 'integer'], [b_id => 'integer'], [role => 'varchar', 20], [since => 'datetime']);
            $ddl  = "CREATE TABLE $name (a_id INTEGER NOT NULL, b_id INTEGER NOT NULL, role VARCHAR(20), since $t->{ts}, PRIMARY KEY (a_id, b_id)," . " FOREIGN KEY (a_id) REFERENCES $ent(id), FOREIGN KEY (b_id) REFERENCES $kid(id))";
        }
        else {
            @cols = ([id => 'uuid'], [ref_id => 'integer'], [amount => 'bigint'], [at => 'datetime'], [label => 'varchar', 50]);
            $ddl  = "CREATE TABLE $name (id $t->{uuid} NOT NULL PRIMARY KEY, ref_id INTEGER, amount BIGINT, at $t->{ts}, label VARCHAR(50)," . " UNIQUE (ref_id, label), FOREIGN KEY (ref_id) REFERENCES $ent(id))";
        }
        push @out => {name => $name, kind => $kind, cols => \@cols, ddl => $ddl, ent => $ent, kid => $kid};
    }
    return \@out;
}

sub write_file {
    my ($file, $text) = @_;
    (my $dir = $file) =~ s{/[^/]+$}{};
    make_path($dir);
    open my $fh, '>', $file or die "$file: $!";
    print $fh $text;
    close $fh;
}

# The QuickORM class tree: an ORM class, and one table class per table that is also its row class.
sub gen_qorm {
    my ($lib, $ns, $tables) = @_;
    write_file("$lib/" . ($ns =~ s{::}{/}gr) . "/ORM.pm", "package ${ns}::ORM;\nuse DBIx::QuickORM::DSL ':orm';\n\norm { tables '${ns}::Tables' };\n\n1;\n");
    for my $tb (@$tables) {
        my @types = map { "    type $_->[0] => 'JSON';\n" } grep { $_->[1] eq 'json' } @{$tb->{cols}};
        my $pkg   = "${ns}::Tables::" . ucfirst($tb->{name});
        write_file("$lib/" . ($pkg =~ s{::}{/}gr) . ".pm", "package $pkg;\nuse DBIx::QuickORM::DSL qw/:table :row/;\n\ntable {\n    name '$tb->{name}';\n@types};\n\nrow { parent };\n\n1;\n");
    }
}

# The DBIx::Class tree: a schema class and one Result class per table, with keys, unique constraints and
# relationships, as a hand-written schema would have. With $inflate it also inflates what QuickORM inflates here:
# dates and timestamps to DateTime (InflateColumn::DateTime) and JSON through Cpanel::JSON::XS, as QuickORM does.
sub gen_dbic {
    my ($lib, $ns, $tables, $inflate) = @_;
    write_file("$lib/" . ($ns =~ s{::}{/}gr) . ".pm", "package $ns;\nuse base 'DBIx::Class::Schema';\n__PACKAGE__->load_namespaces;\n\n1;\n");
    my %children;
    for my $tb (@$tables) {
        push @{$children{$tb->{ent}}} => [$tb->{name}, 'parent_id'] if $tb->{kind} eq 'child';
        push @{$children{$tb->{ent}}} => [$tb->{name}, 'a_id']      if $tb->{kind} eq 'link';
        push @{$children{$tb->{kid}}} => [$tb->{name}, 'b_id']      if $tb->{kind} eq 'link';
        push @{$children{$tb->{ent}}} => [$tb->{name}, 'ref_id']    if $tb->{kind} eq 'keyed';
    }
    my %dt = (integer => 'integer', varchar => 'varchar', uuid => 'char', datetime => 'timestamp', boolean => 'boolean', numeric => 'numeric', json => 'text', text => 'text', date => 'date', binary => 'blob', bigint => 'bigint');
    for my $tb (@$tables) {
        my $class = "${ns}::Result::" . ucfirst($tb->{name});
        my @cols  = map {
            my ($c, $type, $x) = @$_;
            my $spec = "data_type => '$dt{$type}'";
            $spec .= ", is_auto_increment => 1" if ($x // '') eq 'pk_auto';
            $spec .= ", size => $x"             if $type eq 'varchar';
            $spec .= ", is_nullable => 1" unless ($x // '') eq 'pk_auto' || $c =~ m/^(?:a_id|b_id|parent_id|name)$/ || ($tb->{kind} eq 'keyed' && $c eq 'id');
            "    $c => {$spec},\n"
        } @{$tb->{cols}};
        my $pk = $tb->{kind} eq 'link' ? "'a_id', 'b_id'" : "'id'";
        my @extra;
        push @extra => "__PACKAGE__->add_unique_constraint(['email']);\n__PACKAGE__->add_unique_constraint(['ext_id']);\n" if $tb->{kind} eq 'entity';
        push @extra => "__PACKAGE__->add_unique_constraint(['ref_id', 'label']);\n"                                        if $tb->{kind} eq 'keyed';
        push @extra => "__PACKAGE__->belongs_to(parent => '${ns}::Result::" . ucfirst($tb->{ent}) . "', 'parent_id');\n"   if $tb->{kind} eq 'child';
        push @extra => "__PACKAGE__->belongs_to(a => '${ns}::Result::" . ucfirst($tb->{ent}) . "', 'a_id');\n__PACKAGE__->belongs_to(b => '${ns}::Result::" . ucfirst($tb->{kid}) . "', 'b_id');\n"
            if $tb->{kind} eq 'link';
        push @extra => "__PACKAGE__->belongs_to(ref => '${ns}::Result::" . ucfirst($tb->{ent}) . "', 'ref_id');\n" if $tb->{kind} eq 'keyed';

        if ($inflate) {
            push @extra => map { "__PACKAGE__->inflate_column($_->[0] => {inflate => sub { \$JSON_XS->decode(\$_[0]) }, deflate => sub { \$JSON_XS->encode(\$_[0]) }});\n" }
                grep { $_->[1] eq 'json' } @{$tb->{cols}};
        }
        my $i = 0;
        push @extra => map { "__PACKAGE__->has_many(kids" . $i++ . " => '${ns}::Result::" . ucfirst($_->[0]) . "', '$_->[1]');\n" } @{$children{$tb->{name}} // []};
        write_file(
            "$lib/" .                                            ($class =~ s{::}{/}gr) . ".pm",
            "package $class;\nuse base 'DBIx::Class::Core';\n" . ($inflate ? "use Cpanel::JSON::XS ();\nmy \$JSON_XS = Cpanel::JSON::XS->new->utf8;\n__PACKAGE__->load_components('InflateColumn::DateTime');\n" : '') . "__PACKAGE__->table('$tb->{name}');\n__PACKAGE__->add_columns(\n" . join('', @cols) . ");\n__PACKAGE__->set_primary_key($pk);\n" . join('', @extra) . "\n1;\n"
        );
    }
}

my @CONFIGS = qw/dbi qorm_scan qorm_scan_raw qorm_classes dbic_plain dbic_inflate dbic_loader/;

for my $n (split m/,/, $SIZES) {
    my $dbname = "boot$n";
    if ($server) {
        my $admin = $server->connect;
        $admin->do("CREATE DATABASE $dbname");
        $admin->disconnect;
    }
    my $dsn    = $make_dsn->($dbname);
    my $tables = tables_for($n);
    my $dbh    = DBI->connect($dsn, $user, $pass, {RaiseError => 1, AutoCommit => 1, PrintError => 0});
    $dbh->do('PRAGMA foreign_keys = ON') if $FAMILY eq 'sqlite';
    $dbh->begin_work;
    $dbh->do($_->{ddl}) for @$tables;
    # The row every configuration finds and reads.
    $dbh->do("INSERT INTO t0001 (id, name, email, ext_id, created, data) VALUES (1, 'Ann', 'ann\@example.org', '1b4e28ba-2fa1-11d2-883f-0016d3cca427', '2026-11-28 01:02:03', '{\"k\":42}')");
    $dbh->commit;
    $dbh->disconnect;

    my $lib = "$TMP/lib$n";
    gen_qorm($lib, "Boot${n}Q", $tables);
    gen_dbic($lib, "Boot${n}D",  $tables, 0);
    gen_dbic($lib, "Boot${n}DI", $tables, 1);

    for my $config (@CONFIGS) {
        next if %ONLY && !$ONLY{$config};
        my @runs;
        for my $run (0 .. $RUNS) {    # run 0 warms the file cache and is dropped
            my $start = time;
            my $out   = qx{$^X -Ilib -I$lib $FindBin::Bin/boot_one.pl --config $config --n $n --family $FAMILY --dsn '$dsn' --user '$user' --pass '$pass' 2>&1};
            my $wall  = time - $start;
            die "boot_one $config $n failed: $out" if $?;
            my ($line) = $out =~ m/^(\{.*\})$/m or die "boot_one $config $n printed no result: $out";
            my $r = $JSON->decode($line);
            push @runs => {%$r, wall => $wall} if $run;
        }
        my %checks = map { $_->{check} => 1 } @runs;
        die "boot_one $config $n read @{[sort keys %checks]}, not the seeded 2026/42\n" unless keys(%checks) == 1 && $checks{'2026/42'};
        my %med = (check => $runs[0]->{check});
        for my $k (grep { $_ ne 'check' } keys %{$runs[0]}) {
            my @v = sort { $a <=> $b } map { $_->{$k} } @runs;
            $med{$k} = @v % 2 ? $v[$#v / 2] : ($v[@v / 2 - 1] + $v[@v / 2]) / 2;
        }
        my @w = sort { $a <=> $b } map { $_->{wall} } @runs;
        print $JSON->encode({db => $DB, tables => $n, config => $config, runs => $RUNS, wall_min => $w[0], wall_max => $w[-1], %med}), "\n";
    }
}
