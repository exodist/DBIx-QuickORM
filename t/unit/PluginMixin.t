# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Sub::Util qw/subname/;

use DBIx::QuickORM::PluginMixin ();

{

    package Local::DeclaredUnitMixin;
    use DBIx::QuickORM::PluginMixin qw/label <read_only >write_only/;

    sub named_injection { 'named injection' }

    inject 'named_injection';
    inject dynamic_value => sub { 'dynamic injection' };
    override existing => sub {
        my $original = shift;
        return 'wrapped ' . $original->(@_);
    };
    init sub { $_[0]->{init_count}++ };
    recompose sub { $_[0]->{previous}  = $_[1] };
    reinit sub { $_[0]->{successor_of} = $_[1] };
}

subtest declaration_metadata => sub {
    my $metadata = Local::DeclaredUnitMixin::mixin_metadata();

    is($metadata->{attr_order}, [qw/label read_only write_only/], 'attribute declaration order is retained');
    is(
        $metadata->{attributes},
        {
            label      => {reader => 1, writer => 1},
            read_only  => {reader => 1, writer => 0},
            write_only => {reader => 0, writer => 1},
        },
        'attribute modes become reader and writer capabilities',
    );
    is([sort keys %{$metadata->{inject}}],         [qw/dynamic_value named_injection/], 'named and coderef injections are registered');
    is([sort keys %{$metadata->{override}}],       ['existing'],                        'override is registered separately from injections');
    is($metadata->{inject}->{named_injection}->(), 'named injection',                   'named injection retains its implementation');
    is($metadata->{inject}->{dynamic_value}->(),   'dynamic injection',                 'coderef injection retains its implementation');
    like(subname($metadata->{inject}->{dynamic_value}), qr/Local::DeclaredUnitMixin::dynamic_value\z/, 'anonymous declaration receives the target method name');

    my $original = sub { 'base' };
    is($metadata->{override}->{existing}->($original),                                      'wrapped base',              'override receives and calls the original method');
    is([sort grep { defined $metadata->{lifecycle}->{$_} } keys %{$metadata->{lifecycle}}], [qw/init recompose reinit/], 'all lifecycle callbacks are recorded');
};

subtest metadata_is_returned_as_a_copy => sub {
    my $copy = Local::DeclaredUnitMixin::mixin_metadata();
    delete $copy->{attributes}->{label};
    push @{$copy->{attr_order}} => 'other';
    delete $copy->{inject}->{dynamic_value};
    delete $copy->{lifecycle}->{init};

    my $fresh = Local::DeclaredUnitMixin::mixin_metadata();
    ok($fresh->{attributes}->{label}, 'mutating copied attributes does not change declarations');
    is($fresh->{attr_order}, [qw/label read_only write_only/], 'mutating copied order does not change declarations');
    ok($fresh->{inject}->{dynamic_value}, 'mutating copied methods does not change declarations');
    ok($fresh->{lifecycle}->{init},       'mutating copied lifecycle does not change declarations');
};

subtest declaration_validation => sub {
    like(
        dies {
            Local::DeclaredUnitMixin::inject(dynamic_value => sub { 'duplicate' })
        },
        qr/inject\(\) for 'dynamic_value' was already declared/,
        'a method declaration cannot be replaced',
    );
    like(
        dies {
            Local::DeclaredUnitMixin::init(sub { })
        },
        qr/init\(\) was already declared/,
        'a lifecycle declaration cannot be replaced',
    );
    like(
        dies { DBIx::QuickORM::PluginMixin->_declare_attributes('Local::DeclaredUnitMixin', 'label') },
        qr/attribute 'label' is declared more than once/,
        'an attribute declaration cannot be repeated',
    );
    ok(!DBIx::QuickORM::PluginMixin::does_mixin({}, 'Local::DeclaredUnitMixin'), 'does_mixin rejects an unblessed candidate');
};

done_testing;
