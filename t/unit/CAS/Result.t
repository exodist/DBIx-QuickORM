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

    for my $invalid (undef, -2, 2, '', 'many', '1x', '0E0', '01', '1.0') {
        my $result = DBIx::QuickORM::CAS::Result->new(
            sth      => Local::PendingCASStatement->new,
            resolver => sub { $invalid },
        );
        my $error;
        my $warnings = warnings {
            $error = dies { $result->count }
        };
        my $label = defined($invalid) ? "'$invalid'" : 'undef';
        like($error, qr/Invalid count .*expected -1, 0, or 1/, "resolver rejects $label");
        is($warnings, [], "resolver rejection for $label emits no numeric-conversion warning");
    }
};

subtest synchronous_count_validation => sub {
    for my $invalid (undef, -2, 2, '', 'many', '1x', '0E0', '01', '1.0') {
        my $error;
        my $warnings = warnings {
            $error = dies {
                DBIx::QuickORM::CAS::Result->new(count => $invalid)
            }
        };
        my $label = defined($invalid) ? "'$invalid'" : 'undef';
        like($error, qr/Invalid count .*expected -1, 0, or 1/, "constructor rejects $label");
        is($warnings, [], "constructor rejection for $label emits no numeric-conversion warning");
    }
};

subtest canonical_count_forms => sub {
    for my $case (
        [-1   => -1],
        ['-1' => -1],
        [0    =>  0],
        ['0'  =>  0],
        [1    =>  1],
        ['1'  =>  1],
        )
    {
        my ($supplied, $expected) = @$case;

        for my $kind (qw/constructor resolver/) {
            my $result;
            my $count;
            my $warnings = warnings {
                $result =
                    $kind eq 'constructor'
                    ? DBIx::QuickORM::CAS::Result->new(count => $supplied)
                    : DBIx::QuickORM::CAS::Result->new(
                    sth      => Local::PendingCASStatement->new,
                    resolver => sub { $supplied },
                    );
                $count = $result->count;
            };
            is($count,    $expected, "$kind accepts '$supplied' as $expected");
            is($warnings, [],        "$kind acceptance for '$supplied' emits no warning");
        }
    }
};

done_testing;
