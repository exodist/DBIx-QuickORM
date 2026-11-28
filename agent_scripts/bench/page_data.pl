#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Summarizes a run_all results directory as JSON for the results page:
# {env, dbs: {db => server}, scenarios: [{name, what, impls: {impl => {db => {per_op, spread}}}}]}.
# Usage: perl agent_scripts/bench/page_data.pl RESULTS_DIR > data.json

use Cpanel::JSON::XS ();
use List::Util qw/sum min max/;

my $dir = shift or die "usage: page_data.pl RESULTS_DIR\n";
my (%r, %what, %server, @order, %seen);
for my $file (sort glob "$dir/pass*-*.jsonl") {
    open my $fh, '<', $file or die "$file: $!";
    while (<$fh>) {
        next unless m/^\{/;
        my $d = Cpanel::JSON::XS::decode_json($_);
        push @order => $d->{scenario} unless $seen{$d->{scenario}}++;
        $what{$d->{scenario}} = $d->{what};
        $server{$d->{db}}     = $d->{server};
        push @{$r{$d->{scenario}}{order}}                => $d->{impl} unless grep { $_ eq $d->{impl} } @{$r{$d->{scenario}}{order} // []};
        push @{$r{$d->{scenario}}{$d->{impl}}{$d->{db}}} => $d->{per_op};
    }
}

my @scenarios;
for my $sc (@order) {
    my %impls;
    for my $impl (@{$r{$sc}{order}}) {
        for my $db (keys %{$r{$sc}{$impl}}) {
            my @m = @{$r{$sc}{$impl}{$db}};
            $impls{$impl}{$db} = {per_op => sum(@m) / @m, spread => @m > 1 ? max(@m) / min(@m) - 1 : 0, passes => scalar @m};
        }
    }
    push @scenarios => {name => $sc, what => $what{$sc}, order => $r{$sc}{order}, impls => \%impls};
}

my $env = do { local (@ARGV, $/) = ("$dir/env.txt"); <> }
    // '';
print Cpanel::JSON::XS->new->canonical->encode({env => $env, dbs => \%server, scenarios => \@scenarios});
