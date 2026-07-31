# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';

use DBI;
use File::Temp qw/tempdir/;
use POSIX ();

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::ORM;
use DBIx::QuickORM::SQLBuilder::LiteralSQL ();

{

    package Local::MalformedBuilder;
    use Object::HashBase qw{
        <malformed
        <calls
        <last
    };
    use Role::Tiny::With qw/with/;

    sub qorm_validate_envelope  { die 'producer validation override must not run' }
    sub _qorm_validate_envelope { die 'producer private validation override must not run' }

    with 'DBIx::QuickORM::Role::SQLBuilder';

    sub qorm_select {
        my $self   = shift;
        my %params = @_;

        $self->{+CALLS}++;
        my $envelope = {
            statement => 'SELECT 1',
            bind      => $self->{+MALFORMED} ? {} : [],
            source    => $params{source},
        };
        $self->{+LAST} = $envelope;
        return $envelope;
    }
}

{

    package Local::MalformedDerivedBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::LiteralSQL';

    sub qorm_select {
        my $self   = shift;
        my %params = @_;

        return {
            statement => 'SELECT 1',
            bind      => {},
            source    => $params{source},
        } unless $params{source}->isa('DBIx::QuickORM::Handle');

        return $self->SUPER::qorm_select(%params);
    }
}

{

    package Local::MalformedCountBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::LiteralSQL';

    sub qorm_select {
        my $self = shift;
        return [];
    }
}

{

    package Local::TiedHash;

    sub TIEHASH {
        my $class = shift;
        my ($fetches) = @_;
        return bless {fetches => $fetches}, $class;
    }

    sub FETCH {
        my $self = shift;
        ${$self->{fetches}}++;
        return;
    }
}

{

    package Local::TiedArray;

    sub TIEARRAY {
        my $class = shift;
        my ($fetches) = @_;
        return bless {fetches => $fetches}, $class;
    }

    sub FETCHSIZE {
        my $self = shift;
        ${$self->{fetches}}++;
        return 0;
    }

    sub FETCH {
        my $self = shift;
        ${$self->{fetches}}++;
        return;
    }
}

{

    package Local::StringCounter;
    use overload '""' => sub {
        ${$_[0]->{counter}}++;
        return '1';
    }, fallback => 1;
}

sub default_debug {
    my %env = @_;

    local $ENV{AUTHOR_TESTING};
    local $ENV{TEST_ACTIVE};
    local $ENV{AUTOMATED_TESTING};
    for my $name (qw/AUTHOR_TESTING TEST_ACTIVE AUTOMATED_TESTING/) {
        if (exists $env{$name}) {
            $ENV{$name} = $env{$name};
        }
        else {
            delete $ENV{$name};
        }
    }

    return DBIx::QuickORM::ORM->new(db => 1, autofill => 1)->debug;
}

subtest author_test_default => sub {
    is(
        default_debug(AUTHOR_TESTING => 1, TEST_ACTIVE => 1),
        1,
        'debug defaults on for an active, non-automated author test',
    );
    is(default_debug(AUTHOR_TESTING => 1), 0, 'AUTHOR_TESTING alone does not affect runtime behavior');
    is(default_debug(TEST_ACTIVE    => 1), 0, 'an ordinary active test does not enable ORM debug');
    is(
        default_debug(AUTHOR_TESTING => 1, TEST_ACTIVE => 1, AUTOMATED_TESTING => 1),
        0,
        'an automated smoke test does not enable ORM debug',
    );

    local $ENV{AUTHOR_TESTING}    = 1;
    local $ENV{TEST_ACTIVE}       = 1;
    local $ENV{AUTOMATED_TESTING} = 0;
    is(DBIx::QuickORM::ORM->new(db => 1, autofill => 1, debug => 0)->debug, 0, 'explicit false overrides the environment default');

    local $ENV{AUTHOR_TESTING} = 0;
    local $ENV{TEST_ACTIVE}    = 0;
    is(DBIx::QuickORM::ORM->new(db => 1, autofill => 1, debug => 1)->debug, 1, 'explicit true overrides the environment default');

    local $ENV{AUTHOR_TESTING}    = 1;
    local $ENV{TEST_ACTIVE}       = 1;
    local $ENV{AUTOMATED_TESTING} = 0;
    my $frozen = DBIx::QuickORM::ORM->new(db => 1, autofill => 1);
    $ENV{AUTHOR_TESTING} = 0;
    is($frozen->debug, 1, 'the environment-derived default is frozen when the ORM is constructed');
    is(
        DBIx::QuickORM::ORM->new(db => 1, autofill => 1)->debug,
        0,
        'a later ORM independently resolves the changed environment',
    );

    like(
        dies { DBIx::QuickORM::ORM->new(db => 1, autofill => 1, debug => 2) },
        qr/debug.*0 or 1/,
        'debug accepts only an explicit boolean scalar',
    );
};

