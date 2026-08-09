# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use Scalar::Util qw/reftype/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::Schema::Table::Column;
use DBIx::QuickORM::SQLBuilder::Internal;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;
use DBIx::QuickORM::Type::JSON;
use DBIx::QuickORM::Type::Raw;

{

    package Test::QORM::UpdateHooks::ImportOptions;
    use DBIx::QuickORM
        rename => {on_update       => 'when_updated'},
        skip   => {touch_on_update => 1},
        only   => [qw/on_update touch_on_update/];
}

{

    package Test::QORM::UpdateHooks::ReverseBindOrder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstractPlus';

    sub qorm_update {
        my $self     = shift;
        my $envelope = $self->SUPER::qorm_update(@_);
        @{$envelope->{bind}} = reverse @{$envelope->{bind}};
        return $envelope;
    }
}

{

    package Test::QORM::UpdateHooks::StatefulType;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $DEFLATIONS = 0;

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return undef unless defined $params{value};
        return $params{value} . '-' . ++$DEFLATIONS;
    }

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return $params{value};
    }

    sub qorm_affinity   { 'string' }
    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        return 1 unless defined($left) || defined($right);
        return 0 unless defined($left) && defined($right);
        return $left eq $right;
    }
}

subtest dsl_and_metadata_contract => sub {
    ok(Test::QORM::UpdateHooks::ImportOptions->can('when_updated'),     'on_update participates in DSL rename and only handling');
    ok(!Test::QORM::UpdateHooks::ImportOptions->can('on_update'),       'a renamed on_update export does not retain its original spelling');
    ok(!Test::QORM::UpdateHooks::ImportOptions->can('touch_on_update'), 'touch_on_update participates in DSL skip handling');

    my @dynamic = on_update sub { return 'dynamic' };
    is($dynamic[0],     'perl_on_update', 'on_update uses the perl_on_update metadata key in list context');
    is($dynamic[1]->(), 'dynamic',        'the dynamic callback is retained');

    my @static = on_update \'41 + 1';
    is($static[0],               'perl_on_update', 'static on_update uses the same metadata key');
    is(reftype($static[1]->()),  'SCALAR',         'a static literal is normalized to a one-result callback');
    is(${scalar $static[1]->()}, '41 + 1',         'the normalized callback retains the literal SQL');

    my @touch = touch_on_update;
    is($touch[0],               'perl_on_update',    'touch_on_update uses the same metadata key');
    is(${scalar $touch[1]->()}, 'CURRENT_TIMESTAMP', 'touch_on_update uses the database-clock literal');

    my $scalar = on_update sub { return 'scalar-context' };
    is($scalar->(), 'scalar-context', 'scalar DSL context yields the callback as the pair final value');

    my $expression = DBIx::QuickORM::SQLBuilder::Internal->new->literal(sql => '6 * 7', binds => []);
    my @structured = on_update $expression;
    ref_is($structured[1]->(), $expression, 'a producer-owned literal is accepted and normalized without cloning');

    my $blessed_data = bless {}, 'Test::QORM::UpdateHooks::TypedData';
    for my $bad ('plain', {}, [1, 2], $blessed_data) {
        like(
            dies { my @unused = on_update $bad },
            qr/on_update requires a coderef or recognized literal-write value/,
            'on_update rejects data that is not a callback or recognized literal',
        );
    }
    like(dies { my @unused = on_update() }, qr/requires exactly one/, 'on_update rejects a missing argument');
    like(
        dies {
            my @unused = on_update(sub { 1 }, sub { 2 })
        },
        qr/requires exactly one/,
        'on_update rejects extra arguments'
    );
    like(dies { my @unused = touch_on_update(1) }, qr/does not accept arguments/, 'touch_on_update rejects arguments');
};

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/update-hooks.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do(<<'    SQL');
        CREATE TABLE things (
            id            INTEGER PRIMARY KEY,
            name          TEXT,
            status        TEXT,
            updated_at    TEXT,
            skipped       TEXT,
            nullable      TEXT,
            bound_value   INTEGER,
            aaa_value      INTEGER,
            json_value    TEXT,
            dual_value    TEXT
        )
    SQL
    $dbh->do('CREATE TABLE mutating (id INTEGER PRIMARY KEY, name TEXT, status TEXT)');
    $dbh->do('CREATE TABLE plain_hooks (id INTEGER PRIMARY KEY, name TEXT, status TEXT)');
    $dbh->do('CREATE TABLE no_hooks (id INTEGER PRIMARY KEY, name TEXT)');
    $dbh->do('CREATE TABLE skipping_hooks (id INTEGER PRIMARY KEY, name TEXT, status TEXT)');
    $dbh->do('CREATE TABLE aliased_hooks (id INTEGER PRIMARY KEY, name TEXT, status TEXT)');
    $dbh->do('CREATE TABLE stateful_upserts (id INTEGER PRIMARY KEY, name TEXT, value TEXT, stable TEXT)');
    $dbh->do('CREATE TABLE positional_hooks (id INTEGER PRIMARY KEY, status TEXT, updated_at TEXT)');
    $dbh->do(<<'    SQL');
        CREATE TRIGGER mutating_after_update
        AFTER UPDATE ON mutating
        BEGIN
            UPDATE mutating SET status = 'DB' WHERE id = NEW.id;
        END
    SQL
    $dbh->disconnect;
}

my @status_results   = ('hooked');
my $status_calls     = 0;
my $skip_touch_calls = 0;
my $aliased_calls    = 0;
my $structured_expression;
my $json_hook_value = {z => 2, a => 1};

