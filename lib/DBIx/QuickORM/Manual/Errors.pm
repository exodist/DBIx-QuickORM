package DBIx::QuickORM::Manual::Errors;
use strict;
use warnings;

our $VERSION = '0.000029';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Manual::Errors - Classified database errors and retry policy.

=head1 DESCRIPTION

QuickORM turns failures from its known database-operation boundaries into
portable exception values. This guide covers catching those values, the
classification vocabulary, multi-error propagation, explicit DBI calls, and
automatic retry.

This is part of the L<DBIx::QuickORM> documentation; see
L<DBIx::QuickORM::Manual> for the documentation hub.

=head1 SYNOPSIS

    use Scalar::Util qw/blessed/;

    my $ok = eval {
        $users->insert({email => $email});
        1;
    };
    my $error = $@;

    unless ($ok) {
        return existing_user()
            if blessed($error)
            && $error->isa('DBIx::QuickORM::Exception::DB')
            && $error->is_unique_violation;

        die $error;
    }

=head1 DATABASE EXCEPTIONS

Every classified database failure is a
L<DBIx::QuickORM::Exception::DB>. One class covers all database engines and
categories. Inspect it with C<isa> and the category predicates rather than
matching driver messages:

=over 4

=item is_unique_violation

=item is_foreign_key_violation

=item is_not_null_violation

=item is_check_violation

=item is_deadlock

=item is_serialization_failure

=item is_connection_lost

=item is_lock_timeout

=item is_unknown

=back

C<is_transient> is true for deadlock, serialization failure, connection loss,
and lock timeout. It describes the failure; it does not by itself prove that a
transaction or arbitrary callback is safe to replay.

The C<category> accessor returns the corresponding lower-case category string.
Optional C<CATEGORY_*> constants are available for direct construction and
comparison:

    use DBIx::QuickORM::Exception::DB qw/CATEGORY_LOCK_TIMEOUT/;

    my $error = DBIx::QuickORM::Exception::DB->new(
        message  => 'Lock wait expired',
        category => CATEGORY_LOCK_TIMEOUT,
    );

Construction may instead use one true category selector, such as
C<< lock_timeout => 1 >>. Supplying several true selectors, combining a true
selector with C<category>, or naming an unknown field or category croaks.

=head1 ERROR METADATA

A database exception records the driver message and portable C<category>. When
available it also records C<sqlstate>, native C<dberr>, the stable QuickORM
C<operation>, C<dbi_method>, SQL C<statement>, and ORM C<source_name>.

Bind values are never retained. Driver messages and literal SQL statements can
still contain sensitive data, so exception objects are not inherently safe to
log or expose.

L<DBIx::QuickORM::Exception> supplies C<message>, C<location>, C<retry_count>,
and C<context>. Stringification includes the original message and location,
then any retry context.

=head1 CLASSIFICATION BOUNDARIES

QuickORM classifies plain driver failures from runtime prepare, execute, and
fetch operations; async and aside completion or cancellation; managed
transaction and savepoint control; and C<dbh_call>. A forked query transports a
native database exception back to the parent with scalar metadata intact.

SQL executed directly through C<< $connection->dbh >> is deliberately raw and
is not promoted. Connection establishment and schema introspection are also not
part of the promised classification surface. SQL construction, type
conversion, row inflation, validation, and user callbacks remain outside
database boundaries. A reference exception thrown inside a boundary is
re-thrown unchanged.

=head1 EXACT DBI CALLS

C<dbh_call> invokes exactly one method on the primary DBI handle while retaining
QuickORM's process, async, transaction-alignment, and rollback-only guards:

    my $rows = $connection->dbh_call(
        do => 'UPDATE jobs SET ready = 1 WHERE queue = ?',
        undef,
        $queue,
    );

It preserves the caller's context and successful return values. Transaction
lifecycle methods and recognizable transaction-control SQL are rejected; use
C<txn> for those operations. A transaction facade offers the same method while
it is the active innermost transaction:

    $connection->txn(sub {
        my $txn = shift;
        $txn->dbh_call(do => $sql);
    });

Every accepted call counts as database work. A raw statement handle returned
by C<dbh_call> remains raw, so later methods on it are not promoted. QuickORM
cannot infer which cached Rows a raw write affects; explicitly invalidate those
Rows, identities, or sources before relying on managed observations. See
L<DBIx::QuickORM::Manual::Caching>.

=head1 MULTIPLE ERRORS

When one operation produces one error, QuickORM rethrows that exact value. When
transaction resolution or retry recovery produces independent additional
errors, it throws a L<DBIx::QuickORM::Exception::Aggregate>. The aggregate's
C<errors> accessor returns the exact values in chronological order; C<primary>
identifies the value most responsible for the unresolved requested operation.
C<outcome> and C<operation> provide transaction context when available.

An aggregate is not a database exception and is not transient by default.
Within a transaction, C<< $txn->errors >> exposes the same chronological error
values and C<< $txn->exception >> retains the original action error that forced
rollback. See L<DBIx::QuickORM::Manual::Transactions>.

=head1 AUTOMATIC RETRY

C<auto_retry> is for callbacks the caller knows are replay-safe. Its default
policy accepts native deadlock, serialization-failure, and lock-timeout
exceptions. Connection loss is excluded because the failed operation may
already have completed:

    my $value = $connection->auto_retry(sub { replay_safe_work() });
    my $value = $connection->auto_retry(
        {count => 3, retry_if => sub { my $error = shift; ... }},
        sub { replay_safe_work() },
    );

C<auto_retry_txn> starts a fresh managed transaction for every attempt. It
requires both an approved error and transaction-controller proof that the
action failed and the complete boundary rolled back without another error:

    my $txn = $connection->auto_retry_txn(
        count  => 3,
        action => sub {
            my $txn = shift;
            ...;
        },
    );

Commit, rollback, callback, joined-boundary, external-alignment, and unknown
outcome failures are never replayed. C<retry_if> replaces the default category
test, but cannot override this provenance gate. Neither retry helper may run
inside an existing transaction.

C<count> is the maximum number of retries, not attempts. It defaults to C<1>;
C<< count => 0 >> performs one attempt. On final failure the exact propagated
value is rethrown. A native QuickORM exception is enriched in place with the
actual C<retry_count> and append-only C<context>. Code holding another reference
to that exception observes the enrichment.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM::Exception>

The common native exception value.

=item L<DBIx::QuickORM::Exception::DB>

Database categories, metadata, constants, and predicates.

=item L<DBIx::QuickORM::Exception::Aggregate>

Structured propagation for independent errors.

=item L<DBIx::QuickORM::Manual::Transactions>

Transaction outcomes, propagation, and safe retry.

=item L<DBIx::QuickORM::Manual::Caching>

Invalidation after writes outside the managed query layer.

=back

=cut

1;

__END__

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
