package DBIx::QuickORM::DB;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util::Hooks qw/normalize_hook_list/;

use Object::HashBase qw{
    <name
    +connect
    <attributes
    +db_name
    +dsn
    <host
    <port
    <socket
    <user
    <pass
    <created
    <compiled
    <dialect
    <dbi_driver
    +on_connect
    +on_disconnect
    +on_query
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::DB - Database connection definition for DBIx::QuickORM.

=head1 DESCRIPTION

Holds the parameters needed to reach one database: dialect, connection
coordinates (DSN or host/port/socket plus user/pass), DBI attributes, and an
optional C<connect> callback. It builds DBI handles on demand, either by
invoking the callback or by calling C<< DBI->connect >> with the resolved
DSN.

=head1 SYNOPSIS

    my $db = DBIx::QuickORM::DB->new(
        dialect => $dialect,
        host    => 'localhost',
        user    => 'someuser',
        pass    => 'secret',
    );

    my $dbh = $db->new_dbh;

=head1 ATTRIBUTES

=over 4

=item name

The name of this database definition.

=item connect

Optional coderef that returns a new DBI handle. When set it is used instead
of building one from the DSN.

=item attributes

Hashref of DBI connection attributes. C<RaiseError>, C<AutoCommit>, and
C<AutoInactiveDestroy> default on; C<PrintError> defaults off. Dialect defaults
fill any remaining gaps, and explicit values otherwise win. QuickORM's error
handling is exception-based, so an explicitly false C<RaiseError> is rejected
at construction.

=item db_name

The database (schema) name. Falls back to C<name> when not set.

=item dsn

The DBI DSN string. Built from the dialect on first use when not provided.

=item host

=item port

=item socket

Connection coordinates. A socket and a host are mutually exclusive.

=item user

=item pass

Credentials passed to C<< DBI->connect >>.

=item created

=item compiled

Provenance metadata describing where this definition came from.

=item dialect

The L<DBIx::QuickORM::Dialect> subclass name (required). Used to build the
DSN and to construct per-connection dialect instances.

=item dbi_driver

The DBI driver name associated with this database.

=item on_connect

=item on_disconnect

Ordered SQL-string or coderef lifecycle hooks. A Connection runs them for
each database handle it owns.

=item on_query

Ordered query-observer coderefs inherited by Connections using this database.
These configured hooks are separate from runtime C<P()> Mixin composition.

=back

=head1 PUBLIC METHODS

=over 4

=item $name = $db->db_name

The database name, defaulting to C<name> when C<db_name> is unset.

=item $list = $db->on_connect

=item $list = $db->on_disconnect

=item $list = $db->on_query

The normalized hook lists, each returned as a fresh arrayref so a caller
cannot change what later Connections inherit.

=cut

sub db_name { $_[0]->{+DB_NAME} // $_[0]->{+NAME} }

sub on_connect    { [@{$_[0]->{+ON_CONNECT}    // []}] }
sub on_disconnect { [@{$_[0]->{+ON_DISCONNECT} // []}] }
sub on_query      { [@{$_[0]->{+ON_QUERY}      // []}] }

=pod

=item $db->init

Object construction hook invoked by L<Object::HashBase>. Validates required
attributes and fills in default DBI attributes. Not called directly.

=cut

sub init {
    my $self = shift;

    croak "'dialect' is a required attribute" unless $self->{+DIALECT};

    delete $self->{+NAME} unless defined $self->{+NAME};

    $self->{+ATTRIBUTES} //= {};
    croak "DBIx::QuickORM requires DBI's RaiseError attribute; non-raising connections are unsupported"
        if defined($self->{+ATTRIBUTES}->{RaiseError}) && !$self->{+ATTRIBUTES}->{RaiseError};

    $self->{+ATTRIBUTES}->{RaiseError}          //= 1;
    $self->{+ATTRIBUTES}->{PrintError}          //= 0;
    $self->{+ATTRIBUTES}->{AutoCommit}          //= 1;
    $self->{+ATTRIBUTES}->{AutoInactiveDestroy} //= 1;

    my $dialect_attributes = $self->{+DIALECT}->default_dbi_attributes;
    $self->{+ATTRIBUTES}->{$_} //= $dialect_attributes->{$_} for keys %$dialect_attributes;

    croak "Cannot provide both a socket and a host" if $self->{+SOCKET} && $self->{+HOST};

    $self->{+ON_CONNECT}    = normalize_hook_list(on_connect    => $self->{+ON_CONNECT},    allow_sql => 1);
    $self->{+ON_DISCONNECT} = normalize_hook_list(on_disconnect => $self->{+ON_DISCONNECT}, allow_sql => 1);
    $self->{+ON_QUERY}      = normalize_hook_list(on_query      => $self->{+ON_QUERY});
}

=pod

=item $bool = $db->cas_count_reliable

True if a connection to this database reports the affected-row count that
compare-and-set needs (rows matched, not rows changed). The MySQL and MariaDB
drivers enable that by default; this is false only when the found-rows client
flag was explicitly turned off in the connect attributes.

=cut

sub cas_count_reliable { $_[0]->{+DIALECT}->cas_count_reliable($_[0]->attributes) }

=pod

=item $dsn = $db->dsn

Returns the DSN, building it from the dialect and caching it on first call.

=cut

sub dsn {
    my $self = shift;
    return $self->{+DSN} if $self->{+DSN};
    return $self->{+DSN} = $self->{+DIALECT}->dsn($self);
}

=pod

=item $dbh = $db->new_dbh

Returns a new DBI handle, using the C<connect> callback when present or
C<< DBI->connect >> with the resolved DSN and credentials otherwise. Croaks if
the connection attempt throws, fails to produce a handle, or a callback
produces a non-raising handle.

This method returns a raw configured DBI handle; it never runs connection
lifecycle hooks itself. Hooks run only once a L<DBIx::QuickORM::Connection>
has adopted the handle: a primary or replacement handle sees them after that
Connection has built its dialect and so performed the dialect's session setup,
while the private aside and fork-child handles this method also builds get no
dialect of their own and so no per-handle dialect setup before their hooks run.
Dialect-detection probes and C<< $con->aside_dbh >> handles run no hooks at
all.

=back

=cut

sub new_dbh {
    my $self = shift;

    my $attrs = $self->attributes;

    my $dbh;
    my $ok = eval {
        if ($self->{+CONNECT}) {
            $dbh = $self->{+CONNECT}->();
        }
        else {
            require DBI;
            $dbh = DBI->connect($self->dsn, $self->user, $self->pass, $attrs);
        }

        1;
    };
    my $err = $@;
    croak $err unless $ok;

    unless (blessed($dbh)) {
        my $reason = $DBI::errstr // 'connect did not return a handle';
        croak "Could not connect to the database: $reason";
    }

    croak "DBIx::QuickORM requires DBI's RaiseError attribute; non-raising connections are unsupported"
        if $self->{+CONNECT} && defined($dbh->{RaiseError}) && !$dbh->{RaiseError};

    # A connect callback returns its own handle, so the attributes the DSN path
    # passes to DBI->connect never reach it. Enforce the same attributes here
    # (RaiseError, so the eval-based error handling throughout the codebase
    # works; AutoCommit, so the dialect owns transaction control; and whatever
    # else the DSN path was given) as the DSN path already gets, by copying
    # every defined attribute onto the handle. Harmless on the DSN path, which
    # already has them.
    $dbh->{$_} = $attrs->{$_} for grep { defined $attrs->{$_} } keys %$attrs;

    croak "DBIx::QuickORM requires DBI's RaiseError attribute; non-raising connections are unsupported"
        unless $dbh->{RaiseError};

    return $dbh;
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