db update_hook_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm update_hook_orm => sub {
    db 'update_hook_db';
    autofill;
    schema update_hook_schema => sub {
        table things => sub {
            column status => sub {
                on_update sub {
                    $status_calls++;
                    return @status_results;
                };
            };
            column updated_at => sub { touch_on_update };
            column skipped    => sub {
                on_update sub { return }
            };
            column nullable => sub {
                on_update sub { return undef }
            };
            column bound_value => sub {
                on_update [\'? + 1', 41];
            };
            column aaa_value => sub {
                on_update sub { return $structured_expression };
            };
            column json_value => sub {
                type 'DBIx::QuickORM::Type::JSON';
                on_update sub { return $json_hook_value };
            };
            column dual_value => sub {
                default sub { return 'insert-default' };
                on_update sub { return 'update-hook' };
            };
        };

        table mutating => sub {
            column status => sub {
                on_update sub { return 'HOOK' }
            };
        };

        table plain_hooks => sub {
            column status => sub {
                on_update sub { return 'HOOK' }
            };
        };

        table skipping_hooks => sub {
            column status => sub {
                on_update sub {
                    $skip_touch_calls++;
                    return;
                };
            };
        };

        table aliased_hooks => sub {
            column my_status => sub {
                db_name 'status';
                on_update sub {
                    $aliased_calls++;
                    return 'HOOK';
                };
            };
        };

        table stateful_upserts => sub {
            column value => sub {
                type 'Test::QORM::UpdateHooks::StatefulType';
            };
            column stable => sub {
                default sub { return 'same' };
                on_update sub { return 'same' };
            };
        };

        table positional_hooks => sub {
            column status     => on_update(sub { return 'direct' });
            column updated_at => touch_on_update();
        };
    };
};

my $con = orm('update_hook_orm')->connect;
my $h   = $con->handle('things');

my $positional = $con->source('positional_hooks');
is($positional->column('status')->perl_on_update->(), 'direct', 'the positional column parser retains a direct on_update pair');
is(
    ${scalar $positional->column('updated_at')->perl_on_update->()},
    'CURRENT_TIMESTAMP',
    'the positional column parser retains a direct touch_on_update pair',
);

$structured_expression = $h->sql_builder->literal(
    sql   => '?',
    binds => [{field => 'name', value => 42}],
);

sub db_status {
    my ($id)  = @_;
    my $dbh   = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($got) = $dbh->selectrow_array('SELECT status FROM things WHERE id = ?', undef, $id);
    $dbh->disconnect;
    return $got;
}

sub make_row {
    my ($id, $name) = @_;
    return $h->insert({
        id          => $id,
        name        => $name,
        status      => 'before',
        updated_at  => undef,
        skipped     => 'keep',
        nullable    => 'before',
        bound_value => 0,
        aaa_value   => 0,
        json_value  => {before => 1},
    });
}

subtest row_bound_update_and_caller_precedence => sub {
    @status_results = ('hooked');
    my $row          = make_row(1, 'one');
    my $before_calls = $status_calls;

    $con->handle($row)->update({name => 'one-updated'});

    is($status_calls,              $before_calls + 1, 'an eligible dynamic hook runs exactly once');
    is($row->field('name'),        'one-updated',     'the explicit update landed');
    is($row->field('status'),      'hooked',          'a plain hook value landed');
    is($row->field('skipped'),     'keep',            'an empty callback result skipped its field');
    is($row->field('nullable'),    undef,             'one undef callback result wrote SQL NULL');
    is($row->field('bound_value'), 42,                'a bound static literal used the literal pipeline');
    is($row->field('aaa_value'),   42,                'a producer-owned hook literal used its exact-owner pipeline');
    is($row->field('json_value'),  {a => 1, z => 2},  'a generated data value used its Type pipeline');
    is($row->field('dual_value'),  'update-hook',     'the update hook is independent of the insert default');
    ok(defined($row->field('updated_at')) && !ref($row->field('updated_at')), 'touch_on_update read back a database value');

    $before_calls = $status_calls;
    $con->handle($row)->update({
        name        => 'manual-update',
        status      => undef,
        updated_at  => 'manual-stamp',
        dual_value  => 'manual-dual',
        bound_value => 7,
        aaa_value   => 8,
        json_value  => {manual => 1},
    });
    is($status_calls,              $before_calls,  'an explicit caller field suppresses its callback');
    is($row->field('status'),      undef,          'an explicit caller undef wins');
    is($row->field('updated_at'),  'manual-stamp', 'an explicit caller value suppresses static sugar');
    is($row->field('dual_value'),  'manual-dual',  'an explicit caller value suppresses the dual hook');
    is($row->field('bound_value'), 7,              'an explicit caller value suppresses a bound literal hook');
    is($row->field('aaa_value'),   8,              'an explicit caller value suppresses a producer-owned hook');
    is($row->field('json_value'),  {manual => 1},  'an explicit typed value suppresses its hook');
};

