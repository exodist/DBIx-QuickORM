# Test origin: AI
use strict;
use warnings;

use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all 'DBD::SQLite is required for these tests'
        unless eval { require DBD::SQLite; 1 };
}

use DBIx::QuickORM;
use DBIx::QuickORM::Type::JSON;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/generators.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do(<<'    SQL');
        CREATE TABLE generated_values (
            id           INTEGER PRIMARY KEY,
            sql_value    TEXT DEFAULT 'server-default',
            null_value   TEXT,
            zero_value   INTEGER,
            empty_value  TEXT,
            literal_value INTEGER,
            typed_json   TEXT,
            caller_value TEXT
        )
    SQL
    $dbh->do('CREATE TABLE multiple_values (id INTEGER PRIMARY KEY, value TEXT)');
    $dbh->disconnect;
}

my @dynamic_default;
my @multiple_default = ('ordinary');
my @contexts;
my $dynamic_calls = 0;
my $caller_calls  = 0;

db perl_generator_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm perl_generator_orm => sub {
    db 'perl_generator_db';
    schema perl_generator_schema => sub {
        table generated_values => sub {
            column id => sub {
                primary_key;
                affinity 'numeric';
            };
            column sql_value => sub {
                affinity 'string';
                default \q{'server-default'};
                default sub {
                    push @contexts => defined(wantarray) && wantarray ? 'list' : 'not-list';
                    $dynamic_calls++;
                    return @dynamic_default;
                };
            };
            column null_value => sub {
                affinity 'string';
                default sub {
                    push @contexts => defined(wantarray) && wantarray ? 'list' : 'not-list';
                    return undef;
                };
            };
            column zero_value => sub {
                affinity 'numeric';
                default sub {
                    push @contexts => defined(wantarray) && wantarray ? 'list' : 'not-list';
                    return 0;
                };
            };
            column empty_value => sub {
                affinity 'string';
                default sub {
                    push @contexts => defined(wantarray) && wantarray ? 'list' : 'not-list';
                    return '';
                };
            };
            column literal_value => sub {
                affinity 'numeric';
                default sub {
                    push @contexts => defined(wantarray) && wantarray ? 'list' : 'not-list';
                    return \'40 + 2';
                };
            };
            column typed_json => sub {
                affinity 'string';
                type 'DBIx::QuickORM::Type::JSON';
                default sub {
                    push @contexts => defined(wantarray) && wantarray ? 'list' : 'not-list';
                    return {z => 2, a => 1};
                };
            };
            column caller_value => sub {
                affinity 'string';
                default sub {
                    push @contexts => defined(wantarray) && wantarray ? 'list' : 'not-list';
                    $caller_calls++;
                    return 'generated';
                };
            };
        };

        table multiple_values => sub {
            column id => sub {
                primary_key;
                affinity 'numeric';
            };
            column value => sub {
                affinity 'string';
                default sub { return @multiple_default };
            };
        };
    };
};

my $con = orm('perl_generator_orm')->connect;
my $h   = $con->handle('generated_values');

subtest result_arity_and_value_pipelines => sub {
    my $row = $h->insert({id => 1, caller_value => undef});

    is($row->stored_data->{literal_value}, 42,               'a generated literal takes the immediate readback path');
    is($row->field('sql_value'),           'server-default', 'an empty callback result leaves the field for its SQL default');
    is($row->field('null_value'),          undef,            'one undef result writes SQL NULL');
    is($row->field('zero_value'),          0,                'numeric zero is a real generated value');
    is($row->field('empty_value'),         '',               'an empty string is a real generated value');
    is($row->field('literal_value'),       42,               'a scalar-ref result uses the existing literal SQL pipeline');
    is($row->field('typed_json'),          {a => 1, z => 2}, 'a plain result uses the existing Type pipeline');
    is($row->field('caller_value'),        undef,            'an explicit caller undef suppresses the callback and writes NULL');
    is($caller_calls,                      0,                'the caller-suppressed callback was not invoked');

    my $raw = $con->dbh->selectrow_hashref('SELECT * FROM generated_values WHERE id = 1');
    is($raw->{literal_value}, 42,              'the database stored the generated literal result');
    is($raw->{typed_json},    '{"a":1,"z":2}', 'the database stored the deflated generated JSON value');
    ok(!(grep { $_ ne 'list' } @contexts), 'every invoked Perl default observed list context');
};

subtest skip_undef_and_caller_precedence_are_distinct => sub {
    @dynamic_default = (undef);
    my $null = $h->insert({id => 2});
    is($null->field('sql_value'),    undef,       'one undef bypasses the SQL default and writes NULL');
    is($null->field('caller_value'), 'generated', 'an omitted caller field uses its callback');
    is($caller_calls,                1,           'the eligible callback ran exactly once');

    my $pending = $h->vivify({id => 3, caller_value => 'from-row'});
    $pending->insert;
    is($pending->field('caller_value'), 'from-row', 'pending Row data has the same caller precedence');
    is($caller_calls,                   1,          'the supplied Row field also suppresses its callback');

    @dynamic_default = ('generated-default');
    my $dynamic_before = $dynamic_calls;
    my $explicit       = $h->insert({id => 4, sql_value => 'from-caller'});
    is($explicit->field('sql_value'), 'from-caller',   'an explicit plain value wins over the generator');
    is($dynamic_calls,                $dynamic_before, 'the explicit field suppresses the relevant callback entirely');
};

subtest defaults_can_supply_the_entire_payload => sub {
    @dynamic_default = ('only-defaults');
    my $row = $h->insert({});

    ok($row->field('id'), 'the database supplied an identity for a generator-only insert');
    is($row->field('sql_value'),           'only-defaults', 'Perl defaults may supply the entire input payload');
    is($row->stored_data->{literal_value}, 42,              'a generator-only literal is read back immediately');

    my $upsert = $h->upsert({});
    ok($upsert->field('id'), 'the database supplied an identity for a generator-only upsert');
    is($upsert->field('sql_value'),           'only-defaults', 'Perl defaults may supply the entire upsert payload');
    is($upsert->stored_data->{literal_value}, 42,              'an upsert generator literal is read back immediately');
};

subtest multiple_results_fail_before_sql => sub {
    my $bad = $con->handle('multiple_values');
    $bad->insert({id => 1, value => 'caller'});
    is($bad->count, 1, 'an explicit value suppresses even a currently multi-valued callback');

    @multiple_default = qw/first second/;
    for my $method (qw/insert upsert/) {
        like(
            dies { $bad->$method({id => 2}) },
            qr/perl_default for column 'value' returned more than one value/,
            "$method rejects multiple callback results",
        );
        is($bad->count, 1, "$method failed before executing SQL");
    }
};

done_testing;
