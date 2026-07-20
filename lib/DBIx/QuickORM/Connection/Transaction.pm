package DBIx::QuickORM::Connection::Transaction;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak confess/;
use Scalar::Util qw/blessed weaken/;

use Object::HashBase qw{
    <id
    +connection
    +savepoint

    +on_success
    +on_failure
    +on_completion

    verbose

    <result
    <errors
    <trace

    exception
    +aborted

    <in_destroy
    +finalize

    no_last

    +scope
    +boundary
    +status
    +after_commit
    +after_rollback
    +after_completion
    +retryable
    <pid
    <rollback_reason
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Connection::Transaction - One transaction or savepoint on a
DBIx::QuickORM connection.

=head1 DESCRIPTION

Represents one root, savepoint, or joined transaction boundary. It records the
confirmed database outcome, exposes manual commit and rollback, and owns local
and root-durable callbacks. Row state is published only after the database
boundary succeeds.

=head1 SYNOPSIS

    my $txn = $connection->txn(
        on_success => sub { ... },
        action     => sub {
            my $txn = shift;
            ...
        },
    );

=head1 ATTRIBUTES

=over 4

=item id

The transaction identifier (required).

=item connection

Weak reference to the owning L<DBIx::QuickORM::Connection>.

=item savepoint

The savepoint name when this transaction is implemented as a savepoint, undef
for a top-level transaction. Use C<is_savepoint> for a boolean check.

=item on_success

=item on_failure

=item on_completion

Local callback queues. Success or failure callbacks run for the matching
confirmed outcome, followed by completion callbacks.

=item verbose

When true, C<commit> / C<rollback> warn a trace line. A string longer than
one character is used as the transaction name in that warning.

=item result

Undef while active or unknown; 1 after commit and 0 after rollback.

=item errors

The error(s) captured on failure.

=item trace

Arrayref describing where the transaction was started, used in C<throw>.

=item exception

The exception that forced the transaction to roll back, if any. Set when the
transaction's body threw (or the transaction fell out of scope); undef for a
normal commit or an explicit C<rollback>.

=item in_destroy

True while finalize runs from C<DESTROY>.

=item finalize

The finalize callback, if set.

=item no_last

When true, C<commit> / C<rollback> skip the C<last QORM_TRANSACTION> jump.

=item scope

The internal RowScope controlled by this facade.

=item boundary

C<root>, C<savepoint>, or C<joined>.

=item status

C<active>, C<committed>, C<rolled_back>, or C<unknown>.

=item after_commit

=item after_rollback

=item after_completion

Durable callback queues promoted through successful nested boundaries and run
only at the root outcome.

=item retryable

Internal flag indicating that an action failure ended in a confirmed rollback
without additional errors.

=item pid

Process that created this transaction facade.

=item rollback_reason

Reason supplied to an explicit C<rollback>, if any.

=back

=head1 PUBLIC METHODS

=over 4

=item $kind = $txn->boundary

Returns C<root>, C<savepoint>, or C<joined>.

=item $bool = $txn->is_savepoint

True when this is a savepoint.

=item $bool = $txn->unknown

True when the database outcome could not be confirmed.

=cut

sub boundary     { $_[0]->{+BOUNDARY} }
sub is_savepoint { $_[0]->{+BOUNDARY}            ? ($_[0]->{+BOUNDARY} eq 'savepoint' ? 1 : 0) : ($_[0]->{+SAVEPOINT} ? 1 : 0) }
sub unknown      { $_[0]->{+STATUS} eq 'unknown' ? 1                                           : 0 }

=pod

=item $txn->init

Object construction hook invoked by L<Object::HashBase>. Validates the id and
normalizes the callback queues. Not called directly.

=cut

sub init {
    my $self = shift;

    croak "A transaction ID is required" unless $self->{+ID};

    # Hold the connection weakly. The connection holds its transactions weakly in
    # turn, so this back-reference does not create a strong cycle; weakening it
    # keeps a transaction from pinning its connection alive and from dragging the
    # whole connection into a dump or deep comparison of the txn.
    weaken($self->{+CONNECTION}) if $self->{+CONNECTION};
    weaken($self->{+SCOPE})      if $self->{+SCOPE};

    $self->{+RESULT}    = undef;
    $self->{+STATUS}    = 'active';
    $self->{+RETRYABLE} = 0;
    $self->{+PID}       = $$;

    $self->{+ON_SUCCESS}       = [$self->{+ON_SUCCESS}]       if 'CODE' eq ref($self->{+ON_SUCCESS});
    $self->{+ON_FAILURE}       = [$self->{+ON_FAILURE}]       if 'CODE' eq ref($self->{+ON_FAILURE});
    $self->{+ON_COMPLETION}    = [$self->{+ON_COMPLETION}]    if 'CODE' eq ref($self->{+ON_COMPLETION});
    $self->{+AFTER_COMMIT}     = [$self->{+AFTER_COMMIT}]     if 'CODE' eq ref($self->{+AFTER_COMMIT});
    $self->{+AFTER_ROLLBACK}   = [$self->{+AFTER_ROLLBACK}]   if 'CODE' eq ref($self->{+AFTER_ROLLBACK});
    $self->{+AFTER_COMPLETION} = [$self->{+AFTER_COMPLETION}] if 'CODE' eq ref($self->{+AFTER_COMPLETION});
}

=pod

=item $bool = $txn->complete

True once a result has been recorded.

=cut

sub complete { $_[0]->{+STATUS} ne 'active' }

=pod

=item $result = $txn->dbh_call($method, @args)

Delegate one exact DBI call through the owning connection's classified
C<dbh_call> boundary. The transaction must be active and must be the current,
innermost transaction.

=cut

sub dbh_call {
    my $self = shift;

    croak "Transaction is already complete" if $self->complete;
    $self->_assert_innermost('use dbh_call through');

    my $connection = $self->{+CONNECTION}
        or croak "Cannot use dbh_call through a transaction whose connection is gone";

    my $want = wantarray;
    unless (defined $want) {
        $connection->dbh_call(@_);
        return;
    }
    return $connection->dbh_call(@_) if $want;
    return scalar $connection->dbh_call(@_);
}

=pod

=item $str = $txn->state

Returns C<active>, C<committed>, C<rolled_back>, or C<unknown>.

=item $bool = $txn->committed

True if the transaction committed, false for another completed outcome, and
undef while active.

=item $bool = $txn->rolled_back

True if the transaction rolled back, false for another completed outcome, and
undef while active.

=item $bool = $txn->aborted

True if an explicit C<rollback> was requested on this transaction.

=cut

sub committed {
    return undef if $_[0]->{+STATUS} eq 'active';
    return $_[0]->{+STATUS} eq 'committed' ? 1 : 0;
}

sub rolled_back {
    return undef if $_[0]->{+STATUS} eq 'active';
    return $_[0]->{+STATUS} eq 'rolled_back' ? 1 : 0;
}

# True if an explicit rollback was requested (drives the commit/rollback
# decision in Connection::txn before the result is recorded).
sub aborted { $_[0]->{+ABORTED} ? 1 : 0 }

sub _assert_innermost {
    my $self = shift;
    my ($op) = @_;

    # last QORM_TRANSACTION unwinds to the innermost dynamically-enclosing
    # transaction callback, which is not necessarily this transaction's. When a
    # nested (callback-managed) transaction is open, committing or rolling back
    # an outer transaction object would resolve the wrong (inner) one, so refuse.
    #
    # The connection is held weakly (the connection already holds its
    # transactions weakly, so this just avoids following the back-ref in a dump
    # or deep comparison). By the time commit()/rollback() reach this point we
    # are running inside the transaction's own action, so the connection is
    # alive and it always has a current transaction (at least this one) --
    # neither being missing is a normal case, so croak rather than skip the
    # check silently.
    my $con = $self->{+CONNECTION}
        or croak "Cannot $op a transaction whose connection is gone";
    my $current = $con->current_txn
        or croak "Cannot $op: the connection reports no current transaction";
    return if $current == $self;

    croak "Cannot $op an outer transaction from within a nested transaction; resolve the innermost transaction first";
}

sub state {
    my $self = shift;
    return $self->{+STATUS};
}

=pod

=item $txn->rollback

=item $txn->rollback($why)

=item $txn->abort

=item $txn->abort($why)

Records the rollback (optionally with a reason), runs finalize when set, and
breaks out of the enclosing C<QORM_TRANSACTION> loop unless C<no_last> is set.
C<abort> is an alias for C<rollback>.

=cut

{
    no warnings 'once';
    *abort = \&rollback;
}

sub rollback {
    my $self = shift;
    my ($why) = @_;

    croak "Transaction is already complete" if $self->complete;
    $self->_assert_innermost('roll back');

    if ($self->{+VERBOSE} || !$why) {
        my @caller = caller;
        my $trace  = "$caller[1] line $caller[2]";

        if (my $verbose = $self->{+VERBOSE}) {
            my $name = length($verbose) > 1 ? $verbose : $self->{+ID};
            warn "Transaction '$name' rolled back in $trace" . ($why ? " ($why)" : ".") . "\n";
        }

        if ($why) {
            $why .= " in $trace" unless $why =~ m/\n$/;
        }
        else {
            $why = $trace;
        }
    }

    $self->{+ABORTED}         = 1;
    $self->{+ROLLBACK_REASON} = $why if defined $why;

    $self->finalize(1, $why) if $self->{+FINALIZE};

    return if $self->{+NO_LAST};

    no warnings 'exiting';
    last QORM_TRANSACTION;
}

=pod

=item $txn->commit

=item $txn->commit($why)

Records the commit (optionally with a reason), runs finalize when set, and
breaks out of the enclosing C<QORM_TRANSACTION> loop unless C<no_last> is set.

=cut

sub commit {
    my $self = shift;
    my ($why) = @_;

    croak "Transaction is already complete" if $self->complete;
    $self->_assert_innermost('commit');

    # rollback() sets ABORTED before running finalize; if that finalize was
    # refused by a guard (e.g. an in-flight async query) the transaction stays
    # recoverable but aborted. A later commit would silently issue a ROLLBACK
    # while returning normally, so the caller believes the data committed.
    croak "Cannot commit a transaction that has already been rolled back"
        if $self->{+ABORTED};

    if ($self->{+VERBOSE} || !$why) {
        my @caller = caller;
        my $trace  = "$caller[1] line $caller[2]";

        if (my $verbose = $self->{+VERBOSE}) {
            my $name = length($verbose) > 1 ? $verbose : $self->{+ID};
            warn "Transaction '$name' committed in $trace" . ($why ? " ($why)" : ".") . "\n";
        }

        if ($why) {
            $why .= " in $trace" unless $why =~ m/\n$/;
        }
        else {
            $why = $trace;
        }
    }

    $self->finalize(1) if $self->{+FINALIZE};

    return if $self->{+NO_LAST};

    no warnings 'exiting';
    last QORM_TRANSACTION;
}

=pod

=item ($ok, $errors) = $txn->terminate($outcome, $err)

Records C<committed>, C<rolled_back>, or C<unknown>, clears the local callback
queues, then runs callbacks appropriate to the confirmed outcome. Returns a
boolean and an arrayref of callback errors. Boolean outcomes remain accepted
for compatibility with internal callers.

=cut

sub terminate {
    my $self = shift;
    my ($outcome, $err) = @_;
    $outcome = $outcome ? 'committed' : 'rolled_back'
        unless defined($outcome) && !ref($outcome) && $outcome =~ m{^(?:committed|rolled_back|unknown)$};

    $self->{+STATUS} = $outcome;
    $self->{+RESULT} =
          $outcome eq 'committed'   ? 1
        : $outcome eq 'rolled_back' ? 0
        :                             undef;
    $self->{+ERRORS} = $outcome eq 'committed' ? undef : $err;

    my $todo =
          $outcome eq 'committed'   ? $self->{+ON_SUCCESS}
        : $outcome eq 'rolled_back' ? $self->{+ON_FAILURE}
        :                             [];
    $todo = [@{$todo // []}, @{$self->{+ON_COMPLETION} // []}];

    delete $self->{+ON_SUCCESS};
    delete $self->{+ON_FAILURE};
    delete $self->{+ON_COMPLETION};

    return $self->_run_callbacks($todo, $self);
}

=pod

=item $txn->add_success_callback($cb)

=item $txn->add_fail_callback($cb)

=item $txn->add_completion_callback($cb)

=item $txn->on_success($cb)

=item $txn->on_failure($cb)

=item $txn->on_completion($cb)

Queue a callback to run from C<terminate> on success, on failure, or in both
cases respectively. The C<add_*> names are compatibility aliases for the local
C<on_*> queues.

=item $txn->after_commit($cb)

=item $txn->after_rollback($cb)

=item $txn->after_completion($cb)

Queue a durable callback. Child queues are promoted only when the child
commits; root queues run after the confirmed root outcome.

=cut

sub add_success_callback {
    my $self = shift;
    return $self->on_success(@_);
}

sub add_fail_callback {
    my $self = shift;
    return $self->on_failure(@_);
}

sub add_completion_callback {
    my $self = shift;
    return $self->on_completion(@_);
}

sub on_success {
    my $self = shift;
    my ($cb) = @_;
    croak "Transaction is already complete" if $self->complete;
    croak "on_success requires a coderef" unless ref($cb) eq 'CODE';
    push @{$self->{+ON_SUCCESS} //= []} => $cb;
    return $self;
}

sub on_failure {
    my $self = shift;
    my ($cb) = @_;
    croak "Transaction is already complete" if $self->complete;
    croak "on_failure requires a coderef" unless ref($cb) eq 'CODE';
    push @{$self->{+ON_FAILURE} //= []} => $cb;
    return $self;
}

sub on_completion {
    my $self = shift;
    my ($cb) = @_;
    croak "Transaction is already complete" if $self->complete;
    croak "on_completion requires a coderef" unless ref($cb) eq 'CODE';
    push @{$self->{+ON_COMPLETION} //= []} => $cb;
    return $self;
}

sub after_commit {
    my $self = shift;
    my ($cb) = @_;
    croak "Transaction is already complete" if $self->complete;
    croak "after_commit requires a coderef" unless ref($cb) eq 'CODE';
    push @{$self->{+AFTER_COMMIT} //= []} => $cb;
    return $self;
}

sub after_rollback {
    my $self = shift;
    my ($cb) = @_;
    croak "Transaction is already complete" if $self->complete;
    croak "after_rollback requires a coderef" unless ref($cb) eq 'CODE';
    push @{$self->{+AFTER_ROLLBACK} //= []} => $cb;
    return $self;
}

sub after_completion {
    my $self = shift;
    my ($cb) = @_;
    croak "Transaction is already complete" if $self->complete;
    croak "after_completion requires a coderef" unless ref($cb) eq 'CODE';
    push @{$self->{+AFTER_COMPLETION} //= []} => $cb;
    return $self;
}

=pod

=item $txn->throw($err)

Confesses with C<$err> annotated by where the transaction was started, noting
when the throw happens during C<DESTROY>.

=cut

sub throw {
    my $self = shift;
    my ($err) = @_;

    my $trace = $self->{+TRACE} // [qw/unknown unknown unknown/];
    $err = "Transaction error in transaction started in $trace->[1] line $trace->[2]: $err";
    $err = "[In DESTROY] $err" if $self->{+IN_DESTROY};

    confess $err;
}

=pod

=item $txn->set_finalize($cb)

Sets the finalize callback.

=cut

sub set_finalize {
    my $self = shift;
    my ($cb) = @_;

    $self->{+FINALIZE} = $cb;
}

=pod

=item $ok = $txn->finalize($ok, $err)

Runs the finalize callback, passing it the transaction, C<$ok>, and C<$err>;
returns C<$ok>. The callback is cleared only after it returns successfully, so
a refused finalization (for example a commit attempted while an async query is
active) can be retried later. Croaks when there is no finalize callback set.

=back

=cut

sub finalize {
    my $self = shift;
    my ($ok, $err) = @_;
    my $cb = $self->{+FINALIZE} or croak "Nothing to finalize!";
    $cb->($self, $ok, $err);
    delete $self->{+FINALIZE};
    return $ok;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $cb = $class->_build_finalizer($connection, $boundary, $scope)

Builds the one-shot connection-bound finalizer used by callback and manual
transactions.

=item $bool = $class->_claim_finalization($connection, $txn, $scope, \$ran)

Enforces async and LIFO guards, including abandoned outer-facade handling.

=item ($outcome, $plan) = $class->_classify_outcome(...)

Classifies database alignment, preflights a commit, and resolves the database
boundary.

=item $class->_apply_scope_outcome(...)

Applies confirmed scoped state or discards uncertain/rolled-back state.

=item $parent = $class->_pop_boundary(...)

Pops matching transaction and RowScope entries.

=item $class->_run_outcome_callbacks(...)

Promotes or discards durable queues and runs local and root callbacks.

=cut

sub _build_finalizer {
    my $class = shift;
    my ($connection, $boundary, $scope) = @_;

    my $ran = 0;
    return sub {
        my ($txn, $body_ok, @errors) = @_;
        @errors = grep { defined($_) && length($_) } @errors unless $body_ok;
        @errors = () if $body_ok;
        my $body_error_count = @errors;

        return unless $class->_claim_finalization($connection, $txn, $scope, \$ran);
        my ($outcome, $plan) = $class->_classify_outcome($connection, $boundary, $scope, $txn, $body_ok, \@errors);
        $class->_apply_scope_outcome($connection, $boundary, $scope, $outcome, $plan);
        my $parent = $class->_pop_boundary($connection, $txn, $scope);
        $class->_run_outcome_callbacks($boundary, $txn, $parent, $outcome, \@errors);

        $txn->_set_retryable(!$txn->in_destroy && !$body_ok && $outcome eq 'rolled_back' && @errors == $body_error_count);
        $connection->_quarantine_row_epoch if $outcome eq 'unknown' && $boundary->{mode} eq 'root';
        $connection->_unwind_abandoned_scopes;

        if ($txn->in_destroy) {
            $connection->_warn_abandoned_transaction($txn);
            return;
        }

        return if $body_ok && $outcome ne 'unknown' && !@errors;
        $txn->throw(join "\n" => grep { defined($_) && length($_) } @errors);
    };
}

sub _claim_finalization {
    my $class = shift;
    my ($connection, $txn, $scope, $ran) = @_;
    return 0 if $$ran;

    if ($txn->pid != $$) {
        $$ran = 1;
        return 0 if $txn->in_destroy;
        $txn->throw("A transaction cannot be finalized from a process other than the one that created it");
    }

    my $async = $connection->_active_async;
    if ($async && !$async->done) {
        unless ($txn->in_destroy) {
            $txn->throw("Cannot stop a transaction while there is an active async query");
        }

        $$ran = 1;
        $scope->doom('transaction facade fell out of scope during an active async query');
        $connection->_doom_managed_root('a transaction facade fell out of scope during an active async query');
        $connection->_warn_abandoned_transaction(
            $txn,
            'will be rolled back after the active async query finishes',
        );
        return 0;
    }

    my $txns = $connection->_transaction_stack;
    unless (@$txns && $txns->[-1] && $txns->[-1] == $txn) {
        if ($txn->in_destroy && $scope->active && $scope->is_ancestor_of($connection->_current_row_scope)) {
            $$ran = 1;
            $scope->doom('transaction facade fell out of scope');
            $connection->_doom_managed_root('an enclosing transaction facade fell out of scope');
            $connection->_warn_abandoned_transaction(
                $txn,
                'will be rolled back after its nested transaction finishes',
            );
            return 0;
        }
        $txn->throw("Cannot resolve an outer transaction while a nested transaction is active");
    }

    $$ran = 1;
    return 1;
}

sub _classify_outcome {
    my $class = shift;
    my ($connection, $boundary, $scope, $txn, $body_ok, $errors) = @_;
    my $outcome = $body_ok && !$txn->aborted ? 'committed' : 'rolled_back';

    my $database_active;
    local $@;
    my $alignment_ok    = eval { $database_active = $connection->dialect->in_txn ? 1 : 0; 1 };
    my $alignment_error = $@;
    unless ($alignment_ok && $database_active) {
        $outcome = 'unknown';
        push @$errors => $alignment_ok
            ? 'The database transaction ended outside DBIx::QuickORM'
            : $alignment_error;
    }

    my $rollback_only = $scope->rollback_only;
    my $root          = $connection->_row_scope_stack->[1];
    $rollback_only = $root->rollback_only if !defined($rollback_only) && $root;
    if ($outcome eq 'committed' && defined $rollback_only) {
        $outcome = 'rolled_back';
        push @$errors => "Transaction is rollback-only: $rollback_only";
    }

    my $plan;
    if ($outcome eq 'committed') {
        local $@;
        my $ok  = eval { $plan = $scope->prepare_merge; 1 };
        my $err = $@;
        unless ($ok) {
            $outcome = 'rolled_back';
            push @$errors => $err;
        }
    }

    if ($outcome ne 'unknown') {
        my ($confirmed, $db_errors) = $connection->_txn_resolve_boundary($boundary, $outcome);
        push @$errors => @$db_errors if $db_errors;
        $outcome = $confirmed;
    }

    return ($outcome, $plan);
}

sub _apply_scope_outcome {
    my $class = shift;
    my ($connection, $boundary, $scope, $outcome, $plan) = @_;

    if ($outcome eq 'committed') {
        $scope->finish_commit($plan);
    }
    elsif ($outcome eq 'rolled_back') {
        $scope->finish_rollback;
    }
    else {
        $scope->finish_unknown;
        $connection->_doom_managed_root('a nested transaction boundary has an unknown outcome')
            unless $boundary->{mode} eq 'root';
    }

    $connection->_doom_managed_root('a joined nested transaction failed after database work')
        if $boundary->{mode} eq 'joined' && $outcome ne 'committed' && $scope->work_started;
    return;
}

sub _pop_boundary {
    my $class = shift;
    my ($connection, $txn, $scope) = @_;

    my $txns = $connection->_transaction_stack;
    pop @$txns;
    my $scopes = $connection->_row_scope_stack;
    $txn->throw('Transaction and RowScope stacks do not agree')
        unless @$scopes > 1 && $scopes->[-1] == $scope;
    pop @$scopes;
    return @$txns ? $txns->[-1] : undef;
}

sub _run_outcome_callbacks {
    my $class = shift;
    my ($boundary, $txn, $parent, $outcome, $errors) = @_;

    if    ($outcome eq 'committed' && $parent) { $txn->_promote_durable_to($parent) }
    elsif ($boundary->{mode} ne 'root')        { $txn->_discard_durable }

    my ($callbacks_ok, $callback_errors) = $txn->terminate($outcome, $errors);
    push @$errors => @$callback_errors unless $callbacks_ok;

    if ($boundary->{mode} eq 'root') {
        my ($durable_ok, $durable_errors) = $txn->_run_durable($outcome, $txn);
        push @$errors => @$durable_errors unless $durable_ok;
    }
    return;
}

=pod

=item $txn->_promote_durable_to($parent)

Moves durable queues to a successfully reached parent boundary.

=item $txn->_discard_durable

Discards durable queues after a child rollback or unknown outcome.

=cut

sub _promote_durable_to {
    my $self = shift;
    my ($parent) = @_;
    croak "A parent transaction is required for durable callback promotion"
        unless blessed($parent) && $parent->isa(__PACKAGE__);

    for my $key (AFTER_COMMIT, AFTER_ROLLBACK, AFTER_COMPLETION) {
        push @{$parent->{$key} //= []} => @{$self->{$key} // []};
        delete $self->{$key};
    }
    return;
}

sub _discard_durable {
    my $self = shift;
    delete @{$self}{AFTER_COMMIT(), AFTER_ROLLBACK(), AFTER_COMPLETION()};
    return;
}

=pod

=item ($ok, $errors) = $txn->_run_durable($outcome, $root)

Runs root durable callbacks appropriate to the final outcome.

=cut

sub _run_durable {
    my $self = shift;
    my ($outcome, $root) = @_;
    $root //= $self;

    my $todo =
          $outcome eq 'committed'   ? $self->{+AFTER_COMMIT}
        : $outcome eq 'rolled_back' ? $self->{+AFTER_ROLLBACK}
        :                             [];
    $todo = [@{$todo // []}, @{$self->{+AFTER_COMPLETION} // []}];
    $self->_discard_durable;
    return $self->_run_callbacks($todo, $root);
}

=pod

=item ($ok, $errors) = $txn->_run_callbacks($callbacks, $argument)

Runs every callback in FIFO order and collects exceptions.

=back

=cut

sub _run_callbacks {
    my $self = shift;
    my ($callbacks, $argument) = @_;
    return (1, undef) unless $callbacks && @$callbacks;

    my @errors;
    for my $callback (@$callbacks) {
        local $@;
        my $ok  = eval { $callback->($argument); 1 };
        my $err = $@;
        push @errors => $err unless $ok;
    }
    return @errors ? (0, \@errors) : (1, undef);
}

sub _set_retryable { $_[0]->{+RETRYABLE} = $_[1] ? 1 : 0; return }
sub _retryable     { $_[0]->{+RETRYABLE}         ? 1 : 0 }

sub DESTROY {
    my $self     = shift;
    my $finalize = $self->{+FINALIZE} or return;
    $self->{+IN_DESTROY} = 1;
    $self->set_exception("Transaction fell out of scope");
    $finalize->($self, 0, "Transaction fell out of scope");
}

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
