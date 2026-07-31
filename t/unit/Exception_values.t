# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Scalar::Util qw/refaddr/;

use DBIx::QuickORM::Exception;
use DBIx::QuickORM::Exception::Aggregate;
use DBIx::QuickORM::Exception::DB qw{
    CATEGORY_UNIQUE_VIOLATION
    CATEGORY_FOREIGN_KEY_VIOLATION
    CATEGORY_NOT_NULL_VIOLATION
    CATEGORY_CHECK_VIOLATION
    CATEGORY_DEADLOCK
    CATEGORY_SERIALIZATION_FAILURE
    CATEGORY_CONNECTION_LOST
    CATEGORY_LOCK_TIMEOUT
    CATEGORY_UNKNOWN
};

eval q{
    package Local::NoDefaultExceptionExports;
    DBIx::QuickORM::Exception::DB->import;
    1;
} or die $@;

my @categories = (
    [unique_violation      => CATEGORY_UNIQUE_VIOLATION],
    [foreign_key_violation => CATEGORY_FOREIGN_KEY_VIOLATION],
    [not_null_violation    => CATEGORY_NOT_NULL_VIOLATION],
    [check_violation       => CATEGORY_CHECK_VIOLATION],
    [deadlock              => CATEGORY_DEADLOCK],
    [serialization_failure => CATEGORY_SERIALIZATION_FAILURE],
    [connection_lost       => CATEGORY_CONNECTION_LOST],
    [lock_timeout          => CATEGORY_LOCK_TIMEOUT],
    [unknown               => CATEGORY_UNKNOWN],
);

subtest category_construction => sub {
    for my $item (@categories) {
        my ($category, $constant) = @$item;
        is($constant, $category, "$category constant has the canonical value");

        my $from_category = DBIx::QuickORM::Exception::DB->new(
            message  => 'failure',
            category => $constant,
        );
        is($from_category->category, $category, "$category constructs through category");

        my $from_selector = DBIx::QuickORM::Exception::DB->new(
            message   => 'failure',
            $category => 1,
        );
        is($from_selector->category, $category, "$category constructs through its selector");

        my $predicate = "is_$category";
        ok($from_selector->$predicate, "$category predicate is true");
    }

    my $unknown = DBIx::QuickORM::Exception::DB->new(message => 'failure');
    ok($unknown->is_unknown,    'category defaults to unknown');
    ok(!$unknown->is_transient, 'unknown is not transient');
};

subtest transient_categories => sub {
    my %transient = map { $_ => 1 } qw/deadlock serialization_failure connection_lost lock_timeout/;
    for my $item (@categories) {
        my ($category) = @$item;
        my $error = DBIx::QuickORM::Exception::DB->new(message => 'failure', category => $category);
        is($error->is_transient, $transient{$category} ? T() : F(), "$category transient status");
    }
};

subtest construction_validation => sub {
    ok(
        !Local::NoDefaultExceptionExports->can('CATEGORY_UNIQUE_VIOLATION'),
        'database category constants are not exported by default',
    );

    like(
        dies { DBIx::QuickORM::Exception::DB->new(message => 'x', deadlock => 1, lock_timeout => 1) },
        qr/Multiple category selectors are true: deadlock, lock_timeout/,
        'multiple true selectors are rejected and named',
    );
    like(
        dies { DBIx::QuickORM::Exception::DB->new(message => 'x', category => 'deadlock', deadlock => 1) },
        qr/Cannot combine 'category'/,
        'category and a true selector are rejected even when they agree',
    );
    is(
        DBIx::QuickORM::Exception::DB->new(message => 'x', category => 'deadlock', lock_timeout => 0)->category,
        'deadlock',
        'falsy selectors are ignored',
    );
    like(
        dies { DBIx::QuickORM::Exception::DB->new(message => 'x', category => 'bogus') },
        qr/Unknown database exception category 'bogus'/,
        'unknown category values are rejected',
    );
    like(
        dies { DBIx::QuickORM::Exception::DB->new(message => 'x', uniq_violation => 1) },
        qr/Unknown exception field.*uniq_violation/,
        'unknown constructor fields are rejected',
    );
    like(dies { DBIx::QuickORM::Exception->new }, qr/'message' is a required/, 'message is required');
    like(
        dies { DBIx::QuickORM::Exception->new(message => 'x', retry_count => -1) },
        qr/non-negative integer/,
        'negative retry counts are rejected',
    );

    my $immutable = DBIx::QuickORM::Exception::DB->new(message => 'immutable', unique_violation => 1);
    for my $field (qw/message location retry_count context category sqlstate dberr operation dbi_method statement source_name/) {
        ok(!$immutable->can("set_$field"), "$field has no public mutation method");
    }
};

