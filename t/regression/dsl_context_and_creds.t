# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBIx::QuickORM;

# Two DSL defects:
#
#   * creds() rejected falsey credentials by truthiness, so a user literally
#     named '0' or an empty password reported a missing key.
#   * autoskip() and creds() validated their arguments before asserting they
#     were used inside the right builder block, so misuse outside the block
#     reported the wrong diagnostic.

subtest falsey_credentials => sub {
    db falsey_creds => sub {
        dialect 'PostgreSQL';
        creds sub {
            return {
                user   => '0',
                pass   => '',
                socket => 'socketname',
            };
        };
    };

    like(
        db('falsey_creds'),
        {
            user   => '0',
            pass   => '',
            socket => 'socketname',
        },
        "a '0' user and an empty password survive creds()",
    );
};

subtest context_before_argument_validation => sub {
    like(
        dies { creds('not a coderef') },
        qr/can only be used inside one of the following builders/,
        "creds() reports the wrong-context error before rejecting its argument",
    );

    like(
        dies { autoskip(nonsense => 'x') },
        qr/can only be used inside one of the following builders/,
        "autoskip() reports the wrong-context error before rejecting its type",
    );

    like(
        dies { autoskip(table => 'a', 'b', 'c') },
        qr/can only be used inside one of the following builders/,
        "autoskip() reports the wrong-context error before counting arguments",
    );
};

done_testing;
