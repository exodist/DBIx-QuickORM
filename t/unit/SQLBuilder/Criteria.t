# Test origin: AI
use Test2::V0;

use DBI qw/SQL_BLOB SQL_INTEGER/;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::SQLBuilder::Criteria;
use DBIx::QuickORM::SQLBuilder::LiteralSQL;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/criteria.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, parent_id INTEGER)');
$dbh->do('CREATE TABLE compound_parents (key_a INTEGER, key_b INTEGER, name TEXT, PRIMARY KEY (key_a, key_b))');
$dbh->do('CREATE TABLE compound_children (id INTEGER PRIMARY KEY, parent_a INTEGER, parent_b INTEGER, name TEXT, FOREIGN KEY (parent_a, parent_b) REFERENCES compound_parents (key_a, key_b))');
$dbh->do('CREATE TABLE binary_items (id BLOB PRIMARY KEY, name TEXT)');
$dbh->do(q{INSERT INTO items VALUES (1, 'one', NULL), (2, 'two', 1), (3, 'three', 1)});
$dbh->do(q{INSERT INTO compound_parents VALUES (1, 2, 'parent')});
$dbh->do(q{INSERT INTO compound_children VALUES (10, 1, 2, 'first'), (11, 1, 2, 'second'), (12, 1, 9, 'other')});
my $binary_id  = "\x00binary\xff";
my $binary_sth = $dbh->prepare('INSERT INTO binary_items (id, name) VALUES (?, ?)');
$binary_sth->bind_param(1, $binary_id, SQL_BLOB);
$binary_sth->bind_param(2, 'blob row');
$binary_sth->execute;
$dbh->disconnect;

my $con     = DBIx::QuickORM->quick(credentials => {dsn => $dsn});
my $base    = $con->handle('items');
my $literal = DBIx::QuickORM::SQLBuilder::LiteralSQL->new;

subtest mandatory_outer_conjunction => sub {
    my @plus = $base->_with_equality_criteria({id => 1})->where({-or => [{id => 1}, {id => 2}]})->data_only->all;
    is([map { $_->{id} } @plus], [1], 'SQLAbstractPlus keeps criteria outside a user OR');

    my @literal = $base->sql_builder($literal)->_with_equality_criteria({id => 1})->where('id = 1 OR id = 2')->data_only->all;
    is([map { $_->{id} } @literal], [1], 'LiteralSQL keeps criteria outside a user OR');
};

subtest identity_paths_are_builder_independent => sub {
    my $row = $base->by_id(2);
    is($con->handle($row)->sql_builder($literal)->data_only->one->{name}, 'two',   'row-bound LiteralSQL handle uses semantic identity criteria');
    is($base->sql_builder($literal)->by_id(3)->field('name'),             'three', 'by_id uses semantic criteria under LiteralSQL');
    is($base->where({id => 1})->by_id(2)->field('name'),                  'two',   'by_id replaces an existing condition');
    is($con->handle($base->by_id(1))->by_id(3)->field('name'),            'three', 'by_id replaces an associated row');
    ok(!$literal->can('qorm_where_for_row'), 'obsolete producer-language row condition hook is absent');

    is(
        $con->handle('binary_items')->by_id($binary_id)->field('name'),
        'blob row',
        'raw identity criteria retain the binary bind attribute',
    );

    my $scoped_row = $base->by_id(2);
    my $scoped     = $base->_with_equality_criteria({parent_id => 1})->row($scoped_row)->sql_builder($literal)->data_only;
    is(
        scalar(@{$scoped->sql_builder_request->{criteria}->equalities}),
        2,
        'a row-bound clone combines relationship and row identity criteria exactly once',
    );
    is($scoped->one->{name}, 'two', 'row identity is combined with pre-existing mandatory criteria');
    is(
        $base->_with_equality_criteria({parent_id => 1})->row($base->by_id(1))->data_only->one,
        undef,
        'pre-existing mandatory criteria cannot be discarded by binding a row',
    );
};

