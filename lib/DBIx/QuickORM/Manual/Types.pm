package DBIx::QuickORM::Manual::Types;
use strict;
use warnings;

our $VERSION = '0.000029';

1;

__END__

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Manual::Types - Inflating and deflating column values.

=head1 DESCRIPTION

A B<type> in L<DBIx::QuickORM> is a class that knows how to convert a column
value between the form stored in the database and a richer Perl form. Going
from the database to Perl is I<inflation>; going from Perl back to the database
is I<deflation>.

The database stores a JSON document as a string; you usually want a Perl hash
or array. A UUID is bytes or text in a column; you usually want the canonical
hyphenated string. A type bridges that gap so your row accessors hand back the
inflated value and your writes are deflated transparently.

This document explains the raw and inflated views of fetched and pending row
values. It also covers the built-in JSON, UUID, and DateTime types, how to
apply a type to a column, how C<autotype> applies types automatically, and how
to write your own type class.

This is part of the L<DBIx::QuickORM::Manual>.

=head1 HOW A TYPE MAPS DATABASE VALUE TO PERL VALUE

A type class consumes L<DBIx::QuickORM::Role::Type> and implements a small set
of methods. The two you care about most are:

=over 4

=item $perl = $type->qorm_inflate(...)

Convert a raw value just read from the database into its inflated Perl form.

=item $raw = $type->qorm_deflate(...)

Convert an inflated Perl value back into the form to store in the database.

=back

The C<qorm_value_type> method classifies an unblessed value supplied to a row
setter as C<raw>, C<inflated>, or undef when it cannot tell. C<qorm_compare>
compares two values for equality and C<qorm_affinity> declares the storage
affinity. See L<DBIx::QuickORM::Role::Type> for the full contract.

=head1 RAW, INFLATED, AND PENDING ROW VALUES

For a typed column, the same logical value has two useful representations:

=over 4

=item *

The B<raw> representation is the database-format value. For example, raw JSON
is JSON text and a raw binary UUID is 16 bytes.

=item *

The B<inflated> representation is the Perl value produced by the column type.
For example, inflated JSON is a Perl hash or array reference and an inflated
UUID is a canonical UUID string.

=back

An untyped column has no conversion, so its raw and inflated results are the
same value.

=head2 Fetched (stored) values

Values fetched from the database are kept in their original raw form. An
inflated read is cached separately; it never replaces or mutates the stored
raw value. This means the raw result is stable regardless of whether the field
has already been read in inflated form.

Use C<stored_field> and C<raw_stored_field> when you specifically want the
fetched value and want to ignore any unsaved change:

    my $payload      = $row->stored_field('payload');
    my $payload_json = $row->raw_stored_field('payload');

C<stored_field> inflates a typed value on demand. Repeated reads return its
cached inflation until that field's raw stored value changes.
C<raw_stored_field> always returns the raw database-format value.

=head2 Pending (unsaved) values

Setting a field creates a B<pending> value which takes precedence over its
fetched value until it is saved or discarded. Every pending data value has an
authoritative raw snapshot. It may also have a separate inflated value cached
for reads. A pending SQL literal is kept separately because its result is not
known until the database evaluates it.

Use C<pending_field> and C<raw_pending_field> when you specifically want the
unsaved value:

    my $payload      = $row->pending_field('payload');
    my $payload_json = $row->raw_pending_field('payload');

C<pending_field> returns the inflated pending value, inflating its raw snapshot
on demand if necessary. C<raw_pending_field> returns the raw snapshot. If a
SQL literal is pending, both return its literal marker instead. With no
pending entry both return undef, which is also the value of a pending SQL
NULL; use C<exists> on C<pending_fields> or C<raw_pending_fields> when that
distinction matters.

=head2 Reading the effective, stored, or pending view

The usual C<field> and C<raw_field> getters return the B<effective> value:
pending wins when present, otherwise they read the fetched value. C<field>
returns the inflated representation and C<raw_field> returns the raw one.

    my $effective      = $row->field('payload');
    my $effective_json = $row->raw_field('payload');

