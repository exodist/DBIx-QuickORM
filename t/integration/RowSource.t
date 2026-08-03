# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;

package Local::SyntheticSource {
    use parent 'DBIx::QuickORM::Schema::Table';

    sub from {
        my $class = shift;
        my ($source, %params) = @_;
        return bless(
            {
                %$source,
                _local_row_source => $source,
                %params,
            },
            $class,
        );
    }

    sub row_source { $_[0]->{_local_row_source} }

    sub is_writable { 0 }
}

package Local::ProjectionSource {
    use parent -norequire, 'Local::SyntheticSource';

    sub _projection {
        my $self       = shift;
        my $projection = $self->SUPER::_projection(@_);
        my $mutator    = $self->{_local_projection_mutator} or return $projection;
        my $records    = $projection->records;
        $mutator->($records);
        return DBIx::QuickORM::Projection->new(
            records  => $records,
            complete => $projection->is_complete,
        );
    }
}

package Local::CroakSQLSource {
    use parent 'DBIx::QuickORM::Schema::Table';
    use Carp qw/croak/;
    sub field_sql_type { croak 'SQL type unavailable' }
}

package Local::UnstringifiableError {
    use overload q{""} => sub { die "replacement stringification error" }, fallback => 1;
}

package Local::UnstringifiableAffinitySource {
    use parent 'DBIx::QuickORM::Schema::Table';

    sub field_affinity {
        my $self = shift;
        die bless {}, 'Local::UnstringifiableError';
    }
}

package Local::UnstringifiableSQLSource {
    use parent 'DBIx::QuickORM::Schema::Table';

    sub field_sql_type {
        my $self = shift;
        die bless {}, 'Local::UnstringifiableError';
    }
}

package main;

my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/row-source.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT NOT NULL, note TEXT)');
    $dbh->do(q{INSERT INTO items (id, name, note) VALUES (1, 'one', 'first note'), (2, 'two', 'second note')});
    $dbh->disconnect;
}

my $con          = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, dedup => 1, cache => 1);
my $row_source   = $con->source('items');
my $query        = Local::SyntheticSource->from($row_source);
my $storage_hint = qr/check_row_source_storage\(0\).*known to be safe for the Row source's Type/;

