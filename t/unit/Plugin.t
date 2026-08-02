# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Plugin;

{

    package Local::UnitPlugin;
    use parent -norequire, 'DBIx::QuickORM::Plugin';

    sub munge {
        my $self = shift;
        my ($frame) = @_;
        $frame->{seen_by} = ref($self);
        return $frame;
    }
}

subtest base_plugin_is_a_noop => sub {
    my $plugin = DBIx::QuickORM::Plugin->new;
    my $frame  = {name => 'users'};

    is($plugin->munge($frame), undef,             'base munge returns nothing');
    is($frame,                 {name => 'users'}, 'base munge leaves the build frame unchanged');
};

subtest subclass_implements_the_build_hook => sub {
    my $plugin = Local::UnitPlugin->new;
    my $frame  = {name => 'users'};

    ref_is($plugin->munge($frame), $frame, 'subclass receives and may return the same build frame');
    is($frame->{seen_by}, 'Local::UnitPlugin', 'subclass can mutate build-frame metadata');
    isa_ok($plugin, ['DBIx::QuickORM::Plugin']);
};

done_testing;
