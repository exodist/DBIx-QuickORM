#!/usr/bin/env perl
# Turn resolved flags into journal entries and delete the comments on them.
# Owner, 2026-11-25: "flags we resolve can be removed from the flag list and
# put into the journal entries instead. comments related to closed flags can
# also be deleted"
#
#   perl resolve-flags.pl REVIEW_DIR NOTE_ID_PREFIX=RESOLUTION ...
use strict;
use warnings;
use JSON::PP;

my ($dir, @pairs) = @ARGV;
die "Usage: $0 REVIEW_DIR ID=RESOLUTION...\n" unless $dir && @pairs;
my $json = JSON::PP->new->pretty->canonical->utf8;

sub slurp { my ($f) = @_; open my $h, '<', $f or die "$f: $!"; local $/; $json->decode(<$h>) }
sub spew {
    my ($f, $d) = @_;
    open my $h, '>', "$f.tmp" or die "$f.tmp: $!";
    print $h $json->encode($d);
    close $h;
    rename "$f.tmp", $f or die "rename $f: $!";
}

my %comments;
for my $f (glob "$dir/discussion/*.json") {
    (my $id = $f) =~ s{.*/|\.json$}{}g;
    $comments{$id} = {file => $f, data => slurp($f)};
}

for my $pair (@pairs) {
    my ($prefix, $resolution) = split /=/, $pair, 2;
    my @f = glob "$dir/notes/$prefix*.json";
    die "No single note for '$prefix'\n" unless @f == 1;
    (my $id = $f[0]) =~ s{.*/|\.json$}{}g;

    my $note = slurp($f[0]);
    if (delete $note->{color}) {
        $note->{reason} = $resolution;
        spew($f[0], $note);
        print "journal: $id\n";
    }

    # Comments on the note, then their replies, all the way down.
    my %gone;
    my @queue = grep { ($comments{$_}{data}{anchor} // {})->{note} && $comments{$_}{data}{anchor}{note} eq $id } keys %comments;
    while (my $c = shift @queue) {
        next if $gone{$c}++;
        push @queue, grep { ($comments{$_}{data}{parent} // '') eq $c } keys %comments;
    }
    for my $c (sort keys %gone) {
        unlink $comments{$c}{file} or die "unlink $comments{$c}{file}: $!";
        delete $comments{$c};
        print "  deleted comment $c\n";
    }
}
