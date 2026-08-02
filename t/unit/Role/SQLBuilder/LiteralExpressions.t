# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

{

    package Local::LiteralSource;
    sub new           { bless {}, shift }
    sub field_db_name { return 'db_' . $_[1] }
}

my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
my $bind    = {value => ['copy'], field => 'payload', representation => 'raw', bind_args => [12]};
my $expr    = $builder->literal(sql => '? || ?', binds => [$bind, 'tail']);
$bind->{value}->[0]     = 'changed';
$bind->{bind_args}->[0] = 99;

my ($sql, $specs) = $builder->_qorm_literal_parts($expr, Local::LiteralSource->new);
is($sql, '? || ?', 'role retains trusted SQL text');
is(
    $specs,
    [
        {value => ['copy'], field => 'db_payload', type => 'raw', bind_args => [12]},
        {value => 'tail',   type  => 'untyped'},
    ],
    'role copies public values and normalizes field-aware bind provenance',
);

done_testing;
