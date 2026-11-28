package DBIx::QuickORM::Manual::Optimizations;
use strict;
use warnings;

our $VERSION = '0.000032';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Manual::Optimizations - What is fast, what is slow, and the faster alternatives, with numbers.

=head1 DESCRIPTION

When something feels slow, find it here. Each section says what the default
costs, what is faster, and what the faster form gives up, with timings next
to DBIx::Class and raw DBI for scale.

Start with L</IF SOMETHING FEELS SLOW>.

=head1 THE NUMBERS

Collected on 2026-11-28 from commit 8da440cf. One machine (16 cores, 32
threads), throwaway SQLite, PostgreSQL and MariaDB servers with their data on
tmpfs, and DBIx::Class with InflateColumn::DateTime and a JSON inflator.

An operation's time is the median of five passes, each pass the median of
nine runs. A startup time is the median of five fresh processes after a
warmup. A range spans the three databases. Reads of many rows are per row.
The benchmark lives in the repository's F<agent_scripts/bench> (not in the
CPAN distribution).

These numbers will grow stale as QuickORM changes. This page may be updated
from time to time. Treat them as orders of magnitude, and measure your own
code before and after a change.

=head1 SCHEMA

The examples use PostgreSQL and this schema:

=for highlighter language=sql

    CREATE TABLE users (
        id          SERIAL PRIMARY KEY,
        name        TEXT NOT NULL,
        email       TEXT UNIQUE,
        prefs       JSON,
        referred_by INTEGER REFERENCES users (id),
        created     TIMESTAMP NOT NULL DEFAULT now()
    );

    CREATE TABLE posts (
        id      SERIAL PRIMARY KEY,
        user_id INTEGER NOT NULL REFERENCES users (id),
        title   TEXT NOT NULL,
        views   INTEGER NOT NULL DEFAULT 0
    );

=head1 IF SOMETHING FEELS SLOW

=over 4

=item * Reading many rows you do not change

Use C<bare> for plain hashrefs, 3x to 4x faster than row objects. See
L</READING MANY ROWS>.

=item * Reading many rows as row objects you will not write

Use C<no_cache> to skip the row cache, about 1.8x faster.

=item * Reading a JSON or date field you only display or pass on

Use C<raw_field> to skip inflation. See L</READING FIELDS>.

=item * Large fields you rarely read

Leave them out with C<auto_omit> or C<omit>, and ask for them with C<fields>
when you do. See L</LEAVING FIELDS OUT>.

=item * A loop of C<find> calls

Fetch the rows with one handle and C<-in>. See L</FINDING ROWS>.

=item * A loop of C<insert> calls

Use C<insert_many>, in void context when you need nothing back. See
L</WRITING>.

=item * A loop of C<update> calls making the same change

Use a handle's C<update>: one UPDATE changes every matching row.

=item * A loop of small transactions

When the whole loop should commit or roll back together, wrap it in one
transaction.

=item * A slow start with many tables

Scan instead of loading table classes, and turn off C<autotype> when you do
not need types. See L</STARTUP>.

=back

=head1 READING MANY ROWS

=for highlighter language=perl

    my @rows  = $orm->handle('posts')->all;               # row objects, canonical, in the row cache
    my @fresh = $orm->handle('posts')->no_cache->all;     # row objects, not in the row cache
    my @data  = $orm->handle('posts')->data_only->all;    # hashrefs, still in the row cache
    my @bare  = $orm->handle('posts')->bare->all;         # hashrefs the row cache never sees

    my $views = $bare[0]->{views};

Fetching 1000 posts and reading one field, per row:

=over 4

=item * Default row objects: 3.1 to 3.2 µs

=item * C<no_cache>: 1.7 to 1.8 µs

=item * C<data_only>: 2.1 to 2.3 µs

=item * C<bare>: 0.74 to 0.95 µs

=item * DBIx::Class objects: 1.7 to 1.8 µs

=item * DBIx::Class HashRefInflator: 0.99 to 1.03 µs

=item * Raw DBI hashrefs: 0.57 to 0.77 µs

=back

A handle fetches its rows together. Walking those 1000 one at a time with
C<next> costs 3.9 to 4.1 µs a row, against 4.3 to 4.4 for DBIx::Class.

What each gives up, on a table with a primary key (a table without one never
goes through the row cache, and its rows cannot be refreshed or updated one by
one):

=over 4

=item * Default rows

Each row goes into the row cache, so objects for that row share the current
canonical copy until a write or a changed or narrower read replaces it
(L<DBIx::QuickORM::Manual::Caching>). Skipping the cache saved
44% to 45% of the default read time.

=item * C<no_cache>

Rows are full row objects, but not canonical. Writing one needs
C<cas_update> or C<< enforce_canon => 0 >>, or a C<refresh> first.

=item * C<data_only>

Hashrefs, but still in the row cache. It saves building row objects. Each hashref is
the cache's own copy, so never change it.

=item * C<bare>

