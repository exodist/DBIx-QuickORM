# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Exception;
use DBIx::QuickORM::Exception::Aggregate;

subtest preserves_values_without_aliasing_the_list => sub {
    my $first  = DBIx::QuickORM::Exception->new(message => 'first failure');
    my $second = DBIx::QuickORM::Exception->new(message => 'second failure');
    my $input  = [$first, $second];

    my $aggregate = DBIx::QuickORM::Exception::Aggregate->new(
        primary   => $second,
        errors    => $input,
        outcome   => 'rolled_back',
        operation => 'commit',
        context   => 'transaction cleanup failed',
    );

    is($aggregate->message, 'Operation produced 2 errors', 'default message records the error count');
    ref_is($aggregate->primary, $second, 'primary error retains reference identity');
    is($aggregate->errors, [$first, $second], 'errors retain chronological order');

    pop @$input;
    is($aggregate->errors, [$first, $second], 'constructor snapshots the caller-owned list');

    my $copy = $aggregate->errors;
    shift @$copy;
    is($aggregate->errors, [$first, $second], 'the accessor returns a fresh shallow copy');

    like(
        "$aggregate",
        qr/Operation produced 2 errors; outcome is rolled_back; operation is commit:.*second failure \[primary\].*Retry context: transaction cleanup failed/s,
        'stringification carries disposition, primary identity, and retry context',
    );
};

subtest scalar_primary_is_marked_once => sub {
    my $aggregate = DBIx::QuickORM::Exception::Aggregate->new(
        primary => 'same failure',
        errors  => ['same failure', 'same failure'],
    );
    my $string = "$aggregate";

    is(scalar(() = $string =~ m/\[primary\]/g), 1, 'only the first equal scalar is marked primary');
};

subtest validation => sub {
    like(
        dies { DBIx::QuickORM::Exception::Aggregate->new(primary => 'one', errors => ['one']) },
        qr/at least two errors/,
        'an aggregate needs multiple errors',
    );
    like(
        dies { DBIx::QuickORM::Exception::Aggregate->new(primary => 'missing', errors => ['one', 'two']) },
        qr/primary.*present in 'errors'/,
        'primary must be a member of the error list',
    );
    like(
        dies { DBIx::QuickORM::Exception::Aggregate->new(primary => 'one', errors => ['one', 'two'], outcome => 'partial') },
        qr/Invalid aggregate outcome 'partial'/,
        'outcome uses the documented vocabulary',
    );
    like(
        dies { DBIx::QuickORM::Exception::Aggregate->new(primary => 'one', errors => ['one', 'two'], operation => []) },
        qr/'operation' must be a plain scalar/,
        'operation cannot retain a reference',
    );
};

done_testing;
