# Test origin: AI
use Test2::V0;
use File::Temp qw/tempdir/;
use POSIX ();
use DBI   ();

# Regressions for the master-bugfix wave: one subtest per bugfix commit.

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

my $dir          = tempdir(CLEANUP => 1);
my $file_counter = 0;

sub fresh_con {
    $file_counter++;
    my $dsn = "dbi:SQLite:dbname=$dir/db_${file_counter}.sqlite";
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE users (id INTEGER PRIMARY KEY, email TEXT NOT NULL UNIQUE)');
    $dbh->disconnect;
    return DBIx::QuickORM->quick(credentials => {dsn => $dsn, attrs => {PrintError => 0}});
}

subtest retry_count_validation => sub {
    my $con = fresh_con;

    my $attempts = 0;
    my $err      = dies {
        $con->auto_retry(0, sub { $attempts++; die "always fails\n" });
    };
    is($attempts, 1,                'count 0 means a single attempt with no retries');
    is($err,      "always fails\n", 'count 0 rethrows the original failure unchanged');

    for my $bad (-1, 'banana', 1.5) {
        my $ran = 0;
        my $err = dies {
            $con->auto_retry($bad, sub { $ran++ })
        };
        like($err, qr/'count' must be a non-negative integer/, "count '$bad' croaks");
        is($ran, 0, "the callback never ran for count '$bad'");
    }

    my $txn_ran = 0;
    my $txn_err = dies {
        $con->auto_retry_txn(count => -2, action => sub { $txn_ran++ })
    };
    like($txn_err, qr/'count' must be a non-negative integer/, 'auto_retry_txn validates count the same way');
    is($txn_ran, 0, 'the txn action never ran for an invalid count');

    # Positional forms: an invalid count of any spelling must croak, not be
    # silently reinterpreted as flat txn parameters (which dropped the action
    # and left an open transaction behind).
    for my $bad (-1, 1.5, 'banana', []) {
        my $label = ref($bad) || $bad;
        my $ran   = 0;
        my $err   = dies {
            $con->auto_retry_txn($bad, sub { $ran++ })
        };
        like($err, qr/'count' must be a non-negative integer/, "positional (\$count, \\&cb) croaks for '$label'");
        is($ran, 0, "the action never ran for positional count '$label'");
        ok(!$con->in_txn, "no transaction was left open for positional count '$label'");

        $ran = 0;
        $err = dies {
            $con->auto_retry_txn($bad, {action => sub { $ran++ }})
        };
        like($err, qr/'count' must be a non-negative integer/, "positional (\$count, \\%params) croaks for '$label'");
        is($ran, 0, "the action never ran for hashref-form count '$label'");
        ok(!$con->in_txn, "no transaction was left open for hashref-form count '$label'");
    }

    # The required-action invariant: any argument shape that does not resolve
    # to an action coderef croaks instead of degrading into txn()'s manual
    # form (which would return a live transaction and never run anything). A
    # non-'action' scalar paired with a lone coderef is a positional-count
    # attempt and croaks in the count normalizer instead.
    for my $case (
        [[force => sub { }],                  qr/'count' must be a non-negative integer/, 'a non-action scalar paired with a coderef'],
        [[5, {}],                             qr/requires an 'action' coderef/,           'a valid count with an actionless params hashref'],
        [[on_success => sub { }, count => 1], qr/requires an 'action' coderef/,           'flat params with hooks but no action'],
        )
    {
        my ($args, $want, $desc) = @$case;
        my $err = dies { $con->auto_retry_txn(@$args) };
        like($err, $want, "$desc croaks");
        ok(!$con->in_txn, "no transaction was left open when $desc");
    }

    $attempts = 0;
    my $err3;
    my $warnings = warnings {
        $err3 = dies {
            $con->auto_retry({count => 2, retry_if => sub { 1 }}, sub { $attempts++; die "always fails\n" })
        };
    };
    is($attempts,          3,                'count 2 still allows two retries (three attempts)');
    is($err3,              "always fails\n", 'retry exhaustion rethrows the original failure unchanged');
    is(scalar(@$warnings), 2,                'each requested retry emits one warning');
    like($warnings, [map { qr/auto_retry will retry with attempt $_ of 3.*always fails/s } 2, 3], 'retry warnings identify each attempt and its failure');
};

