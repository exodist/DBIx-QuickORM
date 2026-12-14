#!/usr/bin/env perl
use strict;
use warnings;
use utf8;

# Agent Note: dev-only. Turns a compare-tables.sh results directory into the like-for-like comparison tables, two per
# database: writes (contexts as column groups, operators under each) and reads. Each cell is the median ops/s over
# the passes. The best operator is marked within each context group, and a '-' is never best. DBIx::Class's figure
# comes from the Identity process. The other processes' DBIx::Class figures go into the noise list, with every cell
# whose half min-max range is above 12%.
# Usage: perl agent_scripts/bench/compare-report.pl [--format text|html|pod] [--head N] RESULTS_DIR

use FindBin;
use lib "$FindBin::Bin";
use Getopt::Long;
use Cpanel::JSON::XS ();
use BenchLib qw/db_list db_info/;

GetOptions('format=s' => \(my $FORMAT = 'text'), 'head=i' => \(my $HEAD = 2)) or die "bad options\n";
my $dir = shift                                                               or die "usage: compare-report.pl [--format text|html|pod] [--head N] RESULTS_DIR\n";
die "--format must be text, html or pod\n" unless $FORMAT =~ m/^(?:text|html|pod)\z/;
binmode $_, ":utf8" for \*STDOUT, \*STDERR;

my @COLS     = qw/DBIC Identity Scoped Unchecked/;
my %SHORT    = (DBIC => 'DBIC', Identity => 'Iden', Scoped => 'Scop', Unchecked => 'Unch');
my @CONTEXTS = qw/autocommit txn own_txn own_savepoint/;
my %CTX_TEXT = (autocommit => 'autocommit', txn => 'in txn', own_txn => 'own txn', own_savepoint => 'own savepoint');
my %CTX_POD  = (autocommit => 'Autocommit', txn => 'In TXN', own_txn => 'Own TXN', own_savepoint => 'Own savepoint');
my @ENTRIES  = qw/as_given returning batch load load_txn key_only/;
my %ENTRY_AT = map { $ENTRIES[$_] => $_ } 0 .. $#ENTRIES;
my $NOISE    = 12;                                                    # percent

my $data = load($dir);
my @dbs  = grep { $data->{$_} } db_list();
die "No results with a 'side' field under $dir (run bench.pl through compare-tables.sh)\n" unless @dbs;

if ($FORMAT eq 'pod') {
    print pod_db($_) for @dbs;
    print STDERR noise_text($_) for @dbs;
}
else {
    for my $db (@dbs) {
        print $FORMAT eq 'html' ? html_db($db) : text_db($db);
    }
}