subtest aliased_caller_precedence_across_builders => sub {
    my @builders = qw/Internal SQLAbstract SQLAbstractPlus LiteralSQL/;
    my $id       = 100;

    for my $builder (@builders) {
        my $handle = $con->handle('aliased_hooks')->sql_builder($builder);
        my $row    = $handle->insert({id => ++$id, name => "start-$builder", status => 'insert physical'});
        is($row->field('my_status'), 'insert physical', "$builder insert canonicalizes a physical field spelling");

        my $before_calls = $aliased_calls;
        $con->handle($row)->sql_builder($builder)->update({status => 'update physical'});
        is($aliased_calls,           $before_calls,     "$builder update physical spelling suppresses the ORM-named hook");
        is($row->field('my_status'), 'update physical', "$builder update stores the explicit physical-spelling value");

        $row->field(status => 'touch pending physical');
        $before_calls = $aliased_calls;
        $con->handle($row)->sql_builder($builder)->touch;
        is($aliased_calls,           $before_calls,            "$builder touch pending physical spelling suppresses the hook");
        is($row->field('my_status'), 'touch pending physical', "$builder touch stores the pending physical-spelling value");

        $row->field(status => 'stale CAS pending physical');
        $before_calls = $aliased_calls;
        my $canonical_cas = $con->handle($row)->sql_builder($builder)->cas(
            ['name'],
            {name => "canonical-cas-$builder", my_status => 'canonical CAS'},
        );
        ok($canonical_cas, "$builder CAS with an ORM-spelling assignment wins over physical pending data");
        is($aliased_calls,           $before_calls,   "$builder ORM-spelling CAS recognizes alias-equivalent pending precedence");
        is($row->field('my_status'), 'canonical CAS', "$builder ORM-spelling CAS stores its explicit value");
        ok(!$row->has_pending, "$builder ORM-spelling CAS clears alias-equivalent physical pending data after a win");

        $row->field(status => 'second stale CAS pending physical');
        $before_calls = $aliased_calls;
        my $cas = $con->handle($row)->sql_builder($builder)->cas(
            ['name'],
            {name => "cas-$builder", status => 'cas physical'},
        );
        ok($cas, "$builder CAS with a physical-spelling assignment wins");
        is($aliased_calls,           $before_calls,  "$builder CAS physical spelling suppresses the hook");
        is($row->field('my_status'), 'cas physical', "$builder CAS stores the explicit physical-spelling value");
        ok(!$row->has_pending, "$builder CAS clears both spellings of its explicit assignments after a win");

        $row->field(status => 'touch CAS pending physical');
        $before_calls = $aliased_calls;
        my $touch_cas = $con->handle($row)->sql_builder($builder)->touch_cas(['my_status']);
        ok($touch_cas, "$builder touch_cas with pending physical spelling wins");
        is($aliased_calls,           $before_calls,                "$builder touch_cas pending physical spelling suppresses the hook");
        is($row->field('my_status'), 'touch CAS pending physical', "$builder touch_cas stores the pending physical-spelling value");
        ok(!$row->has_pending, "$builder touch_cas clears the original pending spelling after a win");

        $before_calls = $aliased_calls;
        like(
            dies {
                $con->handle($row)->sql_builder($builder)->update({my_status => 'ORM', status => 'physical'});
            },
            qr/update\(\) names field 'my_status' twice, as 'my_status' and as 'status'/,
            "$builder update rejects duplicate spellings deterministically",
        );
        is($aliased_calls, $before_calls, "$builder duplicate spellings are rejected before the hook runs");

        like(
            dies {
                $con->handle($row)->sql_builder($builder)->cas(
                    ['name'],
                    {name => "duplicate-$builder", my_status => 'ORM', status => 'physical'},
                );
            },
            qr/cas\(\) names field 'my_status' twice, as 'my_status' and as 'status'/,
            "$builder CAS rejects duplicate spellings deterministically",
        );

        $row->field(my_status => 'pending ORM');
        $row->field(status    => 'pending physical');
        is(
            $row->pending_fields,
            {my_status => 'pending physical'},
            "$builder physical setter overwrites the same canonical pending field",
        );
        $before_calls = $aliased_calls;
        $con->handle($row)->sql_builder($builder)->touch;
        is($aliased_calls,           $before_calls,      "$builder canonical pending field suppresses its hook");
        is($row->field('my_status'), 'pending physical', "$builder touch writes the final canonical pending value");

        like(
            dies {
                $handle->insert({id => $id + 10_000, name => 'duplicate insert', my_status => 'ORM', status => 'physical'});
            },
            qr/insert\(\) names field 'my_status' twice, as 'my_status' and as 'status'/,
            "$builder insert rejects duplicate spellings deterministically",
        );

        next if $builder eq 'SQLAbstract';

        $row->field(status => 'stale canonical-upsert pending physical');
        $before_calls = $aliased_calls;
        my $canonical_upsert = $handle->upsert({id => $id, name => "canonical-upsert-$builder", my_status => 'canonical upsert'});
        ref_is($canonical_upsert->row_identity, $row->row_identity, "$builder cached upsert deduplicates to the existing identity");
        is($aliased_calls,                        $before_calls,      "$builder ORM-spelling upsert suppresses the conflict hook");
        is($canonical_upsert->field('my_status'), 'canonical upsert', "$builder ORM-spelling upsert stores its explicit value");
        ok(!$canonical_upsert->has_pending, "$builder ORM-spelling upsert clears alias-equivalent physical pending data");
        ok(!$row->has_pending,              "$builder ORM-spelling upsert clears pending data through the original Row facade");

        $row->field(my_status => 'stale physical-upsert pending ORM');
        $before_calls = $aliased_calls;
        my $upsert = $handle->upsert({id => $id, name => "upsert-$builder", status => 'upsert physical'});
        is($aliased_calls,              $before_calls,     "$builder upsert physical spelling suppresses the conflict hook");
        is($upsert->field('my_status'), 'upsert physical', "$builder upsert stores the explicit physical-spelling value");
        ok(!$upsert->has_pending, "$builder physical-spelling upsert clears alias-equivalent ORM pending data");

        $row->field(status => 'stale hook-only upsert pending physical');
        $before_calls = $aliased_calls;
        my $hook_upsert = $handle->upsert({id => $id, name => "hook-upsert-$builder"});
        is($aliased_calls, $before_calls + 1, "$builder conflict-only hook runs for upsert");
        ok(
            !exists($hook_upsert->stored_data->{my_status}),
            "$builder ordinary upsert leaves its unobserved conflict-hook field absent from stored state",
        );
        is(
            $hook_upsert->field('my_status'),
            'stale hook-only upsert pending physical',
            "$builder canonical pending proposal remains the visible unsaved value",
        );
        is(
            $hook_upsert->pending_field('my_status'),
            'stale hook-only upsert pending physical',
            "$builder upsert preserves a conflict-only pending proposal",
        );
        ok($hook_upsert->has_pending, "$builder conflict-only pending proposal remains visible on the returned Row");
        ok($row->has_pending,         "$builder conflict-only pending proposal remains visible through the original Row facade");

        $row->field(status => 'stale refreshed-hook pending physical');
        $before_calls = $aliased_calls;
        my $refreshed_upsert = $handle->upsert_and_refresh({id => $id, name => "refreshed-hook-$builder"});
        is($aliased_calls,                               $before_calls + 1, "$builder conflict-only hook runs for upsert_and_refresh");
        is($refreshed_upsert->stored_field('my_status'), 'HOOK',            "$builder refreshed upsert publishes the conflict-hook value to stored state");
        is(
            $refreshed_upsert->field('my_status'),
            'stale refreshed-hook pending physical',
            "$builder refreshed canonical pending proposal remains the visible unsaved value",
        );
        is(
            $refreshed_upsert->pending_field('my_status'),
            'stale refreshed-hook pending physical',
            "$builder refreshed upsert preserves a conflict-only pending proposal",
        );
        ok($refreshed_upsert->has_pending, "$builder refreshed conflict-only proposal remains visible on the returned Row");
        ok($row->has_pending,              "$builder refreshed conflict-only proposal remains visible through the original Row facade");

        my $insert_id   = $id + 20_000;
        my $pending_new = $handle->vivify({id => $insert_id, name => "vivified-$builder"});
        $pending_new->field(status => 'insert-winning pending physical');
        $before_calls = $aliased_calls;
        my $inserted = $handle->upsert({id => $insert_id, name => "insert-winning-$builder"});
        ref_is($inserted->row_identity, $pending_new->row_identity, "$builder insert-winning upsert deduplicates to the vivified identity");
        is($aliased_calls, $before_calls + 1, "$builder insert-winning upsert invokes the possibly-unused conflict hook");
        is(
            $con->handle('aliased_hooks')->where({id => $insert_id})->data_only->one->{my_status},
            undef,
            "$builder insert arm does not apply the conflict-only hook result",
        );
        is(
            $inserted->pending_field('my_status'),
            'insert-winning pending physical',
            "$builder insert-winning upsert preserves pending data the executed arm did not write",
        );
        ok($pending_new->has_pending, "$builder insert-winning pending proposal remains visible through the original Row facade");

        like(
            dies {
                $handle->upsert({id => $id, name => 'duplicate', my_status => 'ORM', status => 'physical'});
            },
            qr/upsert\(\) names field 'my_status' twice, as 'my_status' and as 'status'/,
            "$builder upsert rejects duplicate spellings deterministically",
        );
    }
};