subtest retry_recovery_ping_is_throw_safe => sub {
    my $con = fresh_con;

    # Make the current handle's ping throw (drivers may report a dead handle
    # by throwing rather than returning false). The retry loop must treat that
    # as a failed ping and reconnect, not let the ping exception replace the
    # original error.
    $con->dbh->{Callbacks}{ping} = sub { die "ping exploded\n" };

    my ($out, $warnings);
    my $attempts = 0;
    $warnings = warnings {
        $out = $con->auto_retry(
            {count => 1, retry_if => sub { 1 }},
            sub {
                $attempts++;
                die "transient failure\n" if $attempts == 1;
                return $con->dbh->selectrow_array('SELECT 42');
            },
        );
    };

    is($attempts,          2,  'the failure was retried despite the throwing ping');
    is($out,               42, 'the retry succeeded on the reconnected handle');
    is(scalar(@$warnings), 2,  'the failed health check and requested retry each emit one warning');
    like($warnings->[0], qr/Connection ping failed while preparing a retry.*ping exploded/s, 'the health-check warning preserves the ping failure');
    like($warnings->[1], qr/auto_retry will retry with attempt 2 of 2.*transient failure/s,  'the retry warning identifies the next attempt and original failure');
};

subtest invalidate_preserves_falsy_reason => sub {
    my $con = fresh_con;
    my $row = $con->insert(users => {id => 1, email => 'zero@x.com'});

    $row->invalidate(0);

    my $err = dies { $row->field('email') };
    like($err, qr/\(Reason: 0\)/, 'an explicit reason of 0 survives to the invalid-row error');
    unlike($err, qr/line \d+\)/, 'the caller-location default did not overwrite the explicit reason');

    # The row validity predicates are real booleans, independent of the
    # reason's truthiness: a row invalidated with reason 0 must not read as
    # valid.
    is($row->is_valid,   0, 'a reason-0 row is not valid');
    is($row->is_invalid, 1, 'a reason-0 row reports is_invalid true');
};

subtest handle_fields_copy_from_source_memo => sub {
    my $con    = fresh_con;
    my $source = $con->source('users');

    my $memo_before = [@{$source->fields_to_fetch}];

    my $h1 = $con->handle('users');
    $h1->count;    # force init

    # Mutate the array the handle exposes; the source memo must not change.
    push @{$h1->fields} => 'corrupted';

    is([@{$source->fields_to_fetch}], $memo_before, 'the source fields_to_fetch memo is unchanged');

    my $h2 = $con->handle('users');
    is([grep { $_ eq 'corrupted' } @{$h2->fields // $source->fields_to_fetch}], [], 'a fresh handle does not see the mutation');
    ok(lives { $h2->count }, 'fresh default handles still work');
};

subtest dbh_enforces_fork_contract => sub {
    my $con = fresh_con;
    $con->dbh;    # live handle pre-fork

    pipe(my $rh, my $wh) or die "pipe failed: $!";
    my $pid = fork // die "fork failed: $!";

    unless ($pid) {
        close($rh);
        my $err = do {
            local $@;
            eval { $con->dbh; 1 } ? '' : $@;
        };
        print $wh ($err =~ /Connections cannot be used across multiple processes/ ? "CROAKED\n" : "GOT: $err\n");
        close($wh);
        POSIX::_exit(0);
    }

    close($wh);
    chomp(my $result = <$rh> // '');
    close($rh);
    waitpid($pid, 0);

    is($result, 'CROAKED', 'a forked child cannot check out the inherited handle via dbh()');
    ok(lives { $con->dbh->ping }, 'the parent handle is unaffected');
};

done_testing;
