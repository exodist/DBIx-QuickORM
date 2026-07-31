# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Link;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;

my $column = 'DBIx::QuickORM::Schema::Table::Column';
my $link   = DBIx::QuickORM::Link->new(
    local_table   => 'posts',
    local_columns => ['author_id'],
    other_table   => 'people',
    other_columns => ['id'],
    aliases       => ['author'],
    unique        => 1,
);
my $source = DBIx::QuickORM::Schema::Table->new(
    name    => 'posts',
    columns => {author_id => $column->new(name => 'author_id', order => 1, affinity => 'numeric')},
    links   => [$link],
);

ref_is($source->resolve_link(alias => 'author'),                           $link, 'linked role resolves an explicit alias');
ref_is($source->resolve_link(table => 'people', columns => ['author_id']), $link, 'linked role resolves a table-and-column key');
like(dies { $source->resolve_link(alias => 'missing') }, qr/Could not resolve link/, 'linked role rejects an unknown relationship');

done_testing;
