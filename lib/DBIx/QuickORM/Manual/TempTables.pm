package DBIx::QuickORM::Manual::TempTables;
use strict;
use warnings;

our $VERSION = '0.000033';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Manual::TempTables - Temporary tables and views, and the views the scan finds, by example.

=head1 DESCRIPTION

The ORM can create temporary tables and views and use them like any table.
They belong to the connection that made them, and every database treats them
the same way:

=over 4

=item *

A rollback of the transaction that created one removes it.

=item *

A rollback of the transaction that dropped one brings it back.

=item *

Otherwise it lasts until dropped, or until the connection ends.

=back

MySQL and MariaDB have no temporary views, so C<temp_view> croaks there.

The scan also finds the database's own views, which you query like tables.
Give a view a primary key to use C<find> and row methods on it.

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

The examples also use this view, a user's id in C<$id>, and the id of one
of that user's posts in C<$post_id>:

    CREATE VIEW active_users AS SELECT id, name FROM users;

=head1 TEMPORARY TABLES

=for highlighter language=perl

    my $scores = $orm->temp_table(sub {
        my $t = shift;
        $t->add_field(user_id => db_type => 'integer', primary_key => 1, references => {users => 'id'});
        $t->add_field(score   => db_type => 'integer');
        $t->add_field(token   => orm_type => 'UUID');    # the type picks the column type
        $t->add_index('score');
    });

    $scores->handle->insert({user_id => $id, score => 10});
    my $user = $orm->follow_fk($scores->name, {user_id => $id}, 'users')->only;

The block describes the table through a
L<DBIx::QuickORM::SchemaBuilder::Table::Temp>. When it
returns, the table is created and read back from the database, and a
L<DBIx::QuickORM::Source::Table::Temp> is returned. Its C<name> is the table's name, made up
unless you pass C<< name => ... >>.

=head2 From a query

    my $busy = $orm->temp_table(
        $orm->handle('posts')->where({views => {'>' => 100}}),
        pk => ['id'],
    );
    my $mine = $orm->temp_table(\['SELECT id, title FROM posts WHERE user_id = ?', $id], name => 'mine');

A handle, or a C<SELECT> as C<\[$sql, @binds]>, creates the table from the
query's rows. Wrap a C<SELECT> that way even with no binds: a plain C<\$sql>
means a whole C<CREATE TEMPORARY TABLE> statement.

The database works out the new columns from the query, and their types may
not match the source's (SQLite keeps few). It copies no key. C<pk> names the
fields that identify a row, so the ORM can cache rows and C<find> them. The
database does not enforce it.

To choose the columns and keys yourself, describe the table and C<fill> it:

    my $staged = $orm->temp_table(sub {
        my $t = shift;
        $t->add_field(id    => db_type => 'integer', primary_key => 1);
        $t->add_field(title => db_type => 'text');
        $t->fill($orm->handle('posts')->fields(['id', 'title']));
    });

From a handle, C<fill> matches columns by name, so every field the handle
selects must be a field of the table (a table handle's C<fields> always
includes its primary key). From C<\[$sql, @binds]>, columns match by
position, in the order the fields were added.

=head2 Kept on a handle

    my $h = $orm->handle('posts')->where({views => 0});
    my $t = $h->temp_table(pk => ['id']);      # creates it
    my $same = $h->temp_table;                 # the same object

    $t->drop;
    $t = $h->temp_table->is_live ? $h->temp_table : $h->temp_table(rebuild => 1);

A handle keeps the temporary table (or view, with C<temp_view>) it made, and
gives that object back, even once the table is gone. An object always refers
to the table it was made for, never to a later one with the same name.
C<< rebuild => 1 >> makes a new table the same way.

A new handle from a modifier, such as C<where> or C<limit>, does not keep the
old handle's table. A handle in a background mode (C<async>, C<aside>, or
C<forked>) croaks: C<sync> gives a copy without one.

=head2 Column types

A field's column type comes from the first of:

=over 4

=item *

C<< db_type => 'varchar(20)' >>, as written.

=item *

C<< db_type => {postgresql => ..., mysql => ..., mariadb => ..., sqlite => ..., duckdb => ...} >>.
MariaDB uses the C<mysql> entry when it has none. MySQL never uses
C<mariadb>.

=item *

The C<orm_type>'s choice. UUID is C<uuid>, or C<binary(16)> on MySQL and on
MariaDB before 10.7. JSON is C<jsonb> on PostgreSQL 9.4 and later, C<json>
elsewhere. DateTime is C<timestamptz> on PostgreSQL and DuckDB,
C<datetime(6)> on MySQL and MariaDB, and C<datetime> on SQLite.

=back

Otherwise the build croaks.

