# Test origin: AI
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
require DBIx::QuickORM::STH::Fork;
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
    sub clear_async          { ${$_[0]->{cleared}}++ if $_[0]->{cleared} }
    sub clear_aside          { ${$_[0]->{cleared}}++ if $_[0]->{cleared} }
    sub clear_fork           { ${$_[0]->{cleared}}++ if $_[0]->{cleared} }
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

subtest destruction_without_a_connection => sub {
    # Perl does not honor references during global destruction, so the owning
    # Connection can be gone before a handle that was never collected. Every
    # finalization step (cancel support, the result fetch, releasing a private
    # handle, the terminal query event) reaches the Connection, so the
    # destructor has to degrade quietly instead of calling a method on undef
    # out of cleanup.
    for my $class (qw/DBIx::QuickORM::STH::Async DBIx::QuickORM::STH::Aside/) {
        my $cleared  = 0;
        my $warnings = warns {
            my ($sth, $con) = build_handle(
                $class,
                on_ready => sub {
                    sub { undef }
                }
            );
            $con->{cleared}    = \$cleared;
            $sth->{connection} = undef;
        };
        is($warnings, 0, "$class destruction without its connection warns about nothing");
        is($cleared,  0, "$class destruction without its connection finalizes nothing");
    }

    # The finalization it skips is real: with its connection intact the same
    # destruction releases the handle through the connection.
    for my $class (qw/DBIx::QuickORM::STH::Async DBIx::QuickORM::STH::Aside/) {
        my $cleared  = 0;
        my $warnings = warns {
            my ($sth, $con) = build_handle(
                $class,
                on_ready => sub {
                    sub { undef }
                }
            );
            $con->{cleared} = \$cleared;
        };
        is($warnings, 0, "$class destruction with its connection warns about nothing either");
        is($cleared,  1, "$class destruction with its connection finalizes through it");
    }
};

subtest destruction_preserves_the_wait_status => sub {
    # Cancelling a forked handle signals and reaps its child, which sets $?.
    # Perl takes the process exit status from $?, so an uncollected handle
    # finalized during global destruction used to hand the child's TERM status
    # to the caller's exit code.
    my $child = fork // die "fork failed: $!";
    unless ($child) {
        sleep 60;
        _exit(0);
    }

    pipe(my $rh, my $wh) or die "pipe failed: $!";
    my $con    = t::GuardCon->new;
    my $source = bless({}, 't::GuardSource');

    $? = 0;
    my $cleared  = 0;
    my $warnings = warns {
        my $sth = DBIx::QuickORM::STH::Fork->new(
            connection   => $con,
            source       => $source,
            row_source   => $source,
            row_identity => 1,
            pid          => $child,
            pipe         => $rh,
        );
        $con->{cleared} = \$cleared;
    };

    is($warnings, 0, 'reaping the child during destruction warns about nothing');
    is($cleared,  1, 'and the handle really was finalized through its connection');
    is($?,        0, 'but the reaped wait status did not escape into $?');
};

subtest collection_preserves_the_wait_status => sub {
    # Destruction is not the only path that reaps: cancel() and set_done() reach
    # waitpid on the ordinary collection paths (next, exhaustion, only_one, an
    # explicit cancel), so an application that reads $? after its own system()
    # would lose it to an unrelated ORM read.
    my @cases = (
        ['cancel',   sub { $_[0]->cancel },   sub { sleep 60; _exit(0) }, {}],
        ['set_done', sub { $_[0]->set_done }, sub { _exit(3) },           {terminated => 1}],
    );

    for my $case (@cases) {
        my ($label, $collect, $child_body, $extra) = @$case;

        my $child = fork // die "fork failed: $!";
        unless ($child) {
            $child_body->();
        }

        pipe(my $rh, my $wh) or die "pipe failed: $!";
        my $con    = t::GuardCon->new;
        my $source = bless({}, 't::GuardSource');
        my $sth    = DBIx::QuickORM::STH::Fork->new(
            connection   => $con,
            source       => $source,
            row_source   => $source,
            row_identity => 1,
            pid          => $child,
            pipe         => $rh,
            %$extra,
        );

        my $cleared = 0;
        $con->{cleared} = \$cleared;

        $? = 1792;
        my $warnings = warns { $collect->($sth) };

        is($warnings, 0,    "$label warns about nothing");
        is($cleared,  1,    "$label really did finalize the handle through its connection");
        is($?,        1792, "$label left the caller's wait status alone");
    }
};

done_testing;
