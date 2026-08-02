# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Handle;

{

    package Local::HandleRoleProbe;
    use parent 'DBIx::QuickORM::Handle';

    sub first {
        my $self = shift;
        $self->{seen} = [@_];
        return 'first-result';
    }
}

my $probe = bless {}, 'Local::HandleRoleProbe';
is($probe->any(where => {id => 3}), 'first-result',       'any delegates to the consumer first method');
is($probe->{seen},                  [where => {id => 3}], 'any preserves the complete argument list');
ok($probe->DOES('DBIx::QuickORM::Role::Handle'), 'real Handle consumer carries the interface role');

done_testing;
