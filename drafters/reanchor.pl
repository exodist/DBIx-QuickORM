#!/usr/bin/env perl
# Add head anchors to a review's notes whose anchored file content changed: find the anchored lines' text in the
# file at REV and anchor the same lines there. Old anchors are kept.  Usage: reanchor.pl REVIEW_DIR REV
use strict;
use warnings;
use JSON::PP;
my ($dir, $rev) = @ARGV;
my $json = JSON::PP->new->pretty->canonical->utf8;
for my $f (glob "$dir/notes/*.json") {
    my $n = do { open my $h, '<', $f or die; local $/; $json->decode(<$h>) };
    my @add;
    my %have = map { ("$_->{path}\0$_->{blob}" => 1) } @{$n->{anchors} // []};
    for my $a (@{$n->{anchors} // []}) {
        chomp(my $blob = `git rev-parse $rev:$a->{path}`);
        next if !$blob || $have{"$a->{path}\0$blob"}++;
        my @old = split /\n/, `git cat-file -p $a->{blob}`, -1;
        my @new = split /\n/, `git cat-file -p $blob`, -1;
        my @lines;
        for my $r (@{$a->{lines} // []}) {
            my @want = @old[$r->[0] - 1 .. $r->[1] - 1];
            my $at;
            for my $i (0 .. $#new - $#want) { if (join("\n", @new[$i .. $i + $#want]) eq join("\n", @want)) { $at = $i; last } }
            do { warn "$f: lines $r->[0]-$r->[1] of $a->{path} not found at $rev\n"; @lines = (); last } unless defined $at;
            push @lines => [$at + 1, $at + 1 + $#want];
        }
        push @add => {path => $a->{path}, blob => $blob, @lines ? (lines => \@lines) : ()};
        print "$f: $a->{path} -> @{[map { qq{$_->[0]-$_->[1]} } @lines]}\n";
    }
    next unless @add;
    push @{$n->{anchors}} => @add;
    open my $h, '>', "$f.tmp" or die; print $h $json->encode($n); close $h; rename "$f.tmp", $f or die;
}
