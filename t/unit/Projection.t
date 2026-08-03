# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Projection;
use DBIx::QuickORM::Schema;
use DBIx::QuickORM::Schema::Table;
use DBIx::QuickORM::Schema::Table::Column;
use DBIx::QuickORM::Link;
use DBIx::QuickORM::Join;
use DBIx::QuickORM::SQLBuilder::Internal;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;
use DBIx::QuickORM::SQLBuilder::SQLAbstract;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

my $C = 'DBIx::QuickORM::Schema::Table::Column';

my $owners = DBIx::QuickORM::Schema::Table->new(
    name    => 'owners',
    db_name => 'owner_records',
    columns => {
        id => $C->new(
            name     => 'id',
            db_name  => 'owner_pk',
            order    => 1,
            affinity => 'numeric',
        ),
        legacy_id => $C->new(
            name     => 'legacy_id',
            db_name  => 'legacy_key',
            order    => 2,
            affinity => 'numeric',
        ),
        nickname => $C->new(
            name     => 'nickname',
            db_name  => 'display_name',
            order    => 3,
            affinity => 'string',
            sql_type => 'VARCHAR(80)',
        ),
    },
    primary_key => ['id'],
);

subtest value_contract => sub {
    my $projection = $owners->_projection([qw/nickname id/], undef);

    is($projection->names, [qw/nickname id/], 'known output order is preserved');
    is($projection->width, 2,                 'complete projection has a known width');
    ok($projection->is_complete,              'ordinary table fields are enumerable');
    ok($projection->has_output('id'),         'exact lookup finds a known output');
    ok(!$projection->has_output('legacy_id'), 'exact lookup rejects an unselected output');
    is($projection->affinity('nickname'), 'string',      'affinity lookup retains source metadata');
    is($projection->sql_type('nickname'), 'VARCHAR(80)', 'SQL-type lookup retains concrete source metadata');
    ok($projection->aspect_is_known('type'),     'an explicitly absent type is still known');
    ok($projection->aspect_is_known('sql_type'), 'present undef is honest known SQL-type metadata');
    like(
        dies { $projection->aspect_is_known('imaginary') },
        qr/Unknown projection aspect 'imaginary'/,
        'aspect lookup rejects unknown aspect names',
    );

    my $records = $projection->records;
    $records->[0]->{name} = 'changed';
    $records->[0]->{expression}->{field} = 'changed';
    is($projection->names, [qw/nickname id/], 'record containers are copied on read');
    is(
        $projection->output('nickname')->{expression}->{field},
        'nickname',
        'nested expression containers are copied on read',
    );

    my $opaque = $owners->_projection(['id', \'COUNT(*)'], undef);
    ok(!$opaque->is_complete, 'an opaque selection makes the output list incomplete');
    is($opaque->width, undef, 'an opaque selection has unknown width');
    ok(!$opaque->aspect_is_known('name'),     'unknown record aspects are reported');
    ok(!$opaque->aspect_is_known('sql_type'), 'an opaque record may omit SQL-type metadata');

    my $incomplete_metadata = DBIx::QuickORM::Projection->new(
        records => [
            {
                name     => 'computed_id',
                type     => undef,
                affinity => 'numeric',
            },
        ],
    );
    ok($incomplete_metadata->is_complete,                  'known names can be enumerable despite missing metadata aspects');
    ok(!$incomplete_metadata->aspect_is_known('sql_type'), 'a complete projection can explicitly omit the SQL-type aspect');

    like(
        dies {
            DBIx::QuickORM::Projection->new(
                records => [
                    {name => 'same'},
                    {name => 'same'},
                ],
            );
        },
        qr/Duplicate projection output name 'same'/,
        'duplicate known output names are rejected',
    );
};