Hashrefs straight from the fetch: no inflation, no row methods, no cache.
The ORM's CRUD operations take a hashref wherever a row is expected
(L<DBIx::QuickORM::Manual::RowClasses/HASHREFS>), but a C<bare> hashref is
not canonical, so C<update_row> needs a canonical copy first (from C<find> or
C<refresh_row>), or C<< enforce_canon => 0 >>.

=back

=head1 READING FIELDS

    my $user  = $orm->find(users => $id);
    my $prefs = $user->field('prefs');                    # a Perl hash, copied on every read
    my $json  = $user->raw_field('prefs');                # the stored text
    my $year  = substr($user->raw_field('created'), 0, 4);    # no DateTime built

A typed field inflates on first read, and the row keeps the inflated value.
JSON comes back as a copy on every read, so changing it cannot change the
row. A DateTime is built only when used.

Fetching 1000 users and reading one typed field, per row:

=over 4

=item * JSON with C<field>: 6.9 to 7.0 µs

=item * JSON with C<raw_field>: 3.7 to 3.9 µs

=item * DBIx::Class JSON: 3.7 to 3.8 µs (it hands back its own copy, without copying)

=item * DateTime year with C<field>: 24 to 25 µs

=item * Date text with C<raw_field>: 3.4 to 3.6 µs

=item * DBIx::Class DateTime year: 23 to 24 µs

=back

Building the DateTime is nearly all of the date cost, for both ORMs. When the
stored text is enough, C<raw_field> skips it.

=head1 LEAVING FIELDS OUT

    my $lean = DBIx::QuickORM->new(
        connect   => $connect,
        auto_omit => {types => ['JSON']},    # leave JSON fields out of default selects
    );

    my @names = map { $_->field('name') } $lean->handle('users')->all;    # prefs never fetched

    # asked for up front: no extra query per row
    my @prefs = map { $_->field('prefs') } $lean->handle('users')->fields([qw/name prefs/])->all;

C<auto_omit> leaves fields out by ORM type or database type, on every table
with a primary key whose default fields no C<omit>, C<default_fields>, or
given C<db_map> sets. It keeps primary, unique, and foreign key fields.
C<< omit => {users => ['prefs']} >> leaves out named fields of one table, and
C<default_fields> lists what to keep instead. C<omit> refuses primary key
fields, and C<default_fields> adds them (L<DBIx::QuickORM/Constructor>).

MariaDB reports JSON columns as text, so name their type with C<types> (the
benchmark did) or match them with C<db_types>.

Fetching 1000 rows and reading a plain field, per row:

=over 4

=item * Documents with about 6 KB of JSON, default: 4.6 to 6.7 µs

=item * The same with C<auto_omit>: 3.0 to 3.5 µs

=item * DBIx::Class, every column: 3.0 to 6.0 µs

=item * DBIx::Class, listing columns: 1.6 to 1.9 µs

=item * Users with small JSON, default: 3.4 to 3.6 µs

=item * The same with C<auto_omit>: 3.3 to 3.4 µs

=back

The gain grows with the size of the field left out. For small fields it is
a few percent.

The cost comes when code reads a field that was left out. On a row object,
the first read of it sends a query for that row. A C<bare> or C<data_only>
hashref just lacks the key. Either way, name it in C<fields> when you need it.
Without that, each row fetches it with its own query:

=over 4

=item * Small JSON read with C<auto_omit> and no C<fields>: 36 to 43 µs, against 6.9 to 7.0 by default

=item * Large JSON, the same: 198 to 207 µs, against 148 to 157 by default

=item * Large JSON with C<fields> asking for it: 160 to 166 µs

=back

The large JSON reads varied by a fifth or more between passes, so read those
three as rough.

So leave out what is rarely read, and name it in C<fields> on the handles
that read it.

Leaving fields out also changes what stays canonical. A read that lacks a
field the canonical copy holds replaces that copy. So with C<auto_omit> or
C<omit>, listing a table replaces the canonical copy of every row object that
holds a field the listing left out. For example, insert a row with its JSON,
list the table, then update the row: the update croaks, saying the row data is
no longer canonical. Fix it with C<refresh> before the write, with
C<cas_update>, or by listing every field the row holds in the listing's
C<fields>, since C<fields> replaces the default fields
(L<DBIx::QuickORM::Manual::Caching/FIELDS LEFT OUT OF A SELECT>). A row's
C<canon_status> says which call replaced it
(L<DBIx::QuickORM::Manual::Caching/WHY A ROW IS NOT CANONICAL>).

=head1 FINDING ROWS

    my @users = $orm->handle('users')->where({id => {-in => \@ids}})->all;    # one query

Finding a user by primary key, per find:

=over 4

=item * C<find>, row not held: 22 to 29 µs

=item * C<find>, the canonical copy already holding every field asked for: 11 to 12 µs, with no query

=item * DBIx::Class C<find>: 150 to 154 µs

=item * Raw DBI: 3.6 to 8.1 µs

=back

