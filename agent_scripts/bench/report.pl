#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Turns a run_all results directory (BenchLib's summarize) into Markdown tables: per database
# and scenario each implementation's time per operation (the median of the passes' medians), spread, and ratio to
# QuickORM, then a summary of DBIx::Class time over QuickORM time.
# Usage: perl agent_scripts/bench/report.pl RESULTS_DIR > tables.md

use FindBin;
use lib "$FindBin::Bin";
use BenchLib qw/db_names db_info summarize/;

my $dir = shift or die "usage: report.pl RESULTS_DIR\n";
my $sum = summarize($dir);
my @dbs = grep { $sum->{dbs}->{$_} } db_names();

sub fmt {
    my ($s) = @_;
    return sprintf('%.2f s',  $s)       if $s >= 1;
    return sprintf('%.2f ms', $s * 1e3) if $s >= 1e-3;
    return sprintf('%.2f µs', $s * 1e6);
}

# The main QuickORM and DBIx::Class players of a scenario.
sub pair {
    my ($s) = @_;
    my ($q) = grep { $s->{impls}->{$_} } qw/qorm qorm_void/;
    my ($d) = grep { $s->{impls}->{$_} } qw/dbic dbic_void/;
    return ($q, $d);
}

print "# DBIx::QuickORM benchmarks\n\n```\n$sum->{env}```\n\n";
print "Time per operation, the median of the passes' medians. `spread` is how far the passes' medians differ.\n";
print "Ratios compare against the scenario's main QuickORM implementation.\n\n";

for my $db (@dbs) {
    print "## " . db_info($db)->{label} . " ($sum->{dbs}->{$db})\n\n";
    for my $name (@{$sum->{order}}) {
        my $s    = $sum->{scenarios}->{$name};
        my ($q)  = pair($s);
        my $base = $q && $s->{impls}->{$q}->{$db} ? $s->{impls}->{$q}->{$db}->{per_op} : undef;
        print "### $name\n\n$s->{what}\n\n| impl | per op | spread | vs qorm |\n|---|---:|---:|---:|\n";
        for my $impl (@{$s->{order}}) {
            my $p = $s->{impls}->{$impl}->{$db} or next;
            printf "| %s | %s | %.0f%% | %s |\n", $impl, fmt($p->{per_op}), $p->{spread} * 100, $base ? sprintf('%.2fx', $p->{per_op} / $base) : '';
        }
        print "\n";
    }
}

print "## Summary: DBIx::Class time divided by QuickORM time\n\nAbove 1.00 means QuickORM is faster.\n\n";
print "| scenario | " . join(' | ', map { db_info($_)->{label} } @dbs) . " |\n|---|" . join('', map { '---:|' } @dbs) . "\n";
for my $name (@{$sum->{order}}) {
    my $s = $sum->{scenarios}->{$name};
    my ($q, $d) = pair($s);
    my @cells = map {
        my $x = $q && $s->{impls}->{$q}->{$_};
        my $y = $d && $s->{impls}->{$d}->{$_};
        $x && $y ? sprintf('%.2f', $y->{per_op} / $x->{per_op}) : '';
    } @dbs;
    print "| $name | " . join(' | ', @cells) . " |\n";
}