subtest frozen_debug_survives_fork => sub {
    local $ENV{AUTHOR_TESTING}    = 1;
    local $ENV{TEST_ACTIVE}       = 1;
    local $ENV{AUTOMATED_TESTING} = 0;
    my $frozen = DBIx::QuickORM::ORM->new(db => 1, autofill => 1);

    pipe(my $reader, my $writer) or die "Could not create debug test pipe: $!";
    my $pid = fork // die "Could not fork debug test: $!";
    if (!$pid) {
        close($reader) or die "Could not close child debug reader: $!";
        $ENV{AUTHOR_TESTING}    = 0;
        $ENV{TEST_ACTIVE}       = 0;
        $ENV{AUTOMATED_TESTING} = 1;
        print {$writer} $frozen->debug or die "Could not write child debug result: $!";
        close($writer)                 or die "Could not close child debug writer: $!";
        POSIX::_exit(0);
    }

    close($writer) or die "Could not close parent debug writer: $!";
    my $observed = <$reader>;
    close($reader) or die "Could not close parent debug reader: $!";
    waitpid($pid, 0);
    is($?,        0, 'the debug probe child exits cleanly');
    is($observed, 1, 'the ORM keeps its frozen debug value after fork despite child environment changes');
};

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/debug.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE items (id INTEGER PRIMARY KEY, name TEXT, code TEXT UNIQUE)');
    $dbh->do('CREATE TABLE children (id INTEGER PRIMARY KEY, item_code TEXT REFERENCES items(code))');
    $dbh->do(q{INSERT INTO items (id, name, code) VALUES (1, 'one', 'item-one')});
    $dbh->disconnect;
}

my $normal = DBIx::QuickORM->quick(
    credentials => {dsn => $dsn},
    debug       => 0,
);
my $strict = DBIx::QuickORM->quick(
    credentials => {dsn => $dsn},
    debug       => 1,
);

