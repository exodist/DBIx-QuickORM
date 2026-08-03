package DBIx::QuickORM::Connection;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/confess croak carp/;
use Scalar::Util qw/blessed refaddr weaken/;
use Time::HiRes qw/time/;
use DBIx::QuickORM::Util qw/load_class load_class_for_method merge_hash_of_objs normalize_bool stringify_safely valid_raw_primary_key warn_safely/;
use DBIx::QuickORM::Util::Hooks qw{
    normalize_hook_list
    run_connect_hooks
    run_disconnect_hooks
    run_query_hooks
};
use DBIx::QuickORM::Util::TableSelector qw{
    normalize_table_selector
    select_table_catalog
    table_is_skipped
};
use DBIx::QuickORM::Handle;
use DBIx::QuickORM::Iterator;
use DBIx::QuickORM::Connection::Transaction;
use DBIx::QuickORM::Connection::Rows;
use DBIx::QuickORM::Plugin::Factory ();
use DBIx::QuickORM::RowScope;
use DBIx::QuickORM::Schema;

use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::RawValueFactory';

use Object::HashBase qw{
    <orm
    +dbh
    +connection_error
    <dialect
    <pid
    <schema
    <transactions
    +_savepoint_counter
    +_txn_counter
    <dedup
    <cache
    <in_async
    <asides
    <forks
    +private_dialect_sources
    <default_sql_builder
    <default_handle_class
    <default_iterator_class
    +_lineage_counter
    +row_epoch
    +row_scope_counter
    +row_scopes
    +rows
    +sql_builder_cache
    +sql_builder_instances
    +sql_builder_owner_token
    <debug
    <plugin_factory
    +on_connect
    +on_disconnect
    +on_query
    +query_hook_active
    <only_tables
    <autoload_links
    +initial_tables
    +reconnecting
    +transaction_rollback_observed
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Connection - ORM connection to database.

=head1 DESCRIPTION

This module is the primary interface when using the ORM to connect to a
database. This contains the database connection itself, a clone of the original
schema along with any connection specific changes (temp tables, etc). You use
this class to interact with the database, manage transactions, and get
L<DBIx::QuickORM::Handle> objects that can be used to make queries against the
database.

=head1 SYNOPSIS

    use My::Orm qw/orm/;

    # Get the orm's connection.
    # Note: This will return the same connection each time, no need to cache it yourself.
    my $con = orm('my_orm')->connection;

    # Do something to all rows in the 'people' table.
    my $people_handle = $con->handle('people');
    for my $person ($people_handle->all) {
        ...
    }

    # Find all people with the surname 'smith' and print their first names.
    my $smith_handle = $people_handle->where({surname => 'smith'});
    for my $person ($smith_handle->all) {
        print $person->field('first_name') . "\n";
    }

    # Do a transaction that is managed by the ORM.
    $con->txn(sub {
        my $txn = shift;

        ...

        if (good()) {
            # Can call commit or rollback manually. Or, if all is good just let
            # the sub exit and the transaction will commit itself.
            $txn->commit; # This will exit the subroutine
        }
        else {
            # Can call rollback manually, or if the sub exits due to an
            # exception being thrown, rollback will happen automatically.
            $txn->rollback; # This will exit the subroutine
        }
    });

=head1 ATTRIBUTES

These are accessed via read-only accessors of the same name.

=over 4

=item orm

The L<DBIx::QuickORM::ORM> object this connection belongs to.

=item dbh

The C<DBI> database handle for this connection.

=item dialect

The L<DBIx::QuickORM::Dialect> subclass instance for this connection.

=item pid

The PID the connection was established under.

=item schema

The connection-local L<DBIx::QuickORM::Schema> (a clone of the ORM's schema).

=item transactions

Arrayref forming the active transaction/savepoint stack. Internal use only.

=item dedup

Whether this connection reuses canonical RowIdentity cells and scoped state by
database identity.

=item cache

Whether adequate scoped Row state may satisfy a lookup without querying.

=item in_async

The active L<DBIx::QuickORM::STH::Async> object, if an async query is running.

=item asides

Hashref of active "aside" queries.

=item forks

Hashref of active "forked" queries.

=item default_sql_builder

Connection-owned default SQL builder, normally
L<DBIx::QuickORM::SQLBuilder::Internal>. Builder classes are cached per
connection and rebound when reconnect replaces the dialect.

=item default_handle_class

Default handle class, normally L<DBIx::QuickORM::Handle>.

=item debug

True when additional extension-contract and invariant validation is enabled.
The value is fixed for this connection's lifetime.

=item plugin_factory

The owning ORM's runtime Mixin subclass factory.

=item on_connect

=item on_disconnect

The effective ordered lifecycle hooks inherited from the DB and ORM
configuration.

=item on_query

The effective ordered native query-observer callbacks. The Connection owns a
private copy so programmatic additions do not mutate its ORM or DB definition.
These accessors return fresh arrayrefs; use C<add_query_hook> to append.

=item only_tables

The normalized initial table restriction inherited from the ORM or supplied
to C<< ORM->connect >>.

=item autoload_links

Whether direct traversal may load one known omitted relationship target.

=back

=head1 PUBLIC METHODS

=over 4

=item $con->init

Object construction hook invoked by L<Object::HashBase>. Establishes the
database handle, dialect, schema, and base RowScope. Not called directly.

=cut

sub init {
    my $self = shift;

    croak "The 'manager' and 'row_manager' constructor parameters have been removed"
        if exists($self->{manager}) || exists($self->{row_manager});

    my $orm = $self->{+ORM} or croak "An orm is required";
    $self->{+PLUGIN_FACTORY} //= $orm->_qorm_plugin_factory
        or croak 'A plugin factory is required';

    $self->{+DEBUG} =
        exists($self->{+DEBUG})
        ? normalize_bool($self->{+DEBUG}, "Connection 'debug'")
        : $orm->debug;

    $self->{+_SAVEPOINT_COUNTER} //= 1;
    $self->{+_TXN_COUNTER}       //= 1;

    $self->{+PID} = $$;

    $self->_initialize_hooks;
    $self->_establish_primary_dbh('primary');

    my $ok;
    my $error;
    {
        local $@;
        $ok    = eval { $self->_initialize_connected_state; 1 };
        $error = $@;
    }
    return if $ok;

    my $cleanup_ok;
    my $cleanup_error;
    {
        local $@;
        $cleanup_ok    = eval { $self->_release_dbh; 1 };
        $cleanup_error = $@;
    }
    warn_safely('Failed to release primary database handle after Connection initialization failed: ' . stringify_safely($cleanup_error))
        unless $cleanup_ok;
    die $error;
}

########################
# {{{ Async/Aside/Fork #
########################

=pod

=item $con->set_async($async)

Change state to be inside an async query, argument must be an
L<DBIx::QuickORM::STH::Async> instance.

=item $con->add_aside($aside)

Register an "aside" query.

=item $con->add_fork($fork)

Register a "forked" query.

=item $con->clear_async($async)

Change state to be outside of an async query. The argument must be an
L<DBIx::QuickORM::STH::Async> instance, and it must be the same object as the
one returned by C<in_async()>.

=item $con->clear_aside($aside)

Clear a previously registered "aside" query.

=item $con->clear_fork($fork)

Clear a previously registered "forked" query.

=cut

sub set_async {
    my $self = shift;
    my ($async) = @_;

    croak "There is already an async query in progress" if $self->{+IN_ASYNC} && !$self->{+IN_ASYNC}->done;

    $self->{+IN_ASYNC} = $async;
    weaken($self->{+IN_ASYNC});

    return $async;
}

sub add_aside {
    my $self = shift;
    my ($aside) = @_;

    $self->{+ASIDES}->{$aside} = $aside;
    weaken($self->{+ASIDES}->{$aside});

    return $aside;
}

sub add_fork {
    my $self = shift;
    my ($fork) = @_;

    $self->{+FORKS}->{$fork} = $fork;
    weaken($self->{+FORKS}->{$fork});

    return $fork;
}

sub clear_async {
    my $self = shift;
    my ($async) = @_;

    # A reconnect drops the async registry; a handle that survived it (it ran on
    # the now-dead handle) can still try to clear itself as it finalizes. Treat a
    # missing or mismatched entry as an already-cleared no-op rather than an error.
    my $current = $self->{+IN_ASYNC} or return;
    return unless $async == $current;

    delete $self->{+IN_ASYNC};
    $self->_unwind_abandoned_scopes;
}

sub clear_aside {
    my $self = shift;
    my ($aside) = @_;

    # A reconnect drops the aside registry; a surviving handle can still clear
    # itself as it finalizes, so a missing entry is an already-cleared no-op.
    return unless $self->{+ASIDES}->{$aside};

    delete $self->{+ASIDES}->{$aside};
}

sub clear_fork {
    my $self = shift;
    my ($fork) = @_;

    # A reconnect drops the fork registry; a surviving handle can still clear
    # itself as it finalizes, so a missing entry is an already-cleared no-op.
    return unless $self->{+FORKS}->{$fork};

    delete $self->{+FORKS}->{$fork};
}

########################
# }}} Async/Aside/Fork #
########################

#####################
# {{{ SANITY CHECKS #
#####################

=pod

=item $con->pid_and_async_check

Throws an exception if the PID does not match, or if there is an async query
running.

=item $con->pid_check

Throws an exception if the current PID does not match the connection's PID.

=item $con->async_check

Throws an exception if there is an async query running.

=cut

sub pid_and_async_check {
    my $self = shift;
    return $self->pid_check && $self->async_check;
}

sub pid_check {
    my $self = shift;
    confess "Connections cannot be used across multiple processes, you must reconnect post-fork" unless $$ == $self->{+PID};
    croak "Connection is unavailable while reconnect is in progress"
        if $self->{+RECONNECTING};
    croak "Connection is unavailable until the engine-completed rollback boundary finishes"
        if exists $self->{+TRANSACTION_ROLLBACK_OBSERVED};
    croak "Connection is unavailable because reconnect failed: $self->{+CONNECTION_ERROR}"
        if exists $self->{+CONNECTION_ERROR};
    return 1;
}

=pod

=item $dbh = $con->dbh

Public checkout of the connection's DBI handle. Enforces the documented fork
contract: a handle inherited across a fork must never be handed out (the child
would talk over the parent's socket), so a PID mismatch croaks; reconnect() in
the child resets the PID. Internal release/detach code reads the C<DBH> slot
directly so it can neutralize an inherited handle safely.

=cut

sub dbh {
    my $self = shift;
    $self->pid_check;
    return $self->{+DBH};
}

=pod

=item $result = $con->dbh_call($method, @args)

Invoke exactly one method on the primary DBI handle and promote a plain driver
failure to L<DBIx::QuickORM::Exception::DB>. Return context and successful
values are preserved. Arguments and bind values are never retained.

A disconnected Connection is rejected with a clear "not connected" error;
call C<reconnect> to establish a new handle.

Transaction lifecycle methods and recognizable transaction-control SQL passed
to C<do> are rejected; use C<txn> for those operations. Every accepted call is
conservatively treated as database work, even a local-looking method such as
C<quote>. QuickORM cannot infer which cached rows a raw write affects, so call
C<invalidate_rows> afterward when needed. A raw statement handle returned by
this method remains raw; its later calls are not promoted. This explicit raw
escape is outside C<on_query> observation.

=cut

sub dbh_call {
    my $self = shift;
    my ($method, @args) = @_;

    $self->pid_and_async_check;
    $self->_assert_transaction_alignment;

    croak "dbh_call requires a DBI method name"
        unless defined($method) && !ref($method) && length($method);

    my $normalized = lc($method);
    my %denied     = map { $_ => 1 } qw/begin_work commit rollback disconnect clone destroy/;
    croak "dbh_call cannot manage the DBI connection lifecycle with '$method'"
        if $denied{$normalized};

    if ($normalized eq 'do' && $self->_is_transaction_control_sql($args[0])) {
        croak "dbh_call cannot execute transaction-control SQL; use txn()";
    }

    my $dbh = $self->{+DBH} or croak "Connection is not connected";
    croak "The DBI handle has no '$method' method" unless $dbh->can($method);

    $self->_mark_row_scope_work($self->_current_row_scope);

    my %call = (
        target                 => $dbh,
        dbh                    => $dbh,
        method                 => $method,
        args                   => \@args,
        operation              => 'dbh_call',
        dbi_method             => $method,
        transaction_connection => $self->current_txn ? $self : undef,
    );

    my $want = wantarray;
    unless (defined $want) {
        $self->dialect->_dbi_call(%call);
        return;
    }
    return $self->dialect->_dbi_call(%call) if $want;
    return scalar $self->dialect->_dbi_call(%call);
}

sub async_check {
    my $self = shift;

    my $async = $self->{+IN_ASYNC} or return 1;
    confess "There is currently an async query running, it must be completed before you run another query" unless $async->done;
    delete $self->{+IN_ASYNC};
    return 1;
}

#####################
# }}} SANITY CHECKS #
#####################

########################
# {{{ SIMPLE ACCESSORS #
########################

=pod

=item $db = $con->db

Shortcut for C<< $con->orm->db >>. Returns an L<DBIx::QuickORM::DB> object.

=item $bool = $con->cas_count_reliable

True if this connection reports the affected-row count that compare-and-set
needs (rows matched, not rows changed). See L<DBIx::QuickORM::DB/cas_count_reliable>.

=item $dbh = $con->aside_dbh

Returns a completely new and independent C<$dbh> connected to the database.
The caller owns and must disconnect it. It is not registered with this
Connection and receives no connect, disconnect, or query hooks. ORM-managed
aside and fork queries use separate private paths which retain those hooks.
Before return, a hook-free dialect clone verifies or selects the asserted real
database exactly as it does for Connection-owned handles.

=item @names = $con->volatile_free_tables

The sorted names of tables that have no volatile columns -- the tables whose
written values can be trusted without a re-read. Delegates to the schema.

=cut

sub db                 { $_[0]->{+ORM}->db }
sub cas_count_reliable { $_[0]->db->cas_count_reliable }

sub aside_dbh {
    my $self = shift;
    my $dbh  = $self->db->new_dbh;

    my ($ok, $error);
    {
        local $@;
        $ok = eval {
            my $dialect =
                  $self->{+DIALECT}
                ? $self->{+DIALECT}->clone_for_dbh($dbh)
                : $self->db->dialect->new(dbh => $dbh, db_name => $self->db->db_name);
            $self->_assert_database_selection($dialect);
            1;
        };
        $error = $@;
    }
    unless ($ok) {
        $self->_cleanup_failed_dbh($dbh, 'aside');
        die $error;
    }

    return $dbh;
}

# The sorted names of tables that have no volatile columns (see the volatile
# column marker) -- the tables whose written values can be trusted as-is.
sub volatile_free_tables { $_[0]->{+SCHEMA}->volatile_free_tables }

########################
# }}} SIMPLE ACCESSORS #
########################

#####################
# {{{ STATE CHANGES #
#####################

=pod

=item $bool = $con->connected

True while this connection has a live database handle, false once it has been
disconnected.

=item $con->disconnect

Disconnect the current dbh (if any) without establishing a new one. Croaks if
any ORM-managed transactions are open. Any in-progress async query is abandoned
and the aside/forked query registries are cleared, exactly as for C<reconnect>.
After this the connection reports C<< connected >> false. Disconnecting also
ends the current Row epoch, so retained Rows cannot observe data through a
later database handle.

=item $con->reconnect

Disconnect the current dbh (if any) and establish a fresh one, typically after
a fork or a lost connection. Croaks if any ORM-managed transactions are open.
Any in-progress async query is abandoned (it ran on the old handle), and the
aside/forked query registries are cleared; those queries keep their own
private connections but are no longer tracked by this connection.
Releasing the old handle always ends its Row epoch. Establishing the
replacement, retiring session-local schema facts, and rebinding SQL builders
complete as one guarded transition. If any step fails, the Connection retains
the primary error and rejects use until a later explicit C<reconnect> succeeds.
The Connection rejects managed database operations beginning before
old-handle disconnect hooks run and continuing throughout that transition.
Pure construction of objects such as Handles does not access the database and
is not guarded. Lifecycle callbacks should use their supplied DBH and context
rather than calling back through the transitioning Connection.

=cut

sub connected {
    my $self = shift;
    return $self->{+DBH} ? 1 : 0;
}

sub _release_dbh {
    my $self = shift;
    my ($release_ok, $release_error) = (1, undef);

    if (my $dbh = delete $self->{+DBH}) {
        if ($self->{+PID} == $$) {
            # Our own handle: close it cleanly.
            {
                local $@;
                my $ok    = eval { $self->_run_disconnect_hooks($dbh, 'primary'); 1 };
                my $error = $@;
                unless ($ok) {
                    $release_ok    = 0;
                    $release_error = $error;
                }
            }
            {
                local $@;
                my $ok    = eval { $dbh->disconnect; 1 };
                my $error = $@;
                unless ($ok) {
                    if ($release_ok) {
                        $release_ok    = 0;
                        $release_error = $error;
                    }
                    else {
                        warn_safely('Failed to disconnect primary database handle after disconnect hook failure: ' . stringify_safely($error));
                    }
                }
            }
        }
        else {
            # Inherited across a fork: the socket is shared with the parent.
            # DBI's InactiveDestroy suppresses the implicit disconnect at
            # DESTROY, but NOT an explicit disconnect(), which would send a
            # protocol-level terminate and tear down the parent's server
            # session. Detach without disconnecting.
            $dbh->{InactiveDestroy} = 1;
        }
    }

    # The old handle is gone, so an in-progress async query on it can never
    # complete. Mark a surviving async handle invalidated so an attempt to use
    # it gives a clear error instead of a raw driver failure, and so its
    # finalizer does not read the dead handle. (Aside/forked queries hold their
    # own private connections and legitimately survive, so they are not
    # invalidated; they belong to the pre-release (possibly pre-fork) state, so
    # stop tracking them.)
    if (my $async = $self->{+IN_ASYNC}) {
        $async->mark_invalidated if $async->can('mark_invalidated');
    }
    delete $self->{+IN_ASYNC};
    $self->{+ASIDES} = {};
    $self->{+FORKS}  = {};

    die $release_error unless $release_ok;
    return;
}

sub _release_primary_epoch {
    my $self = shift;

    my ($release_ok, $release_error);
    {
        local $@;
        $release_ok    = eval { $self->_release_dbh; 1 };
        $release_error = $@;
    }

    my ($epoch_ok, $epoch_error);
    {
        local $@;
        $epoch_ok    = eval { $self->_advance_row_epoch; 1 };
        $epoch_error = $@;
    }

    unless ($release_ok) {
        warn_safely('Failed to advance the Row epoch after releasing the primary database handle failed: ' . stringify_safely($epoch_error))
            unless $epoch_ok;
        die $release_error;
    }
    die $epoch_error unless $epoch_ok;
    return;
}

sub _quarantine_reconnect_failure {
    my $self = shift;
    my ($error) = @_;
    $self->{+CONNECTION_ERROR} = $error;

    my ($release_ok, $release_error);
    {
        local $@;
        $release_ok    = eval { $self->_release_dbh; 1 };
        $release_error = $@;
    }
    delete $self->{+DIALECT};
    delete $self->{+RECONNECTING};
    warn_safely('Failed to release replacement database handle after reconnect failed: ' . stringify_safely($release_error))
        unless $release_ok;
    return;
}

sub disconnect {
    my $self = shift;

    croak "Cannot disconnect while reconnect is in progress"
        if $self->{+RECONNECTING};
    croak "Cannot disconnect while there are active ORM-managed transactions"
        if $self->{+PID} == $$ && grep { defined } @{$self->{+TRANSACTIONS} // []};

    $self->{+TRANSACTIONS} = [];
    $self->_release_primary_epoch;

    return;
}

sub reconnect {
    my $self = shift;

    croak "Cannot reconnect while reconnect is in progress"
        if $self->{+RECONNECTING};
    croak "Cannot reconnect while there are active ORM-managed transactions"
        if $self->{+PID} == $$ && grep { defined } @{$self->{+TRANSACTIONS} // []};

    $self->{+TRANSACTIONS} = [];
    $self->{+RECONNECTING} = 1;
    my ($release_ok, $release_error);
    {
        local $@;
        $release_ok    = eval { $self->_release_primary_epoch; 1 };
        $release_error = $@;
    }
    unless ($release_ok) {
        $self->{+PID} = $$;
        $self->_quarantine_reconnect_failure($release_error);
        die $release_error;
    }

    $self->{+PID} = $$;

    my ($reconnect_ok, $reconnect_error);
    {
        local $@;
        $reconnect_ok = eval {
            $self->_establish_primary_dbh('reconnect');
            $self->_cleanup_reconnected_schema;
            $self->_rebind_sql_builders;
            1;
        };
        $reconnect_error = $@;
    }
    unless ($reconnect_ok) {
        $self->_quarantine_reconnect_failure($reconnect_error);
        die $reconnect_error;
    }

    delete $self->{+CONNECTION_ERROR};
    delete $self->{+RECONNECTING};
    return;
}

#####################
# }}} STATE CHANGES #
#####################

###########################
# {{{ TRANSACTION METHODS #
###########################

=pod

=item $txn = $con->transaction(sub { my $txn = shift; ... })

=item $txn = $con->txn(sub { my $txn = shift; ... })

=item $txn = $con->transaction(%params)

=item $txn = $con->txn(%params)

Start a managed transaction and return its
L<DBIx::QuickORM::Connection::Transaction> object. Calls may be nested.

    $con->txn(sub {
        $con->txn(sub { ... }); # Nested! uses savepoints
    });

The outer boundary is a database transaction. Nested boundaries use savepoints
when supported. A dialect without savepoints may reject nesting or use a
C<joined> child whose failure after database work makes the root rollback-only.

If an action is provided, a normal return commits and an exception rolls back.
The transaction object is passed as the action's only argument.

You can also manually commit/rollback which will exit the action subroutine.

    $txn->commit;
    $txn->rollback;

Without an action, the returned object remains active until C<commit> or
C<rollback>. Boundaries must close in last-in, first-out order. Destruction of
an active object attempts rollback and warns.

All possible arguments:

    my $txn = $con->txn(
        # Action sub for this transaction, transaction ends when sub does.
        action => sub { my $txn = shift; ... },

        # Local callbacks run after this boundary resolves.
        on_failure    => sub { my $txn = shift; ... },
        on_success    => sub { my $txn = shift; ... },
        on_completion => sub { my $txn = shift; ... },

        # Durable callbacks wait for the root outcome.
        after_commit     => sub { my $root = shift; ... },
        after_rollback   => sub { my $root = shift; ... },
        after_completion => sub { my $root = shift; ... },

        # Reserved for ORM-managed multi-statement operations.
        internal => $BOOL,

        verbose => $BOOL_OR_NAME,
    );

Local callbacks run after the database outcome is confirmed and scoped Row
state is merged or discarded. Successful children promote durable callbacks;
the root runs them after its confirmed outcome. Unknown outcomes never merge
Row state or run success/failure-specific callbacks.

An active primary-connection async query blocks transaction start and close.
Aside and forked queries do not. Externally managed DBI transactions are
rejected. A disconnected Connection rejects transaction start outright with a
clear "not connected" error, leaving Row state untouched; call C<reconnect>
first. See L<DBIx::QuickORM::Manual::Transactions> for nesting, Row state,
retry, and uncertain-outcome behavior.

=cut

{
    no warnings 'once';
    *transaction = \&txn;
}

sub txn {
    my $self = shift;
    $self->pid_check;

    my @caller = caller;

    my $cb = (@_ && ref($_[0]) eq 'CODE') ? shift : undef;
    croak "Transaction parameters must be key/value pairs" if @_ % 2;
    my %params = @_;
    $cb //= $params{action};

    my %allowed = map { $_ => 1 } qw{
        action internal verbose
        on_success on_failure on_completion
        after_commit after_rollback after_completion
    };
    my @unknown = grep { !$allowed{$_} } keys %params;
    croak "Unknown transaction parameter(s): " . join(', ', sort @unknown) if @unknown;
    croak "Transaction action must be a coderef"                           if defined($cb) && ref($cb) ne 'CODE';

    $self->_txn_guards(\%params);

    my ($boundary, $scope) = $self->_start_txn_scope(%params);
    my $txn_depth = @{$self->{+TRANSACTIONS}};
    my $txn;
    local $@;
    my $facade_ok    = eval { $txn = $self->_new_txn_facade($boundary, $scope, \@caller, \%params); 1 };
    my $facade_error = $@;
    $self->_recover_txn_facade_failure($boundary, $scope, $txn_depth, $facade_error) unless $facade_ok;

    my $finalize = DBIx::QuickORM::Connection::Transaction->_build_finalizer($self, $boundary, $scope);

    unless ($cb) {
        $txn->set_no_last(1);
        $txn->set_finalize($finalize);
        return $txn;
    }

    local $@;
    my $ok = eval {
        QORM_TRANSACTION: { $cb->($txn) }
        1;
    };
    my $err = $@;

    # The body threw - record the exception that forced the rollback.
    $txn->set_exception($err) unless $ok;

    $finalize->($txn, $ok, $err);

    return $txn;
}

=pod

=item $bool_or_txn = $con->in_transaction

=item $bool_or_txn = $con->in_txn

Returns true if there is a transaction active. If the transaction is managed by
L<DBIx::QuickORM> then the L<DBIx::QuickORM::Connection::Transaction> object
will be returned.

=cut

{
    no warnings 'once';
    *in_transaction = \&in_txn;
}

sub in_txn {
    my $self = shift;
    return $self->current_txn // $self->dialect->in_txn;
}

=pod

=item $txn = $con->current_transaction

=item $txn = $con->current_txn

Return the current L<DBIx::QuickORM::Connection::Transaction> if one is active.

B<Note:> Do not use this to check for a transaction, it will return false if
there is a transaction that is not managed by L<DBIx::QuickORM>.

=cut

{
    no warnings 'once';
    *current_transaction = \&current_txn;
}

sub current_txn {
    my $self = shift;
    $self->pid_check;

    if (my $txns = $self->{+TRANSACTIONS}) {
        return $txns->[-1] if @$txns;
    }

    return undef;
}

=pod

=item $con->auto_retry_txn(sub { my $txn = shift; ... })

=item $con->auto_retry_txn(\%params, sub { my $txn = shift; ... })

=item $con->auto_retry_txn(%params, action => sub { my $txn = shift; ... })

Run the specified action in a fresh transaction for each attempt. By default,
retry only a native transient database exception after the transaction
controller confirms that the complete attempt rolled back without another
error.

C<< count => $NUM >> can be used to specify a maximum number of retries, the
default is 1. A count of C<0> means no retries (a single attempt); a negative
or non-integer count croaks.

An action coderef is required; arguments that do not resolve to one croak
(without an action C<txn()> would return a live manual transaction, which is
never what a retry wrapper should silently do).

All other params are passed to C<txn()>.

C<< retry_if => sub { my ($error) = @_; ... } >> replaces the default category
test, but cannot override unsafe transaction provenance. The callback receives
the original action error, or the classified begin error when the database
confirmed that the transaction never began. If it throws, its exception
propagates.

On final failure the exact propagated value is rethrown. A native QuickORM
exception is enriched in place with the actual retry count and readable retry
context before it escapes.

=cut

sub auto_retry_txn {
    my $self = shift;
    $self->pid_check;
    $self->async_check;

    my ($count, $retry_if, $params) = $self->_auto_retry_txn_params(@_);
    croak "auto_retry_txn 'retry_if' must be a coderef"
        if defined($retry_if) && ref($retry_if) ne 'CODE';
    $count = $self->_normalize_retry_count($count);
    croak "Cannot use auto_retry_txn inside a transaction" if $self->in_txn;
    croak "auto_retry_txn requires an 'action' coderef (got " . (defined($params->{action}) ? "'$params->{action}'" : 'none') . ")"
        unless ref($params->{action}) eq 'CODE';

    my $action       = delete $params->{action};
    my $max_attempts = $count + 1;
    my ($txn, $err, $attempts, $retries, $stop);
    $retries = 0;
    for my $attempt (1 .. $max_attempts) {
        $attempts = $attempt;
        $txn      = undef;
        local $@;
        my $ok = eval {
            $txn = $self->txn(
                %$params,
                action => sub {
                    $txn = $_[0];
                    return $action->(@_);
                },
            );
            1;
        };
        $err = $@;
        return $txn if $ok;

        if ($attempt == $max_attempts) {
            $stop = 'exhausted';
            last;
        }
        my ($candidate, $provenance_stop) = $self->_auto_retry_txn_candidate($txn, $err);
        if ($provenance_stop) {
            $stop = $provenance_stop;
            last;
        }

        unless ($self->_retry_error_allowed($candidate, 'auto_retry_txn', $retry_if)) {
            $stop = 'policy did not approve replay';
            last;
        }

        my $recovery_error = $self->_recover_for_retry($candidate);
        if (defined $recovery_error) {
            $err  = $self->_retry_recovery_error($candidate, $recovery_error, 'rolled_back');
            $stop = 'recovery failed';
            last;
        }

        $retries++;
        $self->_warn_retry('auto_retry_txn', $candidate, $attempt + 1, $max_attempts);
    }

    $self->_throw_retry_error(
        $err,
        helper   => 'auto_retry_txn',
        attempts => $attempts,
        retries  => $retries,
        stop     => $stop,
    );
}

###########################
# }}} TRANSACTION METHODS #
###########################

#######################
# {{{ UTILITY METHODS #
#######################

=pod

=item $res = $con->auto_retry(sub { ... })

=item $res = $con->auto_retry($count, sub { ... })

=item $res = $con->auto_retry(\%params, sub { ... })

Run a replay-safe callback until it succeeds or retry policy stops it. Default
policy accepts native deadlock, serialization-failure, and lock-timeout
exceptions. Connection loss requires an explicit C<retry_if> because the
failed operation may already have completed.

Default C<count> is 1; C<0> means no retries (a single attempt); a negative or
non-integer count croaks. A params hashref accepts C<count> and
C<< retry_if => sub { my ($error) = @_; ... } >>. The callback cannot run
inside a transaction.

On final failure the exact error value is rethrown. Native QuickORM exceptions
are enriched in place with actual retry count and readable context.

Returns whatever the provided coderef returns; scalar context is always
assumed.

=cut

sub auto_retry {
    my $self = shift;

    my ($count, $retry_if, $cb);
    if (@_ == 1 && ref($_[0]) eq 'CODE') {
        $cb = $_[0];
    }
    elsif (@_ == 2 && ref($_[0]) eq 'HASH') {
        my %params = %{$_[0]};
        $cb       = $_[1];
        $count    = delete $params{count};
        $retry_if = delete $params{retry_if};
        croak 'Unknown auto_retry parameter(s): ' . join(', ', sort keys %params) if keys %params;
    }
    elsif (@_ == 2) {
        ($count, $cb) = @_;
    }
    else {
        croak "auto_retry requires a callback";
    }

    croak "auto_retry requires a callback coderef" unless ref($cb) eq 'CODE';
    croak "auto_retry 'retry_if' must be a coderef"
        if defined($retry_if) && ref($retry_if) ne 'CODE';
    $count = $self->_normalize_retry_count($count);

    $self->pid_check;
    $self->async_check;

    croak "Cannot use auto_retry inside a transaction" if $self->in_txn;

    my $max_attempts = $count + 1;
    my ($out, $err, $attempts, $retries, $stop);
    $retries = 0;
    for my $attempt (1 .. $max_attempts) {
        $attempts = $attempt;
        local $@;
        my $ok = eval { $out = $cb->(); 1 };
        $err = $@;
        return $out if $ok;

        if ($attempt == $max_attempts) {
            $stop = 'exhausted';
            last;
        }
        unless ($self->_retry_error_allowed($err, 'auto_retry', $retry_if)) {
            $stop = 'policy did not approve replay';
            last;
        }

        my $recovery_error = $self->_recover_for_retry($err);
        if (defined $recovery_error) {
            $err  = $self->_retry_recovery_error($err, $recovery_error);
            $stop = 'recovery failed';
            last;
        }

        $retries++;
        $self->_warn_retry('auto_retry', $err, $attempt + 1, $max_attempts);
    }

    $self->_throw_retry_error(
        $err,
        helper   => 'auto_retry',
        attempts => $attempts,
        retries  => $retries,
        stop     => $stop,
    );
}

=pod

=item $source = $con->source($in, %params)

Resolve C<$in> to an object implementing L<DBIx::QuickORM::Role::Source>. C<$in>
may be such an object, a scalar reference (treated as literal SQL), or a table
name looked up in the schema. Croaks on failure unless C<< no_fatal => 1 >> is
passed, in which case it returns undef.

This is B<NOT> like calling C<source()> from L<DBIx::Class>; you cannot use the
source directly to make queries, look at the C<handle()> method instead.

=cut

sub source {
    my $self = shift;
    my ($in, %params) = @_;
    if (blessed($in)) {
        return $in   if $in->DOES('DBIx::QuickORM::Role::Source');
        return undef if $params{no_fatal};
        croak "'$in' does not implement the 'DBIx::QuickORM::Role::Source' role";
    }

    if (my $r = ref($in)) {
        if ($r eq 'SCALAR') {
            require DBIx::QuickORM::LiteralSource;
            return DBIx::QuickORM::LiteralSource->new($in);
        }

        return undef if $params{no_fatal};
        croak "Not sure what to do with '$r'";
    }

    my $canonical = $self->schema->_canonical_table_spelling($in);
    my $source    = $self->schema->maybe_table($canonical);
    return $source if $source;

    return undef if $params{no_fatal};
    $self->schema->table($in)
        if $self->schema->table_is_deferred($in);
    croak "Could not find the '$in' table in the schema";
}

=pod

=item @tables = $con->load_tables(@names_or_patterns)

Load exact or catalog-pattern-selected relations into this connection's
schema. Exact names absent from the initial restricted snapshot are probed
live, allowing newly created tables, views, and temporary relations. Patterns
remain bounded to the retained initial snapshot. Already loaded names are
idempotent. Loading does not recursively expand a relationship closure.

=item @tables = $con->load_all

Load every remaining loadable relation from the retained catalog, require
every direct link to resolve, and make the schema unrestricted. Autoskipped
relations are skipped, as is a relation with an empty name (which no ORM
table name can spell, so it is never selectable).

=item @tables = $con->unload_tables(@exact_names)

Remove connection-local metadata without issuing DDL. Retained Rows and
Handles using a removed source become permanently invalid.

Pattern loading, C<load_all>, and removal of a pre-existing source are
prohibited inside an ORM-managed transaction. One exact missing source may be
loaded additively. An explicit transaction-local load is retired on outer
completion whether the transaction commits or rolls back. A source introduced
by bounded traversal survives outer commit but is retired on rollback.
Savepoint commit promotes either policy to its parent.

Schema growth is additive. QuickORM does not replace metadata for an already
loaded relation: schema changes normally require matching application-code
changes and a process restart. Temporary relations should use distinct names
instead of shadowing loaded permanent relations.

In-place C<reconnect> retains ordinary initial permanent metadata but retires
dialect-identified connection-local sources and every relation discovered
after the initial snapshot. Catalog visibility follows the database and
driver's transaction rules; these methods do not claim a portable metadata
snapshot beyond the retained initial name catalog.

Restricted schemas are intended mainly for utility scripts and focused tests.
Eager introspection remains preferable for long-lived request-serving
processes because it validates the full schema before requests begin.

=cut

sub load_tables {
    my $self = shift;
    croak 'load_tables() requires at least one exact name or qr// pattern'
        unless @_;
    my $selectors = normalize_table_selector([@_], name => 'load_tables()');
    croak "load_tables() does not accept '*' or undef; use load_all()"
        unless defined $selectors;
    return $self->_load_tables($selectors, mode => 'explicit');
}

sub load_all {
    my $self = shift;
    croak 'load_all() does not accept arguments' if @_;
    $self->pid_and_async_check;
    my $schema = $self->{+SCHEMA};
    return $schema->tables unless $schema->restricted;
    croak 'load_all() cannot run inside an ORM-managed transaction'
        if @{$self->{+TRANSACTIONS}};

    my $autofill = $self->{+ORM}->autofill;
    my @all;
    for my $db_name (sort keys %{$schema->table_catalog}) {
        # An unnamed relation cannot become an ORM table name, so it is
        # unselectable and gets skipped like an autoskipped one.
        next unless length $db_name;
        my $orm_name = $schema->_canonical_table_spelling($db_name);
        next if table_is_skipped($autofill, $db_name, $orm_name);
        push @all => $db_name;
    }
    $self->_load_tables(\@all, mode => 'load_all', snapshot_only => 1)
        if @all;
    $schema->_rebuild_links(strict => 1);
    $schema->_define_autorows;
    $schema->_finish_restriction;
    return $schema->tables;
}

sub unload_tables {
    my $self = shift;
    croak 'unload_tables() requires at least one exact table name'
        unless @_;
    $self->pid_and_async_check;
    croak 'unload_tables() accepts exact nonempty table names, not patterns'
        if grep { !defined($_) || ref($_) || !length($_) } @_;

    my (@names, %seen);
    for my $input (@_) {
        my $name   = $self->{+SCHEMA}->_canonical_table_spelling($input);
        my $source = $self->{+SCHEMA}->maybe_table($name)
            or croak "Table '$input' is not currently loaded";
        croak "Table '$input' was specified more than once"
            if $seen{$name}++;
        if (@{$self->{+TRANSACTIONS}}) {
            croak "Cannot unload pre-existing table '$input' inside an ORM-managed transaction"
                unless $self->_txn_owns_loaded_source($name);
        }
        push @names => $name;
    }

    my @removed = $self->_retire_schema_sources([
        map {
            +{
                name              => $_,
                reason            => 'source unloaded from this connection',
                begin_restriction => 1,
            }
        } @names
    ]);
    return wantarray ? @removed : $removed[-1];
}

#######################
# }}} UTILITY METHODS #
#######################

#########################
# {{{ HANDLE OPERATIONS #
#########################

=pod

See L<DBIx::QuickORM::Handle> for more information on handles.

=item $h = $con->handle(...)

Get an L<DBIx::QuickORM::Handle> object that operates on this connection. Any
argument accepted by the C<new()> or C<handle()> methods on
L<DBIx::QuickORM::Handle> can be provided here as arguments.

B<Passing an existing handle uses it as a subquery source.> A
L<DBIx::QuickORM::Handle> is itself a source, so handing one to C<handle()>
splices its query in as a derived table, C<< ( <inner query> ) AS <alias> >>:

    my $recent = $con->handle('events')->where({ts => {'>' => $cutoff}});
    $con->handle($recent)->where({kind => 'click'})->all;
    # SELECT * FROM ( SELECT ... FROM events WHERE ts > ? ) AS subquery
    #   WHERE kind = ?

Use C<< $recent->subquery_alias('name') >> to control the derived-table alias
(default C<subquery>). To refine an existing handle B<without> wrapping it in
a subquery, call refining methods on the handle directly (e.g.
C<< $recent->where(...) >>), which return a refined clone.

B<Note:> unlike C<source()>, C<handle()> does not accept a scalar reference
(literal SQL) directly; passing one throws. Build the source first and pass
the object:

    $con->handle($con->source(\$sql))->all;

=cut

sub handle {
    my $self = shift;
    return $self->_new_handle(@_);
}

=pod

=back

=head1 PRIVATE METHODS TO CONSTRUCT CONFIGURED HANDLES

=over 4

=item $handle = $con->_new_handle(...)

Construct a Handle using the configured application base and Mixins.

=item $result = $con->_call_handle($method, \@handle_args, \@method_args)

Invoke a public Connection convenience operation through a configured Handle.

=back

=cut

sub _new_handle {
    my $self = shift;
    my ($in) = @_;

    croak "handle() requires a source, a handle, or handle constructor arguments; got undef" unless defined $in;

    # A handle passed here is consumed as a query source (a derived table),
    # because Handle DOES Role::Source: the new handle wraps it as
    # ( <inner query> ) AS <alias>. To refine an existing handle without
    # wrapping it, call refining methods on the handle itself (e.g.
    # $h->where(...)), which already return a refined clone.
    return $self->{+DEFAULT_HANDLE_CLASS}->handle(connection => $self, @_);
}

sub _call_handle {
    my $self = shift;
    my ($method, $handle_args, $method_args) = @_;
    my $handle = $self->_new_handle(@$handle_args);
    return $handle->$method(@$method_args);
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $h = $con->async(@handle_constructor_args)

=item $h = $con->aside(@handle_constructor_args)

=item $h = $con->forked(@handle_constructor_args)

=item $h = $con->all(@handle_constructor_args)

=item $h = $con->iterator(@handle_constructor_args)

=item $h = $con->any(@handle_constructor_args)

=item $h = $con->first(@handle_constructor_args)

=item $h = $con->one(@handle_constructor_args)

=item $h = $con->count(@handle_constructor_args)

=item $h = $con->delete(@handle_constructor_args)

These are convenience methods that simply proxy to handle objects:

    my $h = $con->handle(@handle_constructor_args)->NAME();

See the methods in L<DBIx::QuickORM::Handle> for more info.

=item $h = $con->by_id(@handle_constructor_args, $method_arg)

=item $h = $con->iterate(@handle_constructor_args, $method_arg)

=item $h = $con->insert(@handle_constructor_args, $method_arg)

=item $h = $con->vivify(@handle_constructor_args, $method_arg)

=item $h = $con->update(@handle_constructor_args, $method_arg)

=item $h = $con->update_or_insert(@handle_constructor_args, $method_arg)

=item $h = $con->find_or_insert(@handle_constructor_args, $method_arg)

These are convenience methods that simply proxy to handle objects:

    my $h = $con->handle(@handle_constructor_args)->NAME($method_arg);

See the methods in L<DBIx::QuickORM::Handle> for more info.

=cut

sub async  { my $self = shift; $self->_call_handle(async  => [@_], []) }
sub aside  { my $self = shift; $self->_call_handle(aside  => [@_], []) }
sub forked { my $self = shift; $self->_call_handle(forked => [@_], []) }

sub all      { my $self = shift; $self->_call_handle(all      => [@_], []) }
sub iterator { my $self = shift; $self->_call_handle(iterator => [@_], []) }
sub any      { my $self = shift; $self->_call_handle(any      => [@_], []) }
sub first    { my $self = shift; $self->_call_handle(first    => [@_], []) }
sub one      { my $self = shift; $self->_call_handle(one      => [@_], []) }
sub count    { my $self = shift; $self->_call_handle(count    => [@_], []) }
sub delete   { my $self = shift; $self->_call_handle(delete   => [@_], []) }

sub by_id   { my $self = shift; my $arg = pop; $self->_call_handle(by_id   => [@_], [$arg]) }
sub iterate { my $self = shift; my $arg = pop; $self->_call_handle(iterate => [@_], [$arg]) }
sub insert  { my $self = shift; my $arg = pop; $self->_call_handle(insert  => [@_], [$arg]) }
sub vivify  { my $self = shift; my $arg = pop; $self->_call_handle(vivify  => [@_], [$arg]) }
sub update  { my $self = shift; my $arg = pop; $self->_call_handle(update  => [@_], [$arg]) }

sub update_or_insert { my $self = shift; my $arg = pop; $self->_call_handle(upsert => [@_], [$arg]) }

sub find_or_insert {
    my $self = shift;
    my $arg  = pop;
    my $h    = $self->_new_handle(@_);
    my $row  = $h->one($arg) // $h->insert($arg);
    return $row;
}

=pod

=item $rows_arrayref = $con->by_ids($source, @ids)

Fetch rows in the specified source by their ids.

B<NOTE:> If all the specified rows are already cached, no DB query will occur.

C<$source> can be a table name, or any object that implements
L<DBIx::QuickORM::Role::Source>.

C<@ids> contains one or more row primary keys. The keys may be a scalar value
such as C<12> if the primary key is a single column. If the source has a
compound primary key you may provide an arrayref with all the key field values,
or a hashref with the C<< field => val >> pairs.

An arrayref of L<DBIx::QuickORM::Row> objects will be returned.

For a table name or source object this is a convenience method that boils down
to:

    $con->handle($source)->by_ids(@ids);

B<Note:> when C<$source> is itself a L<DBIx::QuickORM::Handle>, it is used
directly as the handle rather than wrapped as a subquery source the way
C<< handle() >> would treat it. A primary-key lookup over a derived table is
not meaningful, so the handle is reused as-is.

=item $class = DBIx::QuickORM::Connection->P(@plugins)

Compose and return a generated Connection subclass. Calling C<P()> on a
Connection instance croaks because its class must be selected before
construction.

=item $con->add_query_hook($coderef)

Append one query observer to this Connection. The callback receives a flat
event hashref with C<statement>, C<binds>, C<duration>, C<source>,
C<connection>, C<pid>, and C<error>. Bind values are sensitive application
data. Callback failures warn and never replace the database result or error.

=cut

sub by_ids {
    my $self = shift;
    my ($from, @ids) = @_;
    my $handle;
    if (blessed($from) && $from->isa('DBIx::QuickORM::Handle')) {
        $handle = $from;
    }
    else {
        $handle = $self->_new_handle(source => $from);
    }

    return $handle->by_ids(@ids);
}

sub on_connect    { [@{$_[0]->{+ON_CONNECT}}] }
sub on_disconnect { [@{$_[0]->{+ON_DISCONNECT}}] }
sub on_query      { [@{$_[0]->{+ON_QUERY}}] }

sub P {
    my $invocant = shift;
    return DBIx::QuickORM::Plugin::Factory->compose($invocant, @_);
}

sub add_query_hook {
    my $self = shift;
    croak 'add_query_hook() requires one coderef'
        unless @_ == 1 && ref($_[0]) eq 'CODE';
    my ($hook) = @_;
    my $added = normalize_hook_list(on_query => $hook);
    push @{$self->{+ON_QUERY}} => @$added;
    return $self;
}

=pod

=back

=head1 PRIVATE METHODS FOR RUNTIME MIXIN COMPOSITION

=over 4

=item $factory = $con->_qorm_plugin_factory

Return the owning ORM's runtime Mixin class factory.

=back

=cut

sub _qorm_plugin_factory { $_[0]->{+PLUGIN_FACTORY} }

=pod

=head1 PUBLIC METHODS

=over 4

=item $con->invalidate_rows($source)

=item $con->invalidate_rows($source, $primary_key)

Invalidate cached rows for a source, or one complete primary key. The change
belongs to the current transaction scope and is discarded on rollback.

=item $con->clear_row_cache

Invalidate every currently cached Row. Retained old facades become invalid;
later queries build fresh facades from the database.

=back

=cut

sub invalidate_rows {
    my $self = shift;
    my ($source, $primary_key) = @_;
    croak "invalidate_rows requires a source" unless defined $source;
    $self->_assert_transaction_alignment;
    $source = $self->source($source)->row_source;

    unless (defined $primary_key) {
        $self->_current_row_scope->invalidate_source($source);
        return;
    }

    my $fields = $source->primary_key // [];
    my $ref    = ref($primary_key);
    if ($ref eq 'HASH') {
        croak "Missing primary key field '$_'" for grep { !exists $primary_key->{$_} } @$fields;
        $primary_key = [map { $primary_key->{$_} } @$fields];
    }
    elsif ($ref ne 'ARRAY') {
        croak "Scalar primary keys require a single-column primary key" unless @$fields == 1;
        $primary_key = [$primary_key];
    }
    croak "Incorrect primary key field count" unless @$primary_key == @$fields;
    croak "Undefined primary key value"       unless valid_raw_primary_key($primary_key);
    $self->_current_row_scope->invalidate_key($source, $primary_key);
    return;
}

sub clear_row_cache {
    my $self = shift;
    $self->_assert_transaction_alignment;
    $self->_current_row_scope->invalidate_all;
    return;
}

#########################
# }}} HANDLE OPERATIONS #
#########################

sub _row_does_cache { $_[0]->{+ROWS}->does_cache }
sub _row_delete     { my $self = shift; $self->{+ROWS}->delete(@_) }
sub _row_insert     { my $self = shift; $self->{+ROWS}->insert(@_) }
sub _row_select     { my $self = shift; $self->{+ROWS}->select(@_) }
sub _row_update     { my $self = shift; $self->{+ROWS}->update(@_) }
sub _row_vivify     { my $self = shift; $self->{+ROWS}->vivify(@_) }
sub _row_clone      { my $self = shift; $self->{+ROWS}->clone_row(@_) }
sub _row_invalidate { my $self = shift; $self->{+ROWS}->invalidate(@_) }
sub _row_cas_state  { my $self = shift; $self->{+ROWS}->cas_state_for(@_) }
sub _row_cas_lost   { my $self = shift; $self->{+ROWS}->cas_lost(@_) }
sub _row_class      { my $self = shift; $self->{+ROWS}->_row_class(@_) }
sub _recompose_row  { my $self = shift; $self->{+ROWS}->_recompose(@_) }

sub _iterator_class {
    my $self    = shift;
    my ($exact) = @_;
    my $class   = $exact // $self->{+DEFAULT_ITERATOR_CLASS};
    my $loaded  = load_class_for_method($class, 'from_generator');
    my $error   = $@;
    croak "Could not load Iterator class '$class': $error"
        unless $loaded;
    croak "Iterator class '$class' must implement DBIx::QuickORM::Role::Iterator"
        unless $class->DOES('DBIx::QuickORM::Role::Iterator');
    croak "Iterator class '$class' must provide from_generator()"
        unless $class->can('from_generator');
    return $class;
}

sub _row_cache_lookup {
    my $self = shift;
    my ($in, $pk, $row_class) = @_;

    $self->_assert_transaction_alignment;

    my $source = $self->source($in)->row_source;

    if (ref($pk) eq 'HASH') {
        my $fields = $source->primary_key // [];
        $pk = [map { $pk->{$_} } @$fields];
    }

    return $self->{+ROWS}->cache_lookup($source, $pk, undef, $row_class);
}

#######################
# {{{ PRIVATE METHODS #
#######################

=pod

=head1 PRIVATE METHODS

=over 4

=item $lineage = $con->_next_lineage

Returns the next immutable row-lineage identifier for this connection.

=cut

sub _next_lineage {
    my $self = shift;
    $self->{+_LINEAGE_COUNTER} //= 0;
    return ++$self->{+_LINEAGE_COUNTER};
}

=pod

=item $scope = $con->_current_row_scope

Returns the active top RowScope.

=item $arrayref = $con->_transaction_stack

=item $arrayref = $con->_row_scope_stack

Return the live controller stacks.

=item $async = $con->_active_async

Returns the primary-connection async statement, if any.

=item $state = $con->_row_state(%params)

Resolves canonical identity and state through the active RowScope, returning a
facade of the requested class.

=item $detached = $con->_snapshot_row($row)

Builds an immutable detached snapshot.

=cut

sub _current_row_scope { $_[0]->{+ROW_SCOPES}->[-1] }

sub _base_row_scope    { $_[0]->{+ROW_SCOPES}->[0] }
sub _transaction_stack { $_[0]->{+TRANSACTIONS} }
sub _row_scope_stack   { $_[0]->{+ROW_SCOPES} }
sub _active_async      { $_[0]->{+IN_ASYNC} }

sub _row_scope_for_query {
    my $self = shift;
    my ($handle) = @_;
    return $self->_base_row_scope if $handle->is_aside || $handle->is_forked;
    return $self->_current_row_scope;
}

sub _assert_row_scope {
    my $self = shift;
    my ($scope, $epoch) = @_;
    croak "The query's RowScope is no longer active" unless $scope && $scope->active;
    croak "The query belongs to an obsolete connection epoch"
        unless $scope->epoch == $self->{+ROW_EPOCH} && (!defined($epoch) || $epoch == $self->{+ROW_EPOCH});
    $self->_assert_transaction_alignment;

    my $current = $self->_current_row_scope;
    croak "The query's RowScope is not in the active scope chain"
        unless $scope == $current || $scope->is_ancestor_of($current);
    croak "The query's RowScope is rollback-only: " . $scope->rollback_only if $scope->rollback_only;
    return $scope;
}

sub _assert_transaction_alignment {
    my $self   = shift;
    my %params = @_;
    $self->pid_check;
    my $managed  = @{$self->{+ROW_SCOPES}} > 1 ? 1 : 0;
    my $database = $self->dialect->in_txn      ? 1 : 0;

    croak "The database has an external transaction that DBIx::QuickORM does not manage"
        if $database && !$managed;
    if ($managed && !$database) {
        $self->_doom_managed_root('database transaction state changed outside DBIx::QuickORM');
        croak "The managed transaction no longer matches the database transaction state";
    }

    my $root = $self->{+ROW_SCOPES}->[1];
    croak "The managed transaction is rollback-only: " . $root->rollback_only
        if $root && $root->rollback_only && !$params{allow_rollback};
    return 1;
}

sub _mark_row_scope_work {
    my $self = shift;
    my ($scope) = @_;
    $self->_assert_transaction_alignment;
    $self->_assert_row_scope($scope, $scope->epoch);
    $scope->mark_work_started unless $scope->kind eq 'base';
    return;
}

sub _row_state {
    my $self = shift;
    return $self->{+ROWS}->state_for(scope => $self->_current_row_scope, @_);
}

sub _snapshot_row {
    my $self = shift;
    return $self->{+ROWS}->snapshot(@_);
}

=pod

=item $bool = $con->_is_transaction_control_sql($sql)

True when a plain SQL string begins with a recognizable transaction-control
statement after comments and string contents are removed.

=item $count = $con->_normalize_retry_count($count)

Validate and normalize an C<auto_retry>/C<auto_retry_txn> retry count. An
undefined count defaults to 1. C<0> is a valid count meaning "no retries" (a
single attempt). Anything that is not a non-negative integer croaks before the
callback ever runs.

=item $bool = $con->_retry_error_allowed($error, $helper, $retry_if)

Apply an explicit retry policy or the helper's native database-category
default.

=item $error = $con->_recover_for_retry($trigger)

Prepare the connection for another attempt, returning a recovery error on
failure.

=item $error = $con->_retry_recovery_error($trigger, $recovery)

Combine a triggering failure and failed recovery without losing either value.

=item $con->_warn_retry($helper, $error, $next_attempt, $max_attempts)

Warn about an actual next attempt without allowing exception stringification
to replace the original failure.

=item $con->_throw_retry_error($error, %context)

Append retry context to a native QuickORM exception, then rethrow the exact
value.

=cut

sub _is_transaction_control_sql {
    my $self = shift;
    my ($sql) = @_;

    return 0 unless defined($sql) && !ref($sql);
    $sql = $self->dialect->_strip_sql_noise($sql);
    $sql =~ s/^\s+//;

    return $sql =~ m{\A(?:
        BEGIN\b
        | START\s+TRANSACTION\b
        | COMMIT\b
        | END\b
        | ROLLBACK\b
        | ABORT\b
        | SAVEPOINT\b
        | RELEASE(?:\s+SAVEPOINT)?\b
        | SET(?:\s+SESSION)?\s+TRANSACTION\b
        | SET\s+SESSION\s+CHARACTERISTICS\s+AS\s+TRANSACTION\b
    )}ix ? 1 : 0;
}

sub _normalize_retry_count {
    my $self = shift;
    my ($count) = @_;

    return 1 unless defined $count;

    croak "auto_retry 'count' must be a non-negative integer, got '$count'"
        if ref($count) || $count !~ m/^\d+$/;

    return $count + 0;
}

sub _retry_error_allowed {
    my $self = shift;
    my ($error, $helper, $retry_if) = @_;

    return $retry_if->($error) ? 1 : 0 if $retry_if;
    return 0 unless blessed($error) && $error->isa('DBIx::QuickORM::Exception::DB');
    return $error->is_transient if $helper eq 'auto_retry_txn';
    return 1                    if $error->is_deadlock || $error->is_serialization_failure || $error->is_lock_timeout;
    return 0;
}

sub _recover_for_retry {
    my $self = shift;
    my ($trigger) = @_;

    my $reconnect =
           blessed($trigger)
        && $trigger->isa('DBIx::QuickORM::Exception::DB')
        && $trigger->is_connection_lost;

    unless ($reconnect) {
        my $alive;
        local $@;
        my $ping_ok = eval {
            $alive = $self->{+DBH} && $self->{+DBH}->ping ? 1 : 0;
            1;
        };
        my $ping_error = $@;
        warn_safely('Connection ping failed while preparing a retry: ' . stringify_safely($ping_error))
            unless $ping_ok;
        $reconnect = 1 unless $ping_ok && $alive;
    }

    return undef unless $reconnect;

    local $@;
    my $ok = eval {
        $self->reconnect;
        1;
    };
    my $error = $@;
    return $ok ? undef : $error;
}

sub _retry_recovery_error {
    my $self = shift;
    my ($trigger, $recovery, $outcome) = @_;

    my @records = (
        DBIx::QuickORM::Connection::Transaction->_error_record(
            value     => $trigger,
            phase     => 'body',
            operation => 'action',
        ),
        DBIx::QuickORM::Connection::Transaction->_error_record(
            value     => $recovery,
            phase     => 'recovery',
            operation => 'reconnect',
        ),
    );
    return DBIx::QuickORM::Connection::Transaction->_error_from_records(
        \@records,
        outcome => $outcome,
    );
}

sub _warn_retry {
    my $self = shift;
    my ($helper, $error, $next_attempt, $max_attempts) = @_;

    my $display = stringify_safely($error);
    $display =~ s{\s+\z}{};

    warn "$helper will retry with attempt $next_attempt of $max_attempts. Exception was: $display\n";
    return;
}

sub _throw_retry_error {
    my $self = shift;
    my ($error, %params) = @_;

    my $helper       = $params{helper};
    my $attempts     = $params{attempts};
    my $retries      = $params{retries};
    my $stop         = $params{stop} // 'policy did not approve replay';
    my $state        = $stop eq 'exhausted' ? 'exhausted' : 'stopped';
    my $detail       = $stop eq 'exhausted' ? ''          : "; $stop";
    my $attempt_word = $attempts == 1       ? 'attempt'   : 'attempts';
    my $retry_word   = $retries == 1        ? 'retry'     : 'retries';

    if (blessed($error) && $error->isa('DBIx::QuickORM::Exception')) {
        $error->_add_retry_context(
            retry_count => $retries,
            context     => "$helper $state after $attempts $attempt_word ($retries $retry_word$detail)",
        );
    }

    die $error;
}

=pod

=item ($count, $retry_if, \%params) = $con->_auto_retry_txn_params(@args)

Normalizes the supported C<auto_retry_txn> calling forms without validating
the retry count, policy, or action.

=item ($error, $stop) = $con->_auto_retry_txn_candidate($txn, $caught)

Select the candidate error after a failed transactional attempt, or return the
reason that its transaction provenance forbids replay.

=cut

sub _auto_retry_txn_candidate {
    my $self = shift;
    my ($txn, $caught) = @_;

    my $never_began = !$txn && blessed($caught);
    $never_began &&= $caught->isa('DBIx::QuickORM::Exception::DB');
    $never_began &&= $caught->transaction_never_began;
    return ($caught, undef) if $never_began;

    return (
        undef,
        $txn && $txn->committed
        ? 'transaction committed; replay not applicable'
        : 'transaction provenance did not permit replay',
    ) unless $txn && $txn->_retryable;

    return ($txn->exception, undef);
}

sub _auto_retry_txn_params {
    my $self = shift;
    croak "Not enough arguments" unless @_;

    my ($count, %params);
    if (@_ == 1 && ref($_[0]) eq 'CODE') {
        $params{action} = $_[0];
    }
    elsif (@_ == 2 && ref($_[0]) eq 'HASH' && ref($_[1]) eq 'CODE') {
        %params         = %{$_[0]};
        $params{action} = $_[1];
        $count          = delete $params{count};
    }
    elsif (@_ == 2 && !ref($_[0]) && defined($_[0]) && $_[0] eq 'action' && ref($_[1]) eq 'CODE') {
        $params{action} = $_[1];
    }
    elsif (@_ == 2 && (ref($_[1]) eq 'CODE' || ref($_[1]) eq 'HASH')) {
        # Preserve invalid positional counts for the normal validator.
        $count = $_[0];
        if   (ref($_[1]) eq 'CODE') { $params{action} = $_[1] }
        else                        { %params         = %{$_[1]} }
    }
    else {
        %params = @_;
        $count  = delete $params{count};
    }

    my $retry_if = delete $params{retry_if};
    return ($count, $retry_if, \%params);
}

=pod

=item $builder = $con->_resolve_sql_builder($builder)

Resolve a short or fully qualified builder class, or adopt a compatible
builder instance. Class instances are cached per connection.

=item $token = $con->_sql_builder_owner_token

Return the connection's opaque, stable SQL-builder ownership token.

=item $con->_rebind_sql_builders

Rebind every live connection-owned builder after reconnect replaces the
dialect object.

=item $con->_reap_sql_builder_instances

Remove collected weak builder entries from the connection registry.

=item $con->_initialize_hooks

Build private effective hook lists from DB, ORM, and direct Connection
configuration.

=item $con->_initialize_connected_state

Initialize configured classes, builders, schema metadata, and Row state after
the primary handle and connect hooks are ready.

=item $dbh = $con->_establish_primary_dbh($purpose)

=item $dbh = $con->_establish_private_dbh($purpose)

Create a DBI handle, establish or reuse the dialect as appropriate, and run
ordered connect hooks. A hook failure closes the unusable handle and rethrows.

=item $selected_or_undef = $con->_assert_database_selection($dialect)

Apply the DB definition's real-name assertion to a primary or private dialect
before application connect hooks and schema introspection can use its handle.

=item $con->_release_primary_epoch

Release the primary handle and advance the Row epoch even when one operation
fails.

=item $con->_quarantine_reconnect_failure($error)

Record the primary reconnect failure, release any replacement handle, and
remove dialect state so partially transitioned Connections cannot be used.

=item $con->_release_private_dbh($dbh, $purpose, $owner_pid)

Run warning-safe disconnect hooks and release an owned aside or fork-child
handle.

=item $context = $con->_hook_context($purpose, $dialect)

Build lifecycle-hook metadata. Primary contexts default to the Connection's
dialect; private-handle callers supply a hook-scoped clone.

=item $observation = $con->_begin_query_event

=item $con->_pause_query_event($observation)

=item $con->_resume_query_event($observation)

=item $metadata = $con->_query_event_metadata($observation, $sql, %params)

=item $con->_finish_query_event($observation, %params)

Allocate timing state only when query hooks exist, produce transport-safe
fork metadata when requested, and invoke each query hook exactly once in the
parent process. Deferred execution pauses its timer while application code
delays result collection.

=item $bool = $con->_has_query_hooks

True when this Connection needs query timing and event metadata.

=item $schema = $con->_build_schema

Introspects and merges the connection-local schema when autofill is enabled.

=item $con->_cleanup_reconnected_schema

Retire temporary and post-snapshot sources after a primary reconnect.

=item $schema = $con->_build_restricted_schema($declared, $only_tables, %introspection)

Build the initial restricted schema while retaining lightweight relation
facts for later exact loading.

=item @tables = $con->_load_tables(\@selectors, %params)

Resolve, introspect, preflight, and install one bounded set of sources.

=item ($catalog, $selected, $snapshot, $live) = $con->_catalog_for_table_selectors(\@selectors, %params)

Resolve exact and pattern selectors against retained relation facts, probing
the live database only for unknown exact names.

=item $con->_select_table_pattern($pattern, \@snapshot, \%selected)

=item ($db_name, $declared_name) = $con->_select_exact_table($name)

Resolve one pattern or exact spelling under restricted schema and autoskip
rules.

=item $con->_preflight_loaded_tables(\@prepared)

=item @tables = $con->_install_loaded_tables(\@prepared)

Validate link rebuilding against a clone, then install and finalize prepared
Table objects in the live connection schema.

=item $tables = $con->_introspect_table_subset(\@catalog)

=item %params = $con->_schema_introspection_params

=item $table = $con->_table_result_by_db_name(\%tables, $db_name)

=item ($schema_key, $table) = $con->_merge_declared_table($table, $declared_name)

=item ($schema_key, $table) = $con->_declared_table_match($orm_name, $db_name)

Build a table subset using the connection's normal introspection policy and
merge the declaration selected by its exact ORM name or unique physical
database name. The authoritative Schema key is carried separately from the
Table object's C<name> attribute.

=item $source = $con->_unload_table($name, $reason, %params)

=item @sources = $con->_retire_schema_sources(\@items)

=item $con->_apply_schema_retirement($schema, \@items)

=item $con->_retire_source($source, $reason)

Preflight and publish an atomic batch of connection-local schema retirements,
then invalidate every live object that still refers to a retired Table
instance. Internal rollback/reconnect cleanup may additionally discard
source-owned definitions and discovery facts while preserving application
declarations as deferred facts.

=item $bool = $con->_autoload_link($source, %lookup)

Load the one unambiguous catalog-known relationship endpoint when bounded
relationship autoload is enabled.

=item $con->_record_txn_loaded_source($name, $mode)

=item $bool = $con->_txn_owns_loaded_source($name)

=item $con->_schema_txn_outcome($scope, $parent_scope, $outcome, $boundary)

Track transaction-local schema growth, promote nested ownership, and retire
sources according to the outer transaction outcome.

=item $con->_initialize_rows

Creates the first connection epoch, base RowScope, and row materializer.

=cut

sub _initialize_connected_state {
    my $self = shift;
    my $orm  = $self->{+ORM};

    $self->{+ASIDES}                  = {};
    $self->{+FORKS}                   = {};
    $self->{+PRIVATE_DIALECT_SOURCES} = {};

    my $handle_base = $self->{+DEFAULT_HANDLE_CLASS} // $orm->default_handle_class // 'DBIx::QuickORM::Handle';
    $self->{+DEFAULT_HANDLE_CLASS} = $self->{+PLUGIN_FACTORY}->configured_class(Handle => $handle_base);

    my $iterator_base = $self->{+DEFAULT_ITERATOR_CLASS} // $orm->default_iterator_class // 'DBIx::QuickORM::Iterator';
    $self->{+DEFAULT_ITERATOR_CLASS} = $self->{+PLUGIN_FACTORY}->configured_class(Iterator => $iterator_base);
    $self->_iterator_class;

    $self->{+SQL_BUILDER_CACHE}       = {};
    $self->{+SQL_BUILDER_INSTANCES}   = {};
    $self->{+SQL_BUILDER_OWNER_TOKEN} = [];
    my $builder_config = $self->{+DEFAULT_SQL_BUILDER};
    $builder_config = $orm->default_sql_builder unless defined $builder_config;
    $builder_config //= 'Internal';
    $self->{+DEFAULT_SQL_BUILDER} = $self->_resolve_sql_builder($builder_config);

    $self->{+TRANSACTIONS} = [];
    $self->{+SCHEMA}       = $self->_build_schema;
    my %initial_tables = map {
        my $entry = $_->[-1];
        $entry->{db_name} => {%$entry};
    } values %{$self->{+SCHEMA}->table_catalog // {}};
    @initial_tables{map { $_->db_name } $self->{+SCHEMA}->tables} = map {
        +{
            db_name => $_->db_name,
            type    => $_->is_view ? 'view' : 'table',
            is_temp => $_->is_temp ? 1      : 0,
        }
    } $self->{+SCHEMA}->tables;
    $self->{+INITIAL_TABLES} = \%initial_tables;
    $self->{+AUTOLOAD_LINKS} =
        exists($self->{+AUTOLOAD_LINKS})
        ? normalize_bool($self->{+AUTOLOAD_LINKS}, "Connection 'autoload_links'")
        : ($self->{+SCHEMA}->restricted ? 1 : 0);

    $self->{+DEDUP} = 1                       unless defined $self->{+DEDUP};
    $self->{+CACHE} = $self->{+DEDUP} ? 1 : 0 unless defined $self->{+CACHE};
    croak "Row caching requires deduplication" if $self->{+CACHE} && !$self->{+DEDUP};

    $self->_initialize_rows;
    return;
}

sub _initialize_hooks {
    my $self = shift;
    my $db   = $self->{+ORM}->db;
    my %slot = (
        on_connect    => ON_CONNECT(),
        on_disconnect => ON_DISCONNECT(),
        on_query      => ON_QUERY(),
    );

    for my $name (qw/on_connect on_disconnect on_query/) {
        my $allow_sql = $name eq 'on_query' ? 0 : 1;
        my @effective;
        for my $source ($db, $self->{+ORM}) {
            next unless $source->can($name);
            my $entries = normalize_hook_list($name => $source->$name(), allow_sql => $allow_sql);
            push @effective => @$entries;
        }
        my $local = normalize_hook_list($name => $self->{$slot{$name}}, allow_sql => $allow_sql);
        push @effective => @$local;
        $self->{$slot{$name}} = \@effective;
    }
    return;
}

sub _establish_primary_dbh {
    my $self = shift;
    my ($purpose) = @_;
    my $dbh;

    my $ok;
    my $error;
    {
        local $@;
        $ok = eval {
            $dbh = $self->{+ORM}->db->new_dbh;
            $self->{+DBH} = $dbh;

            # Dialect construction performs all required internal setup before
            # application connect hooks see this handle.
            $self->{+DIALECT} = $self->_build_dialect;
            $self->_assert_database_selection($self->{+DIALECT});
            run_connect_hooks($self->{+ON_CONNECT}, $dbh, $self->_hook_context($purpose));
            1;
        };
        $error = $@;
    }
    unless ($ok) {
        delete $self->{+DBH};
        delete $self->{+DIALECT};
        $self->_cleanup_failed_dbh($dbh, $purpose);
        die $error;
    }
    delete $self->{+CONNECTION_ERROR}
        unless $purpose eq 'reconnect';
    return $dbh;
}

sub _establish_private_dbh {
    my $self           = shift;
    my ($purpose)      = @_;
    my $dbh            = $self->{+ORM}->db->new_dbh;
    my $dialect_source = $self->{+DIALECT};

    my $ok;
    my $error;
    {
        local $@;
        $ok = eval {
            my $dialect = $dialect_source->clone_for_dbh($dbh);
            $self->_assert_database_selection($dialect);
            run_connect_hooks($self->{+ON_CONNECT}, $dbh, $self->_hook_context($purpose, $dialect));
            1;
        };
        $error = $@;
    }
    unless ($ok) {
        $self->_cleanup_failed_dbh($dbh, $purpose);
        die $error;
    }
    $self->{+PRIVATE_DIALECT_SOURCES}->{refaddr($dbh)} = $dialect_source;
    return $dbh;
}

sub _assert_database_selection {
    my $self = shift;
    my ($dialect) = @_;

    return $dialect->_assert_database_selection($self->{+ORM}->db->asserted_db_name);
}

sub _cleanup_failed_dbh {
    my $self = shift;
    my ($dbh, $purpose) = @_;
    return unless $dbh;

    my $ok;
    my $error;
    {
        local $@;
        $ok    = eval { $dbh->disconnect; 1 };
        $error = $@;
    }
    warn_safely("Failed to disconnect unusable $purpose database handle after connect failure: " . stringify_safely($error))
        unless $ok;
    return;
}

sub _release_private_dbh {
    my $self = shift;
    my ($dbh, $purpose, $owner_pid) = @_;
    return unless $dbh;

    my $dialect_source = delete $self->{+PRIVATE_DIALECT_SOURCES}->{refaddr($dbh)};
    unless ($owner_pid == $$) {
        $dbh->{InactiveDestroy} = 1;
        return;
    }

    $dialect_source //= $self->{+DIALECT};
    my ($hooks_ok, $hooks_error);
    {
        local $@;
        $hooks_ok = eval {
            my $dialect = $dialect_source->clone_for_dbh($dbh);
            $self->_run_disconnect_hooks($dbh, $purpose, $dialect);
            1;
        };
        $hooks_error = $@;
    }
    warn_safely("Failed to run disconnect hooks for $purpose database handle: " . stringify_safely($hooks_error))
        unless $hooks_ok;

    my $ok;
    my $error;
    {
        local $@;
        $ok    = eval { $dbh->disconnect; 1 };
        $error = $@;
    }
    warn_safely("Failed to disconnect $purpose database handle: " . stringify_safely($error))
        unless $ok;
    return;
}

sub _run_disconnect_hooks {
    my $self = shift;
    my ($dbh, $purpose, $dialect) = @_;
    return if ${^GLOBAL_PHASE} eq 'DESTRUCT';

    my $active;
    {
        local $@;
        my $ok = eval {
            $active = $dbh->{Active} ? 1 : 0;
            1;
        };
        # Cleanup cannot make a useful decision when a driver refuses to
        # expose Active. Treat the handle as already unavailable.
        return unless $ok;
    }
    return unless $active;

    $dialect //= $self->{+DIALECT};
    run_disconnect_hooks($self->{+ON_DISCONNECT}, $dbh, $self->_hook_context($purpose, $dialect));
    return;
}

sub _cleanup_reconnected_schema {
    my $self       = shift;
    my $schema     = $self->{+SCHEMA} or return;
    my %discovered = %{$schema->discovered_tables // {}};

    # Enumerate declaration pairs so each retirement item carries the
    # authoritative Schema key. Recovering a name from the Table object would
    # make Schema removal a no-op for a declaration whose key differs from
    # the object's own name, leaving a loaded key pointing at a retired
    # source that additive loading could not repair.
    my @remove = grep {
        my (undef, $source) = @$_;
        $source->is_temp || $discovered{$source->db_name};
    } $schema->_loaded_table_declarations;
    my (@items, %seen);

    for my $declaration (@remove) {
        my ($name, $source) = @$declaration;
        $seen{$name} = 1;
        push @items => {
            name             => $name,
            source           => $source,
            reason           => "connection-local source '$name' retired during reconnect",
            drop_origin      => 1,
            forget_discovery => 1,
            forget_catalog   => $source->is_temp ? 1 : 0,
        };
    }

    for my $entry (values %discovered) {
        my $name = $schema->_canonical_table_spelling($entry->{db_name});
        next if $seen{$name}++;
        push @items => {
            name             => $name,
            entry            => $entry,
            drop_origin      => 1,
            forget_discovery => 1,
        };
    }

    for my $entries (values %{$schema->table_catalog // {}}) {
        for my $entry (grep { $_->{is_temp} } @$entries) {
            my $name = $schema->_canonical_table_spelling($entry->{db_name});
            next if $seen{$name}++;
            push @items => {
                name             => $name,
                entry            => $entry,
                drop_origin      => 1,
                forget_discovery => 1,
                forget_catalog   => 1,
            };
        }
    }

    $self->_retire_schema_sources(\@items) if @items;
    return;
}

sub _hook_context {
    my $self = shift;
    my ($purpose, $dialect) = @_;
    return {
        dialect => $dialect // $self->{+DIALECT},
        db      => $self->{+ORM}->db,
        purpose => $purpose,
        pid     => $$,
    };
}

sub _begin_query_event {
    my $self = shift;
    return undef unless $self->_has_query_hooks;
    return undef if $self->{+QUERY_HOOK_ACTIVE};
    return {duration => 0, started => time};
}

sub _pause_query_event {
    my $self = shift;
    my ($observation) = @_;
    return unless $observation;
    return unless exists $observation->{started};
    $observation->{duration} += time - delete $observation->{started};
    return;
}

sub _resume_query_event {
    my $self = shift;
    my ($observation) = @_;
    return unless $observation;
    $observation->{started} = time
        unless exists $observation->{started};
    return;
}

sub _has_query_hooks { @{$_[0]->{+ON_QUERY}} ? 1 : 0 }

sub _query_event_metadata {
    my $self = shift;
    my ($observation, $sql) = @_;
    return undef unless $observation;

    return {
        statement => $sql->{statement},
        binds     => $self->_query_bind_values($sql),
        duration  => $observation->{duration} + (exists($observation->{started}) ? time - $observation->{started} : 0),
        pid       => $$,
    };
}

sub _finish_query_event {
    my $self = shift;
    my ($observation, %params) = @_;
    return unless $observation;
    return if $observation->{finished}++;

    my $metadata = $params{metadata} // $self->_query_event_metadata($observation, $params{sql});
    my $event    = {
        statement  => $metadata->{statement},
        binds      => $metadata->{binds},
        duration   => $metadata->{duration},
        source     => $params{source},
        connection => $self,
        pid        => $metadata->{pid},
        error      => $params{error},
    };
    local $self->{+QUERY_HOOK_ACTIVE} = ($self->{+QUERY_HOOK_ACTIVE} // 0) + 1;
    run_query_hooks($self->{+ON_QUERY}, $event);
    return;
}

sub _query_bind_values {
    my $self = shift;
    my ($sql) = @_;
    my @binds;
    for my $bind (@{$sql->{bind} // []}) {
        my $value =
            exists($bind->{sent_value})
            ? $bind->{sent_value}
            : $bind->{value};
        $value = stringify_safely($value, 'Bind value') if defined($value) && ref($value);
        push @binds => $value;
    }
    return \@binds;
}

sub _sql_builder_owner_token {
    my $self = shift;
    return $self->{+SQL_BUILDER_OWNER_TOKEN};
}

sub _resolve_sql_builder {
    my $self = shift;
    my ($spec) = @_;

    my ($builder, $class);
    if (!ref($spec)) {
        croak 'A SQL builder class name must be a defined non-empty scalar'
            unless defined($spec) && length($spec);
        $class = load_class($spec, 'DBIx::QuickORM::SQLBuilder')
            or croak "Could not load SQL builder '$spec': $@";
        croak "SQL Builder class '$class' does not implement the 'DBIx::QuickORM::Role::SQLBuilder' role"
            unless $class->DOES('DBIx::QuickORM::Role::SQLBuilder');
        return $self->{+SQL_BUILDER_CACHE}->{$class}
            if $self->{+SQL_BUILDER_CACHE}->{$class};
        $self->_reap_sql_builder_instances;
        $builder = $class->new(dialect => $self->{+DIALECT});
    }
    else {
        $builder = $spec;
        croak "SQL Builder '$builder' does not implement the 'DBIx::QuickORM::Role::SQLBuilder' role"
            unless blessed($builder) && $builder->DOES('DBIx::QuickORM::Role::SQLBuilder');

        my $owner = $builder->_qorm_owner_token;
        if ($owner && refaddr($owner) == refaddr($self->{+SQL_BUILDER_OWNER_TOKEN})) {
            my $dialect = $builder->dialect;
            my $current = $dialect
                && refaddr($dialect) == refaddr($self->{+DIALECT});
            croak 'SQL builder instance is bound to a stale dialect'
                unless $current;
            return $builder;
        }

        $self->_reap_sql_builder_instances;
    }

    croak "SQL Builder '$builder' does not implement the 'DBIx::QuickORM::Role::SQLBuilder' role"
        unless blessed($builder) && $builder->DOES('DBIx::QuickORM::Role::SQLBuilder');
    $builder->_qorm_bind_dialect($self->{+DIALECT}, $self);

    my $id = refaddr($builder);
    $self->{+SQL_BUILDER_INSTANCES}->{$id} = $builder;
    weaken($self->{+SQL_BUILDER_INSTANCES}->{$id});
    $self->{+SQL_BUILDER_CACHE}->{$class} = $builder if $class;
    return $builder;
}

sub _rebind_sql_builders {
    my $self     = shift;
    my $builders = $self->{+SQL_BUILDER_INSTANCES} // return;
    $self->_reap_sql_builder_instances;
    for my $id (keys %$builders) {
        my $builder = $builders->{$id};
        $builder->_qorm_rebind_dialect($self->{+DIALECT}, $self);
    }
    return;
}

sub _reap_sql_builder_instances {
    my $self     = shift;
    my $builders = $self->{+SQL_BUILDER_INSTANCES} // return;
    delete $builders->{$_} for grep { !$builders->{$_} } keys %$builders;
    return;
}

sub _build_schema {
    my $self          = shift;
    my $orm           = $self->{+ORM};
    my $autofill      = $orm->autofill or return $orm->schema->clone;
    my $declared      = $orm->schema;
    my %introspection = $self->_schema_introspection_params;
    my $only_tables   = $self->{+ONLY_TABLES};
    unless (defined $only_tables) {
        my $schema = $self->{+DIALECT}->build_schema_from_db(%introspection);
        return $declared ? $schema->merge($declared) : $schema->clone;
    }
    return $self->_build_restricted_schema($declared, $only_tables, %introspection);
}

sub _build_restricted_schema {
    my $self = shift;
    my ($declared, $only_tables, %introspection) = @_;
    my %declared_tables =
        $declared
        ? map { @$_ } $declared->_table_declarations
        : ();
    my $catalog   = $self->{+DIALECT}->table_catalog_from_db(%introspection);
    my $selection = select_table_catalog(
        $only_tables,
        $catalog,
        \%declared_tables,
        $introspection{autofill},
    );

    my $introspected = $self->{+DIALECT}->build_table_subset_from_db(
        $selection->{selected_catalog},
        %introspection,
    );
    $self->{+DIALECT}->_finalize_tables_from_db($introspected, %introspection);

    my %loaded_declared   = map { $_ => $selection->{selected_declared}->{$_}->clone } keys %{$selection->{selected_declared}};
    my %deferred_declared = map { $_ => $selection->{deferred_declared}->{$_}->clone } keys %{$selection->{deferred_declared}};

    my $loaded_tables = $declared
        ? merge_hash_of_objs(
        $declared->_rekey_tables($introspected, \%loaded_declared),
        \%loaded_declared,
        )
        : $introspected;

    my %table_name_map = %{$selection->{table_name_map}};
    for my $declaration (
        (map { [$_, $loaded_tables->{$_}] } keys %$loaded_tables),
        (map { [$_, $deferred_declared{$_}] } keys %deferred_declared),
        )
    {
        my ($name, $table) = @$declaration;
        $table_name_map{$name} = $name;
        $table_name_map{$table->db_name} = $name;
    }

    my %schema_params = (
        tables                    => $loaded_tables,
        restricted                => 1,
        deferred_tables           => \%deferred_declared,
        table_catalog             => $selection->{catalog},
        discovered_tables         => {},
        pending_links             => [],
        pending_links_by_endpoint => {},
        table_name_map            => \%table_name_map,
    );

    return $declared
        ? $declared->clone(%schema_params)
        : DBIx::QuickORM::Schema->new(%schema_params);
}

sub _load_tables {
    my $self = shift;
    my ($selectors, %params) = @_;
    $self->pid_and_async_check;
    my $schema = $self->{+SCHEMA};
    $self->{+ORM}->autofill
        or croak 'Schema table loading requires an autofilled ORM';

    my $has_pattern = grep { ref($_) eq 'Regexp' } @$selectors;
    croak 'Pattern-based table loading cannot run inside an ORM-managed transaction'
        if $has_pattern && @{$self->{+TRANSACTIONS}};
    croak 'load_all() cannot run inside an ORM-managed transaction'
        if $params{mode} eq 'load_all' && @{$self->{+TRANSACTIONS}};

    my ($catalog, $selected_db, $snapshot_by_db, $live_by_db, $exact) = $self->_catalog_for_table_selectors($selectors, %params);
    return unless @$catalog;

    $self->{+DIALECT}->clear_schema_cache;
    my $built = $self->_introspect_table_subset($catalog);
    my @prepared;
    for my $db_name (sort keys %$selected_db) {
        my $table = $self->_table_result_by_db_name($built, $db_name, $catalog)
            or croak "Introspection did not return database relation '$db_name'";
        my $declared_name =
              $exact->{$db_name}
            ? $exact->{$db_name}->{declared_name}
            : undef;
        my ($name, $merged) = $self->_merge_declared_table($table, $declared_name);
        next if $schema->maybe_table($name);
        push @prepared => [
            $name,
            $merged,
            (
                  $live_by_db->{$db_name} && !$snapshot_by_db->{$db_name}
                ? $live_by_db->{$db_name}->[-1]
                : undef
            ),
        ];
    }

    my $autorow_plans = $self->_preflight_loaded_tables(\@prepared);
    my @loaded        = $self->_install_loaded_tables(\@prepared, $autorow_plans);
    if (@{$self->{+TRANSACTIONS}}) {
        $self->_record_txn_loaded_source($_->[0], $params{mode})
            for @prepared;
    }
    return wantarray ? @loaded : $loaded[-1];
}

sub _catalog_for_table_selectors {
    my $self = shift;
    my ($selectors, %params) = @_;
    my $schema     = $self->{+SCHEMA};
    my $discovered = $schema->discovered_tables // {};

    my @snapshot = map { @{$schema->table_catalog->{$_}} }
        sort keys %{$schema->table_catalog // {}};
    push @snapshot => values %$discovered
        if $params{snapshot_only};
    my %snapshot_by_db;
    push @{$snapshot_by_db{$_->{db_name}}} => $_ for @snapshot;

    my (%selected_db, %exact, @unknown);
    for my $selector (@$selectors) {
        if (ref($selector) eq 'Regexp') {
            $self->_select_table_pattern($selector, \@snapshot, \%selected_db);
            next;
        }
        my ($db_name, $declared_name) = $self->_select_exact_table($selector);
        next unless defined $db_name;
        $exact{$db_name} = {
            selector      => $selector,
            declared_name => $declared_name,
        };
        $snapshot_by_db{$db_name} || $discovered->{$db_name}
            ? $selected_db{$db_name} = 1
            : push(@unknown => $db_name);
    }

    my %live_by_db;
    if (keys(%selected_db) || (@unknown && !$params{snapshot_only})) {
        $self->{+DIALECT}->clear_schema_cache;
        my $live = $self->{+DIALECT}->table_catalog_from_db;
        push @{$live_by_db{$_->{db_name}}} => $_ for @$live;
    }

    unless ($params{snapshot_only}) {
        for my $db_name (@unknown) {
            next unless $live_by_db{$db_name};
            $selected_db{$db_name} = 1;
        }
    }

    my @missing = grep { !$selected_db{$_} } @unknown;
    for my $db_name (keys %selected_db) {
        next if $live_by_db{$db_name};
        if (exists($exact{$db_name})) {
            push @missing => $db_name;
        }
        delete $selected_db{$db_name};
    }
    my %missing;
    @missing = grep { !$missing{$_}++ } @missing;
    croak 'Unknown database relation(s): ' . join(', ' => map { "'" . (exists($exact{$_}) ? $exact{$_}->{selector} : $_) . "'" } @missing)
        if @missing;

    my @catalog;
    for my $db_name (sort keys %selected_db) {
        push @catalog => @{$live_by_db{$db_name}};
    }
    return (\@catalog, \%selected_db, \%snapshot_by_db, \%live_by_db, \%exact);
}

sub _select_table_pattern {
    my $self = shift;
    my ($selector, $snapshot, $selected) = @_;
    my $schema   = $self->{+SCHEMA};
    my $autofill = $self->{+ORM}->autofill;
    for my $entry (@$snapshot) {
        my $db_name = $entry->{db_name};
        next unless length($db_name // '');
        my $orm_name = $schema->_canonical_table_spelling($db_name);
        next unless $db_name =~ $selector || $orm_name =~ $selector;
        next if table_is_skipped($autofill, $db_name, $orm_name);
        next if $schema->maybe_table($orm_name);
        $selected->{$db_name} = 1;
    }
    return;
}

sub _select_exact_table {
    my $self       = shift;
    my ($selector) = @_;
    my $schema     = $self->{+SCHEMA};
    my $autofill   = $self->{+ORM}->autofill;
    my $orm_name   = $schema->_canonical_table_spelling($selector);
    return undef if $schema->maybe_table($orm_name);

    my ($declared_name, $declared);
    if (my $declared_schema = $self->{+ORM}->schema) {
        my @declarations = $declared_schema->_table_declarations;
        my ($match)      = grep { $_->[0] eq $selector } @declarations;
        ($match) = grep { $_->[0] eq $orm_name } @declarations
            if !$match && $orm_name ne $selector;
        ($match) = grep { $_->[1]->db_name eq $selector } @declarations
            unless $match;
        ($declared_name, $declared) = @$match if $match;
    }

    my $db_name = $declared ? $declared->db_name : $selector;
    croak "Table '$selector' is excluded by autoskip and cannot be loaded exactly"
        if table_is_skipped($autofill, $selector, $orm_name, $db_name);
    return ($db_name, $declared_name);
}

sub _preflight_loaded_tables {
    my $self       = shift;
    my ($prepared) = @_;
    my $candidate  = $self->{+SCHEMA}->clone;
    for my $item (@$prepared) {
        $candidate->_install_table($item->[0], $item->[1]->clone);
        $candidate->_record_discovered_table($item->[2]) if $item->[2];
    }
    $candidate->_rebuild_links;
    return $candidate->_plan_autorows;
}

sub _install_loaded_tables {
    my $self = shift;
    my ($prepared, $autorow_plans) = @_;
    my $schema = $self->{+SCHEMA};
    my @loaded;
    for my $item (@$prepared) {
        my ($name, $table, $discovered) = @$item;
        $schema->_install_table($name, $table);
        $schema->_record_discovered_table($discovered) if $discovered;
        push @loaded => $table;
    }
    $schema->_rebuild_links;
    $schema->_install_autorow_plans($autorow_plans);
    return @loaded;
}

sub _introspect_table_subset {
    my $self          = shift;
    my ($catalog)     = @_;
    my %introspection = $self->_schema_introspection_params;
    my $tables        = $self->{+DIALECT}->build_table_subset_from_db(
        $catalog,
        %introspection,
    );
    $self->{+DIALECT}->_finalize_tables_from_db($tables, %introspection);
    return $tables;
}

sub _schema_introspection_params {
    my $self     = shift;
    my $orm      = $self->{+ORM};
    my $autofill = $orm->autofill
        or croak 'Schema introspection requires an autofilled ORM';

    my %no_volatile;
    if (my $configured = $autofill->no_volatile) {
        if (ref($configured) eq 'ARRAY') { $no_volatile{$_} = 1 for @$configured }
        else                             { $no_volatile{'*'} = 1 }
    }
    if (my $declared = $orm->schema) {
        for my $declaration ($declared->_table_declarations) {
            my ($name, $table) = @$declaration;
            next unless $table->can('no_volatile') && $table->no_volatile;
            $no_volatile{$_} = 1 for $name, $table->name, $table->db_name;
        }
    }
    return (
        autofill    => $autofill,
        no_volatile => \%no_volatile,
    );
}

sub _table_result_by_db_name {
    my $self = shift;
    my ($tables, $db_name, $catalog) = @_;
    my @matches = grep { $_->db_name eq $db_name } values %$tables;
    return $matches[0] if @matches == 1;

    my ($wanted) = reverse grep { $_->{db_name} eq $db_name } @{$catalog // []};
    if ($wanted) {
        my @exact = grep { ($_->is_temp ? 1 : 0) == ($wanted->{is_temp} ? 1 : 0) && ($_->is_view ? 'view' : 'table') eq ($wanted->{type} // 'table') } @matches;
        return $exact[0] if @exact == 1;
    }

    return undef unless @matches;
    croak "Introspection returned ambiguous relation '$db_name' as: " . join(', ' => map { "'" . $_->name . "'" } sort { $a->name cmp $b->name } @matches);
}

sub _merge_declared_table {
    my $self = shift;
    my ($table, $declared_name) = @_;
    my ($name,  $match)         = $self->_declared_table_match($declared_name // $table->name, $table->db_name);
    return ($match ? $name : $table->name, $match ? $table->merge($match->clone) : $table);
}

sub _declared_table_match {
    my $self = shift;
    my ($orm_name, $db_name) = @_;
    my $declared = $self->{+ORM}->schema or return undef;

    my @declarations = $declared->_table_declarations;
    my ($match)      = grep { $_->[0] eq $orm_name && $_->[1]->db_name eq $db_name } @declarations;
    ($match) = grep { $_->[1]->db_name eq $db_name } @declarations
        unless $match;
    return $match ? @$match : ();
}

sub _unload_table {
    my $self = shift;
    my ($name, $reason, %params) = @_;
    return $self->_retire_schema_sources([
        {
            name   => $name,
            reason => $reason,
            %params,
        },
    ]);
}

sub _retire_schema_sources {
    my $self = shift;
    my ($items) = @_;
    return unless @$items;

    my $schema = $self->{+SCHEMA};
    my (@prepared, %seen);
    for my $item (@$items) {
        my $name = $schema->_canonical_table_spelling($item->{name});
        croak "Schema retirement contains duplicate source '$name'"
            if $seen{$name}++;

        my $source = $item->{source};
        $source //= $schema->maybe_table($name)
            if defined $item->{reason};
        croak "Table '$item->{name}' is not currently loaded"
            if defined($item->{reason}) && !$source;

        my $entry = $item->{entry};
        $entry = {
            db_name => $source->db_name,
            type    => $source->is_view ? 'view' : 'table',
            is_temp => $source->is_temp ? 1      : 0,
        } if $source;
        $entry = {%$entry} if $entry;

        push @prepared => {
            %$item,
            name   => $name,
            source => $source,
            entry  => $entry,
        };
    }

    my $candidate = $schema->clone;
    $candidate->_begin_restriction;
    $self->_apply_schema_retirement($candidate, \@prepared);
    $candidate->_rebuild_links;
    my $autorow_plans = $candidate->_plan_autorows;
    my $restrict =
           $schema->restricted
        || (grep { $_->{begin_restriction} } @prepared)
        || @{$candidate->pending_links};

    $schema->_begin_restriction if $restrict && !$schema->restricted;
    $self->_apply_schema_retirement($schema, \@prepared);
    $schema->_rebuild_links;
    $schema->_install_autorow_plans($autorow_plans);

    my @retired;
    for my $item (@prepared) {
        my $source = $item->{source} or next;
        $self->_retire_source($source, $item->{reason});
        push @retired => $source;
    }
    return wantarray ? @retired : $retired[-1];
}

sub _apply_schema_retirement {
    my $self = shift;
    my ($schema, $items) = @_;

    $schema->_clear_materialized_links;
    for my $item (@$items) {
        $schema->_drop_link_origin($item->{name})
            if $item->{drop_origin};
    }
    $schema->_retain_declared_link_definitions($self->{+ORM}->schema)
        if grep { $_->{drop_origin} } @$items;
    $schema->remove_table($_->{name})
        for grep { $_->{source} } @$items;

    for my $item (@$items) {
        my $name    = $item->{name};
        my $entry   = $item->{entry};
        my $db_name = $entry ? $entry->{db_name} : $name;

        $schema->_forget_discovery_entries($name)
            if $item->{forget_discovery};
        $schema->_forget_catalog_entry($entry)
            if $item->{forget_catalog} && $entry;

        my ($declared_name, $match) = $self->_declared_table_match($name, $db_name);
        $schema->_defer_declared_table($declared_name, $match) if $match;

        my $remember_initial = $entry ? 1 : 0;
        $remember_initial &&= !$item->{forget_catalog};
        $remember_initial &&= $self->{+INITIAL_TABLES}->{$entry->{db_name}} ? 1 : 0
            if $entry;
        $schema->_remember_catalog_entry($entry)
            if $remember_initial;
        $schema->_record_discovered_table({%$entry})
            if !$remember_initial && $entry && !$item->{forget_discovery};

        $schema->_remember_table_spelling($name, $db_name);

        my $remember_linked = $entry ? 1 : 0;
        $remember_linked &&= $schema->restricted;
        $remember_linked &&= $schema->_link_definitions_reference_table($name);
        $remember_linked &&= !$schema->table_is_deferred($name);
        $schema->_remember_catalog_entry($entry)
            if $remember_linked;
    }
    return;
}

sub _retire_source {
    my $self = shift;
    my ($source, $reason) = @_;
    $source->_retire($reason);
    $_->retire_source($source, $reason)
        for grep { $_->active } @{$self->{+ROW_SCOPES}};
    return;
}

sub _autoload_link {
    my $self = shift;
    my ($source, %params) = @_;
    return 0 unless $self->{+AUTOLOAD_LINKS};
    my $target = $self->{+SCHEMA}->_pending_link_target($source, %params)
        or return 0;
    $self->_load_tables(
        [$target],
        mode          => 'traversal',
        snapshot_only => 1,
    );
    return 1;
}

sub _record_txn_loaded_source {
    my $self = shift;
    my ($name, $mode) = @_;
    my $scope = $self->{+ROW_SCOPES}->[-1];
    return unless $scope && $scope->kind ne 'base';
    $mode = $mode eq 'traversal' ? 'traversal' : 'explicit';
    $scope->loaded_sources->{$name} //= $mode;
    return;
}

sub _txn_owns_loaded_source {
    my $self = shift;
    my ($name) = @_;
    for my $scope (reverse @{$self->{+ROW_SCOPES}}) {
        next     if $scope->kind eq 'base';
        return 1 if exists $scope->loaded_sources->{$name};
    }
    return 0;
}

sub _schema_txn_outcome {
    my $self = shift;
    my ($scope, $parent, $outcome, $boundary) = @_;
    my $loaded = $scope->loaded_sources;

    if ($boundary ne 'root' && $parent && $outcome eq 'committed') {
        for my $name (keys %$loaded) {
            $parent->loaded_sources->{$name} //= $loaded->{$name};
        }
        return;
    }

    my @remove =
        $boundary eq 'root' && $outcome eq 'committed'
        ? grep { $loaded->{$_} eq 'explicit' } keys %$loaded
        : keys %$loaded;
    my @items;
    for my $name (@remove) {
        my $schema     = $self->{+SCHEMA};
        my $catalog    = $schema->table_catalog     // {};
        my $discovered = $schema->discovered_tables // {};
        my $source     = $schema->maybe_table($name);
        next if !$source && $outcome eq 'committed';

        my $entry;
        if ($source) {
            my $wanted = {
                db_name => $source->db_name,
                type    => $source->is_view ? 'view' : 'table',
                is_temp => $source->is_temp ? 1      : 0,
            };
            ($entry) = grep { $schema->_catalog_entries_match($_, $wanted) } @{$catalog->{$source->db_name} // []};
        }
        unless ($entry) {
            ($entry) = map { $discovered->{$_} }
                grep { $schema->_canonical_table_spelling($_) eq $name }
                sort keys %$discovered;
        }
        unless ($entry) {
            ($entry) = grep { $schema->_canonical_table_spelling($_->{db_name}) eq $name }
                map { @{$catalog->{$_}} }
                sort keys %$catalog;
        }
        push @items => {
            name   => $name,
            source => $source,
            entry  => $entry,
            (
                $source
                ? (
                    reason => $outcome eq 'committed'
                    ? "transaction-local source '$name' retired after transaction completion"
                    : "transaction-local source '$name' retired after transaction rollback",
                    )
                : ()
            ),
            (
                $outcome eq 'committed'
                ? ()
                : (
                    drop_origin      => 1,
                    forget_discovery => 1,
                )
            ),
        };
    }
    $self->_retire_schema_sources(\@items) if @items;
    return;
}

sub _initialize_rows {
    my $self = shift;
    $self->{+ROW_EPOCH}         = 1;
    $self->{+ROW_SCOPE_COUNTER} = 1;
    my $base_scope = DBIx::QuickORM::RowScope->new(
        connection => $self,
        id         => $self->{+ROW_SCOPE_COUNTER},
        kind       => 'base',
        epoch      => $self->{+ROW_EPOCH},
        dedup      => $self->{+DEDUP},
        cache      => $self->{+CACHE},
    );
    $self->{+ROW_SCOPES} = [$base_scope];
    $self->{+ROWS}       = DBIx::QuickORM::Connection::Rows->new(connection => $self);
    return;
}

=pod

=item $dialect = $con->_build_dialect

Construct a fresh dialect instance bound to the current C<dbh>. Used at init
time and again by C<reconnect> so the dialect never operates on a dead handle.

=cut

sub _build_dialect {
    my $self = shift;

    my $db = $self->{+ORM}->db;
    return $db->dialect->new(dbh => $self->{+DBH}, db_name => $db->db_name);
}

=pod

=item $con->_txn_guards(\%params)

Croaks when a missing database handle, an active primary-connection async
query, or a transaction-state mismatch makes a new boundary unsafe.

=cut

sub _txn_guards {
    my $self = shift;
    my ($params) = @_;

    croak "Cannot start a transaction, the connection is not connected" unless $self->{+DBH};
    croak "Cannot start a transaction while there is an active async query" if $self->{+IN_ASYNC} && !$self->{+IN_ASYNC}->done;
    return $self->_assert_transaction_alignment;
}

=pod

=item ($boundary, $scope) = $con->_start_txn_scope(%params)

Starts the database boundary and pushes its RowScope, recovering if scope
construction fails.

=item $txn = $con->_new_txn_facade($boundary, $scope, $trace, $params)

Constructs and pushes the public transaction facade.

=item $con->_recover_txn_facade_failure($boundary, $scope, $transaction_depth, $error)

Rolls back a boundary whose public facade could not be constructed.

=cut

sub _start_txn_scope {
    my $self     = shift;
    my %params   = @_;
    my $boundary = $self->_txn_begin;
    my $scope;

    local $@;
    my $scope_ok    = eval { $scope = $self->_push_row_scope($boundary, internal => $params{internal}); 1 };
    my $scope_error = $@;
    unless ($scope_ok) {
        my @records = DBIx::QuickORM::Connection::Transaction->_error_record(
            value     => $scope_error,
            phase     => 'scope',
            operation => 'construct_scope',
        );
        my ($outcome, $recovery_records) = $self->_txn_resolve_boundary(
            $boundary,
            'rolled_back',
            phase => 'recovery',
        );
        push @records => @$recovery_records if $recovery_records;
        if ($outcome eq 'unknown') {
            $self->_doom_managed_root('new transaction scope could not be constructed or recovered')
                unless $boundary->{mode} eq 'root';
            $self->_quarantine_row_epoch if $boundary->{mode} eq 'root';
        }
        die DBIx::QuickORM::Connection::Transaction->_error_from_records(
            \@records,
            outcome => $outcome,
        );
    }

    return ($boundary, $scope);
}

sub _new_txn_facade {
    my $self = shift;
    my ($boundary, $scope, $trace, $params) = @_;
    my $txn = DBIx::QuickORM::Connection::Transaction->new(
        id               => $self->{+_TXN_COUNTER}++,
        connection       => $self,
        savepoint        => $boundary->{savepoint},
        boundary         => $boundary->{mode},
        scope            => $scope,
        trace            => $trace,
        loaded_sources   => $scope->loaded_sources,
        on_failure       => $params->{on_failure},
        on_success       => $params->{on_success},
        on_completion    => $params->{on_completion},
        verbose          => $params->{verbose},
        after_commit     => $params->{after_commit},
        after_rollback   => $params->{after_rollback},
        after_completion => $params->{after_completion},
    );

    my $txns = $self->{+TRANSACTIONS};
    push @$txns => $txn;
    weaken($txns->[-1]);
    return $txn;
}

sub _recover_txn_facade_failure {
    my $self = shift;
    my ($boundary, $scope, $transaction_depth, $error) = @_;

    my $txns = $self->{+TRANSACTIONS};
    splice @$txns, $transaction_depth if @$txns > $transaction_depth;

    my @records = DBIx::QuickORM::Connection::Transaction->_error_record(
        value     => $error,
        phase     => 'scope',
        operation => 'construct_facade',
    );
    my ($outcome, $recovery_records) = $self->_txn_resolve_boundary(
        $boundary,
        'rolled_back',
        phase => 'recovery',
    );
    push @records => @$recovery_records if $recovery_records;
    $outcome eq 'rolled_back' ? $scope->finish_rollback : $scope->finish_unknown;
    pop @{$self->{+ROW_SCOPES}} if $self->{+ROW_SCOPES}->[-1] == $scope;

    if ($outcome eq 'unknown') {
        $self->_doom_managed_root('new transaction facade could not be constructed or recovered')
            unless $boundary->{mode} eq 'root';
        $self->_quarantine_row_epoch if $boundary->{mode} eq 'root';
    }

    die DBIx::QuickORM::Connection::Transaction->_error_from_records(
        \@records,
        outcome => $outcome,
    );
}

=pod

=item $scope = $con->_push_row_scope($boundary, %params)

Constructs and pushes the RowScope corresponding to a started database or
logical boundary.

=cut

sub _push_row_scope {
    my $self = shift;
    my ($boundary, %params) = @_;
    my $parent = $self->_current_row_scope;
    my $scope  = DBIx::QuickORM::RowScope->new(
        connection => $self,
        parent     => $parent,
        id         => ++$self->{+ROW_SCOPE_COUNTER},
        kind       => $boundary->{mode},
        epoch      => $self->{+ROW_EPOCH},
        dedup      => $parent->dedup,
        cache      => $parent->cache,
        internal   => $params{internal},
        savepoint  => $boundary->{savepoint},
    );
    push @{$self->{+ROW_SCOPES}} => $scope;
    return $scope;
}

=pod

=item $boundary = $con->_txn_begin

Issues the database-side transaction start and returns a root, savepoint, or
joined boundary descriptor. Croaks before SQL when nesting is unsupported or
when an unmanaged transaction is already open.

=item $con->_mark_failed_call_transaction_rollback($dbh)

=item $bool = $con->_failed_call_transaction_rollback_observed

=item $failure = $con->_failed_call_transaction_rollback_failure

=item $con->_clear_failed_call_transaction_rollback

Freeze the Connection after an ORM-observed failing call rolls back the active
root transaction, then inspect or clear the recorded result. Freezing
reconciles the driver's transaction flags with the engine and blocks ordinary
Connection use until the boundary finishes, which is what root teardown clears:
before its callbacks run when the boundary resolved, and only after the
quarantine has released the handle when the root outcome is unknown. A resolved
boundary never disconnects or replaces the physical handle: the session it
carries (temporary tables, pragmas, attached databases, in-memory data) belongs
to the caller, not to the boundary, and every Row keeps its state.

=cut

sub _mark_failed_call_transaction_rollback {
    my $self = shift;
    my ($dbh) = @_;
    return if exists $self->{+TRANSACTION_ROLLBACK_OBSERVED};

    $self->{+TRANSACTION_ROLLBACK_OBSERVED} = {freezing => 1};

    local $@;
    my $reconciled      = eval { $self->{+DIALECT}->reconcile_ended_txn(dbh => $dbh); 1 };
    my $reconcile_error = $@;

    if ($reconciled) {
        $self->{+TRANSACTION_ROLLBACK_OBSERVED} = {confirmed => 1};
    }
    else {
        $self->{+TRANSACTION_ROLLBACK_OBSERVED} = {
            failure => {
                error     => $reconcile_error,
                operation => 'reconcile_transaction_state',
            },
        };
    }
    return;
}

sub _failed_call_transaction_rollback_observed {
    my $self  = shift;
    my $state = $self->{+TRANSACTION_ROLLBACK_OBSERVED} or return 0;
    return $state->{confirmed} ? 1 : 0;
}

sub _failed_call_transaction_rollback_failure {
    my $self  = shift;
    my $state = $self->{+TRANSACTION_ROLLBACK_OBSERVED} or return undef;
    return $state->{failure};
}

sub _clear_failed_call_transaction_rollback {
    my $self = shift;
    delete $self->{+TRANSACTION_ROLLBACK_OBSERVED};
    return;
}

sub _txn_begin {
    my $self = shift;

    my $dialect = $self->dialect;

    if (@{$self->{+TRANSACTIONS}}) {
        my $mode = $dialect->nested_txn_mode;
        if ($mode eq 'savepoint') {
            my $savepoint = "SAVEPOINT_${$}_" . $self->{+_SAVEPOINT_COUNTER}++;
            $self->_txn_dialect_call('create_savepoint', 'savepoint', savepoint => $savepoint);
            return {mode => 'savepoint', savepoint => $savepoint};
        }
        return {mode => 'joined'} if $mode eq 'join_doom_parent';
        croak "Dialect '" . $dialect->dialect_name . "' does not support nested transactions";
    }

    $self->_clear_failed_call_transaction_rollback;
    croak "A transaction is already open, but it is not controlled by DBIx::QuickORM" if $dialect->in_txn;

    local $@;
    my $started = eval { $self->_txn_dialect_call('start_txn', 'begin'); 1 };
    my $error   = $@;
    unless ($started) {
        my $can_mark = blessed($error);
        $can_mark &&= $error->isa('DBIx::QuickORM::Exception::DB');
        $can_mark &&= !$error->is_connection_lost;
        if ($can_mark) {
            my $in_txn;
            local $@;
            my $probed      = eval { $in_txn = $dialect->in_txn; 1 };
            my $probe_error = $@;
            $error->_mark_transaction_never_began if $probed && !$in_txn;
            warn_safely('Failed to determine whether the database transaction began: ' . stringify_safely($probe_error))
                unless $probed;
        }
        die $error;
    }

    return {mode => 'root'};
}

=pod

=item $result = $con->_txn_dialect_call($method, $operation, @args)

Invoke one transaction-control dialect method through the classified database
boundary.

=item ($outcome, $records) = $con->_txn_resolve_boundary($boundary, $wanted, %params)

Resolves one database boundary and classifies failures without changing Row
state. Errors are tagged at the point they are caught. C<phase> may mark the
requested resolution as recovery work.

=cut

sub _txn_dialect_call {
    my $self = shift;
    my ($method, $operation, @args) = @_;

    my $dialect = $self->dialect;
    my $dbh     = $self->{+DBH};
    return $dialect->_dbi_call(
        target    => $dialect,
        method    => $method,
        args      => [dbh => $dbh, @args],
        dbh       => $dbh,
        operation => $operation,
    );
}

sub _txn_resolve_boundary {
    my $self = shift;
    my ($boundary, $wanted, %params) = @_;
    return ($wanted, undef) if $boundary->{mode} eq 'joined';

    my $phase = $params{phase} // 'boundary';
    my @records;
    my ($method, $operation);
    if ($boundary->{mode} eq 'savepoint') {
        ($method, $operation) =
            $wanted eq 'committed'
            ? ('commit_savepoint', 'release_savepoint')
            : ('rollback_savepoint', 'rollback_savepoint');
    }
    else {
        ($method, $operation) =
            $wanted eq 'committed'
            ? ('commit_txn', 'commit')
            : ('rollback_txn', 'rollback');
    }

    local $@;
    my $ok = eval {
        my @args = $boundary->{mode} eq 'savepoint' ? (savepoint => $boundary->{savepoint}) : ();
        $self->_txn_dialect_call($method, $operation, @args);
        1;
    };
    my $err = $@;
    return ($wanted, undef) if $ok;
    push @records => DBIx::QuickORM::Connection::Transaction->_error_record(
        value     => $err,
        phase     => $phase,
        operation => $operation,
    );

    return ('unknown', \@records) unless $boundary->{mode} eq 'root' && $wanted eq 'committed';

    local $@;
    my $recovered      = eval { $self->_txn_dialect_call('rollback_txn', 'rollback'); 1 };
    my $recovery_error = $@;
    push @records => DBIx::QuickORM::Connection::Transaction->_error_record(
        value     => $recovery_error,
        phase     => 'recovery',
        operation => 'rollback',
    ) unless $recovered;
    return ($recovered ? 'rolled_back' : 'unknown', \@records);
}

=pod

=item $con->_doom_managed_root($reason)

Makes the active root scope rollback-only.

=cut

sub _doom_managed_root {
    my $self     = shift;
    my ($reason) = @_;
    my $root     = $self->{+ROW_SCOPES}->[1] or return;
    $root->doom($reason) if $root->active;
    return;
}

=pod

=item $con->_quarantine_row_epoch

Replaces the base RowScope, advances the epoch, and releases the uncertain
database handle.

=cut

sub _quarantine_row_epoch {
    my $self = shift;
    $self->_advance_row_epoch;
    $self->_release_dbh;
    return;
}

sub _advance_row_epoch {
    my $self = shift;
    my $old  = $self->{+ROW_SCOPES}->[0];
    $old->finish_unknown if $old && $old->active;
    return $self->_replace_base_row_scope;
}

=pod

=item $con->_replace_base_row_scope

Creates a fresh base scope with the connection's immutable policy.

=cut

sub _replace_base_row_scope {
    my $self  = shift;
    my $old   = $self->{+ROW_SCOPES}->[0];
    my $scope = DBIx::QuickORM::RowScope->new(
        connection => $self,
        id         => ++$self->{+ROW_SCOPE_COUNTER},
        kind       => 'base',
        epoch      => ++$self->{+ROW_EPOCH},
        dedup      => $old->dedup,
        cache      => $old->cache,
    );
    $self->{+ROW_SCOPES} = [$scope];
    return $scope;
}

=pod

=item $con->_unwind_abandoned_scopes

Rolls back dead transaction facades after their live descendants finish.

=cut

sub _unwind_abandoned_scopes {
    my $self   = shift;
    my $txns   = $self->{+TRANSACTIONS};
    my $scopes = $self->{+ROW_SCOPES};

    my $nested_unknown = 0;
    while (@$txns && !$txns->[-1]) {
        my $scope    = $scopes->[-1];
        my $boundary = {mode => $scope->kind, savepoint => $scope->savepoint};
        my $outcome;
        if ($nested_unknown && $boundary->{mode} ne 'root') {
            $outcome = 'unknown';
        }
        else {
            ($outcome) = $self->_txn_resolve_boundary($boundary, 'rolled_back');
        }
        $outcome eq 'rolled_back' ? $scope->finish_rollback : $scope->finish_unknown;
        $self->_schema_txn_outcome($scope, $scope->parent, $outcome, $boundary->{mode});
        pop @$txns;
        pop @$scopes;
        if ($outcome eq 'unknown') {
            $self->_doom_managed_root('abandoned transaction rollback has an unknown outcome')
                unless $boundary->{mode} eq 'root';
            if ($boundary->{mode} eq 'root') {
                $self->_quarantine_row_epoch;
                last;
            }
            $nested_unknown = 1;
        }
    }
    return;
}

=pod

=item $con->_warn_abandoned_transaction($txn)

Warns when destructor cleanup resolves or dooms an unfinished transaction.

=cut

sub _warn_abandoned_transaction {
    my $self = shift;
    my ($txn, $resolution) = @_;
    my $trace = $txn->trace // [];
    $resolution //= 'was rolled back';
    carp "Transaction started at $trace->[1] line $trace->[2] fell out of scope and $resolution"
        if @$trace > 2;
    return;
}

=pod

=back

=cut

#######################
# }}} PRIVATE METHODS #
#######################

1;

__END__

=head1 SOURCE

The source code repository for DBIx::QuickORM can be found at
L<https://github.com/exodist/DBIx-QuickORM>.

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
