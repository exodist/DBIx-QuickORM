# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;

{

    package Local::DSLIterator;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Iterator';

    sub from_generator {
        my $class  = shift;
        my %params = @_;
        return bless(
            {
                generator => $params{generator},
                ready     => $params{ready},
            },
            $class,
        );
    }

    sub next  { shift->{generator}->() }
    sub first { shift->next }
    sub last  { shift->next }

    sub list {
        my $self = shift;
        my @out;
        while (defined(my $item = $self->next)) {
            push @out => $item;
        }
        return @out;
    }

    sub ready {
        my $self = shift;
        return $self->{ready} ? $self->{ready}->() : 1;
    }
}

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/dsl-iterator.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->do("INSERT INTO items VALUES (1, 'one')");
$dbh->disconnect;

db dsl_iterator_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub {
        return DBI->connect(
            $dsn,
            '',
            '',
            {
                RaiseError => 1,
                PrintError => 0,
            },
        );
    };
};

orm dsl_iterator_orm => sub {
    db 'dsl_iterator_db';
    iterator_class '+Local::DSLIterator';
    autofill;
};

my $connection = orm('dsl_iterator_orm')->connect;
my $iterator   = $connection->handle('items')->iterator;

isa_ok($iterator, ['Local::DSLIterator'], 'the DSL accepts an Iterator contract with no new() method');
is($iterator->first->field('name'), 'one', 'the selected Iterator class materializes query rows');

done_testing;
