#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Turns run_all's results directory into a Markdown report on STDOUT.
# Usage: perl agent_scripts/bench/report.pl RESULTS_DIR

use Cpanel::JSON::XS qw/decode_json/;
use List::Util qw/min max sum/;

my $dir = shift or die "usage: report.pl RESULTS_DIR\n";
my (%r, %what, %server, @order, %seen);
for my $file (sort glob "$dir/pass*-*.jsonl") {
    my ($pass) = $file =~ m/pass(\d+)-/;
    open my $fh, '<', $file or die "$file: $!";
    while (<$fh>) {
        next unless m/^\{/;
        my $d   = decode_json($_);
        my $key = "$d->{db}\0$d->{scenario}";
        push @order => $key unless $seen{$key}++;
        $what{$d->{scenario}} = $d->{what};
        $server{$d->{db}}     = $d->{server};
        push @{$r{$key}{impls}} => $d->{impl} unless grep { $_ eq $d->{impl} } @{$r{$key}{impls} // []};
        $r{$key}{$d->{impl}}{$pass} = $d;
    }
}

sub fmt {
    my ($s) = @_;
    return sprintf('%.2f s',  $s)       if $s >= 1;
    return sprintf('%.2f ms', $s * 1e3) if $s >= 1e-3;
    return sprintf('%.1f µs', $s * 1e6);
}

my %DBNAME = (sqlite => 'SQLite', pg => 'PostgreSQL', mariadb => 'MariaDB');
my $env    = do { local (@ARGV, $/) = ("$dir/env.txt"); <> }
    // '';
print "# DBIx::QuickORM benchmarks\n\n```\n$env```\n\n";
print "Time per operation, the mean of each pass's median. `spread` is how far the passes' medians differ.\n";
print "Ratios compare against the QuickORM implementation named `qorm` in the same scenario.\n\n";

my %RANK = (sqlite => 0, pg => 1, mariadb => 2);
{
    my %pos;
    @pos{@order} = 0 .. $#order;
    @order = sort { my ($da) = split m/\0/, $a; my ($db) = split m/\0/, $b; $RANK{$da} <=> $RANK{$db} or $pos{$a} <=> $pos{$b} } @order;
}

my $cur_db = '';
for my $key (@order) {
    my ($db, $sc) = split m/\0/, $key;
    if ($db ne $cur_db) {
        print "## $DBNAME{$db} ($server{$db})\n\n";
        $cur_db = $db;
    }
    my $e = $r{$key};
    my %per;
    for my $impl (@{$e->{impls}}) {
        my @m = map { $e->{$impl}{$_}{per_op} } sort keys %{$e->{$impl}};
        $per{$impl} = {mean => sum(@m) / @m, spread => @m > 1 ? (max(@m) / min(@m) - 1) * 100 : 0, load => max(map { $_->{load} } values %{$e->{$impl}})};
    }
    my $base = $per{qorm} ? $per{qorm}{mean} : undef;
    print "### $sc\n\n$what{$sc}\n\n| impl | per op | spread | vs qorm |\n|---|---:|---:|---:|\n";
    for my $impl (@{$e->{impls}}) {
        my $p     = $per{$impl};
        my $ratio = $base ? sprintf('%.2fx', $p->{mean} / $base) : '';
        printf "| %s | %s | %.0f%% | %s |\n", $impl, fmt($p->{mean}), $p->{spread}, $ratio;
    }
    print "\n";
}

# The headline: QuickORM against DBIx::Class per scenario and database (DBIC time / QuickORM time; above 1 means QuickORM is faster).
print "## Summary: DBIx::Class time divided by QuickORM time\n\nAbove 1.00 means QuickORM is faster.\n\n| scenario | SQLite | PostgreSQL | MariaDB |\n|---|---:|---:|---:|\n";
my %sc_seen;
for my $key (@order) {
    my (undef, $sc) = split m/\0/, $key;
    next if $sc_seen{$sc}++;
    my @cells;
    for my $db (qw/sqlite pg mariadb/) {
        my $e = $r{"$db\0$sc"};
        my ($q, $d) = map {
            my $i = $_;
            $e && $e->{$i} ? sum(map { $_->{per_op} } values %{$e->{$i}}) / keys %{$e->{$i}} : undef
        } qw/qorm dbic/;
        ($q, $d) = map {
            my $i = $_;
            $e && $e->{$i} ? sum(map { $_->{per_op} } values %{$e->{$i}}) / keys %{$e->{$i}} : undef
        } qw/qorm_void dbic_void/ unless defined $q;
        push @cells => defined($q) && defined($d) ? sprintf('%.2f', $d / $q) : '';
    }
    print "| $sc | ", join(' | ', @cells), " |\n";
}
