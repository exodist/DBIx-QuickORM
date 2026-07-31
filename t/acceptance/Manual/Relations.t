# Test origin: AI
use Test2::V0 '!meta', '!pass';
use lib 't/lib';
use DBIx::QuickORM::Test::SQLite;

use DBIx::QuickORM;

my $dsn = make_sqlite_db(
    relations => sub {
        my ($dbh) = @_;
        $dbh->do('PRAGMA foreign_keys = ON');
        $dbh->do('CREATE TABLE author (author_id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
        $dbh->do('CREATE TABLE book (book_id INTEGER PRIMARY KEY, author_id INTEGER NOT NULL REFERENCES author(author_id), title TEXT NOT NULL)');
        $dbh->do(q{INSERT INTO author (author_id, name) VALUES (1, 'Ada')});
        $dbh->do(q{INSERT INTO book (book_id, author_id, title) VALUES (10, 1, 'One'), (11, 1, 'Two')});
    }
);

db manual_relations_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { sqlite_dbh($dsn) };
};

orm manual_relations_orm => sub {
    db 'manual_relations_db';
    autofill;
    schema manual_relations_schema => sub {
        table 'author' => sub { };
        table 'book'   => sub { };
        link(
            {table => 'author', columns => ['author_id'], alias => 'books'},
            {table => 'book',   columns => ['author_id'], alias => 'author'},
        );
    };
};

my $con = orm('manual_relations_orm')->connect;

# Acceptance contract: DBIx::QuickORM::Manual::Relations / FOLLOWING LINKS BETWEEN ROWS
my $author = $con->one(author => {author_id => 1});
my @books  = $author->follow('books')->order_by('book_id')->all;
is([map { $_->field('title') } @books], [qw{One Two}], 'follow returns a refinable Handle over related rows');

my $book = $con->one(book => {book_id => 10});
is($book->obtain('author')->field('name'), 'Ada', 'obtain returns the unique related row');
is($book->siblings(['author_id'])->count,  2,     'siblings includes every row sharing the local value, including itself');

my $third = $author->insert_related('books', {book_id => 12, title => 'Three'});
is($third->field('author_id'), 1, 'insert_related fills the linking column');

# Acceptance contract: DBIx::QuickORM::Manual::Relations / JOINS
my @joined = $con->handle('book')->left_join('author')->all;
is(scalar(@joined), 3, 'a relationship join returns one joined result per book');
isa_ok($joined[0], ['DBIx::QuickORM::Join::Row']);

done_testing;
