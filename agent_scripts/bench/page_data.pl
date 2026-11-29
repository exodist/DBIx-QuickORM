#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Summarizes a run_all results directory (BenchLib's summarize) as JSON for the results page:
# {env, dbs: {db => server}, db_order: [[db, label]...], scenarios: [{name, what, order, impls: {impl => {db =>
# {per_op, spread, passes}}}}], boot: {db => {tables => {config => {wall, load, build, query, wall_min, wall_max}}}}}.
# Startup results (boot.pl's JSON lines, one file per database) are added when their files follow the directory.
# Usage: perl agent_scripts/bench/page_data.pl RESULTS_DIR [BOOT_JSONL...] > data.json

use Cpanel::JSON::XS ();
use FindBin;
use lib "$FindBin::Bin";
use BenchLib qw/db_names db_info summarize/;

my ($dir, @boot) = @ARGV;
die "usage: page_data.pl RESULTS_DIR [BOOT_JSONL...]\n" unless $dir;

my $sum       = summarize($dir);
my @scenarios = map {
    my $s = $sum->{scenarios}->{$_};
    {name => $_, what => $s->{what}, order => $s->{order}, impls => $s->{impls}}
} @{$sum->{order}};

my %boot;
for my $file (@boot) {
    open my $fh, '<', $file or die "$file: $!";
    while (<$fh>) {
        next unless m/^\{/;
        my $d = Cpanel::JSON::XS::decode_json($_);
        $boot{$d->{db}}{$d->{tables}}{$d->{config}} = {map { $_ => $d->{$_} } qw/wall load build query wall_min wall_max/};
    }
}

my @db_order = map { [$_, db_info($_)->{label}] } grep { $sum->{dbs}->{$_} || $boot{$_} } db_names();
print Cpanel::JSON::XS->new->canonical->encode({env => $sum->{env}, dbs => $sum->{dbs}, db_order => \@db_order, scenarios => \@scenarios, boot => \%boot});
