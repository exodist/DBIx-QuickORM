# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::CAS::Result;

{

    package Local::PendingCASStatement;

    sub new {
        my $class = shift;
        return bless {ready => 0, polls => 0}, $class;
    }

    sub ready {
        my $self = shift;
        $self->{polls}++;
        return $self->{ready};
    }
}

subtest resolved_outcomes => sub {
    for my $case (
        [1  => 'won'     => T() => F() => F()],
        [0  => 'lost'    => F() => T() => F()],
        [-1 => 'unknown' => F() => F() => T()],
        )
    {
        my ($count, $state, $won, $lost, $unknown) = @$case;
        my $result = DBIx::QuickORM::CAS::Result->new(
            count   => $count,
            row     => {id       => 1},
            changes => {revision => 2},
        );

        ok($result->ready, "$state result is immediately ready");
        is($result->count,   $count,   "$state result retains its count");
        is($result->state,   $state,   "$state result reports its state");
        is($result->won,     $won,     "$state result has the expected won predicate");
        is($result->lost,    $lost,    "$state result has the expected lost predicate");
        is($result->unknown, $unknown, "$state result has the expected unknown predicate");
        is($result->result,  $won,     "$state result alias follows won");
        is("$result",        $state,   "$state result stringifies to its state");
        is($result ? 1 : 0,  $won,     "$state result boolean overload follows won");
    }
};

subtest pending_resolution_is_cached => sub {
    my $sth    = Local::PendingCASStatement->new;
    my $calls  = 0;
    my $result = DBIx::QuickORM::CAS::Result->new(
        sth      => $sth,
        resolver => sub {
            my ($seen) = @_;
            ref_is($seen, $sth, 'resolver receives the pending statement');
            $calls++;
            return 1;
        },
    );

    ok(!$result->ready, 'pending result delegates a false readiness poll');
    is($sth->{polls}, 1, 'readiness checks the statement exactly once');
    is($calls,        0, 'a readiness poll does not resolve the count');

    $sth->{ready} = 1;
    ok($result->ready, 'pending result observes statement readiness');
    is($result->count, 1, 'reading the count resolves the result');
    ok($result->won, 'the resolved result has the expected outcome');
    is($calls, 1, 'the resolver runs once');
    ok(!exists $result->{DBIx::QuickORM::CAS::Result::STH()},      'resolved result releases the statement');
    ok(!exists $result->{DBIx::QuickORM::CAS::Result::RESOLVER()}, 'resolved result releases the resolver');

    is($result->state, 'won', 'later reads use the cached count');
    is($calls,         1,     'later reads do not call the resolver again');
};

subtest pending_validation => sub {
    like(
        dies { DBIx::QuickORM::CAS::Result->new(sth => Local::PendingCASStatement->new) },
        qr/pending result requires 'sth' and 'resolver'/,
        'a pending result requires a resolver',
    );
    like(
        dies {
            DBIx::QuickORM::CAS::Result->new(resolver => sub { 1 })
        },
        qr/pending result requires 'sth' and 'resolver'/,
        'a pending result requires a statement',
    );

    for my $invalid (undef, -2, 2) {
        my $result = DBIx::QuickORM::CAS::Result->new(
            sth      => Local::PendingCASStatement->new,
            resolver => sub { $invalid },
        );
        like(
            dies { $result->count },
            qr/Invalid count .*expected -1, 0, or 1/,
            'resolver rejects ' . (defined($invalid) ? "'$invalid'" : 'undef'),
        );
    }

    my $nonnumeric = DBIx::QuickORM::CAS::Result->new(
        sth      => Local::PendingCASStatement->new,
        resolver => sub { 'many' },
    );
    todo 'Phase 5: nonnumeric resolver counts are coerced to zero instead of rejected' => sub {
        my $error;
        my $warnings = warnings {
            $error = dies { $nonnumeric->count }
        };
        like($error, qr/Invalid count .*expected -1, 0, or 1/, 'resolver rejects a nonnumeric count');
        is($warnings, [], 'resolver rejection does not emit numeric-conversion warnings');
    };
};

subtest synchronous_count_validation => sub {
    todo 'Phase 5: synchronous construction bypasses CAS count validation' => sub {
        for my $invalid (-2, 2, 'many') {
            my $error;
            my $warnings = warnings {
                $error = dies {
                    DBIx::QuickORM::CAS::Result->new(count => $invalid)
                }
            };
            like($error, qr/Invalid count .*expected -1, 0, or 1/, "constructor rejects '$invalid'");
            is($warnings, [], "constructor rejection for '$invalid' emits no numeric-conversion warning");
        }
    };
};

done_testing;
