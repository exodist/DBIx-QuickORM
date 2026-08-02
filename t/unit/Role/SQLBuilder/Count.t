# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

my $builder  = DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new;
my $envelope = $builder->qorm_count(source => 'events', where => {kind => 'open'});

like($envelope->{statement}, qr/^SELECT COUNT\(\*\) AS "count" FROM events/, 'count role renders its aggregate projection');
like($envelope->{statement}, qr/WHERE kind = \?/,                            'count role preserves selection criteria');
is($envelope->{result_name},        'count', 'count role labels the scalar result contract');
is($envelope->{bind}->[0]->{value}, 'open',  'count role retains criteria binds');

done_testing;
