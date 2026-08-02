# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use Scalar::Util qw/refaddr/;

use DBIx::QuickORM::Util::Hooks qw{
    normalize_hook_list
    run_connect_hooks
    run_disconnect_hooks
    run_query_hooks
};

{

    package Local::HookDBH;

    sub new {
        my $class = shift;
        return bless {calls => []}, $class;
    }

    sub do {
        my $self = shift;
        my ($sql) = @_;
        push @{$self->{calls}} => $sql;
        die "driver rejected SQL\n" if $sql eq 'DIE';
        return undef                if $sql eq 'REFUSE';
        return 1;
    }

    sub errstr { 'driver returned no result' }
}

subtest normalization => sub {
    my $hook       = sub { };
    my $input      = [$hook];
    my $normalized = normalize_hook_list(on_query => $input);

    is($normalized, [$hook], 'an array of coderefs is retained in order');
    isnt(refaddr($normalized), refaddr($input), 'normalization returns a fresh arrayref');
    push @$input => sub { };
    is($normalized, [$hook], 'later caller mutations do not change the normalized list');

    is(normalize_hook_list(on_query   => undef),                                               [],                                  'undef normalizes to an empty list');
    is(normalize_hook_list(on_connect => ['PRAGMA foreign_keys = ON', $hook], allow_sql => 1), ['PRAGMA foreign_keys = ON', $hook], 'lifecycle hooks may include SQL when enabled');

    like(
        dies { normalize_hook_list(on_query => 'SELECT 1') },
        qr/on_query hook entries must be a coderef/,
        'query hooks reject SQL strings',
    );
    like(
        dies { normalize_hook_list(on_connect => '', allow_sql => 1) },
        qr/nonempty SQL string or coderef/,
        'lifecycle hooks reject empty SQL',
    );
};

subtest connect_hooks_are_ordered_and_fatal => sub {
    my $dbh = Local::HookDBH->new;
    my @seen;
    my $context = {name => 'primary'};
    my $first   = sub {
        my ($seen_dbh, $seen_context) = @_;
        ref_is($seen_dbh,     $dbh,     'connect hook receives the database handle');
        ref_is($seen_context, $context, 'connect hook receives the context');
        push @seen => 'coderef';
    };

    run_connect_hooks([$first, 'SET application_name = qorm'], $dbh, $context);
    is(\@seen,        ['coderef'],                     'coderef runs before the later SQL entry');
    is($dbh->{calls}, ['SET application_name = qorm'], 'SQL entry executes through do');

    like(
        dies {
            run_connect_hooks(['REFUSE', sub { push @seen => 'after' }], $dbh, $context)
        },
        qr/on_connect hook 1 \(SQL 'REFUSE'\) failed: driver returned no result/,
        'connect failure reports its position and SQL provenance',
    );
    is(\@seen, ['coderef'], 'connect failure stops later hooks');
};

subtest disconnect_and_query_hooks_warn_and_continue => sub {
    my $dbh = Local::HookDBH->new;
    my @seen;
    my $disconnect_warnings = warnings {
        run_disconnect_hooks(
            [sub { die "disconnect callback failed\n" }, sub { push @seen => 'disconnect continued' }],
            $dbh,
            {},
        );
    };
    is(\@seen, ['disconnect continued'], 'disconnect hooks continue after an exception');
    like($disconnect_warnings->[0], qr/on_disconnect hook 1 .*disconnect callback failed/s, 'disconnect failure warns with its position');

    my $event          = {sql => 'SELECT 1'};
    my $query_warnings = warnings {
        run_query_hooks(
            [sub { die "query callback failed\n" }, sub { ref_is($_[0], $event, 'later query hook receives the event') }],
            $event,
        );
    };
    like($query_warnings->[0], qr/on_query hook 1 .*query callback failed/s, 'query failure warns with its position');
};

done_testing;
