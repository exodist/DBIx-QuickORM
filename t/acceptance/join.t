# Test origin: human
use Test2::V0 -target => 'DBIx::QuickORM', '!meta', '!pass';
use DBIx::QuickORM;

use lib 't/lib';
use DBIx::QuickORM::Test;

do_for_all_dbs {
    my $db = shift;

    db mydb => sub {
        dialect curdialect();
        db_name 'quickdb';
        connect sub { $db->connect };
    };

    orm my_orm => sub {
        db 'mydb';
        autofill sub {
            autorow 'My::Test::Row';
            autoname link => sub {
                my %params = @_;
                return "get_$params{fetch_table}";
            };
        };
    };

    ok(my $con = orm('my_orm')->connect, "Got a connection");

    my $foo_a = $con->insert(foo => {name => 'a'});
    my $foo_b = $con->insert(foo => {name => 'b'});
    my $foo_c = $con->insert(foo => {name => 'c'});

    my $bar_a  = $con->insert(bar => {name => 'a',  foo_id => $foo_a->foo_id});
    my $bar_a2 = $con->insert(bar => {name => 'a2', foo_id => $foo_a->foo_id});
    my $bar_a3 = $con->insert(bar => {name => 'a3', foo_id => $foo_a->foo_id});
    my $bar_b  = $con->insert(bar => {name => 'b',  foo_id => $foo_b->foo_id});
    my $bar_c  = $con->insert(bar => {name => 'c',  foo_id => $foo_c->foo_id});

    my $baz = $con->insert(baz => {name => 'a', foo_id => $foo_a->foo_id, bar_id => $bar_a->bar_id});

    my $sel  = $con->handle('foo')->join('bar', type => 'left')->join('get_baz', from => 'foo', type => 'left')->order_by(qw/a.foo_id b.bar_id c.baz_id/);
    my $iter = $sel->iterator;
    my $one  = $iter->next;
    isa_ok($one, ['DBIx::QuickORM::Join::Row'], "Correct row type");
    ref_is($one->by_alias('a')->row_identity, $foo_a->row_identity, "Got the foo_a identity");
    ref_is($one->by_alias('b')->row_identity, $bar_a->row_identity, "Got the bar_a identity");
    ref_is($one->by_alias('c')->row_identity, $baz->row_identity,   "Got the baz identity");

    my $two = $iter->next;
    isa_ok($two, ['DBIx::QuickORM::Join::Row'], "Correct row type");
    ref_is($two->by_alias('a')->row_identity, $foo_a->row_identity,  "Got the foo_a identity");
    ref_is($two->by_alias('b')->row_identity, $bar_a2->row_identity, "Got the bar_a2 identity");
    ref_is($two->by_alias('c')->row_identity, $baz->row_identity,    "Got the baz identity");

    my $three = $iter->next;
    isa_ok($three, ['DBIx::QuickORM::Join::Row'], "Correct row type");
    ref_is($three->by_alias('a')->row_identity, $foo_a->row_identity,  "Got the foo_a identity");
    ref_is($three->by_alias('b')->row_identity, $bar_a3->row_identity, "Got the bar_a3 identity");
    ref_is($three->by_alias('c')->row_identity, $baz->row_identity,    "Got the baz identity");

    my $four = $iter->next;
    isa_ok($four, ['DBIx::QuickORM::Join::Row'], "Correct row type");
    ref_is($four->by_alias('a')->row_identity, $foo_b->row_identity, "Got the foo_b identity");
    ref_is($four->by_alias('b')->row_identity, $bar_b->row_identity, "Got the bar_b identity");
    ok(!defined($four->by_alias('c')), "No baz reference");

    my $five = $iter->next;
    isa_ok($five, ['DBIx::QuickORM::Join::Row'], "Correct row type");
    ref_is($five->by_alias('a')->row_identity, $foo_c->row_identity, "Got the foo_c identity");
    ref_is($five->by_alias('b')->row_identity, $bar_c->row_identity, "Got the bar_c identity");
    ok(!defined($five->by_alias('c')), "No baz reference");

    ok(!$iter->next, "Got all rows");

    $sel = $con->handle('foo')->left_join('bar')->left_join('bar:get_baz')->left_join('foo:get_baz')->order_by(qw/a.foo_id b.bar_id c.baz_id d.baz_id/);
    my @rows = $sel->data_only->all;
    is(scalar(@rows), 5, "composed 4-way left join returns one row per foo/bar pair");
    is(
        [map { [@{$_}{qw/a.foo_id b.bar_id c.baz_id d.baz_id/}] } @rows],
        [
            [1, 1, 1,     1],
            [1, 2, undef, 1],
            [1, 3, undef, 1],
            [2, 4, undef, undef],
            [3, 5, undef, undef],
        ],
        "each alias resolves to the expected row across the composed join",
    );
};

done_testing;