subtest row_save_and_row_update_paths => sub {
    @status_results = ('from-save');
    my $row = make_row(2, 'save-start');
    $row->field(name => 'saved');
    $row->save;
    is($row->field('status'), 'from-save', 'Row save applies update hooks through the Handle engine');

    @status_results = ('from-row-update');
    $row->update({name => 'row-updated'});
    is($row->field('status'), 'from-row-update', 'Row update applies update hooks through Row save');
};

subtest explicit_touch_paths => sub {
    @status_results = ('row-touch');
    my $row          = make_row(4, 'touch-row');
    my $before_calls = $status_calls;
    ref_is($row->touch, $row, 'Row touch returns the Row');
    is($status_calls,         $before_calls + 1, 'Row touch runs each eligible hook exactly once');
    is($row->field('status'), 'row-touch',       'Row touch publishes a plain hook value');
    ok(defined($row->field('updated_at')), 'Row touch reads back a literal hook value');

    $row->field(name   => 'pending-touch');
    $row->field(status => 'pending-wins');
    $before_calls = $status_calls;
    $row->touch;
    is($status_calls,         $before_calls,   'pending data suppresses its same-field hook during touch');
    is($row->field('name'),   'pending-touch', 'Row touch writes existing pending data');
    is($row->field('status'), 'pending-wins',  'the pending value wins over the hook');
    ok(!$row->has_pending, 'Row touch clears the pending data it writes');

    @status_results = ('handle-row-touch');
    my $handle_row = make_row(5, 'touch-handle-row');
    $before_calls = $status_calls;
    $con->handle($handle_row)->touch;
    is($status_calls,                $before_calls + 1,  'a Row-bound Handle touch runs the hook once');
    is($handle_row->field('status'), 'handle-row-touch', 'a Row-bound Handle touch updates its Row');

    @status_results = ('where-touch');
    my $where_row = make_row(6, 'touch-where');
    $before_calls = $status_calls;
    $h->where({id => 6})->touch;
    is($status_calls,               $before_calls + 1, 'a where-bound Handle touch runs the hook once');
    is($where_row->field('status'), 'where-touch',     'a cached Row reflects a where-bound touch');

    like(dies { $row->touch({}) }, qr/touch\(\) does not accept arguments/, 'Row touch rejects arguments');
    like(
        dies { $con->handle($row)->touch({}) },
        qr/touch\(\) does not accept arguments/,
        'Handle touch rejects arguments',
    );

    my $no_hooks = $con->handle('no_hooks');
    my $plain    = $no_hooks->insert({id => 1, name => 'plain'});
    like(dies { $plain->touch }, qr/touch\(\) produced no writable values/, 'Row touch without pending data or hooks croaks before SQL');
    like(
        dies { $no_hooks->where({id => 1})->touch },
        qr/touch\(\) produced no writable values/,
        'where-bound touch without values croaks before SQL',
    );
    $plain->field(name => 'pending-plain');
    ok(lives { $plain->touch }, 'pending data makes a touch valid without hooks');
    is($plain->field('name'), 'pending-plain', 'the no-hook touch writes its pending data');

    my $skipping     = $con->handle('skipping_hooks')->insert({id => 1, name => 'skip', status => 'before'});
    my $before_skips = $skip_touch_calls;
    like(
        dies { $skipping->touch },
        qr/touch\(\) produced no writable values/,
        'a touch whose every eligible hook skips croaks before SQL',
    );
    is($skip_touch_calls,          $before_skips + 1, 'the skipping hook was invoked exactly once');
    is($skipping->field('status'), 'before',          'the rejected skipping touch changed no data');
};

