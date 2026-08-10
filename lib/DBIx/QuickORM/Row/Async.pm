package DBIx::QuickORM::Row::Async;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp();
use Scalar::Util();
use Role::Tiny ();

use overload (
    'bool' => sub {
        my $s = $_[0];
        return $s->{row} ? 1 : 0 if exists $s->{row};         # already materialized
        return 0                 if $s->{invalid};            # known empty / cancelled
        return 1 unless $s->{async} && $s->{async}->ready;    # still pending: treat as truthy
        return $s->row ? 1 : 0;                               # ready: resolve now
    },
);

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Row::Async - Placeholder that swaps itself for a real row once async results arrive.

=head1 DESCRIPTION

A transparent proxy returned for an asynchronous single-row query. It holds an
async statement handle and, once results are ready, materializes the real row
and swaps itself out in place via the C<$_[0]> alias, so callers transparently
end up holding the real row object. Until then it forwards method calls,
C<isa>, C<can>, and C<DOES> to the eventual row's class. If the query returns
no data or is cancelled the proxy becomes invalid: boolean context is false
and method calls croak.

Construction requires an C<async> handle implementing
L<DBIx::QuickORM::Role::Async> and the exact eventual ordinary Row or JoinRow
C<row_class>. Optional C<auto_refresh> refreshes the row once materialized;
the private C<refresh_fields> value may replace that refresh's normal
projection. C<row_method> (default C<_row_select>) and C<row_args> control how
the connection builds the row. The default materializer requires the
corresponding native Row or JoinRow representation; a custom materializer may
use another class implementing the matching role.

=head1 SYNOPSIS

    my $row = $async_row;       # placeholder, true while pending/valid
    print $row->column;         # swaps in the real row, then forwards

=head1 PUBLIC METHODS

=over 4

=item $bool = $row->isa($class)

True if the eventual row would satisfy the C<isa> check; swaps the proxy out
once results are ready.

=cut

sub isa {
    my ($this, $check) = @_;

    return 1 if $check eq __PACKAGE__;

    if (my $class = Scalar::Util::blessed($this)) {

        if ($this->ready) {
            my $a = $_[0];
            $_[0] = $this->swapout;
            return $_[0]->isa($check) unless Scalar::Util::refaddr($a) eq Scalar::Util::refaddr($_[0]);
        }

        return 1 if $check eq $class;

        return $this->{row_class}->isa($check) ? 1 : 0;
    }

    return UNIVERSAL::isa($this, $check) ? 1 : 0;
}

=pod

=item $code = $row->can($method)

Forward C<can> to the eventual row's class; swaps the proxy out once results
are ready.

=cut

sub can {
    my ($this, $check) = @_;

    if (my $class = Scalar::Util::blessed($this)) {
        if ($this->ready) {
            my $orig = $_[0];
            $_[0] = $this->swapout;
            return $_[0]->can($check) unless Scalar::Util::refaddr($orig) == Scalar::Util::refaddr($_[0]);
        }

        return $this->{row_class}->can($check);
    }

    return $this->SUPER::can($check);
}

=pod

=item $bool = $row->DOES($role)

Forward C<DOES> to the eventual row's class; swaps the proxy out once results
are ready.

=cut

sub DOES {
    my ($this, $check) = @_;

    my $class = Scalar::Util::blessed($this) or return undef;

    if ($this->ready) {
        my $orig = $_[0];
        $_[0] = $this->swapout;
        return $_[0]->DOES($check) unless Scalar::Util::refaddr($orig) == Scalar::Util::refaddr($_[0]);
    }

    return $this->{row_class}->DOES($check);
}

=pod

=item $row = DBIx::QuickORM::Row::Async->new(async => $async, ...)

Construct a placeholder around an async handle. Requires C<async> and
C<row_class>; accepts C<auto_refresh>, C<row_method>, and C<row_args>.

=cut

sub new {
    my $class = shift;
    my $self  = bless({@_}, $class);

    Carp::croak("You must specify an 'async'") unless $self->{async};

    Carp::croak("'$self->{async}' does not implement the 'DBIx::QuickORM::Role::Async' role")
        unless $self->{async}->DOES('DBIx::QuickORM::Role::Async');

    $self->{row_method} //= '_row_select';
    $self->{row_args}   //= [];

    my $row_class = $self->{row_class} // Carp::croak("You must specify a 'row_class'");
    my $role =
          !ref($row_class) && Role::Tiny::does_role($row_class, 'DBIx::QuickORM::Role::Row')     ? 'DBIx::QuickORM::Role::Row'
        : !ref($row_class) && Role::Tiny::does_role($row_class, 'DBIx::QuickORM::Role::JoinRow') ? 'DBIx::QuickORM::Role::JoinRow'
        :                                                                                          undef;
    Carp::croak("'row_class' must name a class implementing DBIx::QuickORM::Role::Row or DBIx::QuickORM::Role::JoinRow")
        unless $role;

    if ($self->{row_method} eq '_row_select') {
        my $native =
            $role eq 'DBIx::QuickORM::Role::Row'
            ? 'DBIx::QuickORM::Row'
            : 'DBIx::QuickORM::Join::Row';
        Carp::croak("Default async Row materialization requires 'row_class' to subclass $native")
            unless $row_class->isa($native);
    }

    return $self;
}

