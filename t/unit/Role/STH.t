# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::STH;

{

    package Local::STHRoleProbe;
    use parent 'DBIx::QuickORM::STH';

    sub new       { bless {rows => $_[1], only_one => $_[2], done => 0}, $_[0] }
    sub done      { $_[0]->{done} }
    sub only_one  { $_[0]->{only_one} }
    sub row_epoch { }
    sub _next     { shift @{$_[0]->{rows}} }
    sub set_done  { $_[0]->{done} = 1 }
}

my $many = Local::STHRoleProbe->new([{id => 1}, {id => 2}], 0);
is($many->next, {id => 1}, 'statement-handle role returns one consumer row at a time');
is($many->next, {id => 2}, 'statement-handle role continues through the consumer stream');

my $one = Local::STHRoleProbe->new([{id => 1}, {id => 2}], 1);
like(dies { $one->next }, qr/Expected only 1 row/, 'only-one contract rejects a second row');
ok($one->done,              'only-one failure finalizes the statement before throwing');
ok(!$one->cancel_supported, 'role defaults to a non-cancellable statement');
like(dies { $one->cancel }, qr/not supported/, 'default cancellation reports the capability boundary');

done_testing;
