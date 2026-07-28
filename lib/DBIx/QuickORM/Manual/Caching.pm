package DBIx::QuickORM::Manual::Caching;
use strict;
use warnings;

our $VERSION = '0.000029';

1;

__END__

=head1 NAME

DBIx::QuickORM::Manual::Caching - Row identity, scoped state, and caching.

=head1 DESCRIPTION

By default, one connection retains one live canonical Row identity and scoped
state for a database identity, and may satisfy a lookup from already observed
data. Public Row facades are not canonical and may use different application
or generated subclasses. These are separate behaviors: C<dedup> controls the
shared identity cell, while C<cache> controls whether a query may be skipped.

For the broader picture see L<DBIx::QuickORM::Manual::Concepts> and the
documentation hub at L<DBIx::QuickORM::Manual>.

=head1 ROW IDENTITY

When you fetch the same database row twice through one connection, both public
facades resolve through the same internal identity cell and RowState:

    my $a = $handle->one(id => 1);
    my $b = $handle->one(id => 1);

    if ($a->row_identity == $b->row_identity) {
        # Same canonical database identity and scoped state.
    }

Facade reference equality is not a Row identity test. Two Handles may select
different Row subclasses and return different facades over one identity.
Changes made through one facade are visible through every facade for that
identity. Transaction-specific values do not require transaction-specific Row
objects; each facade resolves its data through the appropriate transaction
scope.

Identity uses the source and its complete raw primary key. Sources without a
complete primary key produce immutable detached snapshots. Such results own
their data directly and do not participate in identity reuse or caching.

=head1 PER-CONNECTION, NOT GLOBAL

Identity and state belong to one L<DBIx::QuickORM::Connection> epoch. Two
connections return distinct objects for the same database row. Reconnecting
starts a new epoch; Rows and unfinished iterators from the old epoch cannot be
used to observe data through the new database handle.

=head1 WEAK REFERENCES: NO LEAKS

Identity entries and scope indexes hold Row identity cells weakly. A public
facade retains its cell, but the indexes do not keep either alive. Once the
last facade and other strong reference to a cell are dropped, the cell and its
top-level state can be collected.

A consequence: identity is only guaranteed for as long as a facade or another
operation retains the cell. If every reference is dropped and the row is
fetched again, QuickORM may create a fresh identity cell.

The opaque value returned by C<row_identity> does not retain the identity cell,
Row state, facade, or Connection. Keeping only that token cannot extend the
cache lifetime. A later fetch after every facade and identity-cell reference
has gone away may therefore return a different token.

=head1 TRANSACTION-SCOPED STATE

A connection has a permanent base scope and pushes a child scope for each root
transaction, savepoint, or joined nested transaction. A Row resolves C<stored>,
C<pending>, and inflated values from the relevant scope.

The first ordinary use of an existing Row in a new root transaction queries
the database. It does not trust a possibly stale observation from before the
transaction. A savepoint or joined nested transaction begins from the nearest
safe ancestor state. Successful children replace the parent's corresponding
state exactly; rollback discards child state.

This means a Row reference can be carried into a transaction without a special
conversion step. It also means data observed inside a transaction is not
published to its parent until the database boundary succeeds.

=head1 QUERY AND WRITE BEHAVIOR

=over 4

=item select

A result with a complete primary key resolves the scope's identity and updates
that Row's scoped observation. When caching is enabled, an adequate observation
may satisfy a primary-key lookup without SQL.

=item insert

A newly inserted row receives scoped state and, when it has a complete primary
key, its scoped identity.

=item update

An updated Row keeps its identity cell. A primary-key change moves that
identity when the scope commits. Identity swaps within one transaction are
validated and applied together.

=item delete

A confirmed delete invalidates the Row state and tombstones the identity in the
current scope. Commit publishes that result; rollback restores the parent's
view.

=back

=head1 CONFIGURATION

C<< DBIx::QuickORM->quick >> accepts two booleans:

=over 4

=item C<< dedup => 1, cache => 1 >>

The default. Reuse live canonical Row identity/state and allow adequate state
to skip queries.

=item C<< dedup => 1, cache => 0 >>

Reuse live canonical Row identity/state, but execute lookups even when state
is already present. The returned observation updates shared state in the
query's scope.

=item C<< dedup => 0, cache => 0 >>

Build distinct Row identity/state for each result and never satisfy a lookup
from retained Row state.

=item C<< dedup => 0, cache => 1 >>

Invalid. Query caching depends on a stable identity, so construction croaks.

=back

=head1 INVALIDATION AND RAW SQL

C<< $row->invalidate >> invalidates the shared live identity. Use
C<< $connection->invalidate_rows($source) >> for a source,
C<< $connection->invalidate_rows($source, $primary_key) >> for one identity,
or C<< $connection->clear_row_cache >> for all current identities. Invalidation
belongs to the current transaction scope and is discarded on rollback.

SQL executed outside the ORM is not observable by the identity and cache
layers. After raw writes, explicitly invalidate every affected Row, identity,
or source before relying on managed observations.

C<< $connection->dbh_call($method, @args) >> adds QuickORM's classified-error
and connection-state boundary to one exact DBI call, but cannot infer the rows
affected by a raw write. It therefore has the same invalidation requirement.
See L<DBIx::QuickORM::Manual::Errors> for the boundary and its restrictions.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM::Manual>

The documentation hub.

=item L<DBIx::QuickORM::Manual::Concepts>

Key concepts that underpin the rest of the system.

=item L<DBIx::QuickORM::Manual::Connections>

The connection lifecycle that owns the cache.

=item L<DBIx::QuickORM::Connection>

The connection object.

=item L<DBIx::QuickORM::Row>

Row access, pending changes, refresh, and invalidation.

=item L<DBIx::QuickORM::Manual::Transactions>

How scoped Row state follows transaction outcomes.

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