=pod

=item $async = $row->async

The underlying async statement handle.

=item $bool = $row->auto_refresh

Whether the materialized row will be refreshed.

=item $bool = $row->is_invalid

=item $bool = $row->is_valid

Validity of the row; both swap the proxy out first and delegate to the
materialized row when one exists.

=item $row->P(@plugins)

Croak because an async proxy cannot be recomposed. Select the eventual class
with C<rows_as()> before starting the query.

=cut

# {{{ accessors

sub async        { $_[0]->{async} }
sub auto_refresh { $_[0]->{auto_refresh} }

sub P {
    my $self = shift;
    Carp::croak("P() cannot compose an async Row proxy; select rows_as() before starting the query");
}

sub is_valid { $_[0]->is_invalid ? 0 : 1 }

sub is_invalid {
    my ($this) = @_;

    my $row = $_[0]->swapout;

    # Still the proxy (pending or invalid): peek at our own flag.
    return $this->{invalid} ? 1 : 0 if Scalar::Util::refaddr($row) == Scalar::Util::refaddr($this);

    return $row->is_invalid ? 1 : 0;
}

# }}} accessors

=pod

=item $row_or_bool = $row->ready

Returns the materialized row if results are ready (or 1 when already invalid),
undef while still pending.

=cut

sub ready {
    my ($self) = @_;

    return 1 if $self->{invalid};

    return undef unless $self->{async}->ready();

    # Call ->row for its side effects, not just its value: row() drains the
    # async result (via $async->next), finalizes the query ($async->set_done),
    # and materializes (or invalidates) this proxy. Returning a bare 1 here
    # would report ready without ever draining/finalizing the query, so ->row
    # must actually run. The `// 1` then covers the ready-but-empty case, where
    # the result materializes to an undef row but we are still ready (1) -- a
    # bare undef would read as "not ready yet".
    return $self->row // 1;
}

=pod

=item $real_row = $row->row

Pull the single row from the async handle and build the real row object
(refreshing it when C<auto_refresh> is set), or undef if no data arrived.

=cut

sub row {
    my $self = shift;

    return $self->{row}         if exists $self->{row};
    return $self->{row} = undef if $self->{invalid};

    my $async = $self->{async};
    my $data  = $async->next();

    if ($data) {
        $async->set_done();
    }
    else {
        $self->{invalid} = 1;
        return $self->{row} = undef;
    }

    my $auto_refresh = $self->{auto_refresh};

    my @scope;
    @scope = (scope => $async->row_scope)
        if $async->can('row_scope');

    my $meth                  = $self->{row_method};
    my @identity_snapshot     = ();
    my $has_identity_snapshot = $meth eq '_row_select';
    $has_identity_snapshot &&= $async->can('row_identity_cell');
    $has_identity_snapshot &&= $async->can('row_primary_key');
    if ($has_identity_snapshot) {
        my $cell = $async->row_identity_cell;
        @identity_snapshot = (
            row_identity_cell => $cell,
            row_primary_key   => $async->row_primary_key,
        ) if $cell;
    }
    my $row = $self->{row} = $async->connection->$meth(
        @{$self->{row_args}},
        @scope,
        source    => $async->row_source,
        detached  => $async->row_identity ? 0 : 1,
        fetched   => $data,
        row_class => $self->{row_class},
        @identity_snapshot,
    );

    if ($auto_refresh) {
        my $fields = $self->{refresh_fields};
        $fields ? $row->_refresh($fields) : $row->refresh;
    }

    return $row;
}

=pod

=item $row = $row->swapout

Materialize the real row and replace the proxy in the caller's slot via the
C<$_[0]> alias, returning the real row (or the proxy itself when still invalid
or pending).

=cut

sub swapout {
    my ($self) = @_;

    return $self if $self->{invalid};
    my $row = $self->row or return $self;
    return $_[0] = $row;
}

=pod

=item $row->cancel

Cancel the in-flight async query and mark the proxy invalid.

=back

=cut

sub cancel {
    my $self = shift;

    return if $self->{invalid};

    $self->{async}->cancel();

    $self->{invalid} = 1;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item AUTOLOAD

Swap the proxy out for the real row and forward the called method to it,
croaking if the proxy is invalid.

=item DESTROY

Drop the async handle and mark the proxy invalid if it never materialized.

=back

=cut

sub AUTOLOAD {
    my ($self) = @_;

    our $AUTOLOAD;
    my $meth = $AUTOLOAD;
    $meth =~ s/^.*:://;

    # swapout() reassigns its own $_[0], which is aliased to $self here, so it
    # rebinds $self to the materialized row; keep a reference to the proxy so the
    # validity check reads the proxy's flag, not a raw key on the real row.
    my $proxy = $self;
    $_[0] = $self->swapout;

    Carp::croak("This async row is not valid, the query probably returned no data, or the query was canceled")
        if $proxy->{invalid};

    my $sub = $_[0]->can($meth) or Carp::croak(qq{Can't locate object method "$meth" via package "} . ref($_[0]) . '"');

    goto &$sub;
}

sub DESTROY {
    my $self = shift;
    return if $self->{invalid};
    delete $self->{async};
    $self->{invalid} = 1;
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
