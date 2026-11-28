#!/usr/bin/env perl
use strict;
use warnings;

# Agent Note: dev-only. Builds the comparison page: compare_template.html with compare_data.pl's JSON and two HTML
# fragments (the findings and the method) filled in. Prints the page on STDOUT.
# Usage: perl agent_scripts/bench/compare_page.pl data.json findings.html method.html > page.html

use FindBin;

my ($data, $findings, $method) = @ARGV;
die "usage: compare_page.pl data.json findings.html method.html\n" unless $method;
my $read = sub { local (@ARGV, $/) = ($_[0]); my $s = <>; die "$_[0] is empty\n" unless length($s // ''); $s };

my $page = $read->("$FindBin::Bin/compare_template.html");
my $json = $read->($data) =~ s{</}{<\\/}gr;    # keep the JSON from closing the script element
$page =~ s{/\*DATA\*/}{$json}                   or die "no DATA placeholder\n";
$page =~ s{/\*FINDINGS\*/}{$read->($findings)}e or die "no FINDINGS placeholder\n";
$page =~ s{/\*METHOD\*/}{$read->($method)}e     or die "no METHOD placeholder\n";
print $page;
