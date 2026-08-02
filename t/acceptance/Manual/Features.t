# Test origin: AI
use Test2::V0;
use Pod::Simple::PullParser;

use DBIx::QuickORM::Manual::Features;

sub pod_has_item {
    my ($module, $target) = @_;
    my $module_file = "$module.pm";
    $module_file =~ s{::}{/}g;
    require $module_file;

    my $parser = Pod::Simple::PullParser->new;
    $parser->set_source($INC{$module_file});
    while (my $token = $parser->get_token) {
        next unless $token->is_start && $token->tagname eq 'item-text';

        my $item = '';
        while (my $part = $parser->get_token) {
            last                 if $part->is_end && $part->tagname eq 'item-text';
            $item .= $part->text if $part->is_text;
        }

        return 1 if $item =~ m{(?:^|->|[=\s])\Q$target\E(?:\s|\(|$)};
    }

    return 0;
}

# Acceptance contract: DBIx::QuickORM::Manual::Features / feature index headings
my @targets = qw{
    DBIx::QuickORM
    DBIx::QuickORM::Handle
    DBIx::QuickORM::LiteralSource
    DBIx::QuickORM::Manual::Async
    DBIx::QuickORM::Manual::Caching
    DBIx::QuickORM::Manual::Concepts
    DBIx::QuickORM::Manual::Connections
    DBIx::QuickORM::Manual::Errors
    DBIx::QuickORM::Manual::Extensions
    DBIx::QuickORM::Manual::Querying
    DBIx::QuickORM::Manual::QuickStart
    DBIx::QuickORM::Manual::Recipes
    DBIx::QuickORM::Manual::Relations
    DBIx::QuickORM::Manual::Schema
    DBIx::QuickORM::Manual::Transactions
    DBIx::QuickORM::Manual::Types
};

for my $module (@targets) {
    my $file = "$module.pm";
    $file =~ s{::}{/}g;

    ok(lives { require $file }, "$module is an available feature-index destination");
}

subtest 'section-qualified feature links resolve' => sub {
    ok(pod_has_item('DBIx::QuickORM',         'db'),             'the DBIx::QuickORM/db target exists');
    ok(pod_has_item('DBIx::QuickORM::Handle', 'subquery_alias'), 'the Handle/subquery_alias target exists');
};

done_testing;