subtest connection_lifetime_and_entry_points => sub {
    is($normal->debug,                                    0, 'quick() propagates explicit false to the connection');
    is($strict->debug,                                    1, 'quick() propagates explicit true to the connection');
    is($normal->default_sql_builder->_qorm_debug_enabled, 0, 'normal connection adopts its builder without strict validation');
    is($strict->default_sql_builder->_qorm_debug_enabled, 1, 'debug connection adopts its builder with strict validation');

    my $orm       = $normal->orm;
    my $unmanaged = $orm->connect(debug => 1);
    is($unmanaged->debug, 1, 'connect() can override the ORM default for an unmanaged connection');
    ref_is($orm->connection, $normal, 'the ORM does not retain the unmanaged connection');
    $unmanaged->reconnect;
    is($unmanaged->debug, 1, 'an unmanaged connection keeps its fixed debug setting across reconnect');
    $unmanaged->disconnect;

    like(dies { $orm->connect(debug => 2) }, qr/debug.*0 or 1/,            'connect() validates its debug override');
    like(dies { $orm->connect(other => 1) }, qr/Unknown parameter.*other/, 'connect() rejects unknown options');
    like(
        dies { DBIx::QuickORM->quick(credentials => {dsn => $dsn}, debug => 2) },
        qr/debug.*0 or 1/,
        'quick() validates its debug setting',
    );

    db debug_dsl_db => sub {
        dialect 'SQLite';
        db_name 'main';
        connect sub {
            return DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
        };
    };
    orm debug_dsl_orm => sub {
        db 'debug_dsl_db';
        autofill;
        qorm_debug 1;
    };
    my $dsl_orm = orm('debug_dsl_orm');
    is($dsl_orm->debug,             1, 'qorm_debug configures the ORM DSL without colliding with Test2 debug()');
    is($dsl_orm->connection->debug, 1, 'the ORM-managed connection inherits the frozen ORM setting');
    is($dsl_orm->reconnect->debug,  1, 'ORM reconnect rebuilds from the ORM setting');

    my $prototype = Local::MalformedBuilder->new(
        malformed   => 0,
        _qorm_debug => 1,
    );
    my $prototype_normal = DBIx::QuickORM->quick(
        credentials         => {dsn => $dsn},
        default_sql_builder => $prototype,
        debug               => 0,
    );
    my $prototype_strict = DBIx::QuickORM->quick(
        credentials         => {dsn => $dsn},
        default_sql_builder => $prototype,
        debug               => 1,
    );
    is($prototype_normal->default_sql_builder->_qorm_debug_enabled, 0, 'prototype debug state is cleared before normal adoption');
    is($prototype_strict->default_sql_builder->_qorm_debug_enabled, 1, 'strict adoption installs its own builder debug state');
    isnt($prototype_normal->default_sql_builder, $prototype_strict->default_sql_builder, 'parallel connections receive separate prototype copies');
    $prototype_normal->disconnect;
    $prototype_strict->disconnect;
};

subtest observational_boundary_validation => sub {
    my $normal_builder = Local::MalformedBuilder->new(malformed => 1);
    my $normal_handle  = $normal->handle('items')->sql_builder($normal_builder);
    my $normal_sql     = $normal_handle->_build_sql('select', %{$normal_handle->sql_builder_request});
    ref_is($normal_sql, $normal_builder->last, 'normal mode returns the producer envelope itself');
    is($normal_builder->calls, 1, 'normal mode calls the producer operation once');

    my $strict_builder = Local::MalformedBuilder->new(malformed => 1);
    my $strict_handle  = $strict->handle('items')->sql_builder($strict_builder);
    like(
        dies { $strict_handle->_build_sql('select', %{$strict_handle->sql_builder_request}) },
        qr/'bind' must be an arrayref/,
        'debug mode centrally rejects a malformed producer envelope',
    );
    is($strict_builder->calls, 1, 'debug validation does not repeat the producer operation');

    my $malformed_count = Local::MalformedCountBuilder->new;
    like(
        dies { $strict->handle('items')->sql_builder($malformed_count)->count },
        qr/execution envelope that is not a hashref/,
        'debug validates an intermediate count envelope before extending it',
    );

    my $valid_builder = Local::MalformedBuilder->new(malformed => 0);
    my $valid_handle  = $strict->handle('items')->sql_builder($valid_builder);
    my $valid_sql     = $valid_handle->_build_sql('select', %{$valid_handle->sql_builder_request});
    ref_is($valid_sql, $valid_builder->last, 'debug validation returns the exact valid envelope');

    my $normal_query_builder = Local::MalformedBuilder->new(malformed => 0);
    my $strict_query_builder = Local::MalformedBuilder->new(malformed => 0);
    my @normal_rows          = $normal->handle('items')->sql_builder($normal_query_builder)->data_only->all;
    my @strict_rows          = $strict->handle('items')->sql_builder($strict_query_builder)->data_only->all;
    is(\@strict_rows,                \@normal_rows, 'valid debug and normal operations execute equivalent SQL and produce equal results');
    is($normal_query_builder->calls, 1,             'the normal database operation invokes its producer once');
    is($strict_query_builder->calls, 1,             'the debug database operation invokes its producer once');

    my $derived_builder = Local::MalformedDerivedBuilder->new;
    my $inner           = $strict->handle('items')->sql_builder($derived_builder);
    my $outer           = $strict->handle($inner)->sql_builder($derived_builder);
    like(
        dies { $outer->_build_sql('select', %{$outer->sql_builder_request}) },
        qr/'bind' must be an arrayref/,
        'debug validates a malformed inner envelope before derived-source embedding',
    );

    $strict->reconnect;
    is($valid_builder->_qorm_debug_enabled, 1, 'reconnect preserves builder validation mode while rebinding its dialect');
};

