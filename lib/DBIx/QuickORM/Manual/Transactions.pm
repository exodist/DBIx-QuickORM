package DBIx::QuickORM::Manual::Transactions;
use strict;
use warnings;

our $VERSION = '0.000029';

1;

__END__

=head1 NAME

DBIx::QuickORM::Manual::Transactions - A guide to transactions in
L<DBIx::QuickORM>.

=head1 DESCRIPTION

This guide covers transaction boundaries, nested behavior, Row state,
callbacks, manual control, and safe retries.

Transactions are controlled through the connection
(L<DBIx::QuickORM::Connection>). Each transaction or savepoint is represented
by a L<DBIx::QuickORM::Connection::Transaction> object.

This is part of the L<DBIx::QuickORM> documentation; see
L<DBIx::QuickORM::Manual> for the documentation hub.

=head1 BASIC TRANSACTIONS

The simplest way to run a transaction is to pass an action callback to
C<txn()> on the connection:

    $con->txn(sub {
        my $txn = shift;
        $foo->update(...);
        $bar->insert(...);
    });

If the callback returns normally the transaction is committed. If it throws an
exception, the transaction is rolled back and the exception propagates.
When that is the only failure, the exact thrown value propagates unchanged.
Independent rollback or callback failures are preserved with it as a
L<DBIx::QuickORM::Exception::Aggregate>.

C<transaction()> is a full alias for C<txn()>; use whichever reads better.

C<txn()> always returns a L<DBIx::QuickORM::Connection::Transaction> object.
When you pass an action callback the returned object is already complete, so
you can inspect its outcome (see L</"THE TRANSACTION OBJECT"> below).

=head2 MANUAL CONTROL FROM INSIDE THE CALLBACK

The callback receives the transaction object as its only argument. You can end
the transaction early by calling C<commit> or C<rollback> on it; either one
breaks out of the action callback:

    $con->txn(sub {
        my $txn = shift;
        ...
        $txn->rollback if $should_abort;     # exits the callback, rolls back
        ...
        $txn->commit("looks good");          # exits the callback, commits
    });

C<abort> is an alias for C<rollback>. Both C<commit> and C<rollback> accept an
optional reason string.

=head1 NESTED TRANSACTIONS

Calls to C<txn()> may be nested. The outermost call starts a real database
transaction. A nested call uses a savepoint when the dialect supports one.
Committing a savepoint publishes its Row state to the parent; rolling it back
discards that state without disturbing the outer transaction.

    $con->txn(sub {            # real transaction
        $foo->insert(...);

        $con->txn(sub {        # savepoint
            $bar->insert(...);
            # rolling this back undoes only $bar's insert
        });

        $baz->insert(...);
    });                        # commit happens here

Use C<boundary> to inspect C<root>, C<savepoint>, or C<joined> behavior.
C<is_savepoint> is true only for a real savepoint.

Some database engines cannot create savepoints. A dialect may reject nesting,
or may report C<joined> behavior. A joined child shares its parent's database
transaction while keeping independent Row state. A child failure before any
database work can be discarded safely. A failure after database work makes the
root rollback-only because the child work cannot be undone independently.

=head1 CALLBACKS

Callbacks fall into local and durable groups. All callbacks run in FIFO order
and receive a L<DBIx::QuickORM::Connection::Transaction> object.

=head2 LOCAL CALLBACKS

Local callbacks run after that boundary has a confirmed outcome and its Row
state has been merged or discarded.

=over 4

=item on_success

Runs only if the transaction commits.

=item on_failure

Runs only if the transaction is rolled back.

=item on_completion

Runs when the transaction finishes, regardless of outcome.

=back

Pass them as parameters to C<txn()>:

    $con->txn(
        on_success    => sub { my $txn = shift; ... },
        on_failure    => sub { my $txn = shift; ... },
        on_completion => sub { my $txn = shift; ... },
        action        => sub { my $txn = shift; ... },
    );

The transaction object provides C<on_success>, C<on_failure>, and
C<on_completion> methods. The older C<add_success_callback>,
C<add_fail_callback>, and C<add_completion_callback> names are aliases for
those local queues.

=head2 DURABLE CALLBACKS

