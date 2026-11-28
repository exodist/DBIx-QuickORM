#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Summarizes a compare_run results directory as JSON for the comparison report and page:
# {env, dbs: {db => server}, scenarios: [{name, what, order, impls: {impl => {db => {old, new}}}}],
#  boot: {db => {tables => {config => {old, new}}}}}. Each old/new is {per_op, spread, passes} for the operation
# benchmark (the median of the passes' medians, so one disturbed pass does not move it) and {wall, load, build, query, wall_min, wall_max} for startup.
# Usage: perl agent_scripts/bench/compare_data.pl RESULTS_DIR > data.json

use Cpanel::JSON::XS ();
use List::Util qw/min max/;

my $dir = shift or die "usage: compare_data.pl RESULTS_DIR\n";
my (%r, %what, %server, @order, %seen, %iorder);
for my $ver (qw/new old/) {    # new first, so the player order follows the newer harness run
    for my $file (sort glob "$dir/$ver/pass*-*.jsonl") {
        open my $fh, '<', $file or die "$file: $!";
        while (<$fh>) {
            next unless m/^\{/;
            my $d = Cpanel::JSON::XS::decode_json($_);
            push @order => $d->{scenario} unless $seen{$d->{scenario}}++;
            $what{$d->{scenario}} = $d->{what};
            $server{$d->{db}}     = $d->{server};
            push @{$iorder{$d->{scenario}}}                        => $d->{impl} unless grep { $_ eq $d->{impl} } @{$iorder{$d->{scenario}} // []};
            push @{$r{$d->{scenario}}{$d->{impl}}{$d->{db}}{$ver}} => $d->{per_op};
        }
    }
}

my @scenarios;
for my $sc (@order) {
    my %impls;
    for my $impl (@{$iorder{$sc}}) {
        for my $db (keys %{$r{$sc}{$impl}}) {
            for my $ver (keys %{$r{$sc}{$impl}{$db}}) {
                my @m      = @{$r{$sc}{$impl}{$db}{$ver}};
                my @s      = sort { $a <=> $b } @m;
                my $median = @s % 2 ? $s[$#s / 2] : ($s[@s / 2 - 1] + $s[@s / 2]) / 2;
                $impls{$impl}{$db}{$ver} = {per_op => $median, spread => @m > 1 ? max(@m) / min(@m) - 1 : 0, passes => scalar @m};
            }
        }
    }
    push @scenarios => {name => $sc, what => $what{$sc}, order => $iorder{$sc}, impls => \%impls};
}

my %boot;
for my $ver (qw/old new/) {
    for my $file (glob "$dir/boot-$ver/*.jsonl") {
        open my $fh, '<', $file or die "$file: $!";
        while (<$fh>) {
            next unless m/^\{/;
            my $d = Cpanel::JSON::XS::decode_json($_);
            $boot{$d->{db}}{$d->{tables}}{$d->{config}}{$ver} = {map { $_ => $d->{$_} } qw/wall load build query wall_min wall_max/};
        }
    }
}

my $env = do { local (@ARGV, $/) = ("$dir/env.txt"); <> }
    // '';
print Cpanel::JSON::XS->new->canonical->encode({env => $env, dbs => \%server, scenarios => \@scenarios, boot => \%boot});
