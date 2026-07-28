package DBIx::QuickORM::Manual::Extensions;
use strict;
use warnings;

our $VERSION = '0.000029';

1;

__END__

=head1 NAME

DBIx::QuickORM::Manual::Extensions - Extend builds, runtime classes, and
connection events.

=head1 DESCRIPTION

L<DBIx::QuickORM> has three deliberately separate extension channels:

=over 4

=item * Build-time plugin objects modify DSL build frames.

=item * Runtime plugin Mixins add behavior to generated Connection, Handle,
Row, Iterator, and JoinRow subclasses.

=item * Ordered connection and query hooks observe ORM-owned database-handle
lifecycle and generated data statements.

=back

Choose the narrowest channel for the behavior. Loading a build-time plugin
does not add runtime methods, adding a runtime Mixin does not run a build-time
plugin, and neither replays connection hooks.

=head1 SYNOPSIS

    my $class   = DBIx::QuickORM::Handle->P('+My::Audit');
    my $audited = $handle->P('+My::Audit');

=head1 BUILD-TIME PLUGINS

A build-time plugin is an object whose C<munge> method receives each build
frame in its scope:

    package My::SchemaPlugin;
    use parent 'DBIx::QuickORM::Plugin';

    sub munge {
        my $self = shift;
        my ($frame) = @_;
        # Inspect or modify the frame.
        return;
    }

Activate these objects with the C<plugin> and C<plugins> DSL functions. A
plugin attached to an outer frame also sees the builds nested beneath it.

    orm app => sub {
        plugin '+My::SchemaPlugin';
        ...
    };

Build-time plugins may contribute schema or DSL behavior and may append
ordered connection or query hooks. They do not create runtime plugin instances
for Rows or Handles. See L<DBIx::QuickORM::Plugin> and
L<DBIx::QuickORM/plugin>.

=head1 RUNTIME MIXINS

Runtime plugins provide behavior which QuickORM composes into real native
subclasses. C<P()> accepts plugin prefixes in chronological order. Short names
resolve under C<DBIx::QuickORM::Plugin>; a leading C<+> selects an exact
external package.

    my $class = DBIx::QuickORM::Handle->P(
        'Metrics',
        '+My::Policy',
    );

A runtime plugin conventionally supplies any of these packages:

    DBIx::QuickORM::Plugin::Metrics::Connection
    DBIx::QuickORM::Plugin::Metrics::Handle
    DBIx::QuickORM::Plugin::Metrics::Row
    DBIx::QuickORM::Plugin::Metrics::Iterator
    DBIx::QuickORM::Plugin::Metrics::JoinRow

External prefixes use the same suffixes, for example
C<My::Policy::Handle>. Each explicitly requested plugin must provide the Mixin
for the class being composed. Row defaults are the exception: a row plugin
prefix is accepted when it supplies a C<Row> Mixin, a C<JoinRow> Mixin, or
both, and each applies only to its matching result kind.

The generated class inherits from the configured application base. That base
must inherit from the corresponding QuickORM native class before Mixins may be
applied. A contract-only Iterator class may be selected exactly when no
Mixins need to be composed onto it.

Build-time plugin objects and runtime Mixin prefixes are independent. Runtime
composition never constructs a plugin instance or invokes C<munge>.

=head2 Author a Mixin

Use L<DBIx::QuickORM::PluginMixin> to declare only the behavior which should be
copied into generated subclasses:

    package My::Audit::Handle;
    use strict;
    use warnings;

    use DBIx::QuickORM::PluginMixin qw{
        <actor
        context
    };

    sub composed_audit_label {
        my $self = shift;
        return $self->actor // 'unknown';
    }

    inject audit_label => \&composed_audit_label;

    override delete => sub {
        my $orig = shift;
        my $self = shift;
        die 'Deletion is disabled' unless $self->context->{allow_delete};
        return $orig->($self, @_);
    };

    init sub {
        my $self = shift;
        $self->set_context({});
        return;
    };

