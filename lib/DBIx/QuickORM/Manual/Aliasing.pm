package DBIx::QuickORM::Manual::Aliasing;
use strict;
use warnings;

our $VERSION = '0.000029';

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Manual::Aliasing - Using ORM names that differ from database names.

=head1 DESCRIPTION

Sometimes the name you want to use in your code is not the name the database
uses. The database might use a cryptic, abbreviated, reserved, or legacy name,
or the same logical thing might be named differently across database engines.
C<DBIx::QuickORM> lets a database, a table, and a column each carry two names:

=over 4

=item ORM name

The B<canonical, user-facing> name. It is what you write everywhere you use the
ORM: the schema DSL, query handles, where-clauses, C<order_by>, the data you
insert and update, and the keys on fetched rows. It is also the in-memory key
for row data.

=item database name (C<db_name>)

The physical name the B<database> uses. For a database definition it is the
asserted server database; for tables and columns it is the identifier emitted
in generated SQL. If you never set it, it defaults to the ORM name, so the two
are identical and there is nothing to think about.

=back

You set the database name with the C<db_name> DSL function inside the relevant
block. The ORM uses the ORM name everywhere you touch it and translates to the
database name only at the SQL boundary; results coming back from the database
are translated back to ORM names automatically.

This is part of the L<DBIx::QuickORM::Manual>.

=head1 WHAT CAN BE ALIASED

=head2 DATABASES

A database can be known by one name in the ORM and another on the server. This
is handy when the same application uses differently-named databases on
different servers or engines.

    db theapp => sub {       # name used in the ORM
        db_name 'myapp';     # actual database name on the server
        ...
    };

C<< db('theapp') >> resolves the ORM database; the connection is made against
C<myapp>. If an explicit DSN or C<connect> callback already selects a
PostgreSQL or MySQL-family database, that selection must match C<myapp> or
construction croaks before hooks and introspection. A MySQL-family handle with
no selected database safely selects and verifies C<myapp>. Catalog
introspection then scopes through the live selection, matching the unqualified
tables targeted by generated DML.

MySQL comparison is exact. Spell the real C<db_name> exactly as
C<DATABASE()> reports it because the server may normalize database-name case.
The assertion is unconditional; a proxy or pooler must expose the configured
real database rather than rely on an ORM-side opt-out.

The Quick interface spells the same distinction as either
C<< db_name => 'myapp' >> or C<< db_name => ['myapp', 'theapp'] >>. The first
element is always the asserted real database; the optional second element is
the alias and never becomes a DSN database, C<USE> target, catalog predicate,
or generated SQL fragment.

=head2 TABLES

A table can use one name in the schema and another in the database.

    table people => sub {    # name used in the ORM
        db_name 'populace';  # actual table name in the database
        ...
    };

C<< $con->handle('people') >> queries the C<populace> table; every C<SELECT>,
C<INSERT>, C<UPDATE>, and C<DELETE> names it C<populace> in the SQL.

A B<view> behaves exactly like a table here - the same C<db_name> rule applies.
Within one Schema, only one ORM Table declaration may name a given physical
table or view. Define another physical relation when a second ORM Table needs
independent metadata or behavior.

=head2 COLUMNS

A column can use one name in the ORM and another in the database. Set
C<db_name> inside the column block:

    table people => sub {
        primary_key 'people_id';

        column people_id => sub { db_name 'id';   affinity 'numeric' };
        column fullname  => sub { db_name 'name'; affinity 'string'  };
        column data      => sub { db_name 'json'; type 'JSON' };
    };

Now your code uses the ORM names throughout:

    my $h   = $con->handle('people');
    my $row = $h->insert({fullname => 'Bob', data => {x => 1}});

    my $bob = $h->one({fullname => 'Bob'});
    print $bob->field('fullname');
    print $bob->field('people_id');

Read column values with C<< $row->field($orm_name) >>, always using the ORM
name. (If you generate row classes with C<autorow> you also get named
accessors, so C<< $bob->people_id >> works too; a plain row only has
C<< ->field(...) >>.) Meanwhile the generated SQL uses the database names
(C<id>, C<name>, C<json>). The primary key, where-clauses, C<order_by>, the
returned column list, and the keys of C<data_only> result hashes are all in ORM
names.

Two columns in the same table may not map to the same database name; that is
rejected when the schema is built.

Handle write-data hashes also recognize a physical database column name as a
compatibility spelling. They immediately canonicalize it to the ORM name before
defaults, update hooks, generated-column filtering, or SQL production. Do not
name one field under both spellings in one insert, upsert, update, or CAS hash;
that is rejected instead of relying on hash or producer order. The Row setter
also accepts a physical spelling for staging a write, such as C<<
$row->field(name => $value) >> when C<name> is the physical spelling. It
immediately stores the proposal under the ORM name, so successive single-field
setters using both spellings address one pending field and the later proposal
wins. A multi-field Row update naming both spellings is rejected.

For Row value access, the physical setter spelling is a write-only
compatibility affordance: read C<< $row->field(...) >> with the ORM name. After
a successful write, pending data under either spelling is cleared for fields in
the unconditional write payload, and stored Row data and returned result hashes
remain keyed by ORM names. An upsert preserves a pending proposal for a
conflict-only hook field because its portable completion path cannot know
whether the conflict arm used that hook; the proposal remains the Row's unsaved
view over the stored database result.

=head1 HOW IT BEHAVES

=over 4

=item Use ORM names in application code.

Schema definitions, where-clauses, C<order_by>, primary keys, and the keys on
fetched rows (including C<data_only>) use ORM names. Handle C<fields> and
C<omit> also accept physical spellings for projection selection. Write-data
hashes and Row setters accept the compatibility boundary described above;
stored Row data remains ORM-keyed.

=item Generated SQL uses database names.

The SQL builder translates ORM names to database names for every statement it
builds, and translates fetched rows back to ORM names. Database-read Row state
does not expose physical names.

=item Literal SQL you write is never rewritten.

If you pass a raw SQL string (for example a literal where-clause), the ORM does
not parse or rewrite it - write database names in raw SQL yourself. This is the
one place the database name leaks into your code, and only because you asked
for raw SQL.

=item The database stays canonical.

When a schema is autofilled from a live database, introspected columns are
matched to your aliased columns by their database name, so the database's
metadata (types, nullability, identity, keys) fills in while your ORM names and
overrides win.

=back

=head1 ALIASING AND JOINS

Joins translate aliased names too. Refer to columns by their ORM names,
optionally qualified with the component alias:

    my $sel = $con->handle('people')
        ->join('orders')
        ->order_by('a.fullname');

    my $rows = $sel->where({'a.fullname' => 'Bob'})->all;

The generated SQL uses the database column names under each join alias, and the
fetched rows fracture back into per-table rows keyed by ORM names. A bare
(unqualified) column resolves to the first joined table that has it; qualify it
with the alias (C<< 'a.fullname' >>) to choose a specific table when more than
one could match.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM::Manual>

The documentation hub.

=item L<DBIx::QuickORM::Manual::Schema>

Composing schemas, tables, and columns with the DSL.

=item L<DBIx::QuickORM>

The DSL reference, including C<db_name>.

=item L<DBIx::QuickORM::Manual::SQLBuilder>

How the SQL builder performs the ORM-to-database name translation, for anyone
writing a custom builder.

=back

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
