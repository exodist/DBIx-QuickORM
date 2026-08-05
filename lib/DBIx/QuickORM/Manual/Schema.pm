package DBIx::QuickORM::Manual::Schema;
use strict;
use warnings;

our $VERSION = '0.000029';

1;

__END__

=head1 NAME

DBIx::QuickORM::Manual::Schema - Build your schema with the DSL.

=head1 DESCRIPTION

This guide walks through using the L<DBIx::QuickORM> DSL to compose schemas,
tables, columns, and whole ORMs - from a single self-contained ORM package up
to more advanced compositions where servers, databases, and schemas are defined
separately and combined into multiple ORMs.

This page focuses on B<how to put the pieces together>. For the
function-by-function reference (every DSL builder, what it accepts, and what it
returns) see L<DBIx::QuickORM>.

If you have not yet, start with L<DBIx::QuickORM::Manual::QuickStart> for a
fast introduction, and L<DBIx::QuickORM::Manual::Concepts> for the key concepts
(dialects, schema, affinity, ...) that the rest of this guide assumes.

=head1 YOUR ORM PACKAGE

The simplest layout is a single package that uses L<DBIx::QuickORM>, defines an
C<orm> containing a C<db> (the connection) and a C<schema> (the tables). When
your app code does C<use My::ORM>, it gets a C<qorm()> accessor.
C<qorm('name')> returns a ready-to-query L<DBIx::QuickORM::Connection>, while
C<< qorm(orm => 'name') >> returns the underlying L<DBIx::QuickORM::ORM>
object. The accessor name can be changed at import time; see
L<DBIx::QuickORM::Manual::Recipes>.

There are two ways to populate the schema: define it by hand (manual schema) or
let DBIx::QuickORM introspect the live database and fill it in for you
(automagic schema).

=head2 MANUAL SCHEMA

Define every table and column yourself. This gives you complete control and
does not require the database to exist when the schema is defined.

    package My::ORM;
    use DBIx::QuickORM;

    # Define your ORM
    orm my_orm => sub {
        # Define your object
        db my_db => sub {
            dialect 'PostgreSQL'; # Or MySQL, MariaDB, SQLite
            host 'mydb.mydomain.com';
            port 1234;

            # Best not to hardcode these, read them from a secure place and pass them in here.
            user $USER;
            pass $PASS;
        };

        # Define your schema
        schema myschema => sub {
            table my_table => sub {
                column id => sub {
                    identity;
                    primary_key;
                    not_null;
                };

                column name => sub {
                    type \'VARCHAR(128)';    # Exact SQL for the type
                    affinity 'string';       # required if other information does not make it obvious to DBIx::QuickORM
                    unique;
                    not_null;
                };

                column added => sub {
                    type 'DateTime';         # Short for DBIx::QuickORM::Type::DateTime
                    not_null;

                    # Database-side default expression recorded as column metadata
                    default \'NOW()';

                    # Perl code to generate a default value when rows are created by DBIx::QuickORM
                    default sub { ... };
                };
            };
        };
    };

=head2 AUTOMAGIC SCHEMA

