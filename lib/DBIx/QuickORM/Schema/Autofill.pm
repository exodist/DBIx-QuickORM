package DBIx::QuickORM::Schema::Autofill;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use DBIx::QuickORM::Plugin::Factory ();
use DBIx::QuickORM::Util qw/load_class/;
use DBIx::QuickORM::Util::Type qw/assert_column_type/;

# A schema is autofilled twice against the same generated row class: once for
# the introspected schema and again for the merged (introspected + declared)
# schema. Column accessors must be remembered across both passes so that a
# relationship declared only in the merged schema is still caught when it
# collides with a column accessor installed by the introspected pass. The
# registry is kept per-autofill-instance (see define_autorow) rather than in a
# package global, so it does not leak claims between two independent builds
# that happen to reuse the same explicit autorow base class.

use Object::HashBase qw{
    <types
    <affinities
    <hooks
    +skip
    <no_volatile
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Schema::Autofill - Autofill configuration for schema introspection.

=head1 DESCRIPTION

Holds the type maps, affinity callbacks, and hooks used while autofilling a
schema from a live database. It maps introspected SQL types to
L<DBIx::QuickORM::Type> classes, runs user-supplied hooks at well-known points,
and generates field and link accessors on autovivified row classes.

=head1 SYNOPSIS

    my $autofill = DBIx::QuickORM::Schema::Autofill->new(
        types      => {...},
        affinities => {...},
        hooks      => {...},
    );

    $autofill->define_autorow($row_class, $table);

=head1 ATTRIBUTES

=over 4

=item types

Hashref mapping SQL type names to type objects/classes.

=item affinities

Hashref mapping affinity names to arrayrefs of callbacks.

=item hooks

Hashref mapping hook names to arrayrefs of callbacks.

=item skip

Nested hashref describing what to skip during autofill.

=back

=cut

# Maps each valid hook name to its seed key: the args key whose value is
# threaded through the callbacks registered for that hook.
my %HOOKS = (
    column         => 'column',
    columns        => 'columns',
    index          => 'index',
    indexes        => 'indexes',
    links          => 'links',
    post_column    => 'column',
    post_table     => 'table',
    pre_column     => 'column',
    pre_table      => 'table',
    primary_key    => 'primary_key',
    table          => 'table',
    tables         => 'tables',
    unique_keys    => 'unique_keys',
    link_accessor  => 'name',
    field_accessor => 'name',
);

=pod

=head1 PUBLIC METHODS

=over 4

=item $autofill->init

Validate the configured type map during construction.

=item $bool = $autofill->is_valid_hook($name)

True if C<$name> is a recognized hook name.

=cut

sub init {
    my $self = shift;

    my $types = $self->{+TYPES} //= {};
    assert_column_type($types->{$_}, "Autofill type '$_'") for keys %$types;
}

sub is_valid_hook {
    my ($self, $hook) = @_;
    return $HOOKS{$hook} ? 1 : 0;
}

=pod

=item $out = $autofill->hook($name, \%args, $seed)

Run every callback registered for the named hook as a pipeline. Each hook has
a designated seed key in C<\%args> (for example C<table> for the table hooks,
C<name> for the accessor hooks). Every callback is called with the args (plus
C<autofill>) with the running value under the seed key, and its return value
becomes the running value passed to the next callback and ultimately returned.
A callback that modifies the seed in place must still return it so the
callbacks after it (and the caller) see the same value. The pipeline starts
from C<$seed> when given, otherwise from the seed key's value in C<\%args>;
with a single registered callback this matches the old single-callback
behavior exactly.

=cut

sub hook {
    my $self = shift;
    my ($hook, $args, $seed) = @_;

    croak "'$hook' is not a valid hook" unless $HOOKS{$hook};

    my $key = $HOOKS{$hook};
    my $out = @_ > 2 ? $seed : $args->{$key};

    for my $cb (@{$self->{+HOOKS}->{$hook} // []}) {
        $args->{$key} = $out;
        $out = $cb->(%$args, autofill => $self);
    }

    return $out;
}

=pod

=item $val = $autofill->skip(@path)

Walk the nested C<skip> hashref along C<@path>, returning the value found or
false (0) as soon as any step is missing.

=cut

sub skip {
    my $self = shift;

    my $from = $self->{+SKIP};
    while (@_) {
        my $arg = shift @_;
        $from = $from->{$arg} or return 0;
    }
    return $from;
}

=pod

=item $autofill->process_column(\%col)

Resolve the column's scalar-ref type into a real type object, using the type map
first and then affinity callbacks. Updates the column's C<type> and C<affinity>
in place when a match is found.

=cut

sub process_column {
    my $self = shift;
    my ($col) = @_;

    my $type = $col->{type};
    my $tref = ref($type);
    return unless $tref && $tref eq 'SCALAR';

    my $new_type;
    $new_type = $self->{+TYPES}->{$$type} // $self->{+TYPES}->{uc($$type)} // $self->{+TYPES}->{lc($$type)};

    unless ($new_type) {
        if (my $aff = $col->{affinity}) {
            if (my $list = $self->{+AFFINITIES}->{$aff}) {
                for my $cb (@$list) {
                    $new_type = $cb->(%$col) and last;
                }
            }
        }
    }

    return unless $new_type;

    assert_column_type($new_type, "Autofill type for '$$type'");
    $col->{type}     = $new_type;
    $col->{affinity} = $new_type->qorm_affinity(
        sql_type => defined($col->{sql_type}) ? $col->{sql_type} : $$type,
    );
}

=pod

=item $autofill->define_autorow($row_class, $table)

Load (or autovivify) the row class, then install field accessors for each column
and link accessors for each link, honoring the C<field_accessor> and
C<link_accessor> hooks.

An accessor inherited by or already defined on the row class is left
untouched. This applies to both columns and relationships; a skipped
relationship remains available through C<follow> or C<obtain>. Each generated
accessor name must be unique on the row class; if two relationships, or a
relationship and a column, resolve to the same name this croaks and names the
conflict. Names are resolved after any C<aliases> and
C<link_accessor>/C<link> hooks, so those hooks resolve a collision: give the
relationships distinct aliases, or a name hook that returns a distinct name for
each.

=cut

sub define_autorow {
    my $self = shift;
    my ($row_class, $table) = @_;
    my $plan = $self->_plan_autorow($row_class, $table);
    $self->_install_autorow_plan($plan);
    return;
}

=pod

=back

=head1 PRIVATE METHODS TO GENERATE ROW ACCESSORS

=over 4

=item $plan = $autofill->_plan_autorow($row_class, $table, $state)

=item $autofill->_install_autorow_plan($plan)

Plan and then install dynamic accessors. Planning performs every collision and
generated-descendant check without modifying a package or the Autofill claim
registry. A shared C<$state> lets a complete candidate Schema be checked as one
atomic batch.

=item $autofill->_plan_autorow_columns($plan, $table)

=item $autofill->_plan_autorow_links($plan, $table)

Add column and relationship accessors to an installation plan.

=item $state = $autofill->_new_autorow_plan_state($row_class)

Create isolated claim and planned-method state for one Row class.

=cut

sub _plan_autorow {
    my $self = shift;
    my ($row_class, $table, $state) = @_;
    $self->_load_autorow_class($row_class);

    $state //= $self->_new_autorow_plan_state($row_class);
    my $plan = {
        row_class => $row_class,
        claims    => $state->{claims},
        provided  => $state->{provided},
        methods   => [],
    };
    $self->_plan_autorow_columns($plan, $table);
    $self->_plan_autorow_links($plan, $table);
    return $plan;
}

sub _new_autorow_plan_state {
    my $self = shift;
    my ($row_class) = @_;
    return {
        claims   => {%{$self->{claimed}{$row_class} // {}}},
        provided => {},
    };
}

sub _install_autorow_plan {
    my $self      = shift;
    my ($plan)    = @_;
    my $row_class = $plan->{row_class};
    $self->{claimed}{$row_class} = {%{$plan->{claims}}};

    no strict 'refs';
    for my $method (@{$plan->{methods}}) {
        my $name = $method->{name};
        *{"${row_class}::$name"} = $method->{code};
    }
    return;
}

sub _plan_autorow_columns {
    my $self = shift;
    my ($plan, $table) = @_;
    my $row_class = $plan->{row_class};
    my $columns   = $plan->{claims};

    for my $column ($table->columns) {
        my $field    = $column->name;
        my $accessor = $self->hook(field_accessor => {table => $table, name => $field, field => $field, column => $column}, $field);
        next unless $accessor;
        $self->_assert_unreserved_row_accessor($row_class, $accessor, "column '$field'", 'field_accessor');

        my $desc = "the '$field' column accessor";
        if (my $claimed_by = $columns->{$accessor}) {
            # Same column re-registering on a later autofill pass: already
            # installed, skip without complaint.
            next if $claimed_by eq $desc;

            # A different column maps to the same accessor name: a genuine
            # collision that must not silently drop one of them.
            croak join "\n",
                "Cannot generate the '$accessor' accessor on row class '$row_class': $claimed_by and $desc both map to it.",
                "Provide an 'autoname field_accessor' name hook that returns a distinct name for each column.";
        }

        next if $row_class->can($accessor) || $plan->{provided}->{$accessor};

        DBIx::QuickORM::Plugin::Factory->assert_method_growth(
            $row_class,
            $accessor,
            "autorow column '$field'",
        );
        $columns->{$accessor} = $desc;
        $plan->{provided}->{$accessor} = $desc;
        push @{$plan->{methods}} => {
            name => $accessor,
            code => sub { shift->field($field, @_) },
        };
    }
    return;
}

sub _plan_autorow_links {
    my $self = shift;
    my ($plan, $table) = @_;
    my $row_class = $plan->{row_class};
    my $columns   = $plan->{claims};

    # Relationship accessors installed during this pass. A second relationship
    # wanting the same name in the same pass is a genuine collision; the same
    # relationship reappearing in a later pass is already installed.
    my %links;
    for my $link (@{$table->links}) {
        my $to               = $link->other_table;
        my $declared_aliases = $link->aliases;
        my $aliases          = $declared_aliases;

        $aliases = [$link->unique ? $to : "${to}s"] unless $aliases && @$aliases;

        for my $alias (@$aliases) {
            my $accessor = $self->hook(link_accessor => {table => $table, linked_table => $link->other_table, name => $alias, link => $link}, $alias);
            next unless $accessor;
            $self->_assert_unreserved_row_accessor($row_class, $accessor, "relationship alias '$alias'", 'link_accessor');

            croak $self->_autorow_collision_error($row_class, $accessor, $columns->{$accessor}, $link)
                if $columns->{$accessor};

            croak $self->_autorow_collision_error($row_class, $accessor, $links{$accessor}, $link)
                if $links{$accessor};

            next if $row_class->can($accessor) || $plan->{provided}->{$accessor};

            DBIx::QuickORM::Plugin::Factory->assert_method_growth(
                $row_class,
                $accessor,
                "autorow relationship '$alias'",
            );
            $links{$accessor} = $self->_link_description($link);
            $plan->{provided}->{$accessor} = $links{$accessor};
            push @{$plan->{methods}} => {
                name => $accessor,
                code => sub {
                    my $row = shift;
                    my %lookup =
                        @$declared_aliases
                        ? (alias => $alias)
                        : (
                        table         => $link->other_table,
                        columns       => $link->local_columns,
                        other_columns => $link->other_columns,
                        );
                    my $current = $row->source->resolve_link(%lookup, connection => $row->connection);
                    return $current->unique
                        ? $row->obtain($current)
                        : $row->follow($current);
                },
            };
        }
    }
    return;
}

sub _load_autorow_class {
    my $self = shift;
    my ($row_class) = @_;
    return if load_class($row_class);

    my $error = $@;
    die $error unless $error =~ m/Can't locate.*in \@INC/;
    my $row_file = $row_class;
    $row_file =~ s{::}{/}g;
    $row_file .= '.pm';
    $INC{$row_file} = __FILE__;
    return;
}

=pod

=item $autofill->_assert_unreserved_row_accessor(...)

Reject an autorow field or relationship name that would replace the native Row
plugin or raw-value construction surface.

=cut

sub _assert_unreserved_row_accessor {
    my $self = shift;
    my ($row_class, $accessor, $description, $hook) = @_;
    return unless $accessor eq 'P' || $accessor eq 'RAW';

    croak join "\n",
        "Cannot generate reserved Row method '$accessor' on row class '$row_class' for $description.",
        "Provide an 'autoname $hook' name hook that returns a different accessor name.";
}

=pod

=item $desc = $autofill->_link_description($link)

Return a human-readable description of a link for collision diagnostics: the
table it points to, the local columns it joins on, and where the link was
defined.

=cut

sub _link_description {
    my $self = shift;
    my ($link) = @_;

    my $local   = join(', ', @{$link->local_columns});
    my $other   = join(', ', @{$link->other_columns});
    my $created = $link->created;

    my $desc = "the relationship to '" . $link->other_table . "' ($local => $other)";
    $desc .= " defined at $created" if $created && $created ne 'unknown';

    return $desc;
}

=pod

=item $msg = $autofill->_autorow_collision_error($row_class, $accessor, $claimed_by, $link)

Build the croak message for an accessor-name collision: name the row class and
accessor, describe both sides of the collision, and tell the user how to
resolve it.

=back

=cut

sub _autorow_collision_error {
    my $self = shift;
    my ($row_class, $accessor, $claimed_by, $link) = @_;

    return join "\n",
        "Cannot generate the '$accessor' accessor on row class '$row_class': it is wanted by both $claimed_by and " . $self->_link_description($link) . ".",
        "Give the relationships distinct aliases, or provide an 'autoname link_accessor' (or 'autoname link') name hook that returns a distinct name for each.";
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
