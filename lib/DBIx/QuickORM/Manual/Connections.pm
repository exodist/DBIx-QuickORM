package DBIx::QuickORM::Manual::Connections;
use strict;
use warnings;

our $VERSION = '0.000029';

1;

__END__

=head1 NAME

DBIx::QuickORM::Manual::Connections - A guide to the connection lifecycle in
L<DBIx::QuickORM>.

=head1 DESCRIPTION

A L<DBIx::QuickORM::Connection> is the live link between your code and the
database: it holds the C<DBI> handle, a connection-local copy of the schema,
the transaction stack, and scoped Row identity and state. This guide covers how
you obtain a connection, how it is reconnected, why connections cannot cross a
C<fork>, and how the underlying database link is configured.

=head1 GETTING A CONNECTION

An L<DBIx::QuickORM::ORM> owns the primary connection to its database. You do
not construct a connection directly; you ask the ORM for one.

    my $con = $orm->connection;

C<connection> is a memoized singleton: it builds the connection on first use
and returns the B<same> object every time after that. There is no need to cache
the result yourself - call C<< $orm->connection >> wherever you need it and you
will get the one shared connection.

Most of the time you do not even need to call it explicitly. The ORM proxies
the common entry point for you:

    my $handle = $orm->handle('users');   # same as $orm->connection->handle('users')

If you want a brand new, independent connection instead of the shared one, call
C<connect>:

    my $con = $orm->connect;   # a fresh DBIx::QuickORM::Connection, not cached

It may override strict validation for that connection only:

    my $strict = $orm->connect(debug => 1);

The independent connection is not installed as the ORM's managed connection.
C<< $orm->disconnect >> and C<< $orm->reconnect >> therefore do not affect it.

The C<quick()> interface returns an already-connected
L<DBIx::QuickORM::Connection> directly, so you can start querying immediately
without building an ORM by hand - see L<DBIx::QuickORM::Manual::QuickStart>.

=head1 RECONNECTING

There are two distinct "reconnect" operations, and they behave differently.

=head2 Connection->reconnect (in-place)

    $con->reconnect;

This swaps out the underlying C<DBI> handle for a fresh one B<on the same
connection object>. The schema and C<$con> reference remain valid, but
reconnect starts a new Row epoch. Rows and unfinished iterators from the old
epoch cannot observe data through the new handle. Reconnect croaks while a
managed transaction is active. The Connection's C<debug> setting is fixed for
its lifetime and survives this in-place reconnect.

=head2 ORM->reconnect (drop and rebuild)

    my $con = $orm->reconnect;

This drops the ORM's cached connection entirely and builds a new one from
scratch, returning it. Any references you were holding to the previous connection now point
at the old, orphaned object, so re-fetch via C<< $orm->connection >>.

To drop the cached connection without immediately rebuilding it, use
C<< $orm->disconnect >>; the next call to C<< $orm->connection >> will build a
fresh one lazily.

In short: C<< $con->reconnect >> keeps the connection and schema but replaces
the database handle and Row epoch. C<< $orm->reconnect >> replaces the entire
connection.

=head1 STRICT VALIDATION

An ORM and each Connection expose a read-only C<debug> boolean. When true,
QuickORM performs additional invariant and extension-contract checks so
malformed producer output fails earlier. Valid work follows the same producer,
DBI, and database path; strict checking does not enable verbose Internal-engine
output, timing, lazy reads, or alternate implementations.

An explicit C<debug =E<gt> 0> or C<1> always wins. When omitted, the ORM
resolves the default once at construction: true only when C<AUTHOR_TESTING>
and C<TEST_ACTIVE> are true and C<AUTOMATED_TESTING> is false. This makes
ordinary applications and automated smoke machines default off while an
author's active strict test suite defaults on. Changing the environment later
does not change an existing ORM.

=head1 FORK SAFETY

A connection records the PID it was established under, and a C<DBI> handle
B<cannot> be shared across processes. After a C<fork> the child and parent would
otherwise stomp on the same socket. To prevent this, the connection checks the
PID before performing work and throws an exception if it is used from a process
other than the one that created it.

The fix in a forked child is to reconnect in place:

    my $pid = fork // die "fork failed: $!";
    if ($pid == 0) {
        # child
        $con->reconnect;   # gives the child its own dbh and Row epoch
        ...
        exit 0;
    }

C<< $con->reconnect >> marks the inherited handle C<InactiveDestroy> when it
belongs to another process (so the child does not tear down the parent's
socket), then opens a new handle owned by the child. Each process must do this
for itself before issuing queries.

If you want forked queries managed for you rather than forking by hand, see
L<DBIx::QuickORM::Manual::Async>.

=head1 AUTO-RETRY FOR TRANSIENT FAILURES

Some database conflicts are safe to repeat. C<auto_retry> runs a callback the
caller knows is replay-safe. Its default policy retries native deadlock,
serialization-failure, and lock-timeout exceptions; connection loss requires
an explicit policy because the failed operation may already have completed:

    my $result = $con->auto_retry(sub { ... });
    my $result = $con->auto_retry($count => sub { ... });

    my $result = $con->auto_retry(
        {count => 3, retry_if => sub { my $error = shift; ... }},
        sub { ... },
    );

C<auto_retry> cannot be used inside a transaction. For transactional work use
C<auto_retry_txn>, which starts a new transaction for each attempt and retries
only after a clean, confirmed rollback. See
L<DBIx::QuickORM::Manual::Transactions> and
L<DBIx::QuickORM::Manual::Errors>.

=head1 CONFIGURING THE CONNECTION

How the C<DBI> handle is actually built is defined by the
L<DBIx::QuickORM::DB> object behind the ORM. There are two ways to specify it.

=head2 Credentials

Provide the pieces and let the ORM call C<< DBI->connect >> for you:

=over 4

=item dsn

The C<DBI> DSN string. When omitted it is built from the dialect and the
connection coordinates (C<host>/C<port>/C<socket> and C<db_name>).

=item user

=item pass

Credentials passed through to C<< DBI->connect >>.

=item attributes

A hashref of C<DBI> attributes. Sensible defaults (C<RaiseError>,
C<PrintError>, C<AutoCommit>, C<AutoInactiveDestroy>) are filled in for you.

=item dbi_driver

The C<DBI> driver name associated with the database.

=back

=head2 A connect callback

Alternatively, supply a C<connect> coderef that returns a fresh C<DBI> handle.
When present it is used instead of the DSN-based path, giving you full control
over how the handle is opened (custom drivers, connection pools, extra setup,
and so on):

    connect => sub { DBI->connect($dsn, $user, $pass, \%attrs) },

Each new handle - whether for the first connection, a reconnect, or a forked
child - is produced the same way: via your callback if you provided one,
otherwise via C<< DBI->connect >> with the resolved DSN and credentials. See
L<DBIx::QuickORM::DB> for the full set of configuration attributes.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM::Connection>

The connection object itself: transactions, handles, async/aside/forked
queries, and Row invalidation.

=item L<DBIx::QuickORM::ORM>

The owner of the primary connection.

=item L<DBIx::QuickORM::DB>

The database connection definition.

=item L<DBIx::QuickORM::Manual::Transactions>

Transactions, savepoints, and automatic retry.

=item L<DBIx::QuickORM::Manual::Errors>

Classified database exceptions, exact DBI calls, and retry policy.

=item L<DBIx::QuickORM::Manual::Caching>

Row identity, scoped state, query caching, and invalidation.

=item L<DBIx::QuickORM::Manual::QuickStart>

The C<quick()> interface that hands back a ready connection.

=item L<DBIx::QuickORM::Manual>

The documentation hub.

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
