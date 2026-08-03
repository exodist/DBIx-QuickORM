# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use DBIx::QuickORM::Handle;
use File::Temp qw/tempdir/;
use Scalar::Util qw/refaddr/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

{

    package Local::PluginSubclassProof::Connection;
    use parent 'DBIx::QuickORM::Connection';

    sub proof_kind { 'connection' }
}

{

    package Local::PluginSubclassProof::Handle;
    use parent 'DBIx::QuickORM::Handle';

    sub proof_kind { 'handle' }
}

{

    package Local::PluginSubclassProof::Iterator;
    use parent 'DBIx::QuickORM::Iterator';

    sub proof_kind { 'iterator' }
}

{

    package Local::PluginSubclassProof::Row;
    use parent 'DBIx::QuickORM::Row';

    sub proof_kind { 'row' }
}

{

    package Local::PluginSubclassProof::JoinRow;
    use parent 'DBIx::QuickORM::Join::Row';

    sub proof_kind { 'join-row' }
}

{

    package Local::PluginSubclassProof::Presentation::Row;
    use DBIx::QuickORM::PluginMixin;

    inject row_presentation_kind => sub { 'row-mixin' };
}

{

    package Local::PluginSubclassProof::Presentation::JoinRow;
    use DBIx::QuickORM::PluginMixin;

    inject join_row_presentation_kind => sub { 'join-row-mixin' };
}

{

    package Local::PluginSubclassProof::Plugin;
    use parent 'DBIx::QuickORM::Plugin';

    $INC{'Local/PluginSubclassProof/Plugin.pm'} = __FILE__;

    sub munge {
        my $self = shift;
        my ($frame) = @_;
        return unless $frame->{building} eq 'ORM';

        $frame->{meta}->{default_connection_class} = 'Local::PluginSubclassProof::Connection';
        $frame->{meta}->{default_handle_class}     = 'Local::PluginSubclassProof::Handle';
        $frame->{meta}->{default_iterator_class}   = 'Local::PluginSubclassProof::Iterator';
        $frame->{meta}->{row_plugins}              = ['+Local::PluginSubclassProof::Presentation'];
        return;
    }
}

# Acceptance contract: DBIx::QuickORM::Manual::Extensions / Explicit composition
my $label = sub {
    my $self = shift;
    return 'manual-extension';
};

my $class = DBIx::QuickORM::Handle->P({manual_extension_label => $label});
isa_ok($class, ['DBIx::QuickORM::Handle'], 'generated Handle class retains its native base');
can_ok($class, 'manual_extension_label');

# Acceptance contract: DBIx::QuickORM::Manual::Extensions / Explicit composition
my $same = DBIx::QuickORM::Handle->P({manual_extension_label => $label});
is($same, $class, 'reusing the same explicit method composition reuses its generated class');

my $different = DBIx::QuickORM::Handle->P({manual_extension_label => sub { 'other' }});
isnt($different, $class, 'a fresh anonymous implementation creates a distinct composition');

# Acceptance contract: DBIx::QuickORM::Manual::Extensions / Build-time plugins and runtime Mixins
my $dir  = tempdir(CLEANUP => 1);
my $file = "$dir/plugin-subclass-proof.sqlite";
my $dsn  = "dbi:SQLite:dbname=$file";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT NOT NULL)');
    $dbh->do('CREATE TABLE works (id INTEGER PRIMARY KEY, artist_id INTEGER NOT NULL, title TEXT NOT NULL)');
    $dbh->do(q{INSERT INTO artists (id, name) VALUES (1, 'Ada')});
    $dbh->do(q{INSERT INTO works (id, artist_id, title) VALUES (1, 1, 'Notes')});
    $dbh->disconnect;
}

