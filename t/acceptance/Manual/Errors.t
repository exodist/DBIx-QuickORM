# Test origin: AI
use Test2::V0;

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

# Acceptance contract: DBIx::QuickORM::Manual::Errors / DATABASE EXCEPTIONS
subtest 'documented database exception categories' => sub {
    my @categories = (
        [unique_violation      => CATEGORY_UNIQUE_VIOLATION,      0],
        [foreign_key_violation => CATEGORY_FOREIGN_KEY_VIOLATION, 0],
        [not_null_violation    => CATEGORY_NOT_NULL_VIOLATION,    0],
        [check_violation       => CATEGORY_CHECK_VIOLATION,       0],
        [deadlock              => CATEGORY_DEADLOCK,              1],
        [serialization_failure => CATEGORY_SERIALIZATION_FAILURE, 1],
        [connection_lost       => CATEGORY_CONNECTION_LOST,       1],
        [lock_timeout          => CATEGORY_LOCK_TIMEOUT,          1],
        [unknown               => CATEGORY_UNKNOWN,               0],
    );

    for my $item (@categories) {
        my ($name, $constant, $transient) = @$item;
        my $error = DBIx::QuickORM::Exception::DB->new(
            message  => "$name failure",
            category => $constant,
        );

        is($error->category, $name, "$name has its portable lower-case category");
        my $predicate = "is_$name";
        ok($error->$predicate, "$name has its documented predicate");
        is($error->is_transient, $transient ? T() : F(), "$name has its documented transient classification");
    }
};

my $error = DBIx::QuickORM::Exception::DB->new(
    message   => 'Lock wait expired',
    category  => CATEGORY_LOCK_TIMEOUT,
    sqlstate  => '40001',
    operation => 'execute',
);

isa_ok($error, ['DBIx::QuickORM::Exception::DB']);

# Acceptance contract: DBIx::QuickORM::Manual::Errors / ERROR METADATA
is($error->sqlstate,    '40001',   'SQLSTATE metadata is retained');
is($error->operation,   'execute', 'the stable operation name is retained');
is($error->retry_count, 0,         'retry count starts at zero');

like(
    dies { DBIx::QuickORM::Exception::DB->new(message => 'invalid', not_a_field => 1) },
    qr/Unknown exception field.*not_a_field/,
    'an unknown constructor field is rejected',
);

# Acceptance contract: DBIx::QuickORM::Manual::Errors / DATABASE EXCEPTIONS / selector construction
subtest 'category selector construction and conflicts' => sub {
    my $selected = DBIx::QuickORM::Exception::DB->new(
        message      => 'selected',
        lock_timeout => 1,
    );
    is($selected->category, 'lock_timeout', 'one true category selector selects its category');

    like(
        dies {
            DBIx::QuickORM::Exception::DB->new(
                message      => 'ambiguous',
                lock_timeout => 1,
                deadlock     => 1,
            );
        },
        qr/Multiple category selectors are true:.*deadlock.*lock_timeout|Multiple category selectors are true:.*lock_timeout.*deadlock/,
        'several true category selectors are rejected',
    );
    like(
        dies {
            DBIx::QuickORM::Exception::DB->new(
                message      => 'conflicting',
                category     => 'unknown',
                lock_timeout => 1,
            );
        },
        qr/Cannot combine 'category' with a true category selector/,
        'category cannot be combined with a true selector',
    );
    like(
        dies { DBIx::QuickORM::Exception::DB->new(message => 'invalid', category => 'not_a_category') },
        qr/Unknown database exception category 'not_a_category'/,
        'an unknown category is rejected',
    );
};

done_testing;
