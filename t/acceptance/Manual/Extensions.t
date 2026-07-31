# Test origin: AI
use Test2::V0;

use DBIx::QuickORM::Handle;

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

done_testing;