Let DBIx::QuickORM introspect the live database and fill the schema in for you.
The C<autofill> builder reads columns, indexes, primary keys, and so on from the
connected database; the rest of the builders inside it tune that process
(automatic type handling, skipping tables, generating row classes, and custom
naming).

    package My::ORM;
    use DBIx::QuickORM;

    # Define your ORM
    orm my_orm => sub {
        # Define your object
        db my_db => sub {
            dialect 'PostgreSQL'; # Or MySQL, MariaDB, SQLite
            host 'mydb.mydomain.com';
            port 1234;

            # Best not to hardcode these, read them from a secure place and pass them in here.
            user $USER;
            pass $PASS;
        };

        # Introspect the connected database and fill in the schema. The
        # autofill builder goes directly inside orm(), not inside schema() -
        # it produces the schema for you. The class name is optional; the one
        # shown here is the default.
        autofill 'DBIx::QuickORM::Schema::Autofill' => sub {
            autotype 'UUID';    # Automatically handle UUID fields
            autotype 'JSON';    # Automatically handle JSON fields

            # Do not autofill these tables. autoskip takes a single name per
            # call, so call it once per table you want to skip.
            autoskip table => 'foo';
            autoskip table => 'bar';
            autoskip table => 'baz';

            # To skip a single column instead of a whole table, name both the
            # table and the column:
            autoskip column => 'some_table', 'some_column';

            # autorow will automatically create row classes for you with
            # accessors for links and fields. With a base of 'My::Row', a
            # table named "table" becomes My::Row::Table; if My/Row/Table.pm
            # exists it is loaded and anything missing is autofilled.
            autorow 'My::Row';

            # autorow can instead take a subref that accepts a table name and
            # returns the class name to use. Use this form OR the plain form
            # above, not both - a second autorow call croaks. The subref below
            # is the default name generator, used if none is provided:
            #
            #   autorow 'My::Row' => sub {
            #       my $name = shift;
            #       my @parts = split /_/, $name;
            #       return join '' => map { ucfirst(lc($_)) } @parts;
            #   };

            # You can provide custom names for tables. It will still refer to
            # the correct name in queries, but will provide an alternate name
            # for the orm to use in perl code.
            autoname table => sub {
                my %params = @_;
                my $table_hash = $params{table}; # unblessed ref that will become a table
                my $name = $params{name}; # The name of the table
                ...
                return $new_name;
            };

            # You can provide custom names for link (foreign key) accessors when using autorow
            autoname link_accessor => sub {
                my %params = @_;
                my $link = $params{link};

                return "obtain_" . $link->other_table if $params{link}->unique;
                return "select_" . $link->other_table . "s";
            };

            # You can provide custom names for field accessors when using autorow
            autoname field_accessor => sub {
                my %params = @_;
                return "get_$params{name}";
            };
        };
    };

C<autorow> reserves C<P> and C<RAW>, but it does not reserve lowercase native
Row method names. A field or relationship named C<touch> or C<touch_cas> is
therefore legal but can produce a confusing interface. Normally the inherited
method prevents a default same-named accessor from being generated; read such
a field explicitly with C<< $row->field('touch') >> or give the field or
relationship accessor an C<autoname> alias. If a Row class supplies an
accessor with one of these names, it masks the native operation under ordinary
method dispatch. The native methods remain available with fully qualified
calls:

    $row->DBIx::QuickORM::Row::touch();
    my $result = $row->DBIx::QuickORM::Row::touch_cas('version');

=head2 RESTRICT INITIAL INTROSPECTION

An autofilled ORM normally introspects every visible relation. A focused
utility or test may select an initial subset instead:

    orm reporting => sub {
        ...

        only_tables 'users', 'roles', qr/^report_/;
        autofill sub {
            autorow 'My::Reporting::Row';
        };
    };

Exact selectors may use declared ORM names or physical database names. A
declaration's authoritative ORM name is its Schema hash key, even when the
Table object's C<name> attribute differs. Each physical relation may have only
one ORM Table declaration; Schema construction and later table addition croak
when multiple declarations use the same C<db_name>. Patterns match both forms
and may match nothing. Tables excluded by C<autoskip> remain excluded. Views,
temporary tables, and temporary views use the same selection rules as ordinary
tables.

C<only_tables> requires at least one selector. Use C<no_tables> when the
Connection should begin with no loaded tables:

    orm migration => sub {
        ...
        no_tables;
        autofill;
    };

C<quick()> and C<< $orm->connect(...) >> accept the equivalent
C<< only_tables => \@selectors >> option; an empty arrayref means no tables.
A sole C<undef> or C<*> means unrestricted introspection.

A restricted Connection retains enough catalog and declaration information to
grow explicitly:

    $con->load_tables('temporary_results');
    $con->load_tables(qr/^report_/);
    $con->load_all;

It can also unload connection-local metadata. This does not issue DDL, and old
Rows and Handles do not migrate to a later source object with the same name.
QuickORM validates the complete retirement batch before changing live source
objects. Relationships learned by a committed transaction, and relationships
supplied by application declarations, remain pending when an endpoint is
retired. Rollback-only and prior-session discoveries are discarded. A
reconnect makes the Schema restricted only when a surviving relationship
requires such a missing endpoint; loading it remains explicit, and only
C<load_all> clears the restricted state.
Package-global methods already generated by C<autorow> are not removed.
Metadata for an already loaded relation is not replaced in place; restart
after schema changes and use distinct names for temporary relations. See
L<DBIx::QuickORM::Manual::Connections> for lifecycle, transaction, and
reconnect rules.

