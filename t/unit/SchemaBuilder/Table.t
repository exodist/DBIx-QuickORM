# Test origin: AI
use Test2::V0;

use DBIx::QuickORM::SchemaBuilder::Table::Temp;
use DBIx::QuickORM::Value qw/sql/;

my $orm = bless {}, 'My::FakeORM';
my $new = sub { DBIx::QuickORM::SchemaBuilder::Table->new(orm => $orm, name => 't') };

subtest construction => sub {
    like(dies { DBIx::QuickORM::SchemaBuilder::Table->new(name => 't') },  qr/needs the 'orm'/, "The ORM is required");
    like(dies { DBIx::QuickORM::SchemaBuilder::Table->new(orm  => $orm) }, qr/needs a 'name'/,  "and a name");
};

subtest spec => sub {
    my $b = $new->();
    ref_is($b->add_field(id => db_type => 'integer', primary_key => 1), $b, "Describing methods return the builder");
    $b->add_field(code => db_type => {mysql => 'varchar(5)', postgresql => 'text'}, unique => 1, default => 'x');
    $b->add_field(\"note text");
    $b->add_field(sql('n integer DEFAULT ?', 3));
    $b->add_index('code');
    $b->add_index(['code', 'id'], name => 'ci', unique => 1);
    $b->row_class(undef);

    is(
        $b->spec,
        {
            fields => [
                {name => 'id',   db_type => 'integer', primary_key => 1},
                {name => 'code', db_type => {mysql => 'varchar(5)', postgresql => 'text'}, unique => 1, default => 'x'},
                {sql  => \"note text"},
                {sql  => sql('n integer DEFAULT ?', 3)},
            ],
            indexes   => [{fields => ['code']}, {fields => ['code', 'id'], name => 'ci', unique => 1}],
            pk        => ['id'],
            row_class => undef,
        },
        "spec() gives the description as plain data"
    );

    my $p = $new->()->add_field(a => db_type => 'integer')->add_field(b => db_type => 'integer')->primary_key('b', 'a');
    is($p->spec->{pk},                                             ['b', 'a'], "primary_key() sets the key in its order");
    is($new->()->add_field(a => db_type => 'integer')->spec->{pk}, undef,      "No key gives undef");
};

subtest croaks => sub {
    my $b = $new->()->add_field(id => db_type => 'integer');
    like(dies { $b->add_field(id => db_type => 'integer') },                                                qr/The field 'id' is already added/,                "A field name once");
    like(dies { $b->add_field(x => size => 3) },                                                            qr/add_field\('x'\) got unknown option\(s\): size/, "Unknown options croak");
    like(dies { $b->add_field(x => db_type => {oracle => 'x'}) },                                           qr/'db_type' names unknown database\(s\): oracle/,  "and unknown databases in db_type");
    like(dies { $b->add_field(x => references => {a => 'b', c => 'd'}) },                                   qr/'references' must be \{table => field\}/,        "references names one field");
    like(dies { $b->add_field(x => generated => 'a + 1') },                                                 qr/'generated' must be/,                            "generated is literal SQL");
    like(dies { $b->add_field(\"x int", 'extra') },                                                         qr/literal SQL takes nothing else/,                 "A literal column takes nothing else");
    like(dies { $b->add_index(['id'], bogus => 1) },                                                        qr/takes 'name', 'unique', and 'using'/,            "and only name, unique, and using");
    like(dies { $b->add_index(['id'], using => 'b tree') },                                                 qr/'using' must be an index type name/,             "using is one word");
    like(dies { $new->()->add_field(a => db_type => 'integer', primary_key => 1)->primary_key('a')->spec }, qr/given both/,                                     "The key is given one way");
    like(dies { $new->()->add_field(a => db_type => 'integer')->add_index('b')->spec },                     qr/names the field 'b', which was not added/,       "Indexes name added fields");
    like(dies { $new->()->fill('users') },                                                                  qr/fill\(\) takes one handle/,                      "fill() takes a handle or bound SQL");
    like(dies { $new->()->fill(\['SELECT 1'])->fill(\['SELECT 2']) },                                       qr/fill\(\) was called already/,                    "once");
};

done_testing;