# {db => {server, passes => {pass => peak load}, writes => {label => {entries => {entry => 1}, ctx => {context =>
# {row => {col => [rates]}}}}}, write_order => [labels], reads => {row => {col => [rates]}}, read_order => [rows],
# dbic => {group => {row => {lookup => [rates]}}}}}. A write row is "label, entry" (or the label alone without an
# entry), and group is the context, or 'reads'.
sub load {
    my ($dir) = @_;
    my %d;
    my @files = sort(glob("$dir/raw/*.jsonl"), glob("$dir/*.jsonl"));
    for my $file (@files) {
        open my $fh, '<', $file or die "$file: $!";
        my ($pass) = $file =~ m/pass(\d+)/;
        while (<$fh>) {
            next unless m/^\{/;
            my $r = Cpanel::JSON::XS::decode_json($_);
            next unless $r->{side};
            my $db   = $d{$r->{db}} //= {server => $r->{server}};
            my $rate = 1 / $r->{per_op};
            my $col  = $r->{side} eq 'dbic' ? 'DBIC' : $r->{lookup};
            my $peak = $db->{passes}->{$pass // 0} // 0;
            $db->{passes}->{$pass // 0} = $r->{load} if ($r->{load} // 0) > $peak;

            my ($row, $group, $cells);
            if ($r->{context}) {
                my $w = $db->{writes}->{$r->{label}} //= do { push @{$db->{write_order}} => $r->{label}; {} };
                $w->{entries}->{$r->{entry} // ''} = 1;
                $row                               = defined($r->{entry}) ? "$r->{label}, " . entry_name($r->{entry}) : $r->{label};
                $group                             = $r->{context};
                $cells                             = $w->{ctx}->{$group}->{$row} //= {};
            }
            else {
                $row   = $r->{label} // $r->{scenario};
                $group = 'reads';
                $cells = $db->{reads}->{$row} //= do { push @{$db->{read_order}} => $row; {} };
            }
            push @{$db->{dbic}->{$group}->{$row}->{$r->{lookup}}} => $rate if $col eq 'DBIC';
            next if $col eq 'DBIC' && $r->{lookup} ne 'Identity';
            push @{$cells->{$col}} => $rate;
        }
    }
    return \%d;
}

sub entry_name { (my $e = $_[0]) =~ s/_/-/g; $e }

sub median {
    my @s = sort { $a <=> $b } @_;
    return undef unless @s;
    return @s % 2 ? $s[$#s / 2] : ($s[@s / 2 - 1] + $s[@s / 2]) / 2;
}

# The write rows of a database in table order: each write label, then its entries in @ENTRIES order.
sub write_rows {
    my ($db) = @_;
    my $d = $data->{$db};
    my @rows;
    my %rank   = (insert => 0, update => 1);
    my @labels = sort { ($rank{(split ' ', $a)[0]} // 2) <=> ($rank{(split ' ', $b)[0]} // 2) } @{$d->{write_order} // []};
    for my $label (@labels) {
        my @e = sort { ($ENTRY_AT{$a} // -1) <=> ($ENTRY_AT{$b} // -1) } keys %{$d->{writes}->{$label}->{entries}};
        push @rows => map { [$label, $_ eq '' ? $label : "$label, " . entry_name($_)] } @e;
    }
    return @rows;
}

# The medians of one row of one group, in @COLS order, and the index of the best (undef when none has a figure).
# undef for the whole group means the write has no scenario in that context (n/a).
sub group_cells {
    my ($db, $label, $row, $group) = @_;
    my $d     = $data->{$db};
    my $cells = $group eq 'reads' ? $d->{reads}->{$row} : $d->{writes}->{$label}->{ctx}->{$group};
    return undef unless $cells;
    $cells = $group eq 'reads' ? $cells : ($cells->{$row} // {});
    my @m = map { median(@{$cells->{$_} // []}) } @COLS;
    my $best;
    for my $i (0 .. $#m) { $best = $i if defined($m[$i]) && (!defined($best) || $m[$i] > $m[$best]) }
    return {m => \@m, best => $best};
}

# 820/s, 23.2k/s, 1.4m/s. The text tables leave out the /s.
sub rate {
    my ($r, $unit) = @_;
    $unit //= '/s';
    return sprintf('%.0f%s',  $r,       $unit) if $r < 999.5;
    return sprintf('%.1fk%s', $r / 1e3, $unit) if $r < 999_950;
    return sprintf('%.1fm%s', $r / 1e6, $unit);
}

sub db_title { my ($db) = @_; db_info($db)->{label} . " ($data->{$db}->{server})" }

sub passes_note {
    my ($db) = @_;
    my $p    = $data->{$db}->{passes};
    my @n    = sort { $a <=> $b } keys %$p;
    return "Median ops/s over " . scalar(@n) . (@n == 1 ? " pass." : " passes.") . " Peak 1-minute load per pass: " . join(', ', map { "p$_ $p->{$_}" } @n) . ".";
}

# Cells whose passes spread more than $NOISE% (half the min-max range over the median), and rows where DBIx::Class's
# medians in the three lookup table processes spread that much.
sub noise {
    my ($db) = @_;
    my $d = $data->{$db};
    my @out;
    my $check = sub {
        my ($what, @rates) = @_;
        return unless @rates > 1;
        my @s = sort { $a <=> $b } @rates;
        my $n = 50 * ($s[-1] - $s[0]) / median(@s);
        push @out => sprintf('%s ±%.0f%%', $what, $n) if $n > $NOISE;
    };
    for my $w (write_rows($db)) {
        my ($label, $row) = @$w;
        for my $ctx (@CONTEXTS) {
            my $cells = $d->{writes}->{$label}->{ctx}->{$ctx}->{$row} or next;
            $check->("$row [$CTX_TEXT{$ctx}] $_",                    @{$cells->{$_}                                          // []}) for @COLS;
            $check->("$row [$CTX_TEXT{$ctx}] DBIC across processes", map { median(@$_) } values %{$d->{dbic}->{$ctx}->{$row} // {}});
        }
    }
    for my $row (@{$d->{read_order} // []}) {
        $check->("$row $_",                    @{$d->{reads}->{$row}->{$_}                              // []}) for @COLS;
        $check->("$row DBIC across processes", map { median(@$_) } values %{$d->{dbic}->{reads}->{$row} // {}});
    }
    return @out;
}

sub noise_text {
    my ($db) = @_;
    my @n = noise($db);
    return db_info($db)->{label} . ": noise above ±$NOISE% (half the min-max range):" . (@n ? "\n" . join('', map { "    $_\n" } @n) : " none\n");
}

# {{{ Terminal text

sub text_db {
    my ($db) = @_;
    my $cw   = 8;
    my @rows = write_rows($db);
    my @read = @{$data->{$db}->{read_order} // []};
    my $lw   = 9;
    for (map({ $_->[1] } @rows), @read) { $lw = length($_) if length($_) > $lw }
    my $cell = sub {
        my ($g, $i) = @_;
        my $v = $g->{m}->[$i];
        return sprintf("%${cw}s", '- ') unless defined $v;
        return sprintf("%${cw}s", rate($v, '') . (defined($g->{best}) && $g->{best} == $i ? '*' : ' '));
    };
    my $center = sub { my ($s, $w) = @_; my $l = int(($w - length $s) / 2); (' ' x $l) . $s . (' ' x ($w - length($s) - $l)) };
    my $gw     = $cw * @COLS;

    my $out = "\n" . db_title($db) . "\n" . passes_note($db) . " * marks the best in each group.\n\n";
    if (@rows) {
        $out .= "Writes (ops/s)\n" . (' ' x $lw) . join('', map { "│" . $center->($CTX_TEXT{$_}, $gw) } @CONTEXTS) . "\n";
        $out .= sprintf("%-${lw}s", 'operation') . join(
            '',
            map {
                "│" . join('', map { sprintf("%${cw}s", "$SHORT{$_} ") } @COLS)
            } @CONTEXTS
        ) . "\n";
        $out .= ('─' x $lw) . join('', map { "┼" . ('─' x $gw) } @CONTEXTS) . "\n";
        for my $r (@rows) {
            $out .= sprintf("%-${lw}s", $r->[1]);
            for my $ctx (@CONTEXTS) {
                my $g = group_cells($db, @$r, $ctx);
                $out .= "│" . ($g ? join('', map { $cell->($g, $_) } 0 .. $#COLS) : $center->('n/a', $gw));
            }
            $out .= "\n";
        }
        $out .= "\n";
    }
    if (@read) {
        $out .= "Reads and writes without read_back (ops/s)\n";
        $out .= sprintf("%-${lw}s", 'operation') . "│" . join('', map { sprintf("%${cw}s", "$SHORT{$_} ") } @COLS) . "\n";
        $out .= ('─' x $lw) . "┼" . ('─' x $gw) . "\n";
        for my $row (@read) {
            my $g = group_cells($db, undef, $row, 'reads');
            $out .= sprintf("%-${lw}s", $row) . "│" . join('', map { $cell->($g, $_) } 0 .. $#COLS) . "\n";
        }
        $out .= "\n";
    }
    return $out . noise_text($db);
}

# }}} Terminal text

# {{{ HTML

sub html_cells {
    my ($g, $bold) = @_;
    return join '', map {
        my $v = $g->{m}->[$_];
        my $t = defined($v) ? rate($v) : '-';
        $t = "<$bold>$t</$bold>" if defined($g->{best}) && $g->{best} == $_;
        "<td>$t</td>";
    } 0 .. $#COLS;
}

sub html_db {
    my ($db) = @_;
    my @rows = write_rows($db);
    my @read = @{$data->{$db}->{read_order} // []};
    my $out  = "<h2>" . db_title($db) . "</h2>\n<p>" . passes_note($db) . "</p>\n";
    if (@rows) {
        $out .= qq{<table border="1" cellspacing="0" cellpadding="4">\n<thead>\n<tr><th rowspan="2">Write</th>};
        $out .= join('', map { qq{<th colspan="} . scalar(@COLS) . qq{">$CTX_TEXT{$_}</th>} } @CONTEXTS) . "</tr>\n<tr>";
        $out .= join(
            '',
            map {
                join('', map { "<th>$_</th>" } @COLS)
            } @CONTEXTS
        ) . "</tr>\n</thead>\n<tbody>\n";
        for my $r (@rows) {
            $out .= "<tr><td>$r->[1]</td>";
            for my $ctx (@CONTEXTS) {
                my $g = group_cells($db, @$r, $ctx);
                $out .= $g ? html_cells($g, 'b') : qq{<td colspan="} . scalar(@COLS) . qq{">n/a</td>};
            }
            $out .= "</tr>\n";
        }
        $out .= "</tbody>\n</table>\n";
    }
    $out .= html_table($db, 'Operation', \@read, 'b', 'reads') if @read;
    my @n = noise($db);
    return $out . "<p>Noise above ±$NOISE% (half the min-max range): none</p>\n" unless @n;
    return $out . "<p>Noise above ±$NOISE% (half the min-max range):</p>\n<ul>\n" . join('', map { "<li>$_</li>\n" } @n) . "</ul>\n";
}

# A one-level table of rows by @COLS, for the reads, and for one context in the POD.
sub html_table {
    my ($db, $first, $rows, $bold, $group) = @_;
    my $out = qq{<table border="1" cellspacing="0" cellpadding="4">\n<thead>\n<tr><th>$first</th>} . join('', map { "<th>$_</th>" } @COLS) . "</tr>\n</thead>\n<tbody>\n";
    for my $r (@$rows) {
        my ($label, $row) = ref $r ? @$r : (undef, $r);
        my $g = group_cells($db, $label, $row, $group) or next;
        next unless grep { defined } @{$g->{m}};
        $out .= "<tr><td>$row</td>" . html_cells($g, $bold) . "</tr>\n";
    }
    return $out . "</tbody>\n</table>\n";
}

# }}} HTML

# {{{ POD, in the manuals' style: =begin html tables, <strong> for the best

sub pod_db {
    my ($db) = @_;
    my ($h, $h1) = ($HEAD, $HEAD + 1);
    my @rows = write_rows($db);
    my @read = @{$data->{$db}->{read_order} // []};
    my $out  = "=head$h " . db_info($db)->{label} . "\n\n";
    for my $ctx (@CONTEXTS) {
        my @here = grep { group_cells($db, @$_, $ctx) } @rows;
        next unless @here;
        $out .= "=head$h1 $CTX_POD{$ctx}\n\n=begin html\n\n" . html_table($db, 'Operation', \@here, 'strong', $ctx) . "\n=end html\n\n";
    }
    $out .= "=head$h1 Reads\n\n=begin html\n\n" . html_table($db, 'Operation', \@read, 'strong', 'reads') . "\n=end html\n\n" if @read;
    return $out;
}

# }}} POD
