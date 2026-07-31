# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBIx::QuickORM;

use lib 't/lib';
use DBIx::QuickORM::Test;

do_for_all_dbs {
    my $db = shift;

    if (curqdb() eq 'DuckDB') {
        ok(1, "DuckDB has no triggers; the trigger-owned volatile case does not apply");
        return;
    }

    db mydb => sub {
        dialect curdialect();
        db_name 'quickdb';
        connect sub { $db->connect };
    };

    orm my_orm => sub {
        db 'mydb';
        schema myschema => sub {
            table notes => sub {
                column id    => sub { primary_key; affinity 'numeric' };
                column token => sub { affinity 'string' };
                column stamp => sub { affinity 'string'; volatile };
            };
        };
    };

    my $con  = orm('my_orm')->connect;
    my $name = curname();
    my $h    = $con->handle('notes');

    subtest "update distrusts an untouched volatile column ($name)" => sub {
        $h->insert({id => 1, token => 'a'});
        my $row = $h->where({id => 1})->one;
        ok(exists $row->stored_data->{stamp}, "the volatile column was selected into stored data");

        $h->row($row)->update({token => 'b'});

        ok(!exists $row->stored_data->{stamp}, "the untouched volatile column is removed from stored data");
        is($row->field('stamp'), 'DB:b', "the next access lazily re-fetches the trigger-set value");

        my $fresh = $con->handle('notes')->where({id => 1})->one;
        is($row->field('stamp'), $fresh->field('stamp'), "the updated row agrees with a fresh fetch");
    };

    subtest "a winning cas distrusts an untouched volatile column ($name)" => sub {
        $h->insert({id => 2, token => 'a'});
        my $row = $h->where({id => 2})->one;

        my $res;
        my $warns = warnings { $res = $h->row($row)->cas('token', {token => 'b'}) };
        ok($res, "cas won");

        ok(!exists $row->stored_data->{stamp}, "the untouched volatile column is removed from stored data");
        is($row->field('stamp'), 'DB:b', "the next access lazily re-fetches the trigger-set value");
    };

    subtest "a bulk where-bound update clears cached rows' volatile columns ($name)" => sub {
        $h->insert({id => 3, token => 'a'});
        my $row = $h->where({id => 3})->one;
        ok(exists $row->stored_data->{stamp}, "the volatile column was selected into stored data");

        $h->where({id => 3})->update({token => 'c'});

        ok(!exists $row->stored_data->{stamp}, "the cached row's volatile column is removed by the bulk cache maintenance");
        is($row->field('stamp'), 'DB:c', "the next access lazily re-fetches the trigger-set value");
    };

    subtest "the clear survives transaction and savepoint commits ($name)" => sub {
        $h->insert({id => 4, token => 'a'});
        my $row = $h->where({id => 4})->one;

        $con->txn(sub {
            $con->txn(sub { $h->row($row)->update({token => 'd'}) });
        });

        ok(!exists $row->stored_data->{stamp}, "the volatile column stays cleared after both frames merge down");
        is($row->field('stamp'), 'DB:d', "the next access lazily re-fetches the trigger-set value");
    };

    subtest "a re-fetch inside the transaction supersedes the clear ($name)" => sub {
        $h->insert({id => 5, token => 'a'});
        my $row = $h->where({id => 5})->one;

        $con->txn(sub {
            $h->row($row)->update({token => 'e'});
            is($row->field('stamp'), 'DB:e', "the in-transaction access re-fetches the trigger-set value");
        });

        is($row->stored_data->{stamp}, 'DB:e', "the re-fetched value survives the commit instead of being cleared again");
    };
};

done_testing;