sub cloned_columns {
    my ($source, $changes) = @_;
    return {
        map {
            my $name = $_;
            $name => $source->column($name)->clone(%{$changes->{$name} // {}})
        } $source->column_names
    };
}

subtest default_source_contract => sub {
    ref_is($row_source->row_source, $row_source, 'ordinary sources materialize themselves by default');
};

subtest cross_source_storage_contract => sub {
    my $affinity_query = Local::SyntheticSource->from(
        $row_source,
        columns => cloned_columns($row_source, {name => {affinity => 'binary'}}),
    );
    like(
        dies { my @unused = $con->handle($affinity_query)->_row_materialization },
        $storage_hint,
        'strict materialization rejects an affinity mismatch and identifies the escape hatch',
    );
    ok(
        lives { my @unused = $con->handle($affinity_query)->check_row_source_storage(0)->_row_materialization },
        'the escape hatch bypasses a known affinity mismatch',
    );

    my $sql_type_query = Local::SyntheticSource->from(
        $row_source,
        columns => cloned_columns($row_source, {name => {sql_type => 'BLOB'}}),
    );
    like(
        dies { my @unused = $con->handle($sql_type_query)->_row_materialization },
        $storage_hint,
        'strict materialization rejects a concrete SQL-type mismatch and identifies the escape hatch',
    );
    ok(
        lives { my @unused = $con->handle($sql_type_query)->check_row_source_storage(0)->_row_materialization },
        'the escape hatch bypasses a known SQL-type mismatch',
    );

    my $unknown_sql_type = Local::SyntheticSource->from(
        $row_source,
        columns => cloned_columns($row_source, {name => {sql_type => undef}}),
    );
    ok(
        lives { my @unused = $con->handle($unknown_sql_type)->_row_materialization },
        'one honestly unknown SQL type is tolerated in strict mode',
    );

    my $missing_affinity = Local::SyntheticSource->from(
        $row_source,
        columns => cloned_columns($row_source, {name => {affinity => undef, type => undef}}),
    );
    like(
        dies { my @unused = $con->handle($missing_affinity)->_row_materialization },
        $storage_hint,
        'strict materialization rejects an absent query affinity aspect with the escape-hatch diagnostic',
    );
    ok(
        lives { my @unused = $con->handle($missing_affinity)->check_row_source_storage(0)->_row_materialization },
        'the escape hatch bypasses absent query storage metadata',
    );

    my $metadata_less_row = $row_source->clone(
        columns => cloned_columns($row_source, {name => {affinity => undef, type => undef}}),
    );
    my $lookup_query = Local::SyntheticSource->from(
        $metadata_less_row,
        columns => cloned_columns($row_source, {}),
    );
    my $affinity_lookup_error = dies { my @unused = $con->handle($lookup_query)->_row_materialization };
    like($affinity_lookup_error, $storage_hint,                                   'a croaking Row-source affinity lookup identifies the escape hatch');
    like($affinity_lookup_error, qr/No affinity specified, and no type provided/, 'the converted affinity diagnostic retains the underlying exception');
    ok(
        lives { my @unused = $con->handle($lookup_query)->check_row_source_storage(0)->_row_materialization },
        'the escape hatch skips the croaking Row-source storage lookup itself',
    );

    my $croaking_sql_row = $row_source->clone;
    bless $croaking_sql_row, 'Local::CroakSQLSource';
    my $sql_lookup_query = Local::SyntheticSource->from($croaking_sql_row);
    my $sql_lookup_error = dies { my @unused = $con->handle($sql_lookup_query)->_row_materialization };
    like($sql_lookup_error, $storage_hint,            'a croaking Row-source SQL-type lookup identifies the escape hatch');
    like($sql_lookup_error, qr/SQL type unavailable/, 'the converted SQL-type diagnostic retains the underlying exception');
    ok(
        lives { my @unused = $con->handle($sql_lookup_query)->check_row_source_storage(0)->_row_materialization },
        'the escape hatch skips the croaking Row-source SQL-type lookup itself',
    );

    my $unstringifiable_affinity_row = $row_source->clone;
    bless $unstringifiable_affinity_row, 'Local::UnstringifiableAffinitySource';
    my $unstringifiable_affinity_query = Local::SyntheticSource->from($unstringifiable_affinity_row);
    my $unstringifiable_affinity_error = dies {
        my @unused = $con->handle($unstringifiable_affinity_query)->_row_materialization;
    };
    like($unstringifiable_affinity_error, qr/does not provide usable affinity metadata/,                             'an unstringifiable affinity exception retains the public diagnostic');
    like($unstringifiable_affinity_error, qr/Exception could not be stringified: replacement stringification error/, 'an unstringifiable affinity exception is described safely');

    my $unstringifiable_sql_row = $row_source->clone;
    bless $unstringifiable_sql_row, 'Local::UnstringifiableSQLSource';
    my $unstringifiable_sql_query = Local::SyntheticSource->from($unstringifiable_sql_row);
    my $unstringifiable_sql_error = dies {
        my @unused = $con->handle($unstringifiable_sql_query)->_row_materialization;
    };
    like($unstringifiable_sql_error, qr/does not provide usable SQL-type metadata/,                             'an unstringifiable SQL-type exception retains the public diagnostic');
    like($unstringifiable_sql_error, qr/Exception could not be stringified: replacement stringification error/, 'an unstringifiable SQL-type exception is described safely');
};

subtest storage_override_keeps_structural_and_type_checks => sub {
    my $without_note = cloned_columns($row_source, {});
    delete $without_note->{note};
    my $field_row   = $row_source->clone(columns => $without_note);
    my $field_query = Local::SyntheticSource->from(
        $field_row,
        columns => cloned_columns($row_source, {}),
    );
    my $field_error = dies {
        my @unused = $con->handle($field_query)->check_row_source_storage(0)->_row_materialization;
    };
    like($field_error, qr/is not a field on Row source/, 'the override does not bypass field mapping');
    unlike($field_error, qr/check_row_source_storage/, 'field-mapping errors do not advertise the storage override');

    my $missing_type = Local::ProjectionSource->from(
        $row_source,
        _local_projection_mutator => sub {
            my ($records) = @_;
            delete $_->{type} for grep { ($_->{name} // '') eq 'name' } @$records;
        },
    );
    my $missing_type_error = dies {
        my @unused = $con->handle($missing_type)->check_row_source_storage(0)->_row_materialization;
    };
    like($missing_type_error, qr/does not provide type metadata/, 'the override does not bypass Type-metadata presence');
    unlike($missing_type_error, qr/check_row_source_storage/, 'missing Type metadata does not advertise the storage override');

    my $missing_sql_type = Local::ProjectionSource->from(
        $row_source,
        _local_projection_mutator => sub {
            my ($records) = @_;
            delete $_->{sql_type} for grep { ($_->{name} // '') eq 'name' } @$records;
        },
    );
    my $missing_sql_type_error = dies {
        my @unused = $con->handle($missing_sql_type)->_row_materialization;
    };
    like($missing_sql_type_error, qr/does not provide SQL-type metadata/, 'strict mode requires the query SQL-type aspect');
    like($missing_sql_type_error, $storage_hint,                          'missing SQL-type metadata advertises the storage override');
    ok(
        lives { my @unused = $con->handle($missing_sql_type)->check_row_source_storage(0)->_row_materialization },
        'the storage override bypasses a missing query SQL-type aspect',
    );

    require DBIx::QuickORM::Type::JSON;
    my $type_query = Local::SyntheticSource->from(
        $row_source,
        columns => cloned_columns($row_source, {name => {type => 'DBIx::QuickORM::Type::JSON'}}),
    );
    my $type_error = dies {
        my @unused = $con->handle($type_query)->check_row_source_storage(0)->_row_materialization;
    };
    like($type_error, qr/incompatible type metadata/, 'the override does not bypass Type identity');
    unlike($type_error, qr/check_row_source_storage/, 'Type-identity errors do not advertise the storage override');
};

subtest complete_projection_uses_row_source_identity => sub {
    my $handle = $con->handle($query);
    my $sth    = $handle->_do_select;

    ref_is($sth->source,     $query,      'statement retains the structural query source');
    ref_is($sth->row_source, $row_source, 'statement carries the effective Row source explicitly');
    ok($sth->row_identity, 'complete projection authorizes identity-map placement');
    $sth->set_done;

    my $synthetic = $handle->one({id => 1});
    my $ordinary  = $con->handle($row_source)->one({id => 1});
    ref_is($synthetic->source, $row_source, 'materialized Row carries the effective source');
    ref_is(
        $synthetic->row_identity,
        $ordinary->row_identity,
        'synthetic and ordinary reads share the RowScope identity entry',
    );
};

subtest incomplete_projection_is_detached => sub {
    my $handle = $con->handle($query)->fields(['*']);
    my $sth    = $handle->_do_select;
    ok(!$sth->row_identity, 'opaque projection does not authorize identity placement');
    $sth->set_done;

    my $snapshot = $handle->one({id => 1});
    my $managed  = $con->handle($row_source)->one({id => 1});
    ref_is($snapshot->source, $row_source, 'detached result still carries the effective Row source');
    ok($snapshot->_detached, 'opaque result is an immutable detached snapshot');
    ref_is_not($snapshot, $managed, 'opaque result does not impersonate the canonical cached Row');
};

subtest ordinary_incomplete_projection_is_detached => sub {
    my $handle = $con->handle($row_source)->fields(['id AS id', 'name']);
    my $sth    = $handle->_do_select;
    ok(!$sth->row_identity, 'ordinary opaque projection does not authorize identity placement');
    $sth->set_done;

    my $snapshot = $handle->one({id => 1});
    my $managed  = $con->handle($row_source)->one({id => 1});
    ok($snapshot->_detached, 'ordinary opaque result is an immutable detached snapshot');
    ref_is_not(
        $snapshot->row_identity,
        $managed->row_identity,
        'a primary-key-labelled opaque output does not impersonate canonical identity',
    );
};

subtest cache_operations_use_effective_row_source => sub {
    my $handle = $con->handle($query);
    my $first  = $handle->by_id(2);
    $con->dbh->do(q{UPDATE items SET name = 'changed' WHERE id = 2});

    my $cached = $handle->by_id(2);
    ref_is(
        $cached->row_identity,
        $first->row_identity,
        'by_id through a synthetic source finds the effective Row source cache entry',
    );
    is($cached->field('name'), 'two', 'the cache hit avoids an unrequested refresh');

    $con->invalidate_rows($query, 2);
    my $fresh = $handle->by_id(2);
    ref_is_not($fresh, $cached, 'invalidation through a synthetic source retires the cached facade');
    is($fresh->field('name'), 'changed', 'the next lookup observes the database after invalidation');
};

subtest complete_projection_requires_primary_key => sub {
    like(
        dies { my $invalid = $con->handle($query)->fields(['name'])->one },
        qr/explicitly omits primary-key field 'id'/,
        'derived Row queries reject an enumerable projection missing a primary-key member',
    );

    like(
        dies { my $invalid = $con->handle($row_source)->fields(['name'])->one },
        qr/explicitly omits primary-key field 'id'/,
        'ordinary Row queries reject an enumerable projection missing a primary-key member',
    );
};

subtest row_bound_partial_projection_uses_established_identity => sub {
    my $row     = $con->handle($row_source)->by_id(1);
    my $partial = $con->handle($row)->fields(['name'])->one;

    ref_is($partial->row_identity, $row->row_identity, 'bound partial fetch retains the canonical Row identity');
    ok(!$partial->_detached, 'bound partial fetch remains managed');
    is(
        $partial->raw_stored_fields,
        {id => 1, name => 'one'},
        'bound partial fetch retains its primary key but not unrelated omitted fields',
    );

    my $forked = $con->handle($row)->fields(['name'])->forked->one;
    my $ready  = $forked->row;
    ref_is($ready->row_identity, $row->row_identity, 'forked partial fetch retains the bound Row identity');
    ok(!$ready->_detached, 'forked partial fetch remains managed after parent-side materialization');
    is(
        $ready->raw_stored_fields,
        {id => 1, name => 'one'},
        'forked partial fetch has the same exact partial observation',
    );
};

subtest row_bound_reads_preflight_managed_identity => sub {
    my @events;
    my $checked = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn},
        on_query    => sub { push @events => shift },
    );

    my $without_key = $checked->handle('items')->vivify({name => 'no identity'});
    like(
        dies { $checked->handle($without_key)->one },
        qr/Row-bound query requires an established primary-key identity/,
        'a managed Row without a complete primary key gets a public diagnostic',
    );
    is(\@events, [], 'incomplete Row identity is rejected before statement execution');

    my $detached = $checked->handle('items')->fields(['*'])->one({id => 1});
    @events = ();
    like(
        dies { $checked->handle($detached)->one },
        qr/Row-bound query requires a managed Row with an established primary-key identity/,
        'a detached Row reports that it never had managed identity',
    );
    is(\@events, [], 'detached Row binding is rejected before statement execution');

    # Embedding the same Handle as a derived source builds the same identity
    # criteria, so it preflights the same contract with the same diagnostics.
    @events = ();
    like(
        dies { $checked->handle($checked->handle($without_key)->subquery_alias('inner'))->all },
        qr/Row-bound query requires an established primary-key identity/,
        'an incomplete Row-bound Handle embedded as a derived source is rejected the same way',
    );
    like(
        dies { $checked->handle($checked->handle($detached)->subquery_alias('inner'))->all },
        qr/Row-bound query requires a managed Row with an established primary-key identity/,
        'a detached Row-bound Handle embedded as a derived source is rejected the same way',
    );
    is(\@events, [], 'neither embedded rejection reaches the database');

    my $live = $checked->handle('items')->by_id(1);
    my @rows = $checked->handle($checked->handle($live)->subquery_alias('inner'))->all;
    is(scalar(@rows), 1, 'a managed Row-bound Handle still works as a derived source');
};

subtest row_bound_writes_preflight_managed_identity => sub {
    my @events;
    my $checked = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn},
        on_query    => sub { push @events => shift },
    );

    my $without_key = $checked->handle('items')->vivify({name => 'no identity'});
    for my $operation (
        [update => sub { $checked->handle($without_key)->update({name => 'changed'}) }],
        [delete => sub { $checked->handle($without_key)->delete }],
        )
    {
        my ($name, $call) = @$operation;
        like(
            dies { $call->() },
            qr/Row-bound $name requires an established primary-key identity/,
            "a managed Row without a complete identity cannot $name",
        );
    }
    is(\@events, [], 'incomplete Row writes are rejected before statement execution');

    my $detached = $checked->handle('items')->fields(['*'])->one({id => 1});
    @events = ();
    for my $operation (
        [update => sub { $checked->handle($detached)->update({name => 'changed'}) }],
        [delete => sub { $checked->handle($detached)->delete }],
        )
    {
        my ($name, $call) = @$operation;
        like(
            dies { $call->() },
            qr/Row-bound $name requires a managed Row with an established primary-key identity/,
            "a detached Row cannot $name",
        );
    }
    is(\@events, [], 'detached Row writes are rejected before statement execution');
    is(
        $checked->dbh->selectrow_array('SELECT name FROM items WHERE id = 1'),
        'one',
        'rejected Row-bound writes do not change the database',
    );
};

subtest row_bound_partial_projection_uses_ancestor_identity => sub {
    my $row = $con->handle($row_source)->by_id(1);

    $con->txn(sub {
        my $partial = $con->handle($row)->fields(['name'])->one;
        ref_is(
            $partial->row_identity,
            $row->row_identity,
            'bound partial fetch resolves an identity established before the transaction',
        );
        is(
            $partial->raw_stored_fields,
            {id => 1, name => 'one'},
            'bound partial fetch materializes exact state without recursively querying for identity',
        );
    });
};

subtest non_select_operations_ignore_select_projection_identity => sub {
    my $partial = $con->handle($row_source)->fields(['name']);
    is($partial->distinct->count, 2, 'count accepts fields which omit the primary key');

    my $inserted = $partial->insert({name => 'three'});
    is($inserted->field('name'), 'three', 'insert accepts fields which omit the primary key');
    ok(defined($inserted->field('id')), 'insert materialization retains its returned primary key');

    my $upserted = $partial->upsert({id => 4, name => 'four'});
    is($upserted->field('name'), 'four', 'upsert accepts fields which omit the primary key');
    is($upserted->field('id'),   4,      'upsert materialization retains its supplied primary key');
};

subtest row_bound_execution_mode_scope_matrix => sub {
    my @modes = (
        [
            sync => sub {
                my ($handle) = @_;
                return $handle->one;
            }
        ],
        [
            async => sub {
                my ($handle) = @_;
                no warnings qw/redefine once/;
                local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
                local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
                local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };
                return $handle->async->one->row;
            }
        ],
        [
            aside => sub {
                my ($handle) = @_;
                no warnings qw/redefine once/;
                local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
                local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
                local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };
                return $handle->aside->one->row;
            }
        ],
        [
            forked => sub {
                my ($handle) = @_;
                return $handle->forked->one->row;
            }
        ],
    );

    my $id = 10;
    for my $inside (0, 1) {
        my $context = $inside ? 'inside a transaction' : 'outside a transaction';
        for my $case (@modes) {
            my ($mode, $fetch) = @$case;
            my $row_id = $id++;
            $con->dbh->do(
                'INSERT INTO items (id, name, note) VALUES (?, ?, ?)',
                undef,
                $row_id,
                "$mode-$row_id",
                "$context note",
            );

            my $exercise = sub {
                my $row = $con->handle($row_source)->by_id($row_id);
                my $got = $fetch->($con->handle($row)->fields(['name']));
                ref_is(
                    $got->row_identity,
                    $row->row_identity,
                    "$mode row-bound partial fetch retains identity $context",
                );
                is(
                    $got->field('name'),
                    "$mode-$row_id",
                    "$mode row-bound partial fetch returns the requested value $context",
                );
            };

            $inside ? $con->txn($exercise) : $exercise->();
        }
    }
};