subtest producer_rendering => sub {
    my $projection = $owners->_projection([qw/id legacy_id nickname/], undef);

    for my $case (
        [Internal        => DBIx::QuickORM::SQLBuilder::Internal->new],
        [SQLAbstractPlus => DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new],
        )
    {
        my ($name, $builder) = @$case;
        my $sql = $builder->qorm_select(
            source     => $owners,
            fields     => [qw/id legacy_id nickname/],
            projection => $projection,
            where      => {nickname => 'Ada'},
            order_by   => 'id',
        );

        like($sql->{statement}, qr/"owner_pk" AS "id"/,           "$name aliases the physical primary key");
        like($sql->{statement}, qr/"legacy_key" AS "legacy_id"/,  "$name preserves each ORM output name");
        like($sql->{statement}, qr/"display_name" AS "nickname"/, "$name aliases every renamed output");
        like($sql->{statement}, qr/WHERE "?display_name"? = \?/,  "$name keeps WHERE in physical field space");
        like(
            $sql->{statement},
            qr/ORDER BY "owner_records"\."owner_pk"/,
            "$name qualifies ORDER BY against the physical source field",
        );
        ok(!exists($sql->{projection}), "$name does not copy Projection into the execution envelope");
    }

    my $native = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;
    my $sql    = $native->qorm_select(
        source     => $owners,
        fields     => [qw/id nickname/],
        projection => $owners->_projection([qw/id nickname/], undef),
    );
    ok(!$native->qorm_supports('generated_select_projections'), 'narrow SQLAbstract does not advertise projection rendering');
    unlike($sql->{statement}, qr/\bAS\b/, 'narrow SQLAbstract ignores QuickORM projection aliases');
    like($sql->{statement}, qr/owner_pk/, 'narrow SQLAbstract retains its physical field translation');

    my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;
    ok(!$literal->qorm_supports('generated_select_projections'), 'LiteralSQL retains opaque result shapes');

    my $returning = DBIx::QuickORM::SQLBuilder::Internal->new->qorm_insert(
        source    => $owners,
        insert    => {nickname => 'Ada'},
        returning => [qw/id nickname/],
    );
    like(
        $returning->{statement},
        qr/RETURNING owner_pk, display_name/,
        'write RETURNING labels remain physical and outside the SELECT projection contract',
    );
    unlike($returning->{statement}, qr/\bAS\b/, 'write RETURNING does not gain SELECT aliases');

    like(
        dies {
            DBIx::QuickORM::Schema::Table->new(
                name    => 'crossed',
                columns => {
                    id => $C->new(
                        name     => 'id',
                        db_name  => 'owner_pk',
                        order    => 1,
                        affinity => 'numeric',
                    ),
                    owner_pk => $C->new(
                        name     => 'owner_pk',
                        db_name  => 'legacy_key',
                        order    => 2,
                        affinity => 'numeric',
                    ),
                },
            );
        },
        qr/database name 'owner_pk', which is also the ORM name of another column/,
        'the pre-existing ambiguous non-projection name collision remains rejected',
    );
};

subtest join_outputs => sub {
    my $pets = DBIx::QuickORM::Schema::Table->new(
        name    => 'pets',
        columns => {
            id => $C->new(
                name     => 'id',
                db_name  => 'pet_pk',
                order    => 1,
                affinity => 'numeric',
            ),
            owner_id => $C->new(
                name     => 'owner_id',
                db_name  => 'owner_fk',
                order    => 2,
                affinity => 'numeric',
            ),
        },
        primary_key => ['id'],
    );
    my $schema = DBIx::QuickORM::Schema->new(
        name   => 'projection',
        tables => {
            owners => $owners,
            pets   => $pets,
        },
    );
    my $link = DBIx::QuickORM::Link->new(
        local_table   => 'owners',
        other_table   => 'pets',
        local_columns => ['id'],
        other_columns => ['owner_id'],
        unique        => 0,
    );
    my $join = DBIx::QuickORM::Join->new(
        schema         => $schema,
        primary_source => $owners,
    )->left_join($link);
    my $fields     = [qw/a.id a.nickname b.id/];
    my $projection = $join->_projection($fields, undef);
    my $builder    = DBIx::QuickORM::SQLBuilder::Internal->new;
    my $sql        = $builder->qorm_select(
        source     => $join,
        fields     => $fields,
        projection => $projection,
    );

    is($projection->names, $fields, 'join projection retains stable qualified ORM names');
    like($sql->{statement}, qr/"a"\."owner_pk" AS "a\.id"/,           'join owner output uses alias.orm label');
    like($sql->{statement}, qr/"a"\."display_name" AS "a\.nickname"/, 'join renamed output keeps ORM field half');
    like($sql->{statement}, qr/"b"\."pet_pk" AS "b\.id"/,             'joined output uses its stable ORM field name');
};

done_testing;
