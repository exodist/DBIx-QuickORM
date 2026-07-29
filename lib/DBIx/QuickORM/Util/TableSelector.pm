package DBIx::QuickORM::Util::TableSelector;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Importer Importer => 'import';

our @EXPORT_OK = qw{
    normalize_table_selector
    select_table_catalog
    table_is_skipped
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Util::TableSelector - Normalize and apply table restrictions.

=head1 DESCRIPTION

Implements the shared table-name and pattern semantics used by restricted
schema construction. Physical database names and declared ORM names are
resolved through one spelling map.

=head1 SYNOPSIS

    my $selectors = normalize_table_selector(['users', qr/^audit_/]);
    my $selection = select_table_catalog(
        $selectors,
        $catalog,
        $declared,
        $autofill,
    );

=head1 EXPORTS

=over 4

=item $selectors = normalize_table_selector($value, name => $name)

Normalize one scalar, regexp, or arrayref selector. Returns undef for an
unrestricted C<undef> or C<*> selector, and a fresh arrayref otherwise.

=item $selection = select_table_catalog($selectors, $catalog, $declared, $autofill)

Select catalog entries and declared tables. Exact unknown or autoskipped names
croak; regexp selectors may match nothing and silently omit autoskipped names.
A catalog entry whose relation name is empty is retained as a relation fact but
can never be selected, because an ORM table name must be nonempty.

=item $bool = table_is_skipped($autofill, @spellings)

True when any supplied spelling is excluded by the autofill table skip
configuration.

=back

=cut

sub normalize_table_selector {
    my ($value, %params) = @_;
    my $name = $params{name} // 'only_tables';

    return undef unless defined $value;

    my @selectors = ref($value) eq 'ARRAY' ? @$value : ($value);
    return [] unless @selectors;

    if (@selectors == 1 && (!defined($selectors[0]) || (!ref($selectors[0]) && $selectors[0] eq '*'))) {
        return undef;
    }

    croak "$name cannot mix '*' or undef with table names or patterns"
        if grep { !defined($_) || (!ref($_) && $_ eq '*') } @selectors;

    for my $selector (@selectors) {
        next if ref($selector) eq 'Regexp';
        croak "$name entries must be nonempty table names or qr// patterns"
            if ref($selector) || !length($selector);
    }

    return [@selectors];
}

sub select_table_catalog {
    my ($selectors, $catalog, $declared, $autofill) = @_;

    croak 'select_table_catalog() requires a normalized selector arrayref'
        unless ref($selectors) eq 'ARRAY';
    croak 'select_table_catalog() requires a catalog arrayref'
        unless ref($catalog) eq 'ARRAY';
    croak 'select_table_catalog() requires a declared-table hashref'
        unless ref($declared) eq 'HASH';
    croak 'select_table_catalog() requires an autofill object'
        unless $autofill;

    my ($catalog_by_name, $declared_by_db, $spelling_to_db) = _spelling_maps($catalog, $declared);

    my (%selected_db, @unknown);
    _select_catalog_entries(
        $selectors,
        $autofill,
        $spelling_to_db,
        \%selected_db,
        \@unknown,
    );

    croak 'Unknown table name(s) in only_tables: ' . join(', ' => map { "'$_'" } @unknown)
        if @unknown;

    my @selected_catalog = grep { $selected_db{$_->{db_name}} } @$catalog;
    my (%selected_declared, %deferred_declared);
    for my $orm_name (sort keys %$declared) {
        my $table = $declared->{$orm_name};
        my $into =
            $selected_db{$table->db_name // $orm_name}
            ? \%selected_declared
            : \%deferred_declared;
        $into->{$orm_name} = $table;
    }

    my %table_name_map;
    for my $db_name (keys %$spelling_to_db) {
        my $orm_name = $declared_by_db->{$db_name} // $db_name;
        $table_name_map{$db_name} = $orm_name;
    }
    for my $orm_name (keys %$declared) {
        $table_name_map{$orm_name} = $orm_name;
    }

    return {
        catalog           => {%$catalog_by_name},
        selected_catalog  => \@selected_catalog,
        selected_declared => \%selected_declared,
        deferred_declared => \%deferred_declared,
        table_name_map    => \%table_name_map,
    };
}

=pod

=head1 PRIVATE FUNCTIONS

=over 4

=item ($catalog_by_name, $declared_by_db, $spelling_to_db) = _spelling_maps($catalog, $declared)

Index the catalog by relation name and build the shared spelling map every
selector and lookup resolves through. Rejects a declaration whose ORM name is a
different physical relation's name.

=item _select_catalog_entries($selectors, $autofill, \%spellings, \%selected, \@unknown)

Apply normalized exact and pattern selectors to the shared spelling map.

=back

=cut

sub _spelling_maps {
    my ($catalog, $declared) = @_;

    my (%catalog_by_name, %declared_by_db, %spelling_to_db);
    for my $entry (@$catalog) {
        my $name = $entry->{db_name};
        croak 'A table catalog entry is missing db_name'
            unless defined($name) && !ref($name);
        push @{$catalog_by_name{$name}} => $entry;

        # An empty relation name cannot become an ORM table name, so the entry
        # is retained as a relation fact but never offered as a spelling any
        # selector could match. Restricting with only_tables is how a caller
        # excludes such a relation.
        $spelling_to_db{$name} = $name if length($name);
    }

    for my $orm_name (sort keys %$declared) {
        my $db_name = $declared->{$orm_name}->db_name // $orm_name;

        # A declaration that renames a physical relation must not answer to a
        # different relation's name: it would overwrite that relation's own
        # spelling, so every selector, lookup, and load would resolve the
        # shadowed name to this declaration and the relation itself would stay
        # invisible. Eager introspection rejects the same configuration when it
        # merges the two.
        croak "Cannot map declared table '$orm_name' onto database table '$db_name': the name '$orm_name' already belongs to another database relation"
            if $db_name ne $orm_name && $catalog_by_name{$orm_name} && $catalog_by_name{$db_name};

        $declared_by_db{$db_name}  = $orm_name;
        $spelling_to_db{$orm_name} = $db_name;
        $spelling_to_db{$db_name}  = $db_name;
    }

    return (\%catalog_by_name, \%declared_by_db, \%spelling_to_db);
}

sub _select_catalog_entries {
    my ($selectors, $autofill, $spelling_to_db, $selected_db, $unknown) = @_;

    for my $selector (@$selectors) {
        if (ref($selector) eq 'Regexp') {
            for my $spelling (sort keys %$spelling_to_db) {
                next unless $spelling =~ $selector;
                my $db_name = $spelling_to_db->{$spelling};
                next if table_is_skipped($autofill, $spelling, $db_name);
                $selected_db->{$db_name} = 1;
            }
            next;
        }

        my $db_name = $spelling_to_db->{$selector};
        unless (defined $db_name) {
            push @$unknown => $selector;
            next;
        }

        croak "Table '$selector' is excluded by autoskip and cannot be selected exactly"
            if table_is_skipped($autofill, $selector, $db_name);
        $selected_db->{$db_name} = 1;
    }

    return;
}

sub table_is_skipped {
    my ($autofill, @spellings) = @_;
    for my $spelling (@spellings) {
        return 1 if $autofill->skip(table => $spelling);
    }
    return 0;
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