=head1 TABLE METADATA, ROW CLASSES, AND ROWS

A L<DBIx::QuickORM::Schema::Table> object describes a relation: its database
name, columns, keys, links, and Row-class configuration. It is metadata and is
also a query source; it is not a Row instance or a Row class. A Row instance is
one fetched, inserted, or proposed record whose values and transaction state
are managed by L<DBIx::QuickORM::Row>.

A Row class controls the methods available on those instances. An inline
C<table> declaration can select one with C<row_class>. A schema-level
C<row_class> supplies the default for tables that do not select one. The
C<autorow> facility chooses or creates a separate class per introspected table
and installs generated field and relationship accessors into it.

A standalone table declaration is the one form where the declaration package
is also the selected Row base class. Its C<row_class> setting therefore chooses
that package's base class rather than replacing the declaration package in the
Row-class hierarchy. The package gains C<qorm_table> for retrieving a clone of
its Table metadata. Without configured Row plugins or an exact C<rows_as>
selection, objects returned for the table may be blessed into that package
itself.

The effective Row base class for Rows returned by a Handle is selected in this
order:

=over 4

=item 1. The Handle's explicit C<rows_as> selection

=item 2. The Table's C<row_class>

=item 3. The Schema's C<row_class>

=item 4. L<DBIx::QuickORM::Row>

=back

Configured Row plugins compose a generated subclass over that selected base.
An exact C<rows_as> selection wins outright: configured Row plugins do not
compose over it. A Handle already bound to a Row retains that Row facade's
class.

Use C<rows_as>, not C<row_class>, when one query should return a different
class.

=head1 DEFINE TABLES IN THEIR OWN PACKAGES/FILES

If you have many tables, or want each to have a custom row class (custom
methods for items returned by tables), then you probably want to define tables
in their own files.

When you follow this example you create the table C<My::ORM::Table::Foo>. The
package will automatically subclass L<DBIx::QuickORM::Row> unless you use
C<row_class()> to set an alternative base.

Any methods added in the file will be callable on the rows returned when
querying this table.

First create F<My/ORM/Table/Foo.pm>. The C<TableDSL> form is preferred because
it finishes the declaration, and removes the temporary DSL functions, during
compilation of its C<use> statement. Methods declared afterward cannot be
mistaken for an imported DSL function:

    package My::ORM::Table::Foo;
    use DBIx::QuickORM type => 'table';

    # Calling this will define the table. It will also:
    #  * Remove all functions imported from DBIx::QuickORM
    #  * Set the base class to DBIx::QuickORM::Row, or to whatever class you specify with 'row_class'.
    use DBIx::QuickORM::TableDSL foo => sub {
        column a => sub { ... };
        column b => sub { ... };
        column c => sub { ... };

        ....

        # This is the default, but you can change it to set an alternate base class.
        row_class 'DBIx::QuickORM::Row';
    };

    sub custom_row_method {
        my $self = shift;
        ...
    }

The C<TableDSL> declaration runs at compile time, so a custom C<row_class>
must already be loadable. A declared C<row_class> is loaded with C<require>
under either form, so a row base needs its own file or an existing C<%INC>
entry. A circular row-base arrangement can use the older runtime form instead:

    package My::ORM::Table::Foo;
    use DBIx::QuickORM type => 'table';

    table foo => sub {
        column a => sub { ... };
    };

The runtime form is fully supported, but its DSL imports remain in the package
until C<table(...)> executes. An ordinary Perl redefine warning reports a
method already present when an import overwrites it. Cleanup removes an
imported function only when it is still the exact function QuickORM installed;
it leaves a later replacement and every non-code package symbol alone. It does
not restore a function that the original import overwrote. C<rename>, C<skip>,
and C<only> remain available when a table package needs to avoid a name.

Then in your ORM package:

    package My::ORM;

    schema my_schema => sub {
        table 'My::ORM::Table::Foo'; # Bring in the table
    };

Or if you have many tables and want to load all the tables under C<My::ORM::Table::> at once:

    schema my_schema => sub {
        tables 'My::ORM::Table';
    };

=head1 ADVANCED COMPOSING