The complete set of single-field read views is:

=over 4

=item C<field> / C<raw_field>

The effective value, with pending taking precedence over fetched.

=item C<stored_field> / C<raw_stored_field>

Only the fetched value, ignoring pending changes.

=item C<pending_field> / C<raw_pending_field>

Only the pending value.

=back

In each pair the first method returns the inflated form and the C<raw_*>
method returns the database form. The corresponding plural methods are
C<fields>, C<raw_fields>, C<stored_fields>, C<raw_stored_fields>,
C<pending_fields>, and C<raw_pending_fields>. The plural methods return only
fields already present in that view. C<field> and C<raw_field> may fetch a
missing stored column from the database on demand; the stored-only and
pending-only accessors inspect their current view without fetching.

While a SQL literal is pending, effective and pending getters return its SQL
literal marker because no data value exists yet. C<literal_field($name)>
returns that marker only when the field currently has a pending literal. Once
the write completes, normal getters return the value computed by the database.

=head2 Setting a row value

Use C<field> when the column type can reliably recognize the representation.
On a typed field, a blessed value is inflated and an unblessed value is
classified by C<qorm_value_type>. The type returns C<raw>, C<inflated>, or
undef. Undef means both interpretations are possible, so C<field> croaks
instead of guessing. An ordinary value for an untyped field is raw, and undef
always means a raw SQL NULL.

Use an explicit setter when you already know the representation or automatic
classification is ambiguous:

    $row->field(status => 'active');
    $row->raw_field(payload      => $json_text);
    $row->inflated_field(payload => {answer => 42});
    $row->literal_field(updated  => 'CURRENT_TIMESTAMP');
    $row->literal_field(total    => \'price + ?', $increment);

C<raw_field> asserts that its argument is already in database form and stages
it without deflating it. C<inflated_field> asserts that its argument is a Perl
value; it deflates the value immediately and stages both the original inflated
value and the resulting raw snapshot.

C<literal_field> explicitly marks SQL rather than data. It accepts a SQL
string or scalar reference and optional bind values. Values shaped like SQL
literals are deliberately ambiguous through C<field>; use
C<literal_field> for SQL, or C<raw_field> / C<inflated_field> when the same
reference shape is data.

Deflation of an inflated assignment happens when it is staged. The raw result
is the authoritative write snapshot used by C<save>. If you mutate an inflated
reference after assigning it, assign the field again to stage the mutation:

    my $payload = {answer => 42};
    $row->inflated_field(payload => $payload);
    $payload->{answer} = 43;
    $row->inflated_field(payload => $payload); # stage a new raw snapshot

See L<DBIx::QuickORM::Row> for the complete row accessor reference.

=head1 AFFINITY IN BRIEF

Every column has an I<affinity> - one of C<string>, C<numeric>, C<binary>, or
C<boolean> - that describes how its value is treated when written to or read
from the database. A type usually declares an affinity (via
C<qorm_affinity>), and deflation can vary by affinity: the UUID type, for
example, deflates to a hyphenated string for C<string> columns and to packed
16-byte data for C<binary> columns.

This is only a summary. For the full explanation of affinities and where they
come from, see the L<AFFINITY|DBIx::QuickORM::Manual::Concepts/AFFINITY>
section of L<DBIx::QuickORM::Manual::Concepts> and the helper functions in
L<DBIx::QuickORM::Affinity>.

=head1 BUILT-IN TYPES

DBIx::QuickORM ships three type classes.

=head2 JSON

L<DBIx::QuickORM::Type::JSON> stores Perl data structures as JSON. Inflation
decodes the stored JSON into a Perl reference; deflation encodes a reference
back to JSON. Comparison uses a canonical encoding so structurally identical
values compare equal. Its affinity is C<string>. Autofill recognizes native
C<jsonb>/C<json> declarations; any string-affinity column may also be
auto-typed when its name contains C<json>. References classify as inflated;
scalar JSON is ambiguous because both raw JSON text and an inflated JSON
scalar are scalars.

=head2 UUID

