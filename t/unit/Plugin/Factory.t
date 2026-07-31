# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Handle;
use DBIx::QuickORM::Plugin::Factory;

subtest empty_configuration_uses_the_application_base => sub {
    my $factory = DBIx::QuickORM::Plugin::Factory->new;

    is(
        $factory->configured_class(Handle => 'DBIx::QuickORM::Handle'),
        'DBIx::QuickORM::Handle',
        'an empty configured composition returns the application base',
    );
    is($factory->base_class('DBIx::QuickORM::Handle'),           'DBIx::QuickORM::Handle', 'uncomposed class reports itself as its base');
    is($factory->kind('DBIx::QuickORM::Handle'),                 'Handle',                 'uncomposed class kind is inferred from inheritance');
    is([$factory->plugin_prefixes('DBIx::QuickORM::Handle')],    [],                       'uncomposed class has no plugin prefixes');
    is([$factory->mixin_classes('DBIx::QuickORM::Handle')],      [],                       'uncomposed class has no Mixin classes');
    is($factory->explicit_composition('DBIx::QuickORM::Handle'), {},                       'uncomposed class has no explicit composition');
    ok(!$factory->does_mixin(bless({}, 'DBIx::QuickORM::Handle'), 'Local::Mixin'), 'uncomposed object does not claim a Mixin');
};

subtest prefix_normalization => sub {
    my $factory = DBIx::QuickORM::Plugin::Factory->new;
    my $input   = [
        'Audit',
        'DBIx::QuickORM::Plugin::Audit',
        '+DBIx::QuickORM::Plugin::Audit',
        '+Local::Audit',
        '+Local::Audit',
    ];

    is(
        $factory->_normalize_prefixes($input),
        ['Audit', '+Local::Audit'],
        'equivalent built-in spellings and duplicate external spellings collapse in order',
    );
    is(scalar @$input, 5, 'normalization does not mutate caller input');
    is($factory->_mixin_name('Audit',         Handle =>), 'DBIx::QuickORM::Plugin::Audit::Handle', 'short prefix expands below the built-in namespace');
    is($factory->_mixin_name('+Local::Audit', Handle =>), 'Local::Audit::Handle',                  'plus prefix names an external namespace');

    for my $invalid (undef, '', '+', 'Broken::', []) {
        like(
            dies { $factory->_normalize_prefixes([$invalid]) },
            qr/Runtime plugin specification|must not end/,
            'invalid plugin prefix is rejected',
        );
    }
};

subtest specification_parsing => sub {
    my $factory = DBIx::QuickORM::Plugin::Factory->new;
    my $code    = sub { 'local' };
    my $input   = [{local_method => $code}, 'Audit', 'Audit'];

    my $parsed = $factory->_parse_spec(Handle => $input);
    is($parsed->{plugins}, ['Audit'], 'parser normalizes and deduplicates plugin prefixes');
    ref_is($parsed->{compose}->{local_method}, $code, 'parser retains explicit composition coderefs');
    is(scalar @$input, 3, 'parser does not mutate caller input');

    like(
        dies { $factory->_parse_spec(Handle => 'Audit') },
        qr/runtime plugin configuration must be an arrayref/,
        'configuration must be an arrayref',
    );
    like(
        dies { $factory->_parse_spec(Handle => ['Audit', {}]) },
        qr/composition must be a leading hashref/,
        'composition hash is accepted only in the leading position',
    );
    like(
        dies { $factory->_validate_kind('ResultSet') },
        qr/Unknown runtime Mixin kind 'ResultSet'/,
        'only supported runtime composition kinds are accepted',
    );
};

subtest lifecycle_validation_for_uncomposed_objects => sub {
    my $factory = DBIx::QuickORM::Plugin::Factory->new;
    my $object  = bless {} => 'DBIx::QuickORM::Handle';

    ref_is($factory->run_lifecycle($object, init => undef), $object, 'an uncomposed object has no lifecycle callbacks');
    like(
        dies { $factory->run_lifecycle($object, destroy => undef) },
        qr/Unknown Mixin lifecycle event 'destroy'/,
        'unknown lifecycle events are rejected before metadata lookup',
    );
};

done_testing;