subtest relationships_and_compound_identity_are_builder_independent => sub {
    my $parents = $con->handle('compound_parents')->sql_builder($literal);
    my $parent  = $parents->by_id([1, 2]);
    is($parent->field('name'), 'parent', 'LiteralSQL applies both compound primary-key criteria');

    my ($link) = grep { $_->other_table eq 'compound_children' } @{$parent->source->links};
    ok($link, 'the compound reverse relationship was introspected');
    my @children = $parent->follow($link)->sql_builder($literal)->order_by('id')->data_only->all;
    is([map { $_->{id} } @children], [10, 11], 'follow applies both relationship criteria under LiteralSQL');

    my $next_id = 13;
    for my $name (qw/Internal SQLAbstractPlus LiteralSQL/) {
        like(
            dies {
                $parent->follow($link)->sql_builder($name)->upsert({
                    id   => $next_id,
                    name => "$name upsert",
                });
            },
            qr/upsert through a relationship Handle/,
            "$name rejects a relationship-scoped upsert instead of dropping its mandatory criteria",
        );

        my $inserted = $parent->follow($link)->sql_builder($name)->insert({
            id   => $next_id,
            name => "$name child",
        });
        is(
            [$inserted->field('parent_a'), $inserted->field('parent_b')],
            [1,                            2],
            "$name materializes the frozen relationship into an insert",
        );

        like(
            dies {
                $parent->follow($link)->sql_builder($name)->insert({
                    id       => $next_id + 10,
                    parent_a => 1,
                    name     => 'outside relationship',
                });
            },
            qr/already exists in provided row data/,
            "$name rejects caller-supplied relationship target fields even when the value agrees",
        );

        $next_id++;
    }

    is(
        $parent->follow($link)->by_id(12)->field('name'),
        'other',
        'by_id explicitly replaces and clears a relationship scope',
    );
    is(
        $parent->follow($link)->by_id(compound_parents => [1, 2])->field('name'),
        'parent',
        'by_id clears a relationship scope before moving back to another source',
    );
    is(
        $parent->follow($link)->by_ids(12)->[0]->field('name'),
        'other',
        'by_ids delegates through the same relationship-scope clearing rule',
    );
    like(
        dies {
            $parent->follow($link)->where({name => 'none'})->insert({
                id   => 30,
                name => 'refined relationship',
            });
        },
        qr/ordinary where condition/,
        'a relationship scope cannot make an unrelated WHERE refinement writable',
    );

    my $child    = $con->handle('compound_children')->by_id(10);
    my @siblings = $child->siblings([qw/parent_a parent_b/])->sql_builder($literal)->order_by('id')->data_only->all;
    is([map { $_->{id} } @siblings], [10, 11, 13, 14, 15], 'siblings applies both equality records under LiteralSQL');
    like(
        dies { $child->siblings([qw/parent_a parent_b/])->insert({id => 31, name => 'sibling'}) },
        qr/unrelated mandatory criteria/,
        'non-relationship mandatory criteria remain read-only',
    );

    my $outside = $con->handle('compound_children')->by_id(12);
    my $cas     = $parent->follow($link)->where({id => 12})->cas(
        $outside,
        {name => 'incorrectly broadened'},
    );
    ok(!$cas, 'relationship criteria make CAS lose against a row outside the relationship');
    is(
        $con->handle('compound_children')->by_id(12)->field('name'),
        'other',
        'a losing relationship-scoped CAS does not modify the unrelated row',
    );
};

subtest malformed_relationship_scope_is_quietly_rejected => sub {
    my $error;
    my $warnings = warnings {
        $error = dies {
            $base->_clone_private(
                DBIx::QuickORM::Handle::QORM_RELATIONSHIP_SCOPE() => {},
            );
        };
    };
    like($error, qr/Invalid relationship scope/, 'a malformed relationship scope is rejected');
    is($warnings, [], 'the rejection emits no incidental uninitialized-value warning');
};

subtest null_and_bind_metadata => sub {
    my @null = $base->_with_equality_criteria({parent_id => undef})->data_only->all;
    is([map { $_->{id} } @null], [1], 'undefined criterion renders as SQL NULL equality');

    my $criteria = DBIx::QuickORM::SQLBuilder::Criteria->new(
        equalities => [{field => 'id', value => 1, representation => 'raw', bind_args => [SQL_INTEGER]}],
    );
    my $sql = $con->default_sql_builder->qorm_select(
        source   => $base->source,
        fields   => ['id'],
        criteria => $criteria,
    );
    is(
        $sql->{bind},
        [{field => 'id', value => 1, type => 'raw', bind_args => [SQL_INTEGER], param => 1}],
        'SQLAbstract adapter preserves criterion provenance and DBI arguments',
    );

    like(
        dies { $con->handle('compound_parents')->distinct->count },
        qr/compound primary key/,
        'distinct semantic count rejects a compound identity explicitly',
    );
};

done_testing;
