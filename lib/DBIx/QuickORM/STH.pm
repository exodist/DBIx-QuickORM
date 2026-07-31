package DBIx::QuickORM::STH;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed weaken/;

use DBIx::QuickORM::Util qw/stringify_safely warn_safely/;

use Role::Tiny::With qw/with/;

with 'DBIx::QuickORM::Role::STH';

use Object::HashBase qw{
    <connection
    <dbh
    <sth
    <sql
    <source
    <row_source
    <row_identity
    <row_identity_cell
    <row_primary_key

    only_one
    no_rows

    +dialect
    +ready
    <result
    <done
    <owner_pid

    on_ready
    +fetch_cb
    <row_scope
    <row_epoch
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::STH - Synchronous statement-handle wrapper.

=head1 DESCRIPTION

Wraps a live C<DBI> statement handle and its result, implementing the
statement-handle iteration contract (see L<DBIx::QuickORM::Role::STH>):
fetch a row factory, pull rows one at a time, and finalize when exhausted.
The synchronous base class treats results as immediately available; the
async and fork subclasses defer them.

When C<only_one> is set, fetching a second row is an error. When C<no_rows>
is set the statement yields no rows. An optional C<on_ready> callback builds
the per-row fetch coderef once the result is available.

=head1 SYNOPSIS

    my $sth = DBIx::QuickORM::STH->new(
        connection => $connection,
        dbh        => $dbh,
        sth        => $dbi_sth,
        sql        => $sql,
        source     => $source,
        row_source => $source->row_source,
        row_identity => 1,
        result     => $result,
    );

    while (my $row_hr = $sth->next) { ... }

=head1 ATTRIBUTES

=over 4

=item connection

The owning connection.

=item dbh

The C<DBI> database handle.

=item sth

The C<DBI> statement handle.

=item sql

The SQL string that was executed.

=item source

The structural query source used for SQL generation and diagnostics.

=item row_source

The exact source object materialized Rows carry.

=item row_identity

True when the selected Projection proves whether a complete primary key is
present. False forces fetched Rows to remain detached because an opaque shape
cannot safely authorize identity-map placement.

=item row_identity_cell

=item row_primary_key

For a Row-bound query, the exact canonical identity cell and raw primary-key
tuple used to build the statement criteria. They are absent together for
unbound queries.

=item only_one

When true, more than one row is an error.

=item no_rows

When true, the statement is expected to yield no rows.

=item dialect

The dialect, lazily taken from the connection.

=item ready

True once results are available.

=item result

The driver result for the executed statement.

=item done

True once iteration has finished and the handle has been finalized.

=item on_ready

Optional callback invoked with C<($dbh, $sth, $result, $sql)> to build the
per-row fetch coderef.

=item row_scope

Weak reference to the Row scope in which results must be materialized.

=item row_epoch

Connection epoch captured when the statement was created.

=back

=cut

=pod

=head1 PUBLIC METHODS

=over 4

=item $sth->clear

Release any resources tied to the statement. No-op in the synchronous base
class; subclasses override it.

=item $bool = $sth->ready

True once results are available; always true for the synchronous base class.

=item $bool = $sth->got_result

True once a result has been obtained; always true for the synchronous base
class.

=item $bool = $sth->deferred_result

True when the result is fetched lazily rather than up front. False for the
synchronous base class.

=cut

# {{{ Role::STH interface

sub clear      { }
sub ready      { $_[0]->{+READY} //= 1 }
sub got_result { 1 }

sub deferred_result { 0 }

# }}} Role::STH interface

=pod

=item $sth->init

Constructor hook that validates required attributes.

=cut

sub init {
    my $self = shift;

    croak "'connection' is a required attribute"   unless $self->{+CONNECTION};
    croak "'source' is a required attribute"       unless $self->{+SOURCE};
    croak "'row_source' is a required attribute"   unless $self->{+ROW_SOURCE};
    croak "'row_identity' is a required attribute" unless exists $self->{+ROW_IDENTITY};
    croak "'sth' is a required attribute"          unless $self->{+STH};
    croak "'dbh' is a required attribute"          unless $self->{+DBH};
    croak "'result' is a required attribute"       unless exists($self->{+RESULT}) || $self->deferred_result;
    $self->_validate_row_identity_snapshot;
    $self->{+ROW_EPOCH} //= $self->{+ROW_SCOPE}->epoch if $self->{+ROW_SCOPE};

    # The process that owns this handle. An inherited copy in a forked child
    # must not touch the shared pipe / driver socket during destruction.
    $self->{+OWNER_PID} //= $$;
    weaken($self->{+ROW_SCOPE}) if $self->{+ROW_SCOPE};
}

sub in_owner_process { $_[0]->{+OWNER_PID} == $$ }

=pod

=back

=head1 PRIVATE METHODS

=over 4

=item $cb = $sth->_fetch

Build (and cache) the per-row fetch coderef, running C<on_ready> once if set.

=item %metadata = $sth->_db_error_context

Extract scalar statement and source context for a deferred database failure.

=cut

sub _fetch {
    my $self = shift;
    return $self->{+FETCH_CB} if exists $self->{+FETCH_CB};

    if (my $on_ready = $self->{+ON_READY}) {
        my $fetch;
        local $@;
        my $ok = eval {
            $fetch = $on_ready->($self->{+DBH}, $self->{+STH}, $self->result, $self->{+SQL});
            1;
        };
        my $error = $@;
        unless ($ok) {
            $self->{+FETCH_CB} = undef;
            die $error;
        }
        return $self->{+FETCH_CB} = $fetch;
    }

    $self->result;
    $self->{+FETCH_CB} = undef;
    return;
}

sub _db_error_context {
    my $self = shift;

    my $sql    = $self->{+SQL};
    my $source = $self->{+SOURCE};
    my $source_name =
        blessed($source) && $source->can('source_orm_name')
        ? $source->source_orm_name
        : undef;

    return (
        statement   => ref($sql) eq 'HASH' ? $sql->{statement} : undef,
        source_name => $source_name,
    );
}

=pod

=item $row_hr = $sth->_next

Pull one row from the fetch coderef, finalizing the handle when exhausted.

=item $sth->set_done

Finalize the handle: run any pending C<on_ready>, clear resources, and mark
it done. Idempotent. An C<on_ready> that throws still clears resources and
finishes the handle, so a private database handle is released exactly once,
before the callback's error is rethrown.

=item $sth->DESTROY

Finalize the handle on destruction if it has not already finished.

=back

=cut

sub _next {
    my $self = shift;

    return if $self->{+DONE};

    if (my $fetch = $self->_fetch) {
        my $row_hr = $fetch->();
        return $row_hr if $row_hr;
    }

    $self->set_done;

    return undef;
}

sub set_done {
    my $self = shift;

    return if $self->{+DONE};

    # Do this to make sure on_ready runs if it has not already. A callback that
    # throws must not skip cleanup: clear() releases the statement and, for a
    # private aside handle, disconnects it through its disconnect hooks. Finish
    # the handle first, then rethrow the original failure.
    my ($ready_ok, $ready_error);
    {
        local $@;
        $ready_ok    = eval { $self->_fetch; 1 };
        $ready_error = $@;
    }

    unless ($ready_ok) {
        my ($clear_ok, $clear_error);
        {
            local $@;
            $clear_ok    = eval { $self->clear; 1 };
            $clear_error = $@;
        }
        warn_safely('Failed to clear a statement handle after its on_ready callback failed: ' . stringify_safely($clear_error))
            unless $clear_ok;

        $self->{+DONE} = 1;
        die $ready_error;
    }

    $self->clear;

    $self->{+DONE} = 1;
}

sub DESTROY {
    my $self = shift;
    return if $self->{+DONE};
    $self->set_done();
    return;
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
