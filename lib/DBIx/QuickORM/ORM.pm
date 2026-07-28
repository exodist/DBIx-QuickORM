package DBIx::QuickORM::ORM;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;

use DBIx::QuickORM::Connection;
use DBIx::QuickORM::Plugin::Factory;
use DBIx::QuickORM::Util qw/normalize_bool stringify_safely warn_safely/;
use DBIx::QuickORM::Util::Hooks qw/normalize_hook_list/;
use DBIx::QuickORM::Util::TableSelector qw/normalize_table_selector/;

use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::RawValueFactory';

use Object::HashBase qw{
    <name
    +db
    <schema
    <autofill
    <created
    <compiled
    <default_handle_class
    <default_connection_class
    <default_iterator_class
    <default_sql_builder
    <dedup
    <cache
    <debug
    <row_plugins
    <handle_plugins
    <connection_plugins
    <iterator_plugins
    +on_connect
    +on_disconnect
    +on_query
    <only_tables
    <autoload_links

    +connection
    +plugin_factory
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::ORM - Binds a schema to a database for DBIx::QuickORM.

=head1 DESCRIPTION

An ORM object pairs a database definition with a schema (or autofill) and
owns the primary connection to that database. It is the entry point callers
use to obtain a connection or a query handle; the connection is created lazily
and reused.

=head1 SYNOPSIS

    my $orm = DBIx::QuickORM::ORM->new(
        db       => $db,
        schema   => $schema,
    );

    my $con    = $orm->connection;
    my $handle = $orm->handle('users');

=head1 ATTRIBUTES

=over 4

=item name

The name of this ORM.

=item db

The L<DBIx::QuickORM::DB> definition. Settable once via C<db>.

=item schema

The schema object. Either this or C<autofill> is required.

=item autofill

When true, missing schema metadata is introspected from the live database.

=item created

=item compiled

Provenance metadata describing where this ORM came from.

=item default_handle_class

=item default_connection_class

=item default_iterator_class

Optional application base classes for generated Handle, Connection, and
Iterator subclasses.

=item default_sql_builder

Optional default SQL builder class, or an instance used as the configuration
prototype for a fresh connection-owned copy on each connection.

=item dedup

Whether a connection reuses canonical Row identity cells and scoped state for
the same database identity.

=item cache

Whether an adequate scoped Row observation may satisfy a lookup without SQL.

=item debug

Whether additional extension-contract and invariant validation is enabled.
When omitted it defaults on only in an active, non-automated author test.

=item row_plugins

=item handle_plugins

=item connection_plugins

=item iterator_plugins

Independent runtime plugin specifications for each public object kind. Each
is an arrayref containing an optional leading composition hash followed by
plugin class-name strings.

=item on_connect

=item on_disconnect

Ordered SQL strings and/or coderefs run for every Connection-owned database
handle once it is configured, or before deterministic release. A primary or
replacement handle has had its dialect built, and so its dialect session setup
run, before hooks see it; private aside and fork-child handles get no dialect
of their own, and the dialect in the hook context is always the Connection's
own instance, so a hook acts on the handle it is given.

=item on_query

Ordered query-observer coderefs. Their events include sensitive bind values.

=item only_tables

An optional normalized list of exact names and C<qr//> patterns restricting
the initial autofill scope. An empty list loads no tables.

=item autoload_links

Whether direct traversal may load one catalog-known target into a restricted
schema. Defaults true for restricted connections and false otherwise.

=item connection

The active connection, created lazily and cached here.

=back

=head1 PUBLIC METHODS

=over 4

=item $list = $orm->on_connect

=item $list = $orm->on_disconnect

=item $list = $orm->on_query

The normalized hook lists, each returned as a fresh arrayref so a caller
cannot change what later Connections inherit.

=cut

sub on_connect    { [@{$_[0]->{+ON_CONNECT}    // []}] }
sub on_disconnect { [@{$_[0]->{+ON_DISCONNECT} // []}] }
sub on_query      { [@{$_[0]->{+ON_QUERY}      // []}] }

=pod

=item $orm->init

Object construction hook invoked by L<Object::HashBase>. Validates that a
schema or autofill was provided. Not called directly.

=cut

sub init {
    my $self = shift;

    croak "The 'manager' and 'row_manager' constructor parameters have been removed"
        if exists($self->{manager}) || exists($self->{row_manager});

    delete $self->{+NAME} unless defined $self->{+NAME};

    if (exists $self->{+DEBUG}) {
        $self->{+DEBUG} = normalize_bool($self->{+DEBUG}, "ORM 'debug'");
    }
    else {
        $self->{+DEBUG} =
            $ENV{AUTHOR_TESTING} && $ENV{TEST_ACTIVE} && !$ENV{AUTOMATED_TESTING}
            ? 1
            : 0;
    }

    croak "You must either provide the 'schema' attribute or enable 'autofill'"
        unless $self->{+SCHEMA} || $self->{+AUTOFILL};

    $self->{+ONLY_TABLES} = normalize_table_selector($self->{+ONLY_TABLES}, name => "ORM 'only_tables'")
        if exists $self->{+ONLY_TABLES};
    croak "'only_tables' requires an autofilled ORM"
        if defined($self->{+ONLY_TABLES}) && !$self->{+AUTOFILL};
    $self->{+AUTOLOAD_LINKS} = normalize_bool($self->{+AUTOLOAD_LINKS}, "ORM 'autoload_links'")
        if exists $self->{+AUTOLOAD_LINKS};

    $self->{+ON_CONNECT}    = normalize_hook_list(on_connect    => $self->{+ON_CONNECT},    allow_sql => 1);
    $self->{+ON_DISCONNECT} = normalize_hook_list(on_disconnect => $self->{+ON_DISCONNECT}, allow_sql => 1);
    $self->{+ON_QUERY}      = normalize_hook_list(on_query      => $self->{+ON_QUERY});

    $self->{+PLUGIN_FACTORY} = DBIx::QuickORM::Plugin::Factory->new(
        defaults => {
            Row        => $self->{+ROW_PLUGINS}        // [],
            Handle     => $self->{+HANDLE_PLUGINS}     // [],
            Connection => $self->{+CONNECTION_PLUGINS} // [],
            Iterator   => $self->{+ITERATOR_PLUGINS}   // [],
        },
    );
}

=pod

=item $db = $orm->db

=item $orm->db($db)

Gets the database definition, or sets it once. Croaks on a second set or when
fetched before being set.

=cut

sub db {
    my $self = shift;

    if (@_) {
        croak "'db' has already been set" if $self->{+DB};
        croak "Too many arguments"        if @_ > 1;
        ($self->{+DB}) = @_;
    }

    return $self->{+DB} // croak "'db' has not been set";
}

=pod

=item $con = $orm->connect

=item $con = $orm->connect(debug => 0|1)

=item $con = $orm->connect(only_tables => \@names_or_patterns)

=item $con = $orm->connect(autoload_links => 0|1)

Builds and returns a new unmanaged configured
L<DBIx::QuickORM::Connection> for this ORM.
The optional settings override this ORM's debug default, initial table
restriction, or bounded relationship-autoload policy for that connection
only. C<only_tables> accepts exact names, C<qr//> patterns, an empty arrayref
for no tables, or sole C<undef>/C<*> for the unrestricted default. The ORM
does not retain this connection, so the ORM's own C<disconnect> and
C<reconnect> methods do not affect it. Croaks when no database has been set or
an unknown option is supplied.

=cut

sub connect {
    my $self = shift;
    return $self->_new_connection(@_);
}

=pod

=item $con = $orm->connection

Returns the active connection, creating it via C<connect> on first use.

=item $orm->disconnect

Disconnects and drops the cached connection. Croaks if the connection has
active ORM-managed transactions.

=item $con = $orm->reconnect

Drops the cached connection and returns a fresh one.

=item $handle = $orm->handle(...)

Delegates to the active connection's C<handle>.

=back

=cut

sub disconnect {
    my $self = shift;
    my $con  = delete $self->{+CONNECTION} or return;
    $con->disconnect;
    return;
}

sub reconnect {
    my $self = shift;
    $self->disconnect;
    return $self->connection;
}

sub connection {
    my $self = shift;
    return $self->{+CONNECTION} //= $self->_new_connection;
}

sub handle {
    my $self = shift;
    return $self->connection->handle(@_);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $con = $orm->_new_connection(...)

Construct an unmanaged Connection using the configured application base and
Mixins.

=back

=cut

sub _new_connection {
    my $self = shift;
    croak "connect() arguments must be key/value pairs" if @_ % 2;
    my %options            = @_;
    my $debug_set          = exists $options{debug};
    my $debug              = delete $options{debug};
    my $only_tables_set    = exists $options{only_tables};
    my $only_tables        = delete $options{only_tables};
    my $autoload_links_set = exists $options{autoload_links};
    my $autoload_links     = delete $options{autoload_links};
    croak "Unknown parameter(s) to connect(): " . join(', ' => sort keys %options)
        if keys %options;
    $debug       = normalize_bool($debug, "connect() 'debug'") if $debug_set;
    $only_tables = normalize_table_selector($only_tables, name => "connect() 'only_tables'")
        if $only_tables_set;
    $autoload_links = normalize_bool($autoload_links, "connect() 'autoload_links'")
        if $autoload_links_set;
    croak "connect() 'only_tables' requires an autofilled ORM"
        if defined($only_tables) && !$self->{+AUTOFILL};

    croak "'db' has not been set" unless $self->{+DB};

    my %params = (
        orm         => $self,
        debug       => $debug_set       ? $debug       : $self->{+DEBUG},
        only_tables => $only_tables_set ? $only_tables : $self->{+ONLY_TABLES},
    );
    $params{autoload_links} = $autoload_links_set ? $autoload_links : $self->{+AUTOLOAD_LINKS}
        if $autoload_links_set || defined $self->{+AUTOLOAD_LINKS};

    $params{+DEFAULT_HANDLE_CLASS} = $self->{+DEFAULT_HANDLE_CLASS};
    $params{default_iterator_class} = $self->{+DEFAULT_ITERATOR_CLASS};
    my $builder = $self->{+DEFAULT_SQL_BUILDER};
    if (blessed($builder)) {
        croak "Default SQL Builder '$builder' does not implement the 'DBIx::QuickORM::Role::SQLBuilder' role"
            unless $builder->DOES('DBIx::QuickORM::Role::SQLBuilder');
        $builder = $builder->_qorm_connection_copy;
    }
    $params{+DEFAULT_SQL_BUILDER} = $builder;

    $params{dedup} = $self->{+DEDUP};
    $params{cache} = $self->{+CACHE};

    $params{plugin_factory} = $self->{+PLUGIN_FACTORY};
    my $base       = $self->{+DEFAULT_CONNECTION_CLASS} // 'DBIx::QuickORM::Connection';
    my $class      = $self->{+PLUGIN_FACTORY}->configured_class(Connection => $base);
    my $connection = $class->new(%params);
    my $error;
    {
        local $@;
        my $ok = eval {
            DBIx::QuickORM::Plugin::Factory->run_lifecycle($connection, init => undef);
            1;
        };
        my $init_error = $@;
        return $connection if $ok;
        $error = $init_error;
    }

    my ($cleanup_ok, $cleanup_error);
    {
        local $@;
        $cleanup_ok    = eval { $connection->_release_dbh; 1 };
        $cleanup_error = $@;
    }
    warn_safely('Failed to release primary database handle after Connection Mixin initialization failed: ' . stringify_safely($cleanup_error))
        unless $cleanup_ok;
    die $error;
}

=pod

=head1 PRIVATE METHODS FOR RUNTIME MIXIN SELECTION

=over 4

=item $factory = $orm->_qorm_plugin_factory

Return this ORM's runtime Mixin subclass factory.

=back

=cut

sub _qorm_plugin_factory { $_[0]->{+PLUGIN_FACTORY} }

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