Durable callbacks wait for the root database outcome:

    $con->txn(
        after_commit     => sub { my $root = shift; ... },
        after_rollback   => sub { my $root = shift; ... },
        after_completion => sub { my $root = shift; ... },
        action           => sub { ... },
    );

A successful child promotes its durable queues to its parent. A rolled-back or
unknown child discards them. At the root, C<after_commit> or
C<after_rollback> runs after the confirmed outcome, followed by
C<after_completion>. The transaction object offers methods with the same
names.

=head1 LONG-LIVED TRANSACTIONS

If you need a transaction that is not bound to a single callback, call C<txn()>
without an action. It returns a live L<DBIx::QuickORM::Connection::Transaction>
object that you control by hand:

    my $txn = $con->txn();
    ...
    $txn->commit;    # or $txn->rollback;

Transactions must close in last-in, first-out order. Attempting to resolve an
outer transaction while a child is active croaks. If a live transaction object
falls out of scope, cleanup attempts rollback and warns. If an abandoned outer
facade cannot close because a child remains active, the root becomes
rollback-only.

=head1 THE TRANSACTION OBJECT

A L<DBIx::QuickORM::Connection::Transaction> exposes its state:

=over 4

=item $txn->state

Returns C<active>, C<committed>, C<rolled_back>, or C<unknown>.

=item $txn->committed

=item $txn->rolled_back

Each returns true only for its named outcome. Both return undef while active
and false for other completed outcomes.

=item $txn->unknown

True when the database outcome could not be confirmed. Unknown Row state is
never merged.

=item $txn->exception

The exception that forced a rollback, if any. Set when the transaction body
threw or the object fell out of scope; undef for a normal commit or an explicit
C<rollback>.

=item $txn->errors

Arrayref of exact error values captured from the body, database boundary,
recovery, and callbacks in chronological order, or undef when none occurred.

=item $txn->is_savepoint

True when this transaction is a savepoint (i.e. it was nested inside another
transaction).

=item $txn->result

Undef while active or unknown; C<1> after commit and C<0> after rollback.

=back

See L<DBIx::QuickORM::Connection::Transaction> for the full interface.

=head1 ERROR PROPAGATION

A transaction with one failure rethrows that exact value. If finalization also
encounters an independent boundary, recovery, or callback failure, QuickORM
throws a L<DBIx::QuickORM::Exception::Aggregate>. Its C<errors> list preserves
the exact values in chronological order, while C<primary> identifies the error
most responsible for the unresolved requested operation.

C<< $txn->exception >> remains the original action error that forced rollback,
even when the final propagated value is an aggregate. This distinction lets
retry policy inspect the action failure while transaction provenance decides
whether replay is safe. See L<DBIx::QuickORM::Manual::Errors> for classified
database exceptions and aggregates.

=head1 INSPECTING THE CURRENT TRANSACTION

The connection can tell you whether a transaction is active:

=over 4

=item $con->in_txn

Returns true if any transaction is active. If the transaction is managed by
L<DBIx::QuickORM> the transaction object is returned; if a transaction is open
but not managed by the ORM, a plain true value is returned instead.
C<in_transaction> is an alias.

=item $con->current_txn

Returns the current L<DBIx::QuickORM::Connection::Transaction>, or undef if
none is active. Note that this returns undef for transactions not managed by
the ORM, so do not use it as a generic "am I in a transaction" check; use
C<in_txn> for that. C<current_transaction> is an alias.

=back

=head1 AUTOMATIC RETRY

C<auto_retry> runs a callback the caller knows is replay-safe. Its default
policy retries native deadlock, serialization-failure, and lock-timeout
exceptions. Connection loss requires an explicit C<retry_if> because the failed
operation may already have completed.

    my $result = $con->auto_retry(sub { ... });
    my $result = $con->auto_retry($count, sub { ... });
    my $result = $con->auto_retry(
        {count => 3, retry_if => sub { my $error = shift; ... }},
        sub { ... },
    );

C<auto_retry_txn> starts a fresh managed transaction for each attempt. The
default policy accepts any native transient database exception, but only when
the original action failed and the transaction controller proves that the
complete boundary rolled back without an additional error. Commit, rollback,
callback, joined-boundary, external-alignment, and unknown outcome failures are
not replayed.

    $con->auto_retry_txn(sub { my $txn = shift; ... });
    $con->auto_retry_txn(\%params, sub { my $txn = shift; ... });
    $con->auto_retry_txn(%params, action => sub { my $txn = shift; ... });