You can define databases and schemas on their own and create multiple ORMs that
combine them. You can also define a C<server> that has multiple databases.

    package My::ORM;
    use DBIx::QuickORM;

    server pg => sub {
        dialect 'PostgreSQL';
        host 'pg.myapp.com';
        user $USER;
        pass $PASS;

        db 'myapp';       # Points at the 'myapp' database on this db server
        db 'otherapp';    # Points at the 'otherapp' database on this db server
    };

    schema myapp => sub { ... };
    schema otherapp => sub { ... };

    orm myapp => sub {
        db 'pg.myapp';
        schema 'myapp';
    };

    orm otherapp => sub {
        db 'pg.otherapp';
        schema 'otherapp';
    };

Then to use them (each C<qorm('name')> call returns a ready-to-query
L<DBIx::QuickORM::Connection>; use C<< qorm(orm => 'name') >> if you want the
L<DBIx::QuickORM::ORM> object itself):

    use My::ORM;

    my $myapp    = qorm('myapp');
    my $otherapp = qorm('otherapp');

Also note that C<< alt(variant => sub { ... }) >> can be used in any of the
above builders to create MySQL/PostgreSQL/etc. variants on the databases and
schemas. Then access them like:

    my $myapp_pgsql = qorm('myapp:pgsql');
    my $myapp_mysql = qorm('myapp:mysql');

The MySQL/PostgreSQL variant recipe is covered in full in
L<DBIx::QuickORM::Manual::Recipes>.

=head1 MORE RECIPES

This guide does not cover every composition trick. For defining the database
connection separately and attaching it later, renaming the exported C<qorm()>
accessor, supporting nearly-identical MySQL and PostgreSQL databases from one
codebase, and other focused tasks, see L<DBIx::QuickORM::Manual::Recipes>.

=head1 DATABASE WRITE EFFECTS

QuickORM records two separate operational facts instead of asking one flag to
describe every kind of database-owned value.

=head2 PERL DEFAULT GENERATORS

C<< default(sub { ... }) >> installs a C<perl_default> generator for insert
and upsert preparation. QuickORM calls it in list context: no return values
skip the Column, exactly one supplies its value, and multiple values are an
error before SQL. One C<undef> is a real value and writes SQL NULL; it is
different from a bare C<return>, which lets an SQL default apply. Zero and the
empty string are also real values.

An explicitly supplied writable field always wins, including C<undef> and
pending Row data, and suppresses that callback. Generated plain values pass
through the ordinary Type validation/deflation path. Recognized literal-write
values use the existing literal SQL path and, when the source has a complete
primary key, its immediate readback path. Without a primary key an unobserved
computed value remains unavailable on the detached result. An empty input hash
is allowed when these generators produce the final insert payload; QuickORM
rejects the operation if that final payload is still empty. Generators run
during statement preparation; in a conditional write a generated value may not
ultimately be used by the database, so callback side effects are not evidence
that a particular write arm ran.

=head2 PERL UPDATE GENERATORS

C<< on_update(sub { ... }) >> declares a C<perl_on_update> generator for one
Column. QuickORM applies it to ordinary Handle/Row updates, Row saves,
C<touch>, CAS SET values, C<touch_cas>, and the conflict-update arm of upsert.
An explicit caller field always wins by key existence, including C<undef>. A
Row's pending field wins the same way when that Row is the write's own change
set, which covers a Row-bound update, a save, C<touch>, C<cas>, and
C<touch_cas>. A bulk update writes one statement for many rows, so it cannot
consult any individual cached Row: its hook value is written to every matched
row, and the affected rows' pending proposals for that field are cleared as
stale.

    column revision => sub {
        on_update sub { return 1 + next_revision() };
    };

The callback uses the shared Perl write-generator contract: no values skip the
field, exactly one supplies it (including C<undef> for SQL NULL), and multiple
values croak before SQL. Plain values use the Column's Type pipeline. A scalar
ref, a scalar-ref-led array with binds, or a producer-owned structured literal
uses the existing literal SQL pipeline instead. These recognized literal forms
can also be passed directly and are normalized to a callback:

    column counter => sub {
        on_update [\'counter + ?', 1];
    };

C<touch_on_update> is exact sugar for
C<< on_update \'CURRENT_TIMESTAMP' >> and uses the database clock:

    column updated_at => sub {
        touch_on_update;
    };