L<DBIx::QuickORM::Type::UUID> handles UUID columns. Values inflate to the
canonical hyphenated string. Deflation honors the affinity: C<string> produces
the hyphenated form, C<binary> produces the packed 16-byte form. Concrete
C<BINARY>, C<VARBINARY>, C<BYTE>, C<BYTEA>, C<BLOB>, and the compact or
space-separated C<TINY BLOB>, C<MEDIUM BLOB>, and C<LONG BLOB> families select
binary storage unless the column declares an explicit affinity; native C<uuid>
and textual declarations select string storage. UUID strings classify as
inflated. Packed UUIDs classify as raw for binary storage.

A textual UUID already stored in a permissive binary/blob column can still be
read and inflated. New lookup predicates for that column use packed binds, so
they do not match the legacy textual representation; migrate such values to
packed storage before relying on UUID predicates.

C<< DBIx::QuickORM::Type::UUID->new >> returns a fresh v7 UUID string, which
makes it convenient as a Perl C<default> for a UUID column.

=head2 DATETIME

L<DBIx::QuickORM::Type::DateTime> handles date/time columns. Its affinity is
C<string>, and parse/format come from the dialect. The concrete SQL declaration
selects date, clock-time, offset-aware C<timetz>, year, or full-datetime
handling. Explicit C<timetz> uses the formatter's specialized operations when
available and otherwise falls back to ordinary clock-time handling. Missing
date/time formatter operations fall back to strict ISO forms; an absent or
unrecognized declaration retains full-datetime behavior.
Unblessed scalar assignments classify as raw; blessed DateTime and lazy mask
objects are inflated.

C<TIME> values are clock times from C<00:00:00> through C<23:59:59>. The ISO
fallback preserves fractional seconds up to nanosecond precision; a formatter
or database may impose a narrower precision. MySQL's negative and beyond-24-hour
C<TIME> duration forms are not clock times and croak when the lazy DateTime is
first built by actual use; leave duration fields untyped or use a custom
duration type.

It is B<lazy>: the inflated value is a L<DBIx::QuickORM::Util::Mask> wrapping a
L<DateTime>, and the DateTime is not built until you actually use it (call a
method, do arithmetic, etc.). Reading a row and writing it back without
inspecting the column costs nothing - deflation of an untouched value returns
the original database string with no parsing.

Stringification always returns the original database string and never builds
the DateTime, so printing a value is cheap:

    my $dt = $row->field('created');
    print "$dt\n";        # the db string, e.g. "2026-05-24 12:00:00" - nothing parsed
    my $year = $dt->year; # builds the DateTime now, then delegates

The mask also keeps the (large) DateTime out of L<Data::Dumper> output and
L<Carp> stack traces. See L<DBIx::QuickORM::Util::Mask>.

=head1 APPLYING A TYPE TO A COLUMN

Use the C<type> DSL function inside a column builder. A bare name is loaded as
C<DBIx::QuickORM::Type::NAME>; prefix with C<+> to use a fully-qualified class
name unchanged.

    column data => sub {
        type 'JSON';
    };

    column ident => sub {
        type 'UUID';
    };

    column custom => sub {
        type '+My::App::Type::Money';
    };

See L<DBIx::QuickORM/type> for the full DSL reference. C<type> names a type
and never constructs one: it takes exactly one argument (a type class, or a
scalar reference holding custom SQL) and rejects both construction arguments
and an already-built type object.

=head1 AUTOMATIC APPLICATION WITH autotype

Rather than naming a type on every column, register it with C<autotype> in the
autofill block. The type then applies itself to any matching column the ORM
introspects, matching on the column's SQL type and on its name.

    autotype 'JSON';     # json/jsonb columns, and columns with "json" in the name
    autotype 'UUID';     # uuid columns, and columns with "uuid" in the name
    autotype 'DateTime'; # date/time/datetime/timestamp columns (matched by SQL type)

