# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBI;
use File::Temp qw/tempdir/;
use Sub::Util qw/subname/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

require DBIx::QuickORM;
use DBIx::QuickORM::Handle;
use DBIx::QuickORM::Iterator;
use DBIx::QuickORM::Join;
use DBIx::QuickORM::Join::Row;
use DBIx::QuickORM::Plugin::Factory;
use DBIx::QuickORM::PluginMixin ();
use DBIx::QuickORM::Row;

{

    package DBIx::QuickORM::Plugin::Alpha::Handle;
    use DBIx::QuickORM::PluginMixin qw/alpha <read_only >write_only/;

    our @LIFECYCLE;

    inject alpha_value      => sub { shift->alpha };
    inject inherited_choice => sub { 'alpha-inject' };
    override count => sub {
        my $orig = shift;
        my $self = shift;
        return 'alpha-' . $orig->($self, @_);
    };

    sub string_impl { 'string' }

    init sub {
        my $self = shift;
        push @LIFECYCLE => [init => ref($self)];
        $self->set_alpha('fresh');
        $self->set_write_only('write');
    };

    recompose sub {
        my ($self, $previous) = @_;
        push @LIFECYCLE => [recompose => ref($previous)];
        $self->set_alpha('composed');
    };

    reinit sub {
        my ($self, $previous) = @_;
        push @LIFECYCLE => [reinit => ref($previous)];
        $self->set_alpha(($previous->alpha // '') . '+next');
    };
}

{

    package DBIx::QuickORM::Plugin::Beta::Handle;
    use DBIx::QuickORM::PluginMixin;

    inject inherited_choice => sub { 'beta-inject' };
    override inherited_choice => sub {
        my $orig = shift;
        return 'beta-' . $orig->(@_);
    };
    inject beta_only => sub { 'beta' };
}

{

    package DBIx::QuickORM::Plugin::Poly::Handle;
    use DBIx::QuickORM::PluginMixin;

    override by_id => sub {
        my $orig = shift;
        my $self = shift;
        my $row  = $orig->($self, @_);
        $row->{poly_seen}++ if ref($row) eq 'HASH';
        return $row;
    };
}

{

    package DBIx::QuickORM::Plugin::Alpha::Row;
    use DBIx::QuickORM::PluginMixin qw/row_label/;

    our @LIFECYCLE;
    our $FAIL_INIT;

    inject alpha_row => sub { shift->row_label };
    init sub {
        my $self = shift;
        $self->set_row_label('row-fresh');
        $self->field('id');
        push @LIFECYCLE => [init => ref($self) => {%{$self->raw_fields}}];
        die "Alpha Row Mixin init failed\n" if $FAIL_INIT;
    };
    recompose sub {
        my ($self, $previous) = @_;
        push @LIFECYCLE => [recompose => ref($previous)];
        $self->set_row_label('row-composed');
    };
}

{

    package DBIx::QuickORM::Plugin::Beta::Row;
    use DBIx::QuickORM::PluginMixin;
    inject beta_row => sub { 'beta-row' };
}

{

    package DBIx::QuickORM::Plugin::Dynamic::Handle;
    use DBIx::QuickORM::PluginMixin;
    inject dynamic_only => sub { 'dynamic' };
}

{

    package DBIx::QuickORM::Plugin::NegativeLookup::Row;
    use DBIx::QuickORM::PluginMixin;
    inject negative_lookup_row => sub { 1 };
}

{

    package DBIx::QuickORM::Plugin::Alpha::Connection;
    use DBIx::QuickORM::PluginMixin qw/connection_label/;

    inject alpha_connection => sub { shift->connection_label };
    init sub { shift->set_connection_label('connection-fresh') };
}

{

    package DBIx::QuickORM::Plugin::FailInit::Connection;
    use DBIx::QuickORM::PluginMixin;

    init sub { die "Connection Mixin init failed\n" };
}

{

    package DBIx::QuickORM::Plugin::Alpha::Iterator;
    use DBIx::QuickORM::PluginMixin qw/iterator_label/;

    our @LIFECYCLE;

    inject alpha_iterator => sub { shift->iterator_label };
    init sub {
        my $self = shift;
        push @LIFECYCLE => ref($self);
        $self->set_iterator_label('iterator-fresh');
    };
}

{

    package DBIx::QuickORM::Plugin::Alpha::JoinRow;
    use DBIx::QuickORM::PluginMixin;
    inject alpha_join => sub { 'join' };
}

{

    package Local::External::Handle;
    use DBIx::QuickORM::PluginMixin;
    inject external => sub { 'external' };
}

{

    package DBIx::QuickORM::Plugin::Reserved::Handle;
    use DBIx::QuickORM::PluginMixin;
    inject new => sub { 'bad' };
}

{

    package DBIx::QuickORM::Plugin::Collision::Handle;
    use DBIx::QuickORM::PluginMixin qw/source/;
}

{

    package DBIx::QuickORM::Plugin::AccessorCollision::Handle;
    use DBIx::QuickORM::PluginMixin qw/foo set_foo/;
}

{

    package DBIx::QuickORM::Plugin::ReservedAttribute::Handle;
    use DBIx::QuickORM::PluginMixin qw/qorm_mixin_base/;
}

{

    package DBIx::QuickORM::Plugin::SharedAttrOne::Handle;
    use DBIx::QuickORM::PluginMixin qw/shared_tag/;
}

{

    package DBIx::QuickORM::Plugin::SharedAttrTwo::Handle;
    use DBIx::QuickORM::PluginMixin qw/shared_tag/;
}

{

    package DBIx::QuickORM::Plugin::SharedAttrReader::Handle;
    use DBIx::QuickORM::PluginMixin qw/<shared_tag/;
}

{

    package DBIx::QuickORM::Plugin::Redef::Handle;
    use DBIx::QuickORM::PluginMixin;

    sub choice { 'first' }
}

{

    package Local::Iterator;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Iterator';

    sub from_generator {
        my $class  = shift;
        my %params = @_;
        return bless({generator => $params{generator}}, $class);
    }

    sub next  { shift->{generator}->() }
    sub first { shift->next }
    sub last  { shift->next }

    sub list {
        my $self = shift;
        my @out;
        while (defined(my $item = $self->next)) { push @out => $item }
        return @out;
    }
    sub ready { 1 }
}

{

    package Local::ConstantHandle;
    use parent 'DBIx::QuickORM::Handle';
    use constant constant_value => 'base';
}

{

    package DBIx::QuickORM::Plugin::ConstantOverride::Handle;
    use DBIx::QuickORM::PluginMixin;

    override constant_value => sub {
        my $orig = shift;
        return $orig->(@_) . '-mixin';
    };
}

{

    package DBIx::QuickORM::Plugin::ConstantAttribute::Handle;
    use DBIx::QuickORM::PluginMixin qw/constant_value/;
}

{

    package Local::OverriddenIterator;
    use parent 'DBIx::QuickORM::Iterator';

    sub from_generator {
        my $class  = shift;
        my %params = @_;
        my $self   = bless(
            {
                generator => $params{generator},
                ready     => $params{ready},
            },
            $class,
        );
        $self->init;
        return $self;
    }
}

{

    package Local::Application::Connection;
    use parent 'DBIx::QuickORM::Connection';

    package Local::Application::Handle;
    use parent 'DBIx::QuickORM::Handle';

    package Local::Application::Iterator;
    use parent 'DBIx::QuickORM::Iterator';

    package Local::Application::Row;
    use parent 'DBIx::QuickORM::Row';
}

subtest class_composition => sub {
    my $alpha = DBIx::QuickORM::Handle->P('Alpha');
    my $same  = DBIx::QuickORM::Handle->P('Alpha');
    is($same, $alpha, 'identical composition reuses the generated class');
    ok($alpha->isa('DBIx::QuickORM::Handle'), 'generated Handle subclasses its application base');

    is(
        [DBIx::QuickORM::Plugin::Factory->plugin_prefixes($alpha)],
        ['Alpha'],
        'the registry reports ordered normalized prefixes',
    );
    is(
        [DBIx::QuickORM::Plugin::Factory->mixin_classes($alpha)],
        ['DBIx::QuickORM::Plugin::Alpha::Handle'],
        'the registry reports ordered Mixin classes',
    );
    is(DBIx::QuickORM::Plugin::Factory->base_class($alpha), 'DBIx::QuickORM::Handle', 'the original base is inspectable');
    is(DBIx::QuickORM::Plugin::Factory->kind($alpha),       'Handle',                 'the generated kind is inspectable');
    is($alpha->QORM_MIXIN_BASE,                             'DBIx::QuickORM::Handle', 'generated classes expose their application base');
    is($alpha->QORM_MIXIN_KIND,                             'Handle',                 'generated classes expose their Mixin kind');
    is([$alpha->QORM_MIXIN_PREFIXES],                       ['Alpha'],                'generated classes expose ordered plugin prefixes');
    is(
        [$alpha->QORM_MIXIN_CLASSES],
        ['DBIx::QuickORM::Plugin::Alpha::Handle'],
        'generated classes expose ordered Mixin classes',
    );
    is(
        scalar($alpha->QORM_MIXIN_COMPOSITION),
        {},
        'generated classes expose a copy of their explicit composition',
    );

    my $both = DBIx::QuickORM::Handle->P('Alpha', 'Beta');
    isnt($both, DBIx::QuickORM::Handle->P('Beta', 'Alpha'), 'plugin order participates in class identity');
    ok($both->DOES('DBIx::QuickORM::Plugin::Alpha::Handle'), 'generated DOES recognizes a Mixin');
    ok($both->DOES('DBIx::QuickORM::Role::Handle'),          'generated DOES preserves genuine roles');

    my $aliases = DBIx::QuickORM::Handle->P(
        'Alpha',
        'DBIx::QuickORM::Plugin::Alpha',
        '+DBIx::QuickORM::Plugin::Alpha',
    );
    is($aliases, $alpha, 'equivalent plugin-prefix spellings reuse one generated class');
    is(
        [DBIx::QuickORM::Plugin::Factory->plugin_prefixes($aliases)],
        ['Alpha'],
        'equivalent plugin-prefix spellings apply one Mixin exactly once',
    );

    my $external = DBIx::QuickORM::Handle->P('+Local::External');
    ok($external->can('external'), 'a leading plus selects an exact external prefix');
    my $caller_prefixes = ['+Local::External'];
    is(
        DBIx::QuickORM::Plugin::Factory->_normalize_prefixes($caller_prefixes),
        ['+Local::External'],
        'prefix normalization returns the expected exact external prefix',
    );
    is($caller_prefixes, ['+Local::External'], 'prefix normalization does not mutate caller-owned input');

    my $composed = DBIx::QuickORM::Handle->P(
        {
            local_method => sub { 'local' },
            alpha_value  => 'DBIx::QuickORM::Plugin::Alpha::Handle::string_impl',
        },
        'Alpha',
    );
    ok($composed->can('local_method'), 'an explicit coderef is installed before Mixins');
    is(
        DBIx::QuickORM::Plugin::Factory->explicit_composition($composed)->{alpha_value},
        'DBIx::QuickORM::Plugin::Alpha::Handle::string_impl',
        'explicit string composition remains inspectable',
    );

    my $constant = DBIx::QuickORM::Handle->P(
        {SOURCE => sub { 'explicit' }},
        'Alpha',
    );
    is($constant->SOURCE, 'explicit', 'HashBase installation cannot replace explicit composition');

    like(
        dies { my $class = DBIx::QuickORM::Handle->P('Reserved') },
        qr/reserved structural method 'new'/,
        'Mixins cannot replace structural methods',
    );
    like(
        dies { my $class = DBIx::QuickORM::Handle->P('Collision') },
        qr/attribute 'source'.*application-base attribute/s,
        'Mixin attributes cannot claim application-base slots',
    );
    like(
        dies { my $class = DBIx::QuickORM::Handle->P('AccessorCollision') },
        qr/attribute 'set_foo'.*generates method 'set_foo'.*attribute 'foo'/s,
        'different Mixin attributes cannot generate one accessor name',
    );
    like(
        dies { my $class = DBIx::QuickORM::Handle->P('ReservedAttribute') },
        qr/reserved structural method 'QORM_MIXIN_BASE'/,
        'Mixin attributes cannot generate registry metadata methods',
    );

    like(
        dies { my $class = DBIx::QuickORM::Handle->P('No::Such::Plugin') },
        qr/No::Such::Plugin.*DBIx::QuickORM::Plugin::No::Such::Plugin::Handle/s,
        'an explicitly requested missing Mixin names the exact attempted class',
    );

    for my $case (
        ['Connection', 'Local::Application::Connection'],
        ['Handle',     'Local::Application::Handle'],
        ['Iterator',   'Local::Application::Iterator'],
        ['Row',        'Local::Application::Row'],
        )
    {
        my ($kind, $base) = @$case;
        my @warnings;
        my $generated;
        {
            local $SIG{__WARN__} = sub { push @warnings => @_ };
            $generated = $base->P('Alpha');
        }
        ok($generated->isa($base), "$kind composition accepts a normal use parent application base");
        is(\@warnings, [], "$kind composition emits no false Object::HashBase warning");
    }

    like(
        dies { my $class = DBIx::QuickORM::Plugin::Factory->compose('Local::Iterator', 'Alpha') },
        qr/not a supported QuickORM|must subclass/,
        'a role-compatible but representation-incompatible base is rejected',
    );
    like(
        dies { my $class = DBIx::QuickORM::Handle->P('+DBIx::QuickORM::Plugin::') },
        qr/has no plugin package name/,
        'an empty normalized plugin prefix is rejected',
    );
    like(
        dies { my $class = DBIx::QuickORM::Handle->P('+My::Plugin::') },
        qr/must not end in '::'/,
        'a plugin prefix ending in a package separator is rejected',
    );

    my $constant_override = Local::ConstantHandle->P('ConstantOverride');
    is(
        $constant_override->constant_value,
        'base-mixin',
        'Mixin overrides can find an optimized inherited constant',
    );
    like(
        dies { my $class = Local::ConstantHandle->P('ConstantAttribute') },
        qr/Mixin attribute 'constant_value'.*collides with base method 'constant_value'/s,
        'Mixin attribute validation recognizes an optimized inherited constant',
    );

    like(
        dies { my $class = DBIx::QuickORM::Handle->P('SharedAttrOne', 'SharedAttrTwo') },
        qr/Mixin attribute 'shared_tag' from 'DBIx::QuickORM::Plugin::SharedAttrTwo::Handle'.*from 'DBIx::QuickORM::Plugin::SharedAttrOne::Handle'/s,
        'two Mixins declaring one attribute name croak naming both Mixins',
    );
    like(
        dies { my $class = DBIx::QuickORM::Handle->P('SharedAttrOne', 'SharedAttrReader') },
        qr/Mixin attribute 'shared_tag'.*collides with Mixin attribute 'shared_tag'/s,
        'differing capabilities for one attribute name do not silently merge',
    );
    ok(
        lives { my $class = DBIx::QuickORM::Handle->P('SharedAttrOne', 'SharedAttrOne') },
        'one Mixin listed twice still composes',
    ) or note $@;

    my $missing_method = 'qorm_missing_method_probe';
    {
        no strict 'refs';
        ok(
            !exists ${\%{'Local::Application::Handle::'}}{$missing_method},
            'the method probe begins without a symbol-table entry',
        );
    }
    DBIx::QuickORM::Plugin::Factory->_find_method(
        'Local::Application::Handle',
        $missing_method,
    );
    {
        no strict 'refs';
        ok(
            !exists ${\%{'Local::Application::Handle::'}}{$missing_method},
            'a failed method lookup does not vivify an empty glob',
        );
    }

    my $anonymous_a = DBIx::QuickORM::Handle->P({anon_value => sub { 1 }}, 'Alpha');
    my $anonymous_b = DBIx::QuickORM::Handle->P({anon_value => sub { 1 }}, 'Alpha');
    isnt($anonymous_a, $anonymous_b, 'fresh anonymous closures have distinct process-lifetime class identities');

    my $named_a = DBIx::QuickORM::Handle->P(
        {choice => 'DBIx::QuickORM::Plugin::Redef::Handle::choice'},
        'Redef',
    );
    {
        no warnings 'redefine';
        *DBIx::QuickORM::Plugin::Redef::Handle::choice = sub { 'second' };
    }
    my $named_b = DBIx::QuickORM::Handle->P(
        {choice => 'DBIx::QuickORM::Plugin::Redef::Handle::choice'},
        'Redef',
    );
    isnt($named_a, $named_b, 'named-sub redefinition creates a new cache identity');
    is($named_a->choice, 'first',  'the former generated class retains the former named implementation');
    is($named_b->choice, 'second', 'the new generated class receives the redefined implementation');

    my $first_choice = sub { 'first chained value' };
    my $last_choice  = sub { 'last chained value' };
    my $chained      = DBIx::QuickORM::Handle->P({chained_value => $first_choice}, 'Alpha')->P({chained_value => $last_choice});
    is($chained->chained_value, 'last chained value', 'later explicit composition replaces an earlier map entry');
    ref_is(
        DBIx::QuickORM::Plugin::Factory->explicit_composition($chained)->{chained_value},
        $last_choice,
        'chained composition metadata retains the later implementation',
    );

    {
        no warnings 'redefine';
        local *DBIx::QuickORM::Plugin::Factory::sha256_hex = sub { 'd' x 64 };
        my $first = DBIx::QuickORM::Handle->P({digest_a => sub { 1 }}, 'Alpha');
        like(
            dies {
                my $second = DBIx::QuickORM::Handle->P({digest_b => sub { 2 }}, 'Alpha')
            },
            qr/digest collision/,
            'the full cache key prevents two compositions from aliasing one digest namespace',
        );
    }

    my $factory = DBIx::QuickORM::Plugin::Factory->new(
        defaults => {Handle => ['Beta']},
    );
    my $flattened = $factory->configured_class(Handle => $alpha);
    is(
        [DBIx::QuickORM::Plugin::Factory->plugin_prefixes($flattened)],
        [qw/Alpha Beta/],
        'configured Mixins flatten an already generated application base',
    );
    is(
        DBIx::QuickORM::Plugin::Factory->base_class($flattened),
        'DBIx::QuickORM::Handle',
        'flattened composition retains the original application base',
    );

    my $negative_loads = 0;
    {
        my $missing = 'DBIx/QuickORM/Plugin/NegativeLookup/JoinRow.pm';
        my $hook    = sub {
            my (undef, $file) = @_;
            $negative_loads++ if $file eq $missing;
            return;
        };
        local @INC = ($hook, @INC);
        my $negative = DBIx::QuickORM::Plugin::Factory->new(
            defaults => {Row => ['NegativeLookup']},
        );
        $negative->configured_class(JoinRow => 'DBIx::QuickORM::Join::Row');
        $negative->configured_class(JoinRow => 'DBIx::QuickORM::Join::Row');
    }
    is($negative_loads, 1, 'an absent optional Mixin class is probed only once per process');

    my $metadata = DBIx::QuickORM::Plugin::Alpha::Handle::mixin_metadata();
    delete $metadata->{inject}->{alpha_value};
    ok(
        DBIx::QuickORM::Plugin::Alpha::Handle::mixin_metadata()->{inject}->{alpha_value},
        'public Mixin metadata inspection cannot mutate declarations',
    );
};

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/plugins.sqlite";
my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
$dbh->do('CREATE TABLE artists (id INTEGER PRIMARY KEY, name TEXT)');
$dbh->do('CREATE TABLE works (id INTEGER PRIMARY KEY, artist_id INTEGER, title TEXT)');
$dbh->do("INSERT INTO artists VALUES (1, 'Ada')");
$dbh->do("INSERT INTO works VALUES (1, 1, 'Notes')");
$dbh->disconnect;

subtest inline_configuration_classes => sub {
    my $inline = DBIx::QuickORM->quick(
        credentials      => {dsn => $dsn},
        connection_class => '+Local::Application::Connection',
        handle_class     => '+Local::Application::Handle',
        iterator_class   => '+Local::Application::Iterator',
    );
    isa_ok($inline, ['Local::Application::Connection'], 'quick accepts an already declared exact Connection class');
    my $handle = $inline->handle('artists');
    isa_ok($handle, ['Local::Application::Handle'], 'quick accepts an already declared exact Handle class');
    is(
        $handle->iterators_as,
        'Local::Application::Iterator',
        'quick accepts and validates an already declared exact Iterator class during connection setup',
    );

    my $contract_only = DBIx::QuickORM->quick(
        credentials    => {dsn => $dsn},
        iterator_class => '+Local::Iterator',
    );
    is(
        $contract_only->handle('artists')->iterators_as,
        'Local::Iterator',
        'quick accepts an inline Iterator contract which has no new() method',
    );
};

my $connection = DBIx::QuickORM->quick(
    credentials        => {dsn => $dsn},
    handle_plugins     => ['Alpha', 'Beta'],
    row_plugins        => ['Alpha', 'Beta'],
    connection_plugins => ['Alpha'],
    iterator_plugins   => ['Alpha'],
);

subtest configured_objects_and_lifecycle => sub {
    is($connection->alpha_connection, 'connection-fresh', 'configured Connection Mixin init ran after construction');
    ok(
        DBIx::QuickORM::PluginMixin::does_mixin(
            $connection,
            'DBIx::QuickORM::Plugin::Alpha::Connection',
        ),
        'does_mixin recognizes a generated object',
    );
    ok(
        !DBIx::QuickORM::PluginMixin::does_mixin(
            'DBIx::QuickORM::Connection',
            'DBIx::QuickORM::Plugin::Alpha::Connection',
        ),
        'does_mixin is forgiving for an unblessed candidate',
    );

    @DBIx::QuickORM::Plugin::Alpha::Handle::LIFECYCLE = ();
    my $handle = $connection->handle('artists');
    is($handle->alpha, 'fresh', 'configured Handle Mixin init initialized an attribute');
    ok(!$handle->can('write_only'),    'write-only Mixin attribute has no reader');
    ok(!$handle->can('set_read_only'), 'read-only Mixin attribute has no writer');
    is($handle->inherited_choice, 'beta-alpha-inject', 'later injection skips and later override wraps the effective method');
    is($handle->beta_only,        'beta',              'later Mixin injection is available');
    like($handle->count, qr/^alpha-1$/, 'an override can augment an inherited method');

    my $next = $handle->where({id => 1});
    is($next->alpha, 'fresh+next', 'an immucessor runs reinit, not init or recompose');

    my $dynamic = $connection->handle('artists')->P('Dynamic');
    is($dynamic->alpha,        'composed', 'instance P runs recompose');
    is($dynamic->dynamic_only, 'dynamic',  'instance P adds the requested Mixin');
    ref_is_not($dynamic, $handle, 'instance P returns a distinct Handle');

    is(
        [map { $_->[0] } @DBIx::QuickORM::Plugin::Alpha::Handle::LIFECYCLE],
        [qw/init reinit init recompose/],
        'Handle lifecycle callbacks fire only for their matching transitions',
    );

    my $application = Local::Application::Handle->new(
        connection => $connection,
        source     => $connection->schema->table('artists'),
    );
    isa_ok($application->P('Alpha'), ['Local::Application::Handle'], 'instance P accepts an application Handle base');

    my $poly = $connection->handle('artists')->data_only(1)->P('Poly')->by_ids(1);
    is($poly->[0]->{poly_seen}, 1, 'by_ids honors a compatible by_id override through normal dispatch');

    like(
        dies { $connection->handle('artists', alpha => 'constructor value') },
        qr/Unrecognized|Unknown|attribute/i,
        'Mixin attributes do not become generic Handle constructor arguments',
    );

    $connection->dbh->do("INSERT INTO artists VALUES (2, 'Bea'), (3, 'Cy')");
    my $configured_class = DBIx::QuickORM::Plugin::Factory->can('configured_class');
    my $configured_calls = 0;
    {
        no warnings 'redefine';
        local *DBIx::QuickORM::Plugin::Factory::configured_class = sub {
            $configured_calls++;
            return $configured_class->(@_);
        };
        my $many       = $connection->handle('artists');
        my $after_init = $configured_calls;
        my @rows       = $many->all;
        is(scalar(@rows), 3, 'the performance check materializes multiple rows');
        is(
            $configured_calls,
            $after_init,
            'row materialization reuses the Handle row class instead of recomputing it per row',
        );
    }
    $connection->dbh->do('DELETE FROM artists WHERE id > 1');
};

subtest row_identity_and_selection => sub {
    @DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE = ();
    my $base_handle = $connection->handle('artists');
    my $first       = $base_handle->one;
    is($first->alpha_row, 'row-fresh', 'configured Row Mixin init sees an operational Row');
    is($first->beta_row,  'beta-row',  'all configured Row Mixins are present');
    is(
        $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
        {id => 1, name => 'Ada'},
        'SELECT Mixin init sees the final fetched data',
    );

    my $application_rows = $base_handle->rows_as('Local::Application::Row');
    is($application_rows->rows_as, 'Local::Application::Row', 'rows_as selects an exact application Row class');
    is(
        $application_rows->rows_as(undef)->rows_as,
        $base_handle->rows_as,
        'rows_as(undef) restores the configured Row class',
    );
    like(
        dies {
            my $unused = $connection->handle($first)->rows_as('Local::Application::Row');
        },
        qr/bound to a .* Row cannot select a different rows_as class/,
        'a Row-bound Handle rejects a conflicting result class',
    );

    my $before_vivify = @DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE;
    my $vivified      = $base_handle->vivify({id => 1, name => 'Ada'});
    is(
        scalar(@DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE),
        $before_vivify + 1,
        'deduplicating vivify runs Mixin init only for the returned facade',
    );
    ref_is($vivified->row_identity, $first->row_identity, 'deduplicating vivify returns the existing identity');

    my $fresh_vivified = $base_handle->vivify({id => 20, name => 'Vivified'});
    is(
        $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
        {id => 20, name => 'Vivified'},
        'vivify Mixin init sees every staged value',
    );

    my $inserted = $base_handle->insert({id => 21, name => 'Inserted'});
    is(
        $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
        {id => 21, name => 'Inserted'},
        'INSERT Mixin init sees the confirmed stored observation',
    );
    $inserted->delete;

    my $delete_cached = $base_handle->insert({id => 22, name => 'Delete cached'});
    my $before_delete = @DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE;
    ok(
        lives { $base_handle->delete({id => 22}) },
        'unbound delete initializes a cached facade before invalidating it',
    );
    is(
        scalar(@DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE),
        $before_delete + 1,
        'unbound delete initializes its fresh cached facade exactly once',
    );
    is(
        $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
        {id => 22, name => 'Delete cached'},
        'unbound delete Mixin init sees the usable pre-delete observation',
    );
    ok(!$delete_cached->is_valid, 'unbound delete still invalidates the retained facade');

    my $transaction_cached = $base_handle->insert({id => 23, name => 'Transaction cached'});
    $connection->txn(sub {
        $base_handle->delete({id => 23});
        is(
            $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
            {id => 23, name => 'Transaction cached'},
            'transactional unbound delete Mixin init sees the usable ancestor observation',
        );
    });
    ok(!$transaction_cached->is_valid, 'committed transactional unbound delete invalidates the retained facade');

    my $without_returning = $base_handle->insert({id => 24, name => 'Without returning'});
    {
        no warnings qw/once redefine/;
        local *DBIx::QuickORM::Dialect::SQLite::supports_returning_delete = sub { 0 };
        $base_handle->delete({id => 24});
    }
    is(
        $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
        {id => 24, name => 'Without returning'},
        'no-RETURNING unbound delete Mixin init sees the usable pre-delete observation',
    );
    ok(!$without_returning->is_valid, 'no-RETURNING unbound delete invalidates the retained facade');

    my $failing_row = $base_handle->insert({id => 25, name => 'Failing delete'});
    my $error;
    {
        local $DBIx::QuickORM::Plugin::Alpha::Row::FAIL_INIT = 1;
        $error = dies { $base_handle->delete({id => 25}) };
    }
    like(
        $error,
        qr/Alpha Row Mixin init failed/,
        'unbound delete rethrows a Row Mixin init failure',
    );
    ok(!$failing_row->is_valid, 'throwing delete Mixin init still invalidates the retained facade');
    is($base_handle->by_id(25), undef, 'throwing delete Mixin init leaves no phantom cached identity');
    is(
        $connection->dbh->selectrow_array('SELECT COUNT(*) FROM artists WHERE id = 25'),
        0,
        'throwing delete Mixin init does not misreport the committed database delete',
    );

    my $detached = $base_handle->fields(['*'])->one({id => 1});
    ok($detached->_detached, 'opaque star projection constructs a detached Row');
    is(
        $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
        {id => 1, name => 'Ada'},
        'detached Row Mixin init sees the final copied observation',
    );

    my $plain = $base_handle->rows_as('DBIx::QuickORM::Row')->one;
    isa_ok($plain, ['DBIx::QuickORM::Row'], 'rows_as selects an exact Row class');
    ok(!$plain->can('alpha_row'), 'an exact rows_as selection suppresses configured defaults');
    ref_is(
        $plain->row_identity,
        $first->row_identity,
        'different facade classes share one canonical Row identity',
    );

    my $application_row = $base_handle->rows_as('Local::Application::Row')->one;
    isa_ok(
        $application_row->P('Alpha'),
        ['Local::Application::Row'],
        'instance P accepts a normal application Row base',
    );

    my $dynamic = $plain->P('Alpha');
    is($dynamic->alpha_row, 'row-composed', 'Row instance P runs recompose over the same cell');
    ref_is($dynamic->row_identity, $plain->row_identity, 'Row recomposition preserves identity');
    ok(!$plain->can('alpha_row'), 'Row recomposition does not mutate the original facade');

    my $again = $base_handle->one;
    ref_is($again->row_identity, $first->row_identity, 'dedup indexes identity cells, not one facade class');
    ref_is_not($again, $first, 'facade reference equality is not part of dedup');

    my $snapshot = $dynamic->snapshot;
    is(ref($snapshot), ref($dynamic), 'snapshot preserves the invoking facade class');
    ok($snapshot->_detached, 'snapshot creates a detached identity');

    my $clone = $dynamic->clone(name => 'Augusta');
    is(ref($clone), ref($dynamic), 'Row clone preserves the invoking facade class');
    ref_is_not($clone->row_identity, $dynamic->row_identity, 'Row clone creates a new identity');
    is(
        $DBIx::QuickORM::Plugin::Alpha::Row::LIFECYCLE[-1]->[2],
        {name => 'Augusta'},
        'clone Mixin init sees copied fields without the primary key and with overrides applied',
    );

    like(
        dies { $base_handle->row_class('DBIx::QuickORM::Row') },
        qr/use rows_as\(\)/,
        'row_class with an argument points callers to rows_as',
    );
    like(
        dies { ref($first)->new },
        qr/constructed by QuickORM result factories/,
        'generated Rows cannot bypass the private facade factory',
    );
};

subtest iterator_and_connection_boundaries => sub {
    my $handle   = $connection->handle('artists');
    my $iterator = $handle->iterator;
    is($iterator->alpha_iterator, 'iterator-fresh', 'configured Iterator Mixin init ran');
    like(
        dies { my $next = $iterator->P('Alpha') },
        qr/Iterator instances cannot be composed/,
        'live Iterators cannot be recomposed',
    );
    like(
        dies { my $next = $connection->P('Alpha') },
        qr/Connection instances cannot be composed/,
        'live Connections cannot be recomposed',
    );

    my $custom = $handle->iterators_as('Local::Iterator')->iterator;
    isa_ok($custom, ['Local::Iterator'], 'a contract-only exact Iterator class is selectable without Mixins');

    @DBIx::QuickORM::Plugin::Alpha::Iterator::LIFECYCLE = ();
    my $plain = DBIx::QuickORM::Iterator->from_generator(generator => sub { undef });
    isa_ok($plain, ['DBIx::QuickORM::Iterator'], 'an uncomposed base Iterator still constructs normally');
    is(
        \@DBIx::QuickORM::Plugin::Alpha::Iterator::LIFECYCLE,
        [],
        'constructing an uncomposed base object fires no Mixin callback',
    );

    my $generated = Local::OverriddenIterator->P('Alpha');
    @DBIx::QuickORM::Plugin::Alpha::Iterator::LIFECYCLE = ();
    my $direct = $generated->from_generator(generator => sub { undef });
    is($direct->alpha_iterator, 'iterator-fresh', 'generated construction wraps an application constructor override');
    is(
        scalar(@DBIx::QuickORM::Plugin::Alpha::Iterator::LIFECYCLE),
        1,
        'direct generated construction runs Iterator Mixin init exactly once',
    );

    my $selected = $handle->iterators_as($generated)->iterator;
    is($selected->alpha_iterator, 'iterator-fresh', 'Handle-selected construction wraps an application constructor override');
    is(
        scalar(@DBIx::QuickORM::Plugin::Alpha::Iterator::LIFECYCLE),
        2,
        'Handle-selected construction runs Iterator Mixin init exactly once',
    );
};

subtest connection_mixin_init_failure_cleanup => sub {
    my ($retained_dbh, @events);
    my $error = dies {
        DBIx::QuickORM->quick(
            connect => sub {
                $retained_dbh = DBI->connect(
                    $dsn,
                    '',
                    '',
                    {RaiseError => 1, PrintError => 0},
                );
                return $retained_dbh;
            },
            on_connect         => sub { push @events => 'connect' },
            on_disconnect      => sub { push @events => 'disconnect' },
            connection_plugins => ['FailInit'],
        );
    };
    like($error, qr/Connection Mixin init failed/, 'Connection Mixin init failure is propagated');
    ok(!$retained_dbh->{Active}, 'Connection Mixin init failure releases the retained primary handle');
    is(\@events, [qw/connect disconnect/], 'Connection Mixin init failure pairs connect and disconnect hooks');

    my $release_dbh = DBIx::QuickORM::Connection->can('_release_dbh');
    my $fatal_cleanup_error;
    {
        no warnings qw/redefine once/;
        local *DBIx::QuickORM::Connection::_release_dbh = sub {
            my $self = shift;
            $release_dbh->($self, @_);
            die "Mixin cleanup failed after release\n";
        };
        local $SIG{__WARN__} = sub { die "fatal warning: $_[0]" };
        $fatal_cleanup_error = dies {
            DBIx::QuickORM->quick(
                credentials        => {dsn => $dsn},
                connection_plugins => ['FailInit'],
            );
        };
    }
    like(
        $fatal_cleanup_error,
        qr/Connection Mixin init failed/,
        'a fatal cleanup-warning handler cannot replace a Connection Mixin initialization failure',
    );
};

subtest join_row_contract => sub {
    my $artists = $connection->schema->table('artists');
    my $works   = $connection->schema->table('works');
    my $join    = DBIx::QuickORM::Join->new(
        schema         => $connection->schema,
        primary_source => $artists,
    )->join(type => 'CROSS', table => $works);

    my $row = $connection->handle($join)->one;
    ok($row->DOES('DBIx::QuickORM::Role::JoinRow'), 'joined output has the JoinRow contract');
    ok(!$row->DOES('DBIx::QuickORM::Role::Row'),    'joined output does not claim the ordinary Row contract');
    is($row->alpha_join, 'join', 'configured row plugin contributes its explicit JoinRow Mixin');
    like(
        dies { my $next = $row->P('Alpha') },
        qr/JoinRow instances cannot be composed/,
        'live JoinRows cannot be recomposed',
    );

    my @modes = ('forked');
    push @modes => qw/async aside/
        if $connection->dialect->async_supported;
    for my $mode (@modes) {
        my $deferred = $connection->handle($join)->$mode->one;
        ok(
            $deferred->DOES('DBIx::QuickORM::Role::JoinRow'),
            "$mode single-row queries advertise the JoinRow contract",
        );
        ok($deferred->is_valid, "$mode single-row queries materialize a valid JoinRow");
    }
};

subtest composition_names => sub {
    my $class  = DBIx::QuickORM::Handle->P('Alpha');
    my $method = $class->can('count');
    like(subname($method), qr/\Q$class\E::count\z/, 'generated override methods carry useful sub names');
};

done_testing;