=head2 Foreign keys

    my $teams = $orm->temp_table(sub {
        my $t = shift;
        $t->add_field(id   => db_type => 'integer', primary_key => 1);
        $t->add_field(name => db_type => 'text');
    }, name => 'teams');

    my $roster = $orm->temp_table(sub {
        my $t = shift;
        $t->add_field(user_id => db_type => 'integer', primary_key => 1, references => {users => 'id'});
        $t->add_field(team_id => db_type => 'integer', references => {teams => 'id'});
    }, name => 'roster');

    $teams->handle->insert({id => 1, name => 'Blue'});
    $roster->handle->insert({user_id => $id, team_id => 1});

    my $entry  = $orm->find(roster => $id);
    my $member = $entry->follow_fk('users')->only;    # an ordinary table
    my $team   = $entry->follow_fk('teams')->only;    # another temporary table
    my @pairs  = $orm->handle('roster')->join('teams')->all;

C<< references => {$table => $field} >> adds a foreign key to the ORM's map
of the database, from this field to that table's field. C<follow_fk> and
joins use it as they would a key the scan found, in either direction. The
other table may be an ordinary one or another temporary table made earlier.

The database is not told, so it enforces nothing: a row may name a team that
does not exist. Most databases refuse a real foreign key from a temporary
table to an ordinary one, so the ORM never writes one.

=head2 Identity and generated columns

C<< identity => 1 >> makes the database number a column: an identity on
PostgreSQL 10 and later, C<AUTO_INCREMENT> on MySQL and MariaDB (the column
must be a key), the rowid on SQLite (only for a sole C<integer> primary key),
and a temporary sequence on DuckDB.

C<< generated => \'score * 2' >> computes a column from an SQL expression.
DuckDB computes it on read, the others store it, and PostgreSQL needs 12 or
later.

=head1 TEMPORARY VIEWS

    my $quiet = $orm->temp_view($orm->handle('posts')->where({views => 0}));
    my @titles = map { $_->field('title') } $quiet->handle->all;

    my $named = $orm->temp_view(
        \['SELECT id, title FROM posts WHERE user_id = ?', $id],
        name => 'by_author',
        pk   => ['id'],
    );
    my $post = $orm->find(by_author => $post_id);

C<temp_view> takes C<\$sql>, C<\[$sql, @binds]>, or a handle that has no
background mode. A view stores its query and reads the source tables each
time, while a temporary table made from a query stores the rows it selected
once.

A view cannot hold placeholders, so the binds are written into it as
literals: the view keeps the values it was created with. C<pk> gives the
view a primary key, as C<pks> does for a scanned view.

=head1 LIFETIME

    my $again = $orm->temp($scores->name);
    $again->drop;

    my @names = $orm->temp_tables;    # what is left, sorted by name

The connection keeps each temporary table or view until it ends, so losing
the L<DBIx::QuickORM::Source::Table::Temp> loses nothing: C<temp> gives a new object for a
name, and C<temp_tables> lists the names. Nothing is dropped when an object
goes out of scope. In a long-running process, drop what you no longer need,
views before the tables they read.

After one ends, C<handle> and C<drop> on its object croak saying why, and
C<is_live> is false. C<< $orm->handle($name) >> croaks saying why too, and so
does a handle made before it ended, even when a newer table has taken the
name.

A forked child cannot use the parent's temporary tables and views. It opens
its own connection where it can (not with a given C<dbh>, an in-memory
SQLite database, or DuckDB). C<aside> and C<forked> queries run on a second
connection, so they croak on a temporary table or view.

=head1 TRANSACTIONS

    my $txn = $orm->txn;
    my $t   = $orm->temp_table(sub { $_[0]->add_field(n => db_type => 'integer') });
    $txn->rollback;
    my $live = $t->is_live;    # false: the rollback removed the table, on every database

A rollback restores the temporary tables and views that existed when its
transaction began. One created and dropped inside it stays gone. A savepoint
works the same way.

On MySQL and MariaDB a rollback does not undo creating or dropping a
temporary table, so the ORM does it: it drops a table created in the rolled
back transaction, and holds back a drop until the outermost transaction
commits.

On every database, a name dropped inside a transaction cannot be used for a
new temporary table or view until that transaction ends.

=head1 VIEWS IN THE SCAN

    my $orm = DBIx::QuickORM->new(
        credentials => {dsn => $dsn, user => $user, pass => $pass},
        pks         => {active_users => ['id']},
    );

The scan finds the database's views (and PostgreSQL's materialized views),
which then work as tables for handles, joins, and aggregates. A view has no
primary key unless C<pks> (or C<pk> in a class's C<table> block) gives it
one. With a key, its rows are cached, and C<find> and the row methods
(C<update>, C<delete>, C<refresh>) work. Whether a write through a view
succeeds is up to the database.

The cache clears rows by table name. A write to a table does not clear rows
read through a view of it, and a write through a view does not clear rows
read from its tables. Refresh rows that must be current.

=head1 CAVEATS

=over 4

=item *

Dropping a temporary table a temporary view reads does what the database
does: PostgreSQL refuses, SQLite and DuckDB leave a view that fails when
used. Drop the view first.

=item *

C<add_index> takes fields, and optionally a C<name>, C<unique>, and C<using>
(the index type, on PostgreSQL and MySQL only). It has no partial or
expression indexes.

=item *

Each C<?> in a view's SQL text is taken for a placeholder, so SQL with a
question mark inside a string cannot be used in C<temp_view>. A question mark
inside a bind value is fine.

=back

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