{

    package Local::PluginSubclassProof::DSL;
    use DBIx::QuickORM;

    db proof_db => sub {
        dialect 'SQLite';
        dsn $dsn;
        db_name $file;
    };

    schema shared_schema => sub { };

    orm native_orm => sub {
        db 'proof_db';
        schema 'shared_schema';
        autofill;
    };

    orm alternate_orm => sub {
        plugin '+Local::PluginSubclassProof::Plugin';
        db 'proof_db';
        schema 'shared_schema';
        autofill;
    };
}

my $native_orm    = Local::PluginSubclassProof::DSL->can('orm')->('native_orm');
my $alternate_orm = Local::PluginSubclassProof::DSL->can('orm')->('alternate_orm');

is(
    refaddr($alternate_orm->schema),
    refaddr($native_orm->schema),
    'the native and plugin-enabled ORMs share one declared Schema object',
);

my $native_connection    = $native_orm->connect;
my $alternate_connection = $alternate_orm->connect;

subtest native_orm_remains_native => sub {
    is(ref($native_connection), 'DBIx::QuickORM::Connection', 'native ORM constructs the native Connection class');
    ok(!$native_connection->can('proof_kind'), 'native Connection has no alternate application marker');

    my $handle = $native_connection->handle('artists');
    is(ref($handle), 'DBIx::QuickORM::Handle', 'native ORM constructs the native Handle class');
    ok(!$handle->can('proof_kind'), 'native Handle has no alternate application marker');

    my $iterator = $handle->iterator;
    is(ref($iterator), 'DBIx::QuickORM::Iterator', 'native ORM constructs the native Iterator class');
    ok(!$iterator->can('proof_kind'), 'native Iterator has no alternate application marker');

    my $row = $iterator->next;
    is(ref($row), 'DBIx::QuickORM::Row', 'native ORM materializes the native Row class');
    ok(!$row->can('row_presentation_kind'), 'native Row has no configured presentation Mixin');

    my $joined = $handle->cross_join('works')->one;
    is(ref($joined), 'DBIx::QuickORM::Join::Row', 'native ORM materializes the native JoinRow class');
    ok(!$joined->can('join_row_presentation_kind'), 'native JoinRow has no configured presentation Mixin');
};

subtest plugin_configures_application_bases_and_row_mixins => sub {
    is(
        ref($alternate_connection),
        'Local::PluginSubclassProof::Connection',
        'one build-time plugin activation selects the alternate Connection subclass',
    );
    is($alternate_connection->proof_kind, 'connection', 'alternate Connection methods dispatch directly');
    isa_ok($alternate_connection, ['DBIx::QuickORM::Connection']);

    my $handle = $alternate_connection->handle('artists');
    is(
        ref($handle),
        'Local::PluginSubclassProof::Handle',
        'the build-time plugin selects the alternate Handle subclass',
    );
    is($handle->proof_kind, 'handle', 'alternate Handle methods dispatch directly');
    isa_ok($handle, ['DBIx::QuickORM::Handle']);

    my $iterator = $handle->iterator;
    is(ref($iterator),        'Local::PluginSubclassProof::Iterator', 'the build-time plugin selects the default Iterator subclass');
    is($iterator->proof_kind, 'iterator',                             'alternate Iterator methods dispatch directly');
    isa_ok($iterator, ['DBIx::QuickORM::Iterator']);

    my $row = $iterator->next;
    isnt(ref($row), 'DBIx::QuickORM::Row', 'the configured Row Mixin produces a generated subclass');
    isa_ok($row, ['DBIx::QuickORM::Row']);
    is($row->row_presentation_kind, 'row-mixin', 'the plugin-enabled ORM default Row carries the configured Mixin');
    ok(
        DBIx::QuickORM::PluginMixin::does_mixin(
            $row,
            'Local::PluginSubclassProof::Presentation::Row',
        ),
        'the default Row carries the exact configured Row Mixin',
    );

    my $joined = $handle->cross_join('works')->one;
    isnt(ref($joined), 'DBIx::QuickORM::Join::Row', 'the configured Row plugin produces a generated JoinRow subclass');
    isa_ok($joined, ['DBIx::QuickORM::Join::Row']);
    is(
        $joined->join_row_presentation_kind,
        'join-row-mixin',
        'the plugin-enabled ORM default JoinRow carries the configured Mixin',
    );
    ok(
        DBIx::QuickORM::PluginMixin::does_mixin(
            $joined,
            'Local::PluginSubclassProof::Presentation::JoinRow',
        ),
        'the default JoinRow carries the exact configured JoinRow Mixin',
    );
};

