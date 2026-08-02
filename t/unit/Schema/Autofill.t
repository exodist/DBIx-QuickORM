# Test origin: AI
use strict;
use warnings;

use Test2::V0;
use DBIx::QuickORM::Schema::Autofill;
use DBIx::QuickORM::Type::JSON;

{

    package Local::AutofillStorageType;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $SQL_TYPE;
    sub qorm_affinity { my $class = shift; my %args = @_; $SQL_TYPE = $args{sql_type}; return 'binary' }
}

my $autofill = DBIx::QuickORM::Schema::Autofill->new(
    types => {JSON => 'DBIx::QuickORM::Type::JSON'},
    hooks => {
        table => [
            sub { my %args = @_; return $args{table} . '-first' },
            sub { my %args = @_; return $args{table} . '-second' },
        ],
    },
    skip => {tables => {audit => 1}},
);

ok($autofill->is_valid_hook('table'),      'known hook name is accepted');
ok(!$autofill->is_valid_hook('imaginary'), 'unknown hook name is rejected');
is($autofill->hook(table => {table => 'people'}), 'people-first-second', 'hook callbacks form an ordered value pipeline');
ok($autofill->skip(qw/tables audit/),   'skip lookup follows a configured path');
ok(!$autofill->skip(qw/tables people/), 'skip lookup returns false at a missing path');

my $column = {type => \q{json}, affinity => 'string'};
$autofill->process_column($column);
is($column->{type},     'DBIx::QuickORM::Type::JSON', 'autofill resolves a configured SQL type case-insensitively');
is($column->{affinity}, 'string',                     'autofill records the resolved type affinity');

my $storage_autofill = DBIx::QuickORM::Schema::Autofill->new(
    types => {UUID => 'Local::AutofillStorageType'},
);
my $storage_column = {
    type     => \q{UUID},
    sql_type => 'BINARY(16)',
};
$storage_autofill->process_column($storage_column);
is($Local::AutofillStorageType::SQL_TYPE, 'BINARY(16)', 'autofill affinity resolution receives the full SQL declaration');
is($storage_column->{affinity},           'binary',     'autofill stores the affinity resolved from that declaration');

done_testing;
