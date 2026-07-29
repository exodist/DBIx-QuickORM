package DBIx::QuickORM::Role::Linked;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use List::Util qw/uniq/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/column_key/;

use constant 'LINKS'          => '__links__';
use constant 'BUILT'          => 'built';
use constant 'CACHE_ID'       => 'cache_id';
use constant 'BY_ALIAS'       => 'by_alias';
use constant 'BY_TABLE'       => 'by_table';
use constant 'BY_TABLE_ALIAS' => 'by_table_alias';
use constant 'BY_TABLE_KEY'   => 'by_table_key';

use Role::Tiny;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::Linked - Role for sources that expose links.

=head1 DESCRIPTION

Provides link-resolution for sources that know about
L<DBIx::QuickORM::Link> objects. Given a link specification (a name, alias,
table, column set, or an existing link object), C<resolve_link> finds the
matching link, building and caching a set of lookup indexes the first time
it is needed.

=head1 SYNOPSIS

    package My::Source;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::Linked';

    sub links { ... }

    my $link = $source->resolve_link('author');

=head1 REQUIRED METHODS

Consumers must provide C<links>, returning the arrayref of
L<DBIx::QuickORM::Link> objects this source knows about.

=cut

requires qw{
    links
};

=pod

=head1 PUBLIC METHODS

=over 4

=item $source->connection

=item $source->from

Default no-op accessors; consumers override them when they have a
connection or can resolve a sub-source by name.

=back

=cut

sub connection { }
sub from       { }

=pod

=over 4

=item $link = $source->resolve_link($spec, %params)

=item $link = $source->resolve_link(%params)

Resolve a link from a specification. Accepts an existing
L<DBIx::QuickORM::Link> (returned as-is), a reference (a hashref/arrayref
parsed into a link), or a name/alias/table/column lookup. Croaks when the
specification cannot be resolved or is ambiguous.

A bare string spec is a B<fuzzy> lookup: it is matched against aliases, then
table names, then column keys, and the first hit wins. To force a particular
dimension, pass it by keyword instead:

    $source->resolve_link(alias => 'author');           # by link alias only
    $source->resolve_link(table => 'users');            # by destination table only
    $source->resolve_link(table => 'users', columns => ['user_id']);  # by table + columns

C<alias> and C<table> resolve standalone; C<columns> (or a precomputed
C<key>) is scoped to a table, so pass it together with C<table>.
C<other_columns> may further disambiguate relationships that share the same
local table, destination table, and local columns.

=back

=cut