subtest skip_and_multiple_result_contract => sub {
    @status_results = ('hooked');
    my $row = make_row(3, 'arity');

    my $before_calls = $status_calls;
    like(
        dies { $con->handle($row)->update({}) },
        qr/Changes may not be empty/,
        'an accidentally empty ordinary update croaks before hook injection',
    );
    is($status_calls, $before_calls, 'the empty ordinary update invoked no hook');

    like(dies { $row->update({}) }, qr/Changes may not be empty/, 'an empty Row update is not a touch');
    like(dies { $row->update() },   qr/Changes may not be empty/, 'Row update without pending data croaks');
    like(
        dies { $row->update(undef) },
        qr/Changes must be a hashref or key\/value list/,
        'Row update undef has a deliberate invalid-input diagnostic',
    );
    is($status_calls, $before_calls, 'invalid Row update forms invoke no hook');

    $row->field(name => 'pending-update');
    $row->update;
    is($row->field('name'),   'pending-update', 'no-argument Row update writes existing pending data');
    is($row->field('status'), 'hooked',         'the pending Row update still applies hooks');

    @status_results = ();
    $con->handle($row)->update({name => 'skipped-status'});
    is($row->field('status'), 'hooked', 'an empty dynamic result leaves the existing value untouched');

    @status_results = qw/first second/;
    my $count = $h->count;
    like(
        dies { $con->handle($row)->update({name => 'must-not-land'}) },
        qr/perl_on_update for column 'status' returned more than one value/,
        'multiple hook results croak before SQL',
    );
    is($row->field('name'), 'skipped-status', 'the failed preparation did not alter the Row');
    is($h->count,           $count,           'the failed preparation did not execute a write');
    @status_results = ('hooked');
};

subtest cached_bulk_update => sub {
    my $one = make_row(10, 'bulk');
    my $two = make_row(11, 'bulk');
    $one->field(status => 'stale-pending');
    $con->handle('things', where => {name => 'bulk'})->update({name => 'bulk-updated'});

    is($one->field('status'), 'hooked', 'a cached bulk update publishes its plain hook value');
    is($two->field('status'), 'hooked', 'every cached matching Row receives the hook value');
    ok(!$one->has_pending,                       'the cached bulk update clears a pending proposal for its hook-added assignment');
    ok(!exists($one->stored_data->{updated_at}), 'a bulk literal result is cleared until observed');
    ok(defined($one->field('updated_at')),       'later access observes the bulk database timestamp');
};

subtest cas_win_and_loss => sub {
    my $row          = make_row(20, 'cas-v0');
    my $before_calls = $status_calls;
    like(
        dies { $con->handle($row)->cas(['name'], {}) },
        qr/cas\(\) changes may not be empty/,
        'an accidentally empty CAS change set croaks before hook injection',
    );
    is($status_calls, $before_calls, 'the empty CAS invoked no hook');

    my $win = $con->handle($row)->cas(['name'], {name => 'cas-v1'});
    ok($win, 'CAS with update hooks won');
    is($row->field('status'),      'hooked', 'a winning CAS publishes the plain hook value');
    is($row->field('bound_value'), 42,       'a winning CAS observes the literal hook result');

    $before_calls = $status_calls;
    my $lost = $con->handle($row)->cas({name => 'not-current'}, {name => 'cas-v2'});
    ok(!$lost, 'a mismatched CAS guard loses normally');
    is($status_calls,       $before_calls + 1, 'the hook ran before the CAS outcome was known');
    is($row->field('name'), 'cas-v1',          'a losing CAS did not publish its generated changes');
};

subtest cas_pending_fields_suppress_hooks_without_joining_the_write => sub {
    my $row = make_row(21, 'pending-row');
    $row->field(status => 'USER-PENDING');

    my $before_calls = $status_calls;
    my $win          = $con->handle($row)->cas(['name'], {name => 'pending-row-win'});
    ok($win, 'a Row-bound CAS with unrelated pending data wins');
    is($status_calls,                                   $before_calls,  'the pending hook field suppresses its callback');
    is($row->pending_field('status'),                   'USER-PENDING', 'the pending proposal survives the winning CAS');
    is($h->where({id => 21})->data_only->one->{status}, 'before',       'ordinary CAS did not add the pending proposal to SET');

    $before_calls = $status_calls;
    my $loss = $con->handle($row)->cas({name => 'not-current'}, {name => 'pending-row-loss'});
    ok(!$loss, 'the Row-bound CAS can lose with pending data');
    is($status_calls,                 $before_calls,  'the pending field also suppresses the hook before a loss');
    is($row->pending_field('status'), 'USER-PENDING', 'the pending proposal survives the losing CAS');

    my $where_row = make_row(22, 'pending-where');
    $where_row->field(status => 'WHERE-PENDING');
    $before_calls = $status_calls;
    my $where_win = $h->where({name => 'pending-where'})->cas($where_row, {name => 'pending-where-win'});
    ok($where_win, 'a where-bound CAS with a pending Row wins');
    is($status_calls,                                   $before_calls,   'where-bound pending data suppresses its hook');
    is($where_row->pending_field('status'),             'WHERE-PENDING', 'where-bound pending data survives a win');
    is($h->where({id => 22})->data_only->one->{status}, 'before',        'where-bound ordinary CAS leaves the pending value out of SET');

    $before_calls = $status_calls;
    my $where_loss = $h->where({name => 'not-current'})->cas($where_row, {name => 'pending-where-loss'});
    ok(!$where_loss, 'the where-bound CAS can lose with pending data');
    is($status_calls,                       $before_calls,   'where-bound pending data suppresses the hook before a loss');
    is($where_row->pending_field('status'), 'WHERE-PENDING', 'where-bound pending data survives a loss');
};

