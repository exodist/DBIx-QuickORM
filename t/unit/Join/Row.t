# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Join::Row;

{

    package Local::JoinRowSource;
    sub new        { bless {}, shift }
    sub components { {author => 1, book => 1} }
    sub save_order { [qw/author book/] }
}

{

    package Local::JoinSubrow;
    sub new         { bless {data => $_[1], valid => $_[2], actions => $_[3]}, $_[0] }
    sub field       { $_[0]->{data}->{$_[1]} }
    sub raw_field   { $_[0]->{data}->{$_[1]} }
    sub stored_data { +{%{$_[0]->{data}}} }
    sub is_valid    { $_[0]->{valid} }
    sub is_invalid  { $_[0]->{valid} ? 0 : 1 }
    sub is_desynced { 0 }
    sub has_pending { 0 }
    sub in_storage  { 1 }
    sub is_stored   { 1 }
    sub save        { push @{$_[0]->{actions}} => 'save:' . $_[0]->{data}->{name};   return $_[0] }
    sub delete      { push @{$_[0]->{actions}} => 'delete:' . $_[0]->{data}->{name}; return $_[0] }
}

my @actions;
my $author = Local::JoinSubrow->new({id => 1, name => 'Ada'}, 1, \@actions);
my $book   = Local::JoinSubrow->new({id => 2, name => 'Notes'}, 1, \@actions);
my $source = Local::JoinRowSource->new;
my $row    = bless {
    source     => sub { $source },
    connection => sub { bless({}, 'Local::JoinConnection') },
    by_alias   => {author => $author,   book  => $book},
    by_source  => {people => [$author], books => [$book]},
    },
    'DBIx::QuickORM::Join::Row';

is($row->field('author.name'),            'Ada',                                                                              'joined field delegates to its aliased subrow');
is($row->fields(qw/author.id book.name/), {'author.id' => 1, 'book.name' => 'Notes'},                                         'joined bulk fields retain qualified names');
is($row->stored_data,                     {'author.id' => 1, 'author.name' => 'Ada', 'book.id' => 2, 'book.name' => 'Notes'}, 'joined state merges subrow data by alias');
ok($row->is_valid, 'join is valid when every present subrow is valid');
like(dies { $row->field('missing.name') }, qr/No subrow with alias 'missing'/, 'unknown alias is a caller error');

$row->save;
$row->delete;
is(\@actions, [qw/save:Ada save:Notes delete:Notes delete:Ada/], 'join saves parents first and deletes children first');

done_testing;