Use C<< count => $NUM >> to set the maximum number of retries (default C<1>).
C<< count => 0 >> means one attempt. C<retry_if> replaces the category policy,
but cannot override unsafe transaction provenance. Other parameters are passed
through to C<txn()>.

Neither helper can be used inside an open transaction. On final failure the
exact propagated value is rethrown. A native QuickORM exception is enriched in
place with the actual retry count and append-only context; any other reference
to the exception observes that enrichment. See
L<DBIx::QuickORM::Manual::Errors> for the complete error and retry contract.

=head1 TRANSACTIONS AND ROW STATE

One Row facade may be used before, during, and after a transaction. Each
transaction boundary has a separate Row scope containing raw observations,
pending proposals, and inflated values.

The first ordinary use of a pre-existing Row in a root transaction queries the
database. This prevents the transaction from trusting an observation made
before it began. A savepoint or joined child copies the nearest safe ancestor
state. A successful child replaces corresponding parent state exactly after
the database boundary succeeds. Rollback and unknown outcomes discard child
state.

A Row with pending changes outside a transaction remains usable for local
inspection. Using it in a new root transaction fetches current database state
and gives the child an independent copy of the pending proposal. Changes to
that child copy do not alter the parent proposal unless the transaction
commits.
See L<DBIx::QuickORM::Row> and L<DBIx::QuickORM::Manual::Caching>.

=head1 TRANSACTIONS AND ASYNC QUERIES

You cannot start or close a transaction while a primary-connection async query
is active. Aside and forked queries do not block transactions. They are born in
the base Row scope, so their results remain base observations even if consumed
while a transaction is active.

Every statement and iterator retains its birth scope weakly. Its results are
materialized into that scope, not whichever scope happens to be current later.
Consumption croaks if the birth scope has closed or its connection epoch has
ended. This also makes a synchronous iterator created before a transaction safe
to carry into that transaction.

Once an active root becomes rollback-only, all result consumption croaks,
including consumption from base-born aside, forked, and carried iterators. Roll
back the root before consuming more results. The base scope survives a normal
rollback, so its streams can then resume.

See L<DBIx::QuickORM::Manual::Async> for query execution modes.

=head1 EXTERNAL TRANSACTION CONTROL

Do not issue C<begin_work>, C<commit>, C<rollback>, or savepoint control through
the raw DBI handle. If the database transaction state differs from the managed
stack, DBIx::QuickORM rejects new managed boundaries and database operations.
Existing Row data that is already local may still be inspected, but a fetch,
refresh, write, or iterator materialization is rejected until alignment is
restored. If external control changes a managed transaction, the managed root
becomes rollback-only.

=head1 UNCERTAIN DATABASE OUTCOMES

Row state is merged only after the database confirms success. If commit or
rollback cannot be classified, the boundary becomes C<unknown> and its child
state is discarded. An unknown nested boundary dooms the root. An unknown root
also quarantines the connection epoch so old Rows and iterators cannot be
treated as authoritative after reconnect.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM::Manual>

The documentation hub.

=item L<DBIx::QuickORM::Connection>

The connection object, where transactions are controlled.

=item L<DBIx::QuickORM::Connection::Transaction>

The transaction / savepoint object.

=item L<DBIx::QuickORM::Manual::Errors>

Classified database exceptions, aggregates, and retry policy.

=item L<DBIx::QuickORM::Manual::Async>

Asynchronous, aside, and forked queries and how they interact with
transactions.

=item L<DBIx::QuickORM::Row>

The row object, including transaction-aware row state - pending changes staged
against the current transaction or savepoint that unwind when it rolls back.

=back

=head1 SOURCE

The source code repository for DBIx-QuickORM can be found at
L<https://github.com/exodist/DBIx-QuickORM/>.

=head1 MAINTAINERS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 AUTHORS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 COPYRIGHT

Copyright Chad Granum E<lt>exodist7@gmail.comE<gt>.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

See L<https://dev.perl.org/licenses/>

=cut
