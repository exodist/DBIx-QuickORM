# Test origin: AI
use Test2::V0 -target => 'DBIx::QuickORM', '!meta', '!pass';
use DBIx::QuickORM;

use lib 't/lib';
use DBIx::QuickORM::Test;

sub execute_envelope {
    my ($con, $envelope) = @_;
    my $sth = $con->dbh->prepare($envelope->{statement});
    for my $bind (@{$envelope->{bind}}) {
        $sth->bind_param($bind->{param}, $bind->{value});
    }
    $sth->execute;
    return $sth;
}

do_for_all_dbs {
    my $db = shift;

    db json_db => sub {
        dialect curdialect();
        db_name 'quickdb';
        connect sub { $db->connect };
    };

    orm json_orm => sub {
        db 'json_db';
        autofill sub { autotype 'JSON' };
        schema json_schema => sub {
            table documents => sub {
                column payload => sub {
                    affinity 'string';
                    type 'JSON';
                };
            };
        };
    };

    my $con     = orm('json_orm')->connect;
    my $handle  = $con->handle('documents')->sql_builder('Internal');
    my $builder = $handle->sql_builder;
    my $value   = {
        z            => 26,
        a            => 1,
        nested       => [{name => 'first'}, {name => 'second'}],
        digit_object => {'0' => 'object-zero'},
        digit_array  => ['array-zero'],
        present_null => undef,
        unicode      => "caf\x{e9}",
    };

    my $row = $handle->insert({id => 1, payload => {-json => $value}});
    is($row->field('payload'), $value, 'semantic JSON values round-trip');
    is(
        $builder->qorm_supports('json_containment'),
        $con->dialect->supports_json_operation('containment') ? T() : F(),
        'builder containment capability follows the bound dialect',
    );

    is(
        scalar($handle->where({-json_path_exists => ['payload', ['present_null']]})->data_only->all),
        1,
        'a JSON null path exists',
    );
    is(
        scalar($handle->where({-json_path_exists => ['payload', ['missing']]})->data_only->all),
        0,
        'a missing JSON path does not exist',
    );

    my $text = $builder->qorm_select(
        source => $handle->source,
        fields => [{-json_extract_text => ['payload', ['nested', 1, 'name']]}],
        where  => {id => 1},
    );
    is(execute_envelope($con, $text)->fetchrow_array, 'second', 'structured paths extract text');

    my $object_key = $builder->qorm_select(
        source => $handle->source,
        fields => [{-json_extract_text => ['payload', ['digit_object', {key => '0'}]]}],
        where  => {id => 1},
    );
    is(
        execute_envelope($con, $object_key)->fetchrow_array,
        'object-zero',
        'an explicit digit-only object key has portable path semantics',
    );

    my $array_index = $builder->qorm_select(
        source => $handle->source,
        fields => [{-json_extract_text => ['payload', ['digit_array', {index => 0}]]}],
        where  => {id => 1},
    );
    is(
        execute_envelope($con, $array_index)->fetchrow_array,
        'array-zero',
        'an explicit array index remains distinct from a digit-only object key',
    );

    my $json = $builder->qorm_select(
        source => $handle->source,
        fields => [{-json_extract => ['payload', ['present_null']]}],
        where  => {id => 1},
    );
    my ($null) = execute_envelope($con, $json)->fetchrow_array;
    is("$null", 'null', 'JSON extraction preserves JSON null');

    if ($con->dialect->supports_json_operation('containment')) {
        is(
            scalar($handle->where({-json_contains => ['payload', {a => 1}]})->data_only->all),
            1,
            'supported containment recognizes an object subset',
        );
        is(
            scalar($handle->where({-json_contains => ['payload', {a => 2}]})->data_only->all),
            0,
            'supported containment rejects a different value',
        );
        is(
            scalar($handle->where({-json_contains => ['payload', {a => '1'}]})->data_only->all),
            0,
            'supported containment distinguishes a JSON string from a number',
        );
    }
    else {
        like(
            dies { $builder->render_expr({-json_contains => ['payload', {a => 1}]}) },
            qr/does not support JSON containment/,
            'unsupported containment croaks',
        );
    }
};

done_testing;