The exact result is backend-specific. SQLite's C<CURRENT_TIMESTAMP> is UTC at
second precision. MySQL-family servers use the session time zone and normally
second precision unless an explicit fractional form such as
C<CURRENT_TIMESTAMP(6)> is requested. PostgreSQL returns C<timestamptz> with
fractional precision.

Generators run while the statement is prepared. CAS can lose and an upsert
can take its insert arm, so an eligible callback may run even though its value
is never used. Callback side effects do not prove that an update occurred.
Update hooks do not make an empty ordinary update valid. Use C<touch> or
C<touch_cas> when pending data and/or the hooks themselves should supply the
entire assignment set.

=head2 C<fills_on_insert> ON A COLUMN

C<fills_on_insert> means that omitting the Column from the final insert payload
may let the database fill it. Identity, generated, and real server-default
columns are detected automatically. You can provide an explicit true or false
override:

    column created_at => sub {
        affinity 'string';
        fills_on_insert;
    };

Omission is decided after relationship values, Perl defaults, and generated
field filtering. An explicit C<undef> for a writable field is supplied SQL
NULL; supplied generated fields are removed before SQL. An omitted fillable
non-primary-key value is published only when trusted C<RETURNING> or a follow-up
read observes it. Otherwise it remains absent and a managed Row with a complete
primary key fetches it lazily when read. QuickORM does not add every fillable
field to C<RETURNING> or force an immediate read. On a source with a primary
key, use C<insert_and_refresh> or C<upsert_and_refresh> when you want the whole
stored row immediately. A primary-key-free detached result cannot perform that
lookup, and the explicit refresh variants reject such a source; query it
separately if you need database-computed values.

=head2 C<mutates_on_write> ON A TABLE

C<mutates_on_write> means that submitted or previously stored non-primary-key
values cannot prove the final stored row after a write. Generated columns,
database-side C<ON UPDATE> behavior, and any detected insert/update trigger set
it automatically for the whole Table. Trigger bodies are arbitrary code, so
QuickORM deliberately does not guess which individual Columns they assign.

Declare the fact directly when introspection cannot see it:

    table events => sub {
        mutates_on_write;
        ...
    };

An explicit false value is the assertion that known database behavior, such as
an audit-only trigger, does not alter the written row:

    table audit_source => sub {
        mutates_on_write(0);
        ...
    };

When true, only a trusted database observation may repopulate non-primary-key
stored state. Without trusted C<RETURNING> or a follow-up read, QuickORM clears
those fields from every affected cached Row and later access fetches them
lazily. When false, a submitted plain value remains trusted only when the SQL
producer marks its complete assignment provenance or a trusted database
observation returns it. A literal SQL expression is still unknown because the
submitted expression is not its result.

C<omit> is independent selection metadata. It decides which fields an ordinary
C<SELECT> requests; it does not change insert filling or write trust.

C<RETURNING> is computed before C<AFTER> triggers run on supported engines.
QuickORM therefore does not trust it whenever C<mutates_on_write> is true,
including an explicit declaration used when introspection cannot see the
database behavior. An explicit false assertion permits trust in ordinary
database behavior. A write performed by an C<INSTEAD OF> trigger remains
untrustworthy even under that assertion because its result describes a
pseudo-row rather than the stored base row.

C<mutates_on_write> governs non-primary-key trust. It does not make arbitrary
primary-key rewrites recoverable. A trigger or other server-side mechanism must
not change a primary key after a write unless the exact write path returns the
final key through a trusted observation. QuickORM deliberately does not add an
identity-confirmation query to every affected write; violating this restriction
may leave a Row associated with the old key until refresh invalidates it.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM>

The DSL reference: every builder function documented one by one.

=item L<DBIx::QuickORM::Manual::QuickStart>

Connect, query, and get going in a few lines.

=item L<DBIx::QuickORM::Manual::Concepts>

Dialects, schema, affinity, and the other key concepts.

=item L<DBIx::QuickORM::Manual::Relations>

Define links (foreign keys) and follow them between rows.

=item L<DBIx::QuickORM::Manual::Recipes>

Focused recipes for specific composition tasks.

=item L<DBIx::QuickORM::Manual>

The documentation hub linking every tutorial, guide, and reference.

=back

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
