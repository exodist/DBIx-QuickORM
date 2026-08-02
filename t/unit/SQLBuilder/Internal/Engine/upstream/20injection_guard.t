# Test origin: human
# Derived from the SQL::Abstract 2.000001 test suite; mechanically renamed on 2026-07-22.
# Original authorship and license terms are preserved by the distribution.
use lib q{t/lib};
use strict;
use warnings;
use Test2::V0;
use Test::Exception;
use DBIx::QuickORM::SQLBuilder::Internal::Engine::Test import => ['is_same_sql_bind'];
use DBIx::QuickORM::SQLBuilder::Internal::Engine;

my $sqla   = DBIx::QuickORM::SQLBuilder::Internal::Engine->new;
my $sqla_q = DBIx::QuickORM::SQLBuilder::Internal::Engine->new(quote_char => '"');

throws_ok(
    sub {
        $sqla->select(
            'foo',
            ['bar'],
            {'bobby; tables' => 'bar'},
        );
    },
    qr/Possible SQL injection attempt/,
    'Injection thwarted on unquoted column'
);

my ($sql, @bind) = $sqla_q->select(
    'foo',
    ['bar'],
    {'bobby; tables' => 'bar'},
);

is_same_sql_bind(
    $sql, \@bind,
    'SELECT "bar" FROM "foo" WHERE ( "bobby; tables" = ? )',
    ['bar'],
    'Correct sql with quotes on'
);

for ($sqla, $sqla_q) {

    throws_ok(
        sub {
            $_->select(
                'foo',
                ['bar'],
                {x => {'bobby; tables' => 'y'}},
            );
        },
        qr/Possible SQL injection attempt/,
        'Injection thwarted on top level op'
    );

    throws_ok(
        sub {
            $_->select(
                'foo',
                ['bar'],
                {x => {'<' => {"-go\ndo some harm" => 'y'}}},
            );
        },
        qr/Possible SQL injection attempt/,
        'Injection thwarted on chained functions'
    );
}

done_testing;