Import arguments declare ordinary Object::HashBase attributes on the generated
class. C<E<lt>name> supplies a reader, C<E<gt>name> supplies a writer, and
C<name> supplies both.

C<inject> installs a method only when that method is absent at its point in
ordered composition. C<override> installs a method only when it is present and
receives the previous implementation as its first argument. A portable Mixin
may declare both forms for one name; exactly one is selected.

Mixins are intentionally not Role::Tiny roles. They do not declare required
methods or apply generic method modifiers. They are a small mechanism for
adding Object::HashBase attributes and ordered methods to generated native
subclasses. Ordinary QuickORM behavioral contracts continue to use
Role::Tiny.

=head2 Lifecycle

A Mixin may declare three distinct callbacks:

=over 4

=item C<init>

Runs after a freshly constructed generated object is fully usable.

=item C<recompose>

Runs after instance C<P()> creates a Handle or Row facade of another generated
class. The prior object is supplied after the new object.

=item C<reinit>

Runs after an immutable Handle successor has copied and reset its ordinary
object state. The prior Handle is supplied after the successor.

=back

Callbacks run in Mixin order and their return values are ignored. A callback
is not run for another lifecycle merely because it exists. Extract a shared
sub and call it from both declarations when two lifecycles need common work.
If configured Connection C<init> fails, QuickORM runs disconnect hooks and
closes the already established primary handle before propagating that error.

Generated Iterator classes wrap the effective C<from_generator>
implementation, including an application-base override. The wrapper validates
the returned class and runs Iterator Mixin C<init> exactly once.

=head2 Explicit composition

A leading hashref installs concrete methods before Mixins are processed:

    my $class = DBIx::QuickORM::Handle->P(
        {
            audit_label => 'My::Audit::Handle::composed_audit_label',
            allow       => sub {
                my ($self, $operation) = @_;
                ...
            },
        },
        '+My::Audit',
        '+My::Policy',
    );

A string must name a subroutine declared directly in an active Mixin package;
it does not name an anonymous coderef registered under another C<inject> or
C<override> method name. A coderef may provide an arbitrary implementation.
These methods participate in the ordinary C<inject> and C<override> rules as
already-present methods.

Chained C<P()> calls merge their composition maps by method name. A later map
entry replaces the earlier entry, while plugin prefixes retain their original
first-seen order.

=head2 Class and instance composition

C<P()> is a class method on Connection, Handle, Row, Iterator, and JoinRow. It
returns a cached generated class:

    my $row_class = DBIx::QuickORM::Row->P('+My::Audit');

Handle and Row additionally support instance C<P()>:

    my $next_handle = $handle->P('+My::Audit');
    my $next_row    = $row->P('+My::Presentation');

A Handle recomposition returns an immutable successor. A Row recomposition
returns another public facade over the same canonical Row identity and scoped
state. Facade-local Mixin attributes are not shared Row state. Connection,
Iterator, and JoinRow instances must select their class before construction,
so calling C<P()> on one croaks.

Composition order is significant and repeated identical compositions reuse
the same generated class. C<DOES> and
L<DBIx::QuickORM::PluginMixin/does_mixin> inspect exact Mixin membership.
The class cache lives for the process lifetime. Reusing the same coderefs
reuses its class; creating a fresh anonymous closure creates a distinct
composition and therefore another generated namespace.

=head2 Select result classes

A Handle selects its exact public result classes with C<rows_as> and
C<iterators_as>:

    my $rows = DBIx::QuickORM::Row->P('+My::Presentation');
    my $iter = DBIx::QuickORM::Iterator->P('+My::Metrics');

    my $special = $handle
        ->rows_as($rows)
        ->iterators_as($iter);

    my $default_rows = $special->rows_as(undef);