Each built-in type implements C<qorm_register_type> to say which columns it
claims. JSON and UUID match by B<column name>: they register a matcher that
catches B<any> column whose name (or database name) B<contains> the word,
case-insensitively - not only a column named exactly C<json> or C<uuid>. So
C<user_uuid>, C<uuid_pk>, and C<MetaJSON> all match. That name matcher only
applies to columns of the relevant affinity (JSON to C<string> columns; UUID
to C<string> or C<binary> columns).

DateTime instead matches by B<SQL type> (C<datetime>/C<timestamp>/
C<timestamptz>/C<date>/C<time>/C<year>, including variants like C<timestamp
without time zone>); it does not match on column name.

In all cases a recognized SQL type takes precedence over a name match. See
L<DBIx::QuickORM/autotype> for the DSL reference.

=head1 WRITING A CUSTOM TYPE

A custom type is a class that consumes L<DBIx::QuickORM::Role::Type> and
implements the contract. The role provides a default C<qorm_register_type> that
croaks, so you only need that method if you want the type usable with
C<autotype>.

The inflate/deflate methods receive their arguments via
C<parse_conflate_args> (exported by L<DBIx::QuickORM::Util>), which normalizes
the various calling conventions into a hashref. The keys you typically read are
C<value>, C<affinity>, C<sql_type>, and C<class>. C<sql_type> is the concrete
database declaration when the source knows it; it is independent of the
semantic Type class and storage affinity.

This example stores a comma-joined list of tags as a string and inflates it to
an array reference:

    package My::App::Type::CSV;
    use strict;
    use warnings;

    use DBIx::QuickORM::Util qw/parse_conflate_args/;

    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_affinity { 'string' }

    sub qorm_value_type {
        my $params = parse_conflate_args(@_);
        my $val    = $params->{value};
        return 'inflated' if ref($val) eq 'ARRAY';
        return 'raw' unless ref($val);
        return undef;
    }

    sub qorm_inflate {
        my $params = parse_conflate_args(@_);
        my $val    = $params->{value};
        return undef unless defined $val;
        return $val if ref($val);          # already inflated
        return [split /,/, $val];
    }

    sub qorm_deflate {
        my $params = parse_conflate_args(@_);
        my $val    = $params->{value};
        return undef unless defined $val;
        return $val unless ref($val);      # already deflated
        return join(',', @$val);
    }

    sub qorm_compare {
        my $class = shift;
        my ($a, $b) = @_;
        $a = $class->qorm_inflate($a);
        $b = $class->qorm_inflate($b);
        # Equality contract: return true when the two values are the same.
        return join(',', @{$a // []}) eq join(',', @{$b // []});
    }

    1;

Apply it to a column the same way as any other type:

    column tags => sub {
        type '+My::App::Type::CSV';
    };

=head2 Making it work with autotype

To let C<autotype> apply your type automatically, implement
C<qorm_register_type>. It receives a hashref of SQL-type-name to type-class
mappings and a hashref of per-affinity name-matcher lists. Claim the SQL types
your type owns, and push name matchers onto the affinity lists:

    sub qorm_register_type {
        my $self = shift;
        my ($types, $affinities) = @_;

        my $class = ref($self) || $self;

        # Claim columns declared with this SQL type, but do not clobber an
        # existing claim.
        $types->{csv} //= $class;

        # Match any string column whose name looks like a tag list.
        push @{$affinities->{string}} => sub {
            my %params = @_;
            return $class if $params{name}    =~ m/tags?/i;
            return $class if $params{db_name} =~ m/tags?/i;
            return;
        };
    }

With that in place:

    autotype '+My::App::Type::CSV';

See L<DBIx::QuickORM::Type::JSON> and L<DBIx::QuickORM::Type::UUID> for the
two shipped implementations to model your own on.

=head1 SEE ALSO

=over 4

=item L<DBIx::QuickORM::Manual>

The documentation hub.

=item L<DBIx::QuickORM::Role::Type>

The full type contract.

=item L<DBIx::QuickORM::Type::JSON>, L<DBIx::QuickORM::Type::UUID>

The built-in types.

=item L<DBIx::QuickORM::Manual::Concepts>

Affinity and other core concepts.

=item L<DBIx::QuickORM>

The C<type> and C<autotype> DSL functions.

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
