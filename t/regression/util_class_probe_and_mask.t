# Test origin: AI
use Test2::V0 '!meta', '!pass';

# Two utility defects:
#
#   * parse_conflate_args() decided class-vs-value for a bare scalar by %INC
#     lookup, so a type class defined inline (never require'd) was misread as
#     a plain value.
#   * Util::Mask::isa() built the wrapped object to answer any probe the mask
#     class itself could not satisfy, including a negative one, defeating the
#     laziness the mask exists for.

use DBIx::QuickORM::Util qw/parse_conflate_args mask/;

{

    package t::InlineType;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_affinity { 'string' }
    sub qorm_inflate  { $_[1] }
    sub qorm_deflate  { $_[1] }
    sub qorm_compare  { defined($_[1]) && defined($_[2]) && $_[1] eq $_[2] }
}

{

    package t::MaskedObj;
    sub new { bless {}, shift }
}

{

    package t::MaskedSubObj;
    our @ISA = ('t::MaskedObj');
}

subtest inline_type_class_probe => sub {
    ok(!$INC{'t/InlineType.pm'}, "the inline type class was never loaded from disk");

    my $params = parse_conflate_args('t::InlineType', value => 'x');
    is($params->{class}, 't::InlineType', "an inline type class is recognized as a class");
    is($params->{value}, 'x',             "the value is left alone");

    my $plain = parse_conflate_args('a plain value', field => 'name');
    is($plain->{value}, 'a plain value', "a plain scalar is still treated as a value");
    is($plain->{class}, 'main',          "a plain scalar leaves the class defaulting to the caller");

    my $numeric = parse_conflate_args('5', field => 'name');
    is($numeric->{value}, '5', "a numeric scalar is still treated as a value");
};

subtest mask_isa_without_building => sub {
    my $built    = 0;
    my $declared = mask(
        string    => 'display',
        class     => 't::MaskedSubObj',
        generator => sub { $built++; t::MaskedSubObj->new },
    );

    ok($declared->isa('t::MaskedSubObj'), "isa(declared class) is true");
    ok($declared->isa('t::MaskedObj'),    "isa(declared parent class) is true");
    ok(!$declared->isa('t::Unrelated'),   "isa(unrelated class) is false");
    is($built, 0, "none of those probes built the wrapped object");

    ok($declared->isa('DBIx::QuickORM::Util::Mask'), "the mask still reports its own class");
    is($built, 0, "the mask's own class needs no build either");

    isa_ok($declared->qorm_unmask, ['t::MaskedSubObj'], "the object still builds on demand");
    is($built, 1, "the generator ran exactly once");

    my $undeclared_built = 0;
    my $undeclared       = mask(
        string    => 'display',
        generator => sub { $undeclared_built++; t::MaskedSubObj->new },
    );

    ok($undeclared->isa('t::MaskedObj'), "a mask with no declared class still answers correctly");
    is($undeclared_built, 1, "it answered by building, exactly as before");
};

subtest mask_isa_with_an_unloaded_declared_class => sub {
    # Perl answers isa() false for a package that does not exist yet, even for
    # its own name, so a declared class the generator will load on demand
    # cannot answer the probe; the mask must build instead of saying "no".
    my $built = 0;
    my $lazy  = mask(
        string    => 'display',
        class     => 't::NotLoadedYet',
        generator => sub { $built++; bless({}, 't::NotLoadedYet') },
    );

    ok($lazy->isa('t::NotLoadedYet'), "isa() is answered correctly for a class defined only by the generator");
    is($built, 1, "answering it required the build the declaration could not supply");
};

done_testing;