subtest exact_result_selection_overrides_and_restores_configured_defaults => sub {
    my $handle = $alternate_connection->handle('artists');

    my $exact_iterator_handle = $handle->iterators_as('DBIx::QuickORM::Iterator');
    is($exact_iterator_handle->iterators_as, 'DBIx::QuickORM::Iterator', 'iterators_as selects an exact Iterator class');
    my $exact_iterator = $exact_iterator_handle->iterator;
    is(ref($exact_iterator), 'DBIx::QuickORM::Iterator', 'the exact Iterator selection is used for construction');
    ok(!$exact_iterator->can('proof_kind'), 'the exact Iterator does not receive the configured application subclass');

    my $restored_iterator_handle = $exact_iterator_handle->iterators_as(undef);
    is($restored_iterator_handle->iterators_as, $handle->iterators_as, 'iterators_as(undef) restores the configured default');
    my $restored_iterator = $restored_iterator_handle->iterator;
    is(ref($restored_iterator), 'Local::PluginSubclassProof::Iterator', 'the restored Handle constructs the configured Iterator');

    my $exact_row_handle = $handle->rows_as('Local::PluginSubclassProof::Row');
    is($exact_row_handle->rows_as, 'Local::PluginSubclassProof::Row', 'rows_as selects an exact Row class');
    my $exact_row = $exact_row_handle->one;
    is(ref($exact_row),        'Local::PluginSubclassProof::Row', 'the exact Row selection is used for materialization');
    is($exact_row->proof_kind, 'row',                             'the exact Row subclass methods dispatch directly');
    ok(!$exact_row->can('row_presentation_kind'),     'the exact Row does not silently receive configured Mixins');
    ok($exact_row->DOES('DBIx::QuickORM::Role::Row'), 'the exact Row retains the native Row contract');

    my $restored_row_handle = $exact_row_handle->rows_as(undef);
    is($restored_row_handle->rows_as, $handle->rows_as, 'rows_as(undef) restores the configured Row default');
    my $restored_row = $restored_row_handle->one;
    is($restored_row->row_presentation_kind, 'row-mixin', 'the restored Handle materializes the configured Row Mixin');

    my $join_handle       = $handle->cross_join('works');
    my $exact_join_handle = $join_handle->rows_as('Local::PluginSubclassProof::JoinRow');
    is($exact_join_handle->rows_as, 'Local::PluginSubclassProof::JoinRow', 'rows_as selects an exact JoinRow class');
    my $exact_join = $exact_join_handle->one;
    is(ref($exact_join),        'Local::PluginSubclassProof::JoinRow', 'the exact JoinRow selection is used for materialization');
    is($exact_join->proof_kind, 'join-row',                            'the exact JoinRow subclass methods dispatch directly');
    ok(!$exact_join->can('join_row_presentation_kind'),    'the exact JoinRow does not silently receive configured Mixins');
    ok($exact_join->DOES('DBIx::QuickORM::Role::JoinRow'), 'the exact JoinRow retains the native JoinRow contract');

    my $restored_join_handle = $exact_join_handle->rows_as(undef);
    is($restored_join_handle->rows_as, $join_handle->rows_as, 'rows_as(undef) restores the configured JoinRow default');
    my $restored_join = $restored_join_handle->one;
    is(
        $restored_join->join_row_presentation_kind,
        'join-row-mixin',
        'the restored Handle materializes the configured JoinRow Mixin',
    );
};

done_testing;
