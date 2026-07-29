use Test2::V0;
use POSIX qw/_exit/;

# Regression: an async or aside statement handle inherited by a forked child
# shares the owner's driver socket. Destruction already no-ops off-owner, but
# explicitly driving the handle (ready/result/wait/cancel, or pulling a row
# from an already-collected result) used to run the driver call anyway, over
# the owner's socket. A non-owner process must croak instead of touching the
# driver.

require DBIx::QuickORM::STH::Async;
require DBIx::QuickORM::STH::Aside;
require DBIx::QuickORM::Dialect;

{

    package t::GuardDialect;
    our @ISA = ('DBIx::QuickORM::Dialect');
    sub new                    { bless {touched => 0}, shift }
    sub async_cancel_supported { 1 }
    sub async_ready            { $_[0]->{touched}++; 1 }
    sub async_result           { $_[0]->{touched}++; return {} }
    sub async_cancel           { $_[0]->{touched}++; 1 }
}
{

    package t::GuardCon;
    sub new                  { bless {dialect => t::GuardDialect->new}, shift }
    sub dialect              { $_[0]->{dialect} }
    sub clear_async          { }
    sub clear_aside          { }
    sub _release_private_dbh { }
}
{

    package t::GuardSth;
    sub finish { $_[0]->{finished}++ }
}

sub build_handle {
    my ($class, %params) = @_;
    my $con    = t::GuardCon->new;
    my $source = bless({}, 't::GuardSource');

    my $sth = $class->new(
        connection   => $con,
        source       => $source,
        row_source   => $source,
        row_identity => 1,
        sth          => bless({}, 't::GuardSth'),
        dbh          => bless({}, 't::GuardDbh'),
        %params,
    );

    return ($sth, $con);
}

# Runs the named methods on $sth in a forked child and returns the child's
# report: one "name: LIVED-or-error" line per method plus the driver touch
# count observed in the child.
sub child_report {
    my ($sth, $con, @methods) = @_;

    pipe(my $rh, my $wh) or die "pipe failed: $!";

    my $pid = fork // die "fork failed: $!";
    unless ($pid) {
        close($rh);
        my @lines;
        for my $method (@methods) {
            my $ok    = eval { $sth->$method; 1 };
            my $error = $@;
            $error =~ s/\s+/ /g;
            push @lines => $ok ? "$method: LIVED" : "$method: $error";
        }
        push @lines => "touched: " . $con->dialect->{touched};
        print $wh join("\n" => @lines), "\n";
        close($wh);
        _exit(0);
    }

    close($wh);
    my @lines = <$rh>;
    close($rh);
    waitpid($pid, 0);
    chomp(@lines);

    my %report;
    for my $line (@lines) {
        my ($key, $value) = split(m/:\s*/, $line, 2);
        $report{$key} = $value;
    }
    return \%report;
}

my @methods = qw/ready result wait cancel/;

for my $class (qw/DBIx::QuickORM::STH::Async DBIx::QuickORM::STH::Aside/) {
    subtest $class => sub {
        my ($sth, $con) = build_handle($class);

        my $report = child_report($sth, $con, @methods);

        like(
            $report->{$_},
            qr/different process than the one that created it/,
            "$_ croaks in a non-owner process"
        ) for @methods;

        is($report->{touched}, 0, "the child never touched the shared driver");

        # The owner is still free to drive its own handle.
        ok(lives { $sth->ready },    "the owning process can still poll the handle") or diag($@);
        ok($con->dialect->{touched}, "the owning process reached the driver");
    };

    subtest "$class row iteration" => sub {
        my ($sth, $con);
        my $left = 2;
        ($sth, $con) = build_handle(
            $class,
            on_ready => sub {
                return sub {
                    $con->dialect->{touched}++;
                    return $left-- > 0 ? {id => $left} : undef;
                };
            },
        );

        # The owner collects the result, so the child has a cached result and
        # only the row fetch itself would reach the driver.
        ok(lives { $sth->result }, "the owner collected the result") or diag($@);
        my $touched = $con->dialect->{touched};

        my $report = child_report($sth, $con, 'next');
        like(
            $report->{next},
            qr/different process than the one that created it/,
            "next croaks in a non-owner process even with a collected result",
        );
        is($report->{touched}, $touched, "the child never fetched a row over the shared driver");

        ok($sth->next,  "the owner can still pull a row");
        ok($sth->next,  "the owner can still pull the next row");
        ok(!$sth->next, "the owner still sees the end of the rows");
        ok($sth->done,  "the handle finished normally in the owner");
    };
}

done_testing;
