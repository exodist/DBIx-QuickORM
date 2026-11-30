# Test origin: AI
# This test runs copies of the code examples in lib/DBIx/QuickORM/Source/Table/Temp.pm. Whenever an example there
# changes, change its copy here to match: t/acceptance/Examples.t fails while any example has no copy
# in an example test.
use Test2::V0;
use lib 't/lib';

use DBIx::QuickORM;
use DBIx::QuickORM::Test::Examples;

do_for_pg {
    my ($db) = @_;
    my $orm = DBIx::QuickORM->new(dbh => $db->connect, row_class => undef);

    # SYNOPSIS
    my $t = $orm->temp_table(sub { $_[0]->add_column('id', {db_type => 'integer', primary_key => 1}) });

    $t->handle->insert({id => 1});
    my @rows = $orm->handle($t)->all;

    $t->drop;

    is(\@rows, [{id => 1}], "the temporary table held its row");
    ok(!$t->is_live, "until dropped");
};

done_testing;
