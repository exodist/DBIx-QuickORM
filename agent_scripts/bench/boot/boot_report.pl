#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Turns boot.pl's JSON lines (files given as arguments) into Markdown tables on STDOUT.

use Cpanel::JSON::XS qw/decode_json/;
use FindBin;
use lib "$FindBin::Bin/..";
use BenchLib qw/db_names db_info/;

my (%r, %sizes);
for my $file (@ARGV) {
    open my $fh, '<', $file or die "$file: $!";
    while (<$fh>) {
        next unless m/^\{/;
        my $d = decode_json($_);
        $r{$d->{db}}{$d->{tables}}{$d->{config}} = $d;
        $sizes{$d->{tables}} = 1;
    }
}

my %DBNAME  = map { $_ => db_info($_)->{label} } db_names();
my @CONFIGS = qw/dbi qorm_scan qorm_scan_raw qorm_classes dbic_plain dbic_inflate dbic_loader/;
sub ms { defined $_[0] ? sprintf('%.0f', $_[0] * 1000) : '' }

print "Process wall time in ms (median of the runs, after one warmup), then the in-process split: load (compile the code), build (construct the ORM or schema, QuickORM scans here), and the first query.\n\n";
for my $db (grep { $r{$_} } db_names()) {
    print "## $DBNAME{$db}\n\n| tables | config | wall | load | build | query | wall range |\n|---:|---|---:|---:|---:|---:|---:|\n";
    for my $n (sort { $a <=> $b } keys %sizes) {
        for my $c (@CONFIGS) {
            my $d = $r{$db}{$n}{$c} or next;
            printf "| %d | %s | %s | %s | %s | %s | %s-%s |\n", $n, $c, ms($d->{wall}), ms($d->{load}), ms($d->{build}), ms($d->{query}), ms($d->{wall_min}), ms($d->{wall_max});
        }
    }
    print "\n";
}