subtest explicit_touch_cas_paths => sub {
    @status_results = ('hook-only-cas');
    my $row          = make_row(25, 'touch-cas-row');
    my $before_calls = $status_calls;

    my $hook_only;
    my $hook_only_warnings = warnings {
        $hook_only = $row->touch_cas(['name']);
    };
    ok($hook_only, 'Row touch_cas can win using only hook assignments');
    is($status_calls,         $before_calls + 1, 'hook-only touch_cas invokes the hook exactly once');
    is($row->field('status'), 'hook-only-cas',   'hook-only touch_cas publishes the winning hook value');
    like(
        join("\n", @$hook_only_warnings),
        qr/touch_cas\(\) changes do not advance any guard column/,
        'hook assignments outside the guard preserve the concurrency warning',
    );

    @status_results = ('hook-advances');
    my $advanced;
    my $advanced_warnings = warnings {
        $advanced = $row->touch_cas(['status']);
    };
    ok($advanced, 'a hook can advance its guarded field');
    is($advanced_warnings,    [],              'an advancing hook assignment emits no concurrency warning');
    is($row->field('status'), 'hook-advances', 'the advancing hook value is stored');

    $row->field(name   => 'pending-advance');
    $row->field(status => 'pending-suppresses-hook');
    $before_calls = $status_calls;
    my $pending;
    my $pending_warnings = warnings {
        $pending = $row->touch_cas(['name']);
    };
    ok($pending, 'Row touch_cas includes existing pending assignments');
    is($pending_warnings,     [],                        'a differing pending guard assignment advances without warning');
    is($status_calls,         $before_calls,             'pending status suppresses its hook');
    is($row->field('name'),   'pending-advance',         'pending guard value reaches the database');
    is($row->field('status'), 'pending-suppresses-hook', 'pending hook field wins');
    ok(!$row->has_pending, 'a winning touch_cas clears the pending values it wrote');

    @status_results = ('must-not-publish');
    $before_calls   = $status_calls;
    my $lost;
    my $lost_warnings = warnings {
        $lost = $row->touch_cas({name => 'not-current'});
    };
    ok(!$lost, 'Row touch_cas reports a normal loss');
    is($status_calls,         $before_calls + 1,         'the hook runs before a touch_cas loss is known');
    is($row->field('status'), 'pending-suppresses-hook', 'a losing touch_cas publishes no hook value');
    like(join("\n", @$lost_warnings), qr/do not advance any guard column/, 'a losing non-advancing touch still warns');

    @status_results = ('handle-touch-cas');
    my $handle_row    = make_row(26, 'touch-cas-handle');
    my $handle_result = $con->handle($handle_row)->touch_cas(['status']);
    ok($handle_result, 'a Row-bound Handle touch_cas wins');
    is($handle_row->field('status'), 'handle-touch-cas', 'the Row-bound Handle publishes its hook');

    @status_results = ('where-touch-cas');
    my $where_row = make_row(27, 'touch-cas-where');
    $where_row->field(name => 'where-pending');
    my $where_result = $h->where({status => 'before'})->touch_cas($where_row);
    ok($where_result, 'a where-bound Handle touch_cas accepts a Row');
    is($where_row->field('name'),   'where-pending',   'the where-bound form includes pending data');
    is($where_row->field('status'), 'where-touch-cas', 'the where-bound form also includes hooks');

    like(dies { $row->touch_cas() }, qr/requires exactly one guard input/, 'Row touch_cas rejects a missing input');
    like(
        dies { $row->touch_cas(['name'], {}) },
        qr/requires exactly one guard input/,
        'Row touch_cas rejects a changes argument',
    );
    like(
        dies { $con->handle($row)->touch_cas() },
        qr/requires exactly one guard or Row input/,
        'Handle touch_cas rejects a missing input',
    );
    like(
        dies { $con->handle($row)->touch_cas(['name'], {}) },
        qr/requires exactly one guard or Row input/,
        'Handle touch_cas rejects a changes argument',
    );
    like(
        dies { $con->handle($row)->forked->touch_cas(['name']) },
        qr/touch_cas\(\) is not supported with forked handles/,
        'forked touch_cas remains unsupported',
    );

    my $no_hooks = $con->handle('no_hooks');
    my $plain    = $no_hooks->insert({id => 2, name => 'plain-cas'});
    like(
        dies { $plain->touch_cas(['name']) },
        qr/touch_cas\(\) produced no writable assignments/,
        'touch_cas without pending data or hooks croaks before SQL',
    );
    $plain->field(name => 'plain-cas-pending');
    ok($plain->touch_cas(['name']), 'pending data makes touch_cas valid without hooks');
    is($plain->field('name'), 'plain-cas-pending', 'the no-hook CAS touch writes its pending value');

    my $skipping     = $con->handle('skipping_hooks')->insert({id => 2, name => 'skip-cas', status => 'before'});
    my $before_skips = $skip_touch_calls;
    like(
        dies { $skipping->touch_cas(['name']) },
        qr/touch_cas\(\) produced no writable assignments/,
        'a CAS touch whose every hook skips croaks before SQL',
    );
    is($skip_touch_calls, $before_skips + 1, 'the CAS touch invokes a skipping hook exactly once');
};

subtest touch_cas_uses_the_selected_ancestor_state => sub {
    my $plain = $con->handle('no_hooks');
    my $row   = $plain->insert({id => 28, name => 'ancestor-start'});

    my @statements;
    my $capture = 0;
    $con->add_query_hook(sub {
        my $event = shift;
        push @statements => $event->{statement} if $capture;
    });

    my $outer = $con->txn;
    $row->refresh;
    $row->field(name => 'ancestor-pending');

    my $inner = $con->txn;
    my $scope = $con->_current_row_scope;
    ok(!$scope->state_for($row), 'the newer savepoint starts without materializing a RowState');

    $capture = 1;
    my $result = $row->touch_cas(['name']);
    $capture = 0;

    ok($result,                 'touch_cas wins from pending data in the closest stored ancestor');
    ok($scope->state_for($row), 'the winning write installs its result in the selected savepoint');
    is([grep { m{\ASELECT\b}i } @statements], [],                 'touch_cas does not issue a read to materialize the newer frame');
    is($row->field('name'),                   'ancestor-pending', 'the ancestor pending assignment is published');

    $inner->rollback;
    is($row->pending_field('name'), 'ancestor-pending', 'rolling back the savepoint restores the ancestor pending proposal');
    $outer->rollback;
};

