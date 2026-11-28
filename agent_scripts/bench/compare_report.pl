#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Turns compare_data.pl's JSON into Markdown tables: each scenario's players by database,
# old and new time per operation and the speedup, then startup wall times old and new.
# Usage: perl agent_scripts/bench/compare_report.pl data.json > tables.md

use Cpanel::JSON::XS ();

my $file = shift or die "usage: compare_report.pl data.json\n";
my $data = do { local (@ARGV, $/) = ($file); Cpanel::JSON::XS::decode_json(<>) };
my @DBS  = grep { $data->{dbs}->{$_} } qw/sqlite pg mariadb/;
my %NAME = (sqlite => 'SQLite', pg => 'PostgreSQL', mariadb => 'MariaDB');

sub t {
    my ($s) = @_;
    return '' unless defined $s;
    return sprintf('%.1f ms', $s * 1e3) if $s >= 1e-3;
    return sprintf('%.2f µs', $s * 1e6);
}

sub ratio {
    my ($old, $new) = @_;
    return '' unless $old && $new;
    return sprintf('%.2fx', $old->{per_op} / $new->{per_op});
}

print "Time per operation, the median of the five passes' medians. Speedup is old over new, so above 1.00x is faster now.\n";
print "DBIx::Class and DBI do not change between the two, so their old and new columns show the run's noise.\n\n";
for my $sc (@{$data->{scenarios}}) {
    print "### $sc->{name}\n\n$sc->{what}\n\n";
    print '| player | ' . join(' | ' => map { "$NAME{$_} old | new | speedup" } @DBS) . " |\n";
    print '|---|' . join('|' => map { '---:|---:|---:' } @DBS) . "|\n";
    for my $impl (@{$sc->{order}}) {
        my $i = $sc->{impls}->{$impl};
        print "| $impl | " . join(' | ' => map { my $x = $i->{$_} // {}; (t($x->{old} && $x->{old}->{per_op}), t($x->{new} && $x->{new}->{per_op}), ratio($x->{old}, $x->{new})) } @DBS) . " |\n";
    }
    print "\n";
}

my $boot = $data->{boot} // {};
if (%$boot) {
    print "## Startup\n\nProcess wall time in ms, median of 5 fresh processes after a warmup. DBIx::Class and DBI configs ran once.\n\n";
    for my $db (grep { $boot->{$_} } @DBS) {
        print "### $NAME{$db}\n\n| config | 10 old | 10 new | 100 old | 100 new | 1000 old | 1000 new |\n|---|---:|---:|---:|---:|---:|---:|\n";
        my %cfg = map { %{$_} } values %{$boot->{$db}};
        for my $c (grep { $cfg{$_} } qw/dbi qorm_scan_raw qorm_scan qorm_classes dbic_plain dbic_inflate dbic_loader/) {
            print "| $c | " . join(
                ' | ' => map {
                    my $x = $boot->{$db}->{$_}->{$c} // {};
                    map { $x->{$_} ? sprintf('%.0f', $x->{$_}->{wall} * 1e3) : '' } qw/old new/
                } 10,
                100,
                1000
            ) . " |\n";
        }
        print "\n";
    }
}
