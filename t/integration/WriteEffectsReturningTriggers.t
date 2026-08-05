# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBIx::QuickORM;

use lib 't/lib';
use DBIx::QuickORM::Test;

# Cross-flavor consistency for trigger-driven values: a detected trigger marks
# its whole Table mutating, and the real stored value is observed on every
# flavor. On SQLite and PostgreSQL a RETURNING clause would miss an
# AFTER-trigger change (RETURNING is computed before AFTER triggers), so the
# dialect must fall back to a fetch for a table with triggers -- exactly what
# MySQL/MariaDB already do (no RETURNING). Each flavor's schema (with a
# flavor-appropriate trigger) is loaded from the sibling SQL file. DuckDB has no
# triggers, so it is skipped.

do_for_all_dbs {
    my $db = shift;

    if (curqdb() eq 'DuckDB') {    # DuckDB does not support triggers
        ok(1, "DuckDB has no triggers; the RETURNING/trigger case does not apply");
        return;
    }

    db mydb => sub {
        dialect curdialect();
        db_name 'quickdb';
        connect sub { $db->connect };
    };

    orm my_orm => sub {
        db 'mydb';
        autofill sub { };
        schema write_effect_schema => sub {
            table plain => sub {
                column hooked => sub {
                    on_update sub { return 'HOOK' }
                };
            };
        };
    };

    my $con;
    my $warnings = warnings { $con = orm('my_orm')->connect };
    my $name     = curname();
    is($warnings, [], "trigger detection needs no assignment-parser warning ($name)");

    my $t = $con->schema->table('things');
    ok($t->has_triggers,     "has_triggers detected on a triggered table ($name)");
    ok($t->mutates_on_write, "the triggered Table is marked mutating ($name)");

    my $row = $con->handle('things')->insert({name => 'alice'});
    is($row->field('tag'), 'DB:alice', "trigger-computed value read back correctly, not the untrusted written value ($name)");

    # A safe (trigger-free) table still uses the fast RETURNING path and reads
    # back normally.
    my $safe = $con->handle('plain')->insert({name => 'bob'});
    is($safe->field('name'), 'bob', "a trigger-free table still round-trips normally ($name)");
    ok(!$con->schema->table('plain')->has_triggers, "the trigger-free table is not flagged has_triggers ($name)");

    if ($con->dialect->async_supported) {
        my $async = $con->handle('plain')->async->insert({name => 'deferred'});
        is($async->field('name'), 'deferred', "the asynchronous insert materialized ($name)");
        ok(!exists $async->stored_data->{stamp}, "async completion leaves an omitted fillable field unknown ($name)");
        is($async->field('stamp'), 'DB', "later access observes the asynchronous insert default ($name)");

        my $updated = $con->handle('things')->insert({name => 'before async'});
        my $sth     = $con->handle('things')->row($updated)->async->update({name => 'after async'});
        $sth->result;
        ok(!exists $updated->stored_data->{tag}, "async update completion clears unobserved mutating state ($name)");
        is($updated->field('tag'), 'DB:before async', "later access observes the stored trigger value after async update ($name)");

        my $hooked   = $con->handle('plain')->insert({name => 'before hook'});
        my $hook_sth = $con->handle($hooked)->async->update({name => 'after hook'});
        $hook_sth->result;
        is($hooked->field('hooked'), 'HOOK', "async update completion publishes a plain hook value ($name)");
    }
};

done_testing;