subtest debug_adds_no_lazy_fetch => sub {
    my %selects;
    for my $case ([normal => $normal], [strict => $strict]) {
        my ($name, $connection) = @$case;
        my $source = $connection->handle('items')->source;
        my $link   = $source->resolve_link(table => 'children');
        my $row    = $connection->handle('items')->fields(['id'])->by_id(1);

        my @sql;
        $connection->dbh->sqlite_trace(sub {
            my ($statement) = @_;
            push @sql => $statement if $statement =~ /\ASELECT\b/i;
        });
        $row->follow($link);
        $connection->dbh->sqlite_trace(undef);
        $selects{$name} = \@sql;
    }

    is(scalar(@{$selects{normal}}), 1, 'normal follow lazily fetches its missing raw link field once');
    is(scalar(@{$selects{strict}}), 1, 'debug follow performs the same single lazy fetch');
};

subtest validator_has_no_extension_side_effects => sub {
    my $builder = $strict->default_sql_builder;

    my $fetches = 0;
    tie my %tied, 'Local::TiedHash', \$fetches;
    like(
        dies { $builder->qorm_validate_envelope(\%tied) },
        qr/tied execution envelope/,
        'the explicit validator rejects tied containers',
    );
    is($fetches, 0, 'rejecting a tied envelope does not fetch from it');

    $fetches = 0;
    tie my @tied_bind, 'Local::TiedArray', \$fetches;
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'SELECT 1',
                bind      => \@tied_bind,
                source    => 'items',
            });
        },
        qr/'bind' must not be tied/,
        'the explicit validator rejects a tied bind container',
    );
    is($fetches, 0, 'rejecting a tied bind container does not fetch from it');

    $fetches = 0;
    tie my %tied_spec, 'Local::TiedHash', \$fetches;
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'SELECT ?',
                bind      => [\%tied_spec],
                source    => 'items',
            });
        },
        qr/bind specification must not be tied/,
        'the explicit validator rejects a tied bind specification',
    );
    is($fetches, 0, 'rejecting a tied bind specification does not fetch from it');

    $fetches = 0;
    tie my @tied_args, 'Local::TiedArray', \$fetches;
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'SELECT ?',
                bind      => [{param => 1, bind_args => \@tied_args}],
                source    => 'items',
            });
        },
        qr/'bind_args' must not be tied/,
        'the explicit validator rejects tied DBI bind arguments',
    );
    is($fetches, 0, 'rejecting tied DBI bind arguments does not fetch from them');

    my $stringifications = 0;
    my $param = bless {counter => \$stringifications}, 'Local::StringCounter';
    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'SELECT ?',
                bind      => [{param => $param}],
                source    => 'items',
            });
        },
        qr/positive integer 'param'/,
        'the validator rejects an overloaded bind position as a non-plain scalar',
    );
    is($stringifications, 0, 'rejecting an overloaded bind position does not stringify it');

    like(
        dies {
            $builder->qorm_validate_envelope({
                statement => 'SELECT ?',
                bind      => [{param => 1, sent_value => 'producer data'}],
                source    => 'items',
            });
        },
        qr/reserved 'sent_value'/,
        'the validator reserves executor bookkeeping from producer output',
    );
};

done_testing;