Each find that misses the cache sends a query, so a loop of them costs a
query per key. One handle with C<-in> fetches every matching row in one
query. The rows come back in the database's order, once each, so rebuild the
input's order or duplicates yourself if you need them.

=head1 FOLLOWING KEYS AND JOINS

=over 4

=item * Following a post's key to its author: 55 to 68 µs, DBIx::Class 189 to 196 µs

=item * Following a user's key back to their 10 posts: 86 to 99 µs, DBIx::Class 201 to 206 µs

=item * Joining posts to authors, per row: 14 to 15 µs, DBIx::Class 44 to 45 µs

=item * A GROUP BY over 10000 posts into 1000 groups: 1.9 to 3.0 ms, DBIx::Class 1.7 to 2.8 ms

=back

Reading each C<follow_fk> handle sends a query. In a loop over many rows, a
join fetches the matching pairs in one query, and C<left_join> keeps rows with
no match (L<DBIx::QuickORM::Manual::Joins>).

Aggregates are where DBIx::Class is faster: QuickORM takes 7% to 19% longer.
Building a row object per group is part of that. C<bare> on a grouped handle
returns hashrefs instead (not measured here):

    my @per_user = $orm->handle('posts')->group_by('user_id')->fields({user_id => 'user_id', n => [count => '*']})->bare->all;

=head1 WRITING

    # one statement, nothing read back
    $orm->insert_many(posts => [map { {user_id => $id, title => "Post $_"} } 1 .. 100]);

    # one UPDATE changes every matching row
    my $changed = $orm->handle('posts')->where({user_id => $id})->update({views => 0});

    # one transaction around the loop
    $orm->txn(sub { $orm->insert(posts => {user_id => $id, title => "Draft $_"}) for 1 .. 10 });

Per row:

=over 4

=item * C<insert>, getting each row back: 31 to 34 µs, DBIx::Class C<create> 101 to 110 µs

=item * C<insert_many> of 1000, void context: 6.7 to 11 µs, DBIx::Class C<populate> 4.0 to 14 µs

=item * C<insert_many> of 1000, rows back: 9.1 to 13 µs, DBIx::Class C<populate> 68 to 89 µs

=item * C<update> of a fetched row: 41 to 48 µs, DBIx::Class 65 to 75 µs

=item * A transaction holding one insert: 58 to 75 µs, DBIx::Class 120 to 127 µs

=item * A nested transaction (savepoint) holding one insert: 41 to 63 µs, DBIx::Class 119 to 130 µs

=back

A handle's C<update> of 1000 rows took 0.18 to 2.6 ms in one statement. At
41 to 48 µs a row, updating them one at a time would take about 41 to 48 ms.
It returns a count, and drops every canonical copy of the table's rows, since
it cannot tell which changed.

Where the statement supports C<RETURNING>, an C<insert> that returns a row
(without C<as_given>) or a row C<update> reads back the default fields and the
fields written, and a row C<update> also the fields the row held. Other fields left out load when read.

A C<count> is one query: 15 to 16 µs on SQLite and MariaDB, 358 µs on
PostgreSQL (where raw DBI takes 346), against 138 to 510 µs for DBIx::Class.

=head1 STARTUP

    my $quick = DBIx::QuickORM->new(connect => $connect, autotype => undef);    # no types loaded, nothing inflated

Time for a fresh process to load, build, find one row, and read a date and a
JSON value, in ms, at 10, 100, and 1000 tables:

=over 4

=item * Scan, C<< autotype => undef >>: 38 to 48, 42 to 56, 84 to 121

=item * Scan with types: 103 to 118, 106 to 124, 159 to 197

=item * Table classes: 105 to 123, 122 to 132, 270 to 310

=item * DBIx::Class classes, no inflation: 59 to 67, 79 to 85, 383 to 395

=item * DBIx::Class classes, inflating dates and JSON: 116 to 121, 140 to 150, 520 to 526

=item * DBIx::Class::Schema::Loader: 160 to 265, 511 to 1266, 6.7 to 74 s

=back

In "scan with types", the first query and its two field reads took 57 to 61
ms. That first use also loads DateTime and its formatters. A program that
touches no date at startup, not even a date primary key, does not pay it.
DBIx::Class's first inflated read took 54 to 58 ms.

A scan builds faster than table classes, which are compiled and merged onto
the scan. With C<autotype> off, and no C<types> given, nothing is inflated, so
nothing loads DateTime. That is most of the gap above, since the measurement
reads a date. It also saved 3 to 11 ms of build. The cost is that fields come
back as stored (L<DBIx::QuickORM::Manual::Types>).

=head1 SEE ALSO

L<DBIx::QuickORM::Manual::Caching> for what the row cache does,
L<DBIx::QuickORM::Manual::RowClasses> for hashrefs and row classes,
L<DBIx::QuickORM::Manual::BulkInsert> for C<insert_many>, and
L<DBIx::QuickORM::Manual::DBIC> for the same tasks side by side with
DBIx::Class.

=cut

1;

__END__

=head1 SOURCE

The source code repository for DBIx-QuickORM can be found at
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
