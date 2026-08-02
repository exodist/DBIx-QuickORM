# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Row::Async;

{

    package Local::AsyncMaterializedRow;
    use Role::Tiny::With qw/with/;
    sub new        { bless {data => $_[1]}, $_[0] }
    sub source     { }
    sub connection { }
    sub by_alias   { }
    sub by_source  { }
    sub field      { $_[0]->{data}->{$_[1]} }
    sub fields     { { %{$_[0]->{data}} } }
    sub raw_field  { $_[0]->field($_[1]) }
    sub raw_fields { $_[0]->fields }
    sub is_valid   { 1 }
    with 'DBIx::QuickORM::Role::JoinRow';
}

{

    package Local::AsyncMaterializer;
    sub new { bless {}, shift }

    sub materialize {
        my $self   = shift;
        my %params = @_;
        return Local::AsyncMaterializedRow->new($params{fetched});
    }
}

{

    package Local::AsyncHandleProbe;
    sub new          { bless {ready => 0, rows => $_[1], connection => Local::AsyncMaterializer->new, done => 0}, $_[0] }
    sub DOES         { $_[1] eq 'DBIx::QuickORM::Role::Async' ? 1 : $_[0]->SUPER::DOES($_[1]) }
    sub ready        { $_[0]->{ready} }
    sub next         { shift @{$_[0]->{rows}} }
    sub set_done     { $_[0]->{done}++ }
    sub connection   { $_[0]->{connection} }
    sub row_source   { 'source' }
    sub row_identity { 0 }
    sub cancel       { $_[0]->{cancelled}++ }
}

my $async = Local::AsyncHandleProbe->new([{name => 'Ada'}]);
my $proxy = DBIx::QuickORM::Row::Async->new(
    async      => $async,
    row_class  => 'Local::AsyncMaterializedRow',
    row_method => 'materialize',
);

ok($proxy,                                        'pending proxy remains truthy before readiness');
ok($proxy->DOES('DBIx::QuickORM::Role::JoinRow'), 'proxy advertises its eventual row role');
ok(!$proxy->ready,                                'proxy remains unresolved while the handle is pending');
$async->{ready} = 1;
my $row = $proxy->row;
isa_ok($row, ['Local::AsyncMaterializedRow'], 'ready proxy materializes the selected row class');
is($row->field('name'), 'Ada', 'materializer receives fetched async data');
is($async->{done},      1,     'materialization finalizes the async handle');

my $empty_async = Local::AsyncHandleProbe->new([]);
$empty_async->{ready} = 1;
my $empty = DBIx::QuickORM::Row::Async->new(
    async      => $empty_async,
    row_class  => 'Local::AsyncMaterializedRow',
    row_method => 'materialize',
);
is($empty->row, undef, 'empty async result materializes no row');
ok($empty->is_invalid, 'empty async result permanently invalidates the proxy');

done_testing;