subtest stringification_and_enrichment => sub {
    for my $message ('', '0') {
        my $truthy = DBIx::QuickORM::Exception->new(message => $message);
        ok($truthy, "exception with '$message' message is true in boolean context");
        is("$truthy", $message, "exception with '$message' message still stringifies exactly");
    }

    my $error = DBIx::QuickORM::Exception::DB->new(
        message  => "database is locked at Example.pm line 42.\n",
        deadlock => 1,
    );
    is($error->message,  'database is locked',                          'message excludes the source location');
    is($error->location, " at Example.pm line 42.\n",                   'location is retained separately');
    is("$error",         "database is locked at Example.pm line 42.\n", 'plain stringification preserves the original text');

    my $address = refaddr($error);
    my $alias   = $error;
    $error->_add_retry_context(
        retry_count => 2,
        context     => 'auto_retry exhausted after 3 attempts (2 retries)',
    );
    $error->_add_retry_context(
        retry_count => 1,
        context     => 'outer auto_retry stopped after 2 attempts (1 retry)',
    );

    is(refaddr($alias),     $address, 'retry enrichment preserves reference identity');
    is($alias->retry_count, 3,        'aliases observe accumulated actual retry count');
    is(
        $alias->context,
        "auto_retry exhausted after 3 attempts (2 retries)\nouter auto_retry stopped after 2 attempts (1 retry)",
        'context appends in propagation order',
    );
    like("$alias", qr/Retry context: auto_retry exhausted.*Retry context: outer/s, 'stringification includes every context entry');
};

subtest aggregate_errors => sub {
    my $body     = DBIx::QuickORM::Exception::DB->new(message => 'body failed', unique_violation => 1);
    my $rollback = DBIx::QuickORM::Exception::DB->new(
        message         => 'rollback failed',
        connection_lost => 1,
        operation       => 'rollback',
    );
    my $aggregate = DBIx::QuickORM::Exception::Aggregate->new(
        primary   => $rollback,
        errors    => [$body, $rollback],
        outcome   => 'unknown',
        operation => 'rollback',
    );

    ok(!$aggregate->isa('DBIx::QuickORM::Exception::DB'), 'aggregate is not a database exception');
    ok(!$aggregate->is_transient,                         'aggregate is not transient');
    ref_is($aggregate->primary, $rollback, 'primary retains exact identity');
    is(
        [map { refaddr($_) } @{$aggregate->errors}],
        [refaddr($body), refaddr($rollback)],
        'errors retain exact values in chronological order',
    );
    like("$aggregate", qr/1\. body failed.*2\. rollback failed \[primary\]/s, 'aggregate string identifies its primary');

    my $duplicate = DBIx::QuickORM::Exception::Aggregate->new(
        primary => 'db down',
        errors  => ['db down', 'db down'],
    );
    my $duplicate_string = "$duplicate";
    is(scalar(() = $duplicate_string =~ m/\[primary\]/g), 1, 'a duplicate scalar error gets one primary marker');
    like($duplicate_string, qr/1\. db down \[primary\]\n  2\. db down\z/, 'the first matching scalar error is marked primary');

    my $located = DBIx::QuickORM::Exception::Aggregate->new(
        message => "Aggregate failed at Aggregate.pm line 12.\n",
        primary => $rollback,
        errors  => [$body, $rollback],
    );
    is($located->location, " at Aggregate.pm line 12.\n", 'aggregate retains a message location separately');
    like("$located", qr/\Q at Aggregate.pm line 12.\E/, 'aggregate stringification includes its location');

    my $copy = $aggregate->errors;
    pop @$copy;
    is(scalar @{$aggregate->errors}, 2, 'errors accessor returns a shallow copy');

    like(
        dies { DBIx::QuickORM::Exception::Aggregate->new(primary => $body, errors => [$body]) },
        qr/at least two errors/,
        'one-error aggregates are rejected',
    );
    like(
        dies { DBIx::QuickORM::Exception::Aggregate->new(primary => 'other', errors => ['one', 'two']) },
        qr/primary.*present/,
        'primary must be one of the errors',
    );
    like(
        dies { DBIx::QuickORM::Exception::Aggregate->new(primary => 'one', errors => ['one', 'two'], outcome => 'lost') },
        qr/Invalid aggregate outcome 'lost'/,
        'aggregate outcomes are validated',
    );
};

done_testing;