subtest cas_guard_advance_classifies_hook_values => sub {
    my $row = make_row(23, 'typed-guard');
    $con->handle($row)->update({name => 'typed-equal-ready', json_value => {a => 1, z => 2}});

    $json_hook_value = bless {z => 2, a => 1}, 'Test::QORM::UpdateHooks::BlessedJSON';

    my $equal_result;
    my $equal_warnings = warnings {
        $equal_result = $con->handle($row)->cas(['json_value'], {name => 'typed-equal'});
    };
    ok($equal_result, 'CAS with an equal typed hook value still executes');
    like(join("\n", @$equal_warnings), qr/do not advance any guard column/, 'an equal blessed reference hook is compared after Type deflation and warns');
    $json_hook_value = {z => 2, a => 1};

    $con->handle($row)->update({name => 'typed-different-ready', json_value => {different => 1}});
    my $different_result;
    my $different_warnings = warnings {
        $different_result = $con->handle($row)->cas(['json_value'], {name => 'typed-different'});
    };
    ok($different_result, 'CAS with a different typed hook value wins');
    is($different_warnings, [], 'a different plain reference-valued hook advances the guard without warning');

    $con->handle($row)->update({name => 'raw-equal-ready', status => 'before'});
    @status_results = (DBIx::QuickORM::Type::Raw->new('before'));
    my $raw_result;
    my $raw_warnings = warnings {
        $raw_result = $con->handle($row)->cas(['status'], {name => 'raw-equal'});
    };
    ok($raw_result, 'CAS with an equal per-value Raw hook still executes');
    like(join("\n", @$raw_warnings), qr/do not advance any guard column/, 'an equal Raw hook is compared by the database value it carries');
    @status_results = ('hooked');

    my $reversed = make_row(24, 'reversed-binds');
    @status_results = ('after');
    my $reversed_result;
    my $reversed_warnings = warnings {
        $reversed_result = $con->handle($reversed)->sql_builder(Test::QORM::UpdateHooks::ReverseBindOrder->new)->cas(['status'], {name => 'reversed-binds-updated', aaa_value => 0});
    };
    ok($reversed_result, 'CAS through a producer with an unordered bind array wins');
    is($reversed_warnings,                              [],      'parameter order identifies the advancing SET value independently of bind-array order');
    is($reversed->field('status'),                      'after', 'the cached Row receives the SET value selected by parameter order');
    is($h->where({id => 24})->data_only->one->{status}, 'after', 'the cached value agrees with the database after reordered binds');
    @status_results = ('hooked');

    $con->handle($row)->update({name => 'same-guard', aaa_value => 0});
    my $embedded_result;
    my $embedded_warnings = warnings {
        $embedded_result = $con->handle($row)->cas(['name'], {name => 'same-guard'});
    };
    ok($embedded_result, 'CAS with a non-advancing assignment and an unrelated embedded field bind still executes');
    like(
        join("\n", @$embedded_warnings),
        qr/do not advance any guard column/,
        'an expression bind carrying field Type metadata does not masquerade as the guard assignment',
    );
    is($row->field('name'), 'same-guard', 'an embedded field bind does not corrupt cached state for its metadata field');

    $con->handle($row)->update({name => 'literal-ready', bound_value => 42});
    my $literal_result;
    my $literal_warnings = warnings {
        $literal_result = $con->handle($row)->cas(['bound_value'], {name => 'literal-computed'});
    };
    ok($literal_result, 'CAS with a literal hook value wins');
    is($literal_warnings, [], 'a database-computed literal hook counts as advancing the guard');
};

subtest upsert_arms_and_precedence => sub {
    make_row(30, 'existing');
    my $before_calls = $status_calls;
    my $conflict     = $h->upsert({id => 30, name => 'conflict'});
    is($status_calls,                   $before_calls + 1, 'upsert prepares the hook once before its arm is known');
    is($conflict->field('status'),      'hooked',          'the conflict arm uses the plain hook');
    is($conflict->field('dual_value'),  'update-hook',     'a Perl insert default does not suppress the conflict hook');
    is($conflict->field('bound_value'), 42,                'the conflict arm uses the literal hook');
    ok(defined($conflict->field('updated_at')), 'the conflict arm uses timestamp sugar');

    $before_calls = $status_calls;
    my $insert = $h->upsert({id => 31, name => 'insert'});
    is($status_calls,                 $before_calls + 1, 'an insert-winning upsert still prepares its unused hook');
    is($insert->field('status'),      undef,             'the insert arm does not apply the conflict-only hook');
    is($insert->field('dual_value'),  'insert-default',  'the insert arm uses its Perl default');
    is($insert->field('bound_value'), undef,             'a conflict-only literal does not enter the insert list');
    is($insert->field('updated_at'),  undef,             'timestamp sugar remains conflict-only');

    $before_calls = $status_calls;
    my $manual = $h->upsert({id => 30, name => 'manual-conflict', status => undef, dual_value => 'manual'});
    is($status_calls,                $before_calls, 'an explicit upsert field suppresses its update hook');
    is($manual->field('status'),     undef,         'explicit undef wins in both upsert arms');
    is($manual->field('dual_value'), 'manual',      'an explicit value wins over both default and hook');

    my $pending = $h->vivify({id => 32, name => 'pending', status => undef});
    $before_calls = $status_calls;
    my $from_row = $h->row($pending)->upsert;
    is($status_calls,              $before_calls, 'pending Row data has caller precedence for upsert hooks');
    is($from_row->field('status'), undef,         'pending Row undef remains explicit');

    @status_results = qw/first second/;
    like(
        dies { $h->upsert({id => 33, name => 'invalid'}) },
        qr/perl_on_update for column 'status' returned more than one value/,
        'upsert callback failure occurs before SQL even when insert could win',
    );
    is($h->one({id => 33}), undef, 'the failed upsert inserted nothing');
    @status_results = ('hooked');

    my $stateful_h = $con->handle('stateful_upserts');
    my $stateful   = $stateful_h->insert({id => 34, name => 'stateful-before', value => 'original'});
    $Test::QORM::UpdateHooks::StatefulType::DEFLATIONS = 0;
    my $stateful_result = $stateful_h->upsert({id => 34, name => 'stateful-after', value => 'arm'});
    my $database_result = $stateful_h->where({id => 34})->data_only->one->{value};
    is($database_result, 'arm-2', 'the conflict arm stores its independently deflated value');
    ok(!exists($stateful_result->stored_data->{value}), 'differing upsert-arm observations leave cached state unknown');
    is($stateful_result->raw_field('value'), 'arm-2', 'lazy readback observes the conflict-winning value');
    ref_is($stateful_result->row_identity, $stateful->row_identity, 'the conflict result still reuses the cached Row identity');

    my $fork_stateful = $stateful_h->insert({id => 36, name => 'fork-before', value => 'original'});
    $Test::QORM::UpdateHooks::StatefulType::DEFLATIONS = 0;
    my $fork_result   = $stateful_h->forked->upsert({id => 36, name => 'fork-after', value => 'fork-arm'});
    my $fork_stored   = $fork_result->stored_data;
    my $fork_database = $stateful_h->where({id => 36})->data_only->one->{value};
    is($fork_database, 'fork-arm-2', 'a forked conflict arm stores its independently deflated value');
    ok(!exists($fork_stored->{value}), 'fork completion relays differing upsert-arm provenance to the cached Row');
    is($fork_result->raw_field('value'), 'fork-arm-2', 'forked lazy readback observes the conflict-winning value');
    ref_is($fork_result->row_identity, $fork_stateful->row_identity, 'the forked conflict result reuses the cached Row identity');

    my $agreeing        = $stateful_h->insert({id => 35, name => 'agree-before', value => 'plain', stable => 'old'});
    my $agreeing_result = $stateful_h->upsert({id => 35, name => 'agree-after',  value => 'plain'});
    ref_is($agreeing_result->row_identity, $agreeing->row_identity, 'the agreeing upsert arms retain the cached Row identity');
    is($agreeing_result->stored_data->{stable}, 'same', 'agreeing insert and conflict assignments publish their exact shared value');
};

