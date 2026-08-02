# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::DB;

{

    package Local::DBDialect;
    sub new                    { bless {dsn_calls => 0}, shift }
    sub default_dbi_attributes { {private_default => 1} }
    sub dsn                    { $_[0]->{dsn_calls}++; return 'dbi:Probe:dbname=' . $_[1]->db_name }
    sub cas_count_reliable     { $_[1]->{reliable} ? 1 : 0 }
}

my $dialect = Local::DBDialect->new;
my $db      = DBIx::QuickORM::DB->new(
    name       => 'catalog',
    dialect    => $dialect,
    attributes => {private_default => 0, reliable => 1},
    on_connect => ['SET mode = safe'],
    connect    => sub { bless {}, 'Local::DBHandle' },
);

is($db->db_name,          'catalog',                  'database name defaults from the definition name');
is($db->dsn,              'dbi:Probe:dbname=catalog', 'database definition delegates DSN construction to its dialect');
is($db->dsn,              'dbi:Probe:dbname=catalog', 'constructed DSN is cached');
is($dialect->{dsn_calls}, 1,                          'cached DSN is constructed once');
ok($db->cas_count_reliable, 'database definition delegates count reliability with connect attributes');

my $hooks = $db->on_connect;
push @$hooks => 'changed';
is($db->on_connect, ['SET mode = safe'], 'hook accessors return defensive list copies');

my $dbh = $db->new_dbh;
ok($dbh->{RaiseError}, 'connect callback handle receives required raising behavior');
is($dbh->{private_default}, 0, 'explicit attributes override dialect defaults on callback handles');

done_testing;
