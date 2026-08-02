# Test origin: AI
use Test2::V0;

use DBIx::QuickORM::Manual;

# Acceptance contract: DBIx::QuickORM::Manual / GETTING STARTED and GUIDES
my @guides = qw{
    QuickStart
    Concepts
    Features
    DBIxClass
    Schema
    Aliasing
    Querying
    Relations
    Transactions
    Errors
    Async
    Types
    Caching
    Connections
    Extensions
    SQLBuilder
    Recipes
};

for my $guide (@guides) {
    my $module = "DBIx::QuickORM::Manual::$guide";
    my $file   = "$module.pm";
    $file =~ s{::}{/}g;

    ok(lives { require $file }, "$module is an available Manual destination");
}

# Acceptance contract: DBIx::QuickORM::Manual / KEY MODULE DOCS
for my $module (qw{DBIx::QuickORM DBIx::QuickORM::Connection DBIx::QuickORM::Handle}) {
    my $file = "$module.pm";
    $file =~ s{::}{/}g;

    ok(lives { require $file }, "$module is an available key-module destination");
}

done_testing;