subtest mutating_table_distrusts_plain_hook_input => sub {
    my $mutating = $con->handle('mutating');
    my $row      = $mutating->insert({id => 1, name => 'before', status => 'before'});
    $con->handle($row)->update({name => 'after'});

    ok(!exists($row->stored_data->{status}), 'a mutating Table does not publish the submitted plain hook value');
    is($row->field('status'), 'DB', 'later access observes the trigger-owned value');
};

subtest upsert_clears_unobserved_conflict_only_state => sub {
    my $plain = $con->handle('plain_hooks');
    my $row   = $plain->insert({id => 1, name => 'before', status => 'before'});
    my $same  = $plain->upsert({id => 1, name => 'after'});

    ref_is($same->row_identity, $row->row_identity, 'the conflict upsert resolved to the cached Row');
    ok(!exists($same->stored_data->{status}), 'an unobserved conflict-only value is not published from its callback');
    is($same->field('status'), 'HOOK', 'later access observes the conflict arm value');

    my $insert = $plain->upsert({id => 2, name => 'insert'});
    ok(!exists($insert->stored_data->{status}), 'the same unknown-state rule is safe when the insert arm wins');
    is($insert->field('status'), undef, 'later access observes that the insert arm did not use the hook');
};

subtest async_row_update => sub {
    no warnings qw/once redefine/;
    local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
    local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
    local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };

    @status_results = ('hooked');
    my $async = make_row(40, 'async');
    my $sth   = $con->handle($async)->async->update({name => 'async-updated'});
    $sth->result;
    is($async->field('status'), 'hooked', 'async completion publishes a plain hook value');
    ok(!exists($async->stored_data->{updated_at}), 'async completion clears an unobserved literal hook result');
    ok(defined($async->field('updated_at')),       'later access observes the async timestamp');

    @status_results = ('async-touch');
    my $touched   = make_row(42, 'async-touch');
    my $touch_sth = $con->handle($touched)->async->touch;
    $touch_sth->result;
    is($touched->field('status'), 'async-touch', 'async Row touch publishes its hook value on completion');

    @status_results = ('async-touch-cas');
    my $cas_row    = make_row(44, 'async-touch-cas');
    my $cas_result = $con->handle($cas_row)->async->touch_cas(['status']);
    ok($cas_result, 'async touch_cas resolves as a win');
    is($cas_row->field('status'), 'async-touch-cas', 'async touch_cas publishes its hook value on resolution');

    # The stubbed async_result cannot report a loss, so the resolution above
    # proves plumbing rather than the write. Read the database directly.
    is(db_status(44), 'async-touch-cas', 'the async touch_cas statement reached the database');
};

subtest aside_touch_cas => sub {
    no warnings qw/once redefine/;
    local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
    local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
    local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };

    @status_results = ('aside-touch-cas');
    my $row    = make_row(45, 'aside-touch-cas');
    my $result = $con->handle($row)->aside->touch_cas(['status']);
    ok($result, 'aside touch_cas resolves as a win');
    is($row->field('status'), 'aside-touch-cas', 'aside touch_cas publishes its hook value on resolution');
    is(db_status(45),         'aside-touch-cas', 'the aside touch_cas statement reached the database');
};

subtest forked_row_update => sub {
    @status_results = ('hooked');
    my $forked = make_row(41, 'forked');
    {
        my $fork_sth = $con->handle($forked)->forked->update({name => 'forked-updated'});
        ok($fork_sth->DOES('DBIx::QuickORM::Role::Async'), 'forked hook update returns a deferred statement');
    }
    is($forked->field('status'), 'hooked', 'fork completion publishes a plain hook value');
    ok(!exists($forked->stored_data->{updated_at}), 'fork completion clears an unobserved literal hook result');
    ok(defined($forked->field('updated_at')),       'later access observes the forked timestamp');

    @status_results = ('fork-touch');
    my $touched = make_row(43, 'fork-touch');
    {
        my $touch_sth = $con->handle($touched)->forked->touch;
        ok($touch_sth->DOES('DBIx::QuickORM::Role::Async'), 'forked touch returns a deferred statement');
    }
    is($touched->field('status'), 'fork-touch', 'fork completion publishes the touch hook value');
};

done_testing;