With no argument, each method returns the effective class. Supplying C<undef>
clears an explicit selection back to configured defaults. An exact selected
class wins; QuickORM does not silently add configured Mixins to it.
C<row_class> remains source metadata and croaks on an argument with a
suggestion to use C<rows_as>.

Handle Mixins do not automatically activate Row Mixins. Row Mixins do not
apply to JoinRow results, and JoinRow Mixins do not propagate to component
Rows. Select or configure each kind deliberately.

Mixin overrides are ordinary Perl methods on real subclasses. They must retain
the QuickORM contract of any native method they override. QuickORM does not
guess which arbitrary return values need composition or rewrite nested
structures. New behavior which breaks a native contract belongs under a new
method name.

=head2 Configure defaults by kind

An ORM may set independent application bases and ordered default Mixins:

    orm app => sub {
        connection_class '+My::Connection';
        handle_class     '+My::Handle';
        iterator_class   '+My::Iterator';

        row_plugins        '+My::Audit';
        handle_plugins     '+My::Audit', '+My::Policy';
        connection_plugins '+My::Metrics';
        iterator_plugins   '+My::Metrics';
        ...
    };

Table C<row_class> declarations remain the Row application bases.
C<quick()> accepts C<connection_class>, C<handle_class>, and C<iterator_class>,
plus the four plugin lists. Direct ORM construction uses
C<default_connection_class>, C<default_handle_class>, and
C<default_iterator_class>.

The configured Handle class is the base for Handles the Connection constructs,
including internal Handles used by Row writes and relationship traversal.
Passing an already constructed Handle preserves that Handle's selected class;
defaults do not retroactively replace an exact object supplied by the caller.

=head1 ROW IDENTITY AND FACADES

Deduplication retains one internal Row identity cell and scoped RowState, not
one public facade. Different Row subclasses may therefore represent the same
database row without cloning its data or changing a cached object's class:

    my $plain = $handle->one(id => 1);
    my $rich  = $handle->rows_as($row_class)->one(id => 1);

    if ($plain->row_identity == $rich->row_identity) {
        # Same canonical database Row identity and scoped state.
    }

Facade reference equality is not a Row identity test. Mixin attributes live on
each facade; fetched, pending, and inflated Row data belong to the shared
RowScope state.

=head1 CONNECTION AND QUERY HOOKS

Use ordered hooks for native database events rather than runtime method
composition:

    orm app => sub {
        on_connect sub {
            my ($dbh, $context) = @_;
            $dbh->do('SET application_name = ?', undef, 'my-app');
            return;
        };

        on_disconnect sub {
            my ($dbh, $context) = @_;
            ...
            return;
        };

        on_query sub {
            my ($event) = @_;
            warn "$event->{duration}: $event->{statement}\n";
            return;
        };
    };

Database-level entries run before ORM-level entries. Connect hooks run after
dialect setup on a primary or replacement handle; private aside and fork-child
handles get no dialect of their own, and the C<dialect> in the hook context is
always the Connection's own instance, bound to the primary handle (in a fork
child, the parent's), so a hook acts on the C<$dbh> it is given. Disconnect and
query-hook failures warn without replacing the disconnect, query result, or
database exception. Query events can contain sensitive bind values and cover
generated data statements, not every DBI operation. A query performed
recursively by an C<on_query> hook on the same Connection does not generate
another event.

While a reconnect hook runs, the Connection itself remains inside an atomic
transition and rejects public operations. Use the C<$dbh> and C<$context>
arguments supplied to that hook.

Lifecycle hooks are fixed when the Connection is built. C<add_query_hook>
may append one observer to an existing Connection. Runtime C<P()> activation
does not alter either list.

C<aside_dbh> is an unmanaged convenience handle: it runs no connect,
disconnect, or query hooks and the caller owns it. ORM-managed aside and fork
queries use private handles and retain their documented hooks and parent-side
query observation. See L<DBIx::QuickORM::Manual::Connections> for details.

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