sub resolve_link {
    my $self = shift;
    $self->_assert_source_active;

    my %params;
    if (@_ % 2) {
        my $spec = shift;
        %params = @_;
        $params{spec} = $spec;
    }
    else {
        %params = @_;
    }

    return $params{link} if $params{link};

    my $spec = $params{spec};
    return $spec if $spec && blessed($spec) && $spec->isa('DBIx::QuickORM::Link');

    if (defined $params{from}) {
        my $s = $self->from($params{from});
        return $s->resolve_link($spec, %params) if $s;
    }

    if (ref $spec) {
        my $connection = $params{connection};
        $connection //= $self->connection;
        return DBIx::QuickORM::Link->parse(
            source     => $self,
            link       => $spec,
            connection => $connection,
        );
    }

    my $found = $self->_link_from_name(%params);
    if (!$found && $params{connection}) {
        $params{connection}->_autoload_link($self, %params);
        $found = $self->_link_from_name(%params);
    }
    croak "Could not resolve link" unless $found;

    return $found unless ref($found) eq 'ARRAY';
    return $found->[0] if @$found == 1;

    croak join "\n" => (
        "Ambiguous link specification, found the following:",
        (map { "local_table: $_->{local_table} | other_table: $_->{other_table} | key: $_->{key} | aliases: " . join(', ', @{$_->{aliases}}) } @$found),
        '',
    );
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $link = $source->_link_from_name(%params)

Look a link up in the cached indexes by table, alias, key, or columns,
building the indexes on first use. Returns a single link, an arrayref of
candidates, or undef.

=cut

sub _link_from_name {
    my $self = shift;
    my (%params) = @_;

    my $cache = $self->_link_cache;

    my $spec          = $params{spec};
    my $table         = $params{table};
    my $alias         = $params{alias};
    my $columns       = $params{columns};
    my $key           = $params{key} //= $columns ? column_key(@$columns) : undef;
    my $other_columns = $params{other_columns};

    my $out = $self->_link_lookup($cache, $spec, $table, $alias, $key);

    if ($out && $other_columns) {
        my $other_key = column_key(@$other_columns);
        my @found     = grep { column_key(@{$_->other_columns}) eq $other_key } ref($out) eq 'ARRAY' ? @$out : ($out);
        $out = @found > 1 ? \@found : $found[0];
    }

    return $out;
}

=pod

=item $cache = $source->_link_cache

Return the derived link index set for this source, building and merging it on
first use.

=cut

sub _link_cache {
    my $self = shift;

    my $cache = $self->{+LINKS};
    $cache = $self->{+LINKS} = {CACHE_ID() => "$self"} unless $cache && $cache->{+CACHE_ID} eq "$self";

    return $cache if $cache->{+BUILT};

    # Merge only true duplicates. Both sides' columns are part of the
    # relationship: reverse links for two foreign keys can share their
    # local columns while pointing at distinct columns on the same table.
    my %merged;
    for my $l (sort { $a->local_table cmp $b->local_table || $a->other_table cmp $b->other_table || $a->key cmp $b->key } @{$self->links}) {
        my $fk = join("\0" => $l->local_table, $l->other_table, $l->key, column_key(@{$l->other_columns}));
        my $f  = $merged{$fk};
        $merged{$fk} = $f ? $f->merge($l) : $l;
    }

    for my $link (values %merged) {
        # Keyed by (other_table, key). Distinct links colliding here are
        # genuinely ambiguous, so keep every candidate; single candidates
        # are collapsed below so an unambiguous lookup returns the link.
        push @{$cache->{+BY_TABLE_KEY}->{$link->other_table}->{$link->key}} => $link;

        push @{$cache->{+BY_TABLE}->{$link->other_table}} => $link;

        for my $alias (uniq @{$link->aliases}) {
            push @{$cache->{+BY_ALIAS}->{$alias}} => $link;
            $cache->{+BY_TABLE_ALIAS}->{$link->other_table}->{$alias} //= $link;
        }
    }

    for my $by_key (values %{$cache->{+BY_TABLE_KEY} // {}}) {
        $_ = @$_ == 1 ? $_->[0] : $_ for values %$by_key;
    }

    $cache->{+BUILT} = 1;

    return $cache;
}

=pod

=item $out = $source->_link_lookup($cache, $spec, $table, $alias, $key)

Run the table/alias/key lookup cascade against a built index set, returning a
link, an arrayref of candidates, or undef.

=cut

sub _link_lookup {
    my $self = shift;
    my ($cache, $spec, $table, $alias, $key) = @_;

    # Table names are Schema keys and aliases are caller strings; either may
    # be a falsey string such as '0', so presence tests are defined-ness
    # tests, never truthiness.
    my $has_spec  = defined $spec;
    my $has_table = defined $table;
    my $has_alias = defined $alias;
    my $has_key   = defined $key;

    my $out;
    $out //= $cache->{+BY_TABLE_ALIAS}->{$table}->{$alias} if $has_table && $has_alias;
    $out //= $cache->{+BY_TABLE_ALIAS}->{$table}->{$spec}  if $has_table && $has_spec  && !$has_alias;
    $out //= $cache->{+BY_TABLE_ALIAS}->{$spec}->{$alias}  if $has_spec  && $has_alias && !$has_table;

    $out //= $cache->{+BY_TABLE_KEY}->{$table}->{$key}  if $has_table && $has_key;
    $out //= $cache->{+BY_TABLE_KEY}->{$spec}->{$key}   if $has_key   && $has_spec && !$has_table;
    $out //= $cache->{+BY_TABLE_KEY}->{$table}->{$spec} if $has_table && $has_spec && !$has_key;

    $out //= $cache->{+BY_ALIAS}->{$alias} if $has_alias;
    $out //= $cache->{+BY_ALIAS}->{$spec}  if $has_spec && !$has_alias;

    $out //= $cache->{+BY_TABLE}->{$table} if $has_table;
    $out //= $cache->{+BY_TABLE}->{$spec}  if $has_spec && !$has_table;

    return $out;
}

=pod

=item $source->_reset_link_cache

Discard the derived link indexes so the next resolution rebuilds them from
the current link list.

=back

=cut

sub _reset_link_cache {
    my $self = shift;
    delete $self->{+LINKS};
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
