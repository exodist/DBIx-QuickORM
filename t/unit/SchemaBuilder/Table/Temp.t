# Test origin: AI
use Test2::V0;

use DBIx::QuickORM::SchemaBuilder::Table::Temp;

my $orm = bless {}, 'My::FakeORM';
my $new = sub { DBIx::QuickORM::SchemaBuilder::Table::Temp->new(orm => $orm, name => 't') };

isa_ok($new->(), ['DBIx::QuickORM::SchemaBuilder::Table'], "A temporary table builder is a table builder");
like(dies { $new->()->build }, qr/needs at least one field/, "build() needs a field");

subtest build => sub {
    my @built;
    no warnings 'once';
    local *My::FakeORM::_build_temp_table = sub { push @built => $_[1]; 'the temp' };
    my $b = $new->()->add_field(a => db_type => 'integer');
    is($b->build, 'the temp', "build() has the ORM create the table");
    ref_is($built[0], $b, "from this builder");
    like(dies { $b->build },            qr/was built already/,             "only once");
    like(dies { $b->primary_key('a') }, qr/primary_key\(\) cannot change/, "and nothing changes after");
};

done_testing;
