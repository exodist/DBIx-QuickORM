package DBIx::QuickORM::Role::Source;
use strict;
use warnings;

our $VERSION = '0.000029';

use Role::Tiny;
use DBIx::QuickORM::Projection ();

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::Source - Role for things that can be queried.

=head1 DESCRIPTION

A "source" is anything a query can run against: a table, a view, a join, or
a literal SQL fragment. This role defines the interface the query and SQL
layers rely on. Consumers include L<DBIx::QuickORM::Schema::Table>,
L<DBIx::QuickORM::Join>, and L<DBIx::QuickORM::LiteralSource>.

=head1 REQUIRED METHODS

=over 4

=item $name = $source->source_orm_name

The abstract source kind: C<TABLE>, C<VIEW>, C<JOIN>, or C<LITERAL>.

=item $class = $source->row_class

=item $cols = $source->primary_key

=item $type = $source->field_type($field)

=item $aff = $source->field_affinity($field, $dialect)

=item $bool = $source->has_field($field)

=item $db_name = $source->field_db_name($field)

The database name for a field, given either its ORM or database name. Idempotent
and used by the SQL builder to emit database names; an unknown field is returned
unchanged.

=item $orm_name = $source->field_orm_name($field)

The ORM name for a field, given either its ORM or database name. Idempotent and
used to remap fetched result keys back to ORM names; an unknown field is
returned unchanged.

=item $bool = $source->field_is_generated($field)

True if the named field is a database-generated column (stored or virtual
C<GENERATED>). Used by the row and SQL layers to keep generated columns out of
C<INSERT> / C<UPDATE> column lists. Unknown fields return false.

=item $bool = $source->source_has_aliases

True when the source has any column whose ORM name differs from its database
name. Lets the SQL and row layers skip name translation entirely when there is
nothing to translate.

=item $fields = $source->fields_to_fetch

=item $fields = $source->fields_to_omit

=item $fields = $source->fields_list_all

=back

=head1 SOURCE SHAPES

The role does not require one rendered SQL moniker. Producers distinguish the
supported structural source shapes:

=over 4

=item Table or view

C<source_db_moniker> returns the database identifier. This is metadata, not a
pre-rendered composite fragment.

=item L<DBIx::QuickORM::Join>

C<order> and C<components> expose ordered tables, aliases, join kinds, and link
metadata. The producer renders the JOIN and ON clauses.

=item L<DBIx::QuickORM::LiteralSource>

C<sql>, C<complete_statement>, and C<alias> expose trusted caller text and its
structural placement facts. The producer wraps and quotes it.

=item L<DBIx::QuickORM::Handle>

The handle exposes its inner builder arguments and C<subquery_alias>. A capable
producer recursively builds and embeds it as a derived source.

=back

=head1 PROVIDED METHODS

=over 4

=item $bool = $source->cachable

True when the source has a primary key (so its rows can be identity-mapped and
cached), false otherwise.

=item $bool = $source->is_writable

True for a real source that C<INSERT> / C<UPDATE> / C<DELETE> can target.
Non-writable sources such as joins and derived tables override this to false,
so writes croak with a clear message instead of failing deep in statement
construction.

=item $row_source = $source->row_source

Return the exact source object materialized Rows carry. The default is the
query source itself. Structural read-only sources may override this only when
their Projection proves that their output is compatible with another source.

=item $sql_type_or_undef = $source->field_sql_type($field)

Concrete SQL declaration metadata for a field. Unlike the required Type and
affinity probes, the role provides an honest-unknown default returning
C<undef>, so opaque sources do not have to invent a declaration.

=item $reason = $source->retired_reason

Returns C<undef> for ordinary sources. Connection-local table metadata
overrides this after retirement.

=back

=cut

sub cachable {
    my $pk = $_[0]->primary_key or return 0;
    return 1 if @$pk;
    return 0;
}

sub is_writable { 1 }

sub row_source { $_[0] }

sub retired_reason { undef }

sub field_sql_type { undef }

=pod

=head1 PRIVATE METHODS TO DESCRIBE SELECT PROJECTIONS

=over 4

=item $source->_assert_source_active

No-op for ordinary sources. Connection-local table metadata overrides this to
croak after retirement.

=item $projection = $source->_projection($fields, $dialect)

Describe the selected outputs without rendering SQL. The default preserves
each input expression in order but marks the shape opaque. Sources with field
metadata override this method.

=back

=cut

sub _assert_source_active { return }

sub _projection {
    my $self = shift;
    my ($fields) = @_;
    return DBIx::QuickORM::Projection->opaque($fields);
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