subtest row_bound_launch_identity_is_immutable => sub {
    my @modes = (
        [
            sync => sub {
                my ($handle, $mutate) = @_;
                my $sth = $handle->_do_select;
                $mutate->();
                my $fetched = $sth->next;
                return $handle->_row_from_sth($sth, $fetched);
            },
        ],
        [
            iterator => sub {
                my ($handle, $mutate) = @_;
                my $iterator = $handle->iterator;
                $mutate->();
                return $iterator->next;
            },
        ],
        [
            async => sub {
                my ($handle, $mutate) = @_;
                my $pending = $handle->async->one;
                $mutate->();
                return $pending->row;
            },
        ],
        [
            aside => sub {
                my ($handle, $mutate) = @_;
                my $pending = $handle->aside->one;
                $mutate->();
                return $pending->row;
            },
        ],
        [
            forked => sub {
                my ($handle, $mutate) = @_;
                my $pending = $handle->forked->one;
                $mutate->();
                return $pending->row;
            },
        ],
    );

    my $id = 100;
    for my $projection (qw/partial complete/) {
        for my $transition (qw/invalidate rekey/) {
            for my $case (@modes) {
                my ($mode, $exercise) = @$case;
                my $row_id = $id++;
                $con->dbh->do(
                    'INSERT INTO items (id, name, note) VALUES (?, ?, ?)',
                    undef,
                    $row_id,
                    "$mode-$projection-$transition",
                    'identity snapshot',
                );
                my $row    = $con->handle($row_source)->by_id($row_id);
                my $fields = $projection eq 'partial' ? ['name'] : [qw/id name/];
                my $handle = $con->handle($row)->fields($fields);
                my $mutate =
                    $transition eq 'invalidate'
                    ? sub { $row->invalidate('test invalidation after launch') }
                    : sub {
                    $con->_row_update(
                        source          => $row_source,
                        row             => $row,
                        fetched         => {id => $row_id + 1000},
                        old_primary_key => [$row_id],
                        new_primary_key => [$row_id + 1000],
                    );
                    };

                my $error;
                {
                    no warnings qw/redefine once/;
                    local *DBIx::QuickORM::Dialect::SQLite::async_supported    = sub { 1 };
                    local *DBIx::QuickORM::Dialect::SQLite::async_prepare_args = sub { };
                    local *DBIx::QuickORM::Dialect::SQLite::async_result       = sub { 1 };
                    $error = dies { $exercise->($handle, $mutate) };
                }
                like(
                    $error,
                    $transition eq 'invalidate'
                    ? qr/identity became invalid before its result was materialized/
                    : qr/identity changed before its result was materialized/,
                    "$mode rejects a $projection result after bound identity $transition",
                );
                $con->clear_row_cache;
            }
        }
    }

    my $row_id = $id++;
    $con->dbh->do(
        'INSERT INTO items (id, name, note) VALUES (?, ?, ?)',
        undef,
        $row_id,
        'mismatched-return',
        'identity snapshot',
    );
    my $row     = $con->handle($row_source)->by_id($row_id);
    my $handle  = $con->handle($row)->fields([qw/id name/]);
    my $sth     = $handle->_do_select;
    my $fetched = $sth->next;
    $fetched->{id} = $row_id + 1;
    like(
        dies { $handle->_row_from_sth($sth, $fetched) },
        qr/returned a different primary-key value for 'id'/,
        'a complete result must carry the exact primary key used at launch',
    );
};

subtest synchronous_query_hooks_cannot_change_bound_identity => sub {
    my ($armed, $bound, $transition);
    my $hooked = DBIx::QuickORM->quick(
        credentials => {dsn => $dsn},
        dedup       => 1,
        cache       => 1,
        on_query    => sub {
            return unless $armed;
            $armed = 0;
            if ($transition eq 'invalidate') {
                $bound->invalidate('query-hook invalidation');
            }
            else {
                my $id = $bound->field('id');
                $bound->connection->_row_update(
                    source          => $bound->source,
                    row             => $bound,
                    fetched         => {id => $id + 1000},
                    old_primary_key => [$id],
                    new_primary_key => [$id + 1000],
                );
            }
            return;
        },
    );

    for my $action (qw/invalidate rekey/) {
        $hooked->clear_row_cache;
        $bound      = $hooked->handle('items')->by_id(1);
        $transition = $action;
        $armed      = 1;
        like(
            dies { $hooked->handle($bound)->fields(['name'])->one },
            $action eq 'invalidate'
            ? qr/identity became invalid before its result was materialized/
            : qr/identity changed before its result was materialized/,
            "synchronous on_query $action cannot reinterpret a launched Row-bound query",
        );
    }
};

done_testing;
