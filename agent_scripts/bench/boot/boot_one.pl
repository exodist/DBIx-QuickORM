#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. One cold start, run in a fresh process by boot.pl: load the code, build the ORM or schema,
# then find row 1 of t0001 and read its year and JSON value, inflated where the config inflates. Prints {load,
# build, query, total, check} with times in seconds, check being "year/k" so the configs can be compared.

use Time::HiRes qw/time/;
my $T0 = time;
use Getopt::Long;
GetOptions('config=s' => \my $CONFIG, 'n=i' => \my $N, 'dsn=s' => \my $DSN, 'user=s' => \my $USER, 'pass=s' => \my $PASS, 'family=s' => \my $FAMILY) or die "bad options\n";

my %attrs   = (RaiseError => 1, AutoCommit => 1, PrintError => 0);
my $connect = sub { require DBI; DBI->connect($DSN, $USER, $PASS, \%attrs) };
my $first   = 't0001';
my ($load, $build, $query, $check);

# The JSON value from QuickORM: decoded, except on the MariaDB scan, which sees the column as text. Anywhere else a
# string means JSON typing broke, which would leave the decode out of the timing.
sub json_k {
    my ($data) = @_;
    return $data->{k} if ref $data;
    die "data came back as a string from $CONFIG on $DSN\n" unless $CONFIG eq 'qorm_scan' && ($FAMILY // '') eq 'mariadb';
    return raw_check('0000', $data) =~ s{^.*/}{}r;
}

# The check from raw values, for configs that do not inflate.
sub raw_check { my ($created, $data) = @_; my ($year) = $created =~ m/^(\d{4})/; my ($k) = $data =~ m/"k":\s*(\d+)/; "$year/$k" }

if ($CONFIG eq 'dbi') {
    my $t = time;
    require DBI;
    $load = time - $t;
    $t    = time;
    my $dbh = $connect->();
    $build = time - $t;
    $t     = time;
    my $r = $dbh->selectrow_hashref("SELECT * FROM $first WHERE id = ?", undef, 1);
    $check = raw_check(@{$r}{qw/created data/});
    $query = time - $t;
}
elsif ($CONFIG eq 'qorm_scan') {
    my $t = time;
    require DBIx::QuickORM;
    $load = time - $t;
    $t    = time;
    my $orm = DBIx::QuickORM->new(connect => $connect);
    $build = time - $t;
    $t     = time;
    my $r = $orm->find($first => 1);
    $check = $r->field('created')->datetime_ref->year . '/' . json_k($r->field('data'));
    $query = time - $t;
}
elsif ($CONFIG eq 'qorm_scan_raw') {    # the scan with autotype off: no types loaded, nothing inflated
    my $t = time;
    require DBIx::QuickORM;
    $load = time - $t;
    $t    = time;
    my $orm = DBIx::QuickORM->new(connect => $connect, autotype => undef);
    $build = time - $t;
    $t     = time;
    my $r = $orm->find($first => 1);
    $check = raw_check($r->fields(qw/created data/));
    $query = time - $t;
}
elsif ($CONFIG eq 'qorm_classes') {
    my $t     = time;
    my $class = "Boot${N}Q::ORM";
    eval "require $class; 1" or die $@;
    $load = time - $t;
    $t    = time;
    my $orm = $class->new(connect => $connect);
    $build = time - $t;
    $t     = time;
    my $r = $orm->find($first => 1);
    $check = $r->field('created')->datetime_ref->year . '/' . json_k($r->field('data'));
    $query = time - $t;
}
elsif ($CONFIG eq 'dbic_plain' || $CONFIG eq 'dbic_inflate') {
    my $t     = time;
    my $class = $CONFIG eq 'dbic_plain' ? "Boot${N}D" : "Boot${N}DI";
    eval "require $class; 1" or die $@;
    $load = time - $t;
    $t    = time;
    my $schema = $class->connect($connect, {quote_names => 1});
    $schema->storage->ensure_connected;
    $build = time - $t;
    $t     = time;
    my $r = $schema->resultset(ucfirst $first)->find(1);
    $check = $CONFIG eq 'dbic_plain' ? raw_check($r->get_column('created'), $r->get_column('data')) : $r->created->year . '/' . $r->data->{k};
    $query = time - $t;
}
elsif ($CONFIG eq 'dbic_loader') {
    my $t = time;
    require DBIx::Class::Schema::Loader;
    {
        no strict 'refs';
        @{"BootLoader${N}::ISA"} = ('DBIx::Class::Schema::Loader');
    }
    "BootLoader${N}"->loader_options(naming => 'current', use_namespaces => 1, quiet => 1);
    $load = time - $t;
    $t    = time;
    # The loader reads the database name from the DSN, so it gets the DSN itself, not a connect sub. It has no
    # DBD::MariaDB driver (0.07053), so MariaDB and MySQL go through DBD::mysql, as a DBIx::Class user's would.
    (my $dsn = $DSN) =~ s/^dbi:MariaDB:(.*)mariadb_socket=/dbi:mysql:${1}mysql_socket=/;
    my $schema = "BootLoader${N}"->connect($dsn, $USER, $PASS, {%attrs, quote_names => 1});
    $schema->storage->ensure_connected;
    $build = time - $t;
    $t     = time;
    my $r = $schema->resultset(ucfirst $first)->find(1);
    $check = raw_check($r->get_column('created'), $r->get_column('data'));
    $query = time - $t;
}
else { die "unknown config '$CONFIG'\n" }

my $total = time - $T0;
printf qq/{"build":%.6f,"check":"%s","load":%.6f,"query":%.6f,"total":%.6f}\n/, $build, $check, $load, $query, $total;
