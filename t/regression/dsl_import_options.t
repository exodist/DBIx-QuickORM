# Test origin: AI
use Test2::V0 '!meta', '!pass';

# Import-time option handling: only/skip must not disable the machinery
# ('import' + 'builder') that a downstream `use My::ORM` depends on, an unknown
# import 'type' must be rejected, and `no DBIx::QuickORM` must remove a function
# installed under a renamed name.

# 1. only => ['table'] keeps import + builder installed.
{

    package My::Only;
    use DBIx::QuickORM only => ['table'];
}

ok(My::Only->can('table'),   "only => ['table'] installs the requested function");
ok(My::Only->can('builder'), "only => [...] still installs 'builder'");
# ->can('import') is always true (every package inherits a default import), so
# check the actually-installed slot in the package instead.
ok(defined(&My::Only::import), "only => [...] still installs 'import' for a type=>orm package");
ok(!My::Only->can('schema'),   "only => ['table'] does skip the non-listed functions");

# 2. Unknown type croaks at import time.
like(
    dies { eval "package My::Bogus; use DBIx::QuickORM type => 'bogus'; 1" or die $@ },
    qr/Unknown import type 'bogus'/,
    "an unknown import type croaks",
);

# 3. A renamed function is removed by unimport.
{

    package My::Rename;
    use DBIx::QuickORM rename => {table => 'mytable'};
}

ok(My::Rename->can('mytable'), "rename installs the function under the new name");
ok(!My::Rename->can('table'),  "rename does not also install the original name");

# This is exactly what `no DBIx::QuickORM` inside My::Rename resolves to.
DBIx::QuickORM->unimport_from('My::Rename');

ok(!My::Rename->can('mytable'), "unimport removes the renamed function");

# 4. Cleanup removes a CODE slot only while the exact imported wrapper remains.
{

    package My::Replacement;
    our $owned = 'scalar survives';
    use DBIx::QuickORM rename => {column => 'owned'}, only => ['column'];
}

{
    no warnings 'redefine';
    *My::Replacement::owned = sub { 'replacement' };
}

DBIx::QuickORM->unimport_from('My::Replacement');

is(My::Replacement->owned,  'replacement',     'unimport leaves a later replacement CODE slot alone');
is($My::Replacement::owned, 'scalar survives', 'unimport leaves a replacement glob scalar alone');

{

    package My::OwnedWrapper;
    our $owned        = 'kept scalar';
    our @owned        = qw/kept array/;
    our %owned        = (kept => 'hash');
    our $owned_output = '';

    format owned =
kept format
.

    use DBIx::QuickORM rename => {column => 'owned'}, only => ['column'];

    my $owned_glob = \*owned;
    open $owned_glob, '>', \$owned_output or die "Could not open scalar filehandle: $!";
}

DBIx::QuickORM->unimport_from('My::OwnedWrapper');

ok(!My::OwnedWrapper->can('owned'), 'unimport removes its exact wrapper CODE slot');
is($My::OwnedWrapper::owned,  'kept scalar',    'unimport preserves non-CODE slots beside its wrapper');
is(\@My::OwnedWrapper::owned, [qw/kept array/], 'unimport preserves the ARRAY slot beside its wrapper');
is(\%My::OwnedWrapper::owned, {kept => 'hash'}, 'unimport preserves the HASH slot beside its wrapper');

{
    no strict 'refs';
    ok(defined(*{'My::OwnedWrapper::owned'}{FORMAT}), 'unimport preserves the FORMAT slot beside its wrapper');
    my $io = *{'My::OwnedWrapper::owned'}{IO};
    ok($io, 'unimport preserves the IO slot beside its wrapper');
    print {$io} 'kept io';
    close $io;
}

is($My::OwnedWrapper::owned_output, 'kept io', 'the preserved IO slot remains usable');

{

    package My::Skip;
    use DBIx::QuickORM skip => {column => 1};
}

ok(!My::Skip->can('column'), 'skip avoids installing the conflicting DSL name');
ok(My::Skip->can('table'),   'skip leaves unrelated DSL names available');
DBIx::QuickORM->unimport_from('My::Skip');

# 5. A pre-import CODE slot gets Perl's warning but is not restored later.
{

    package My::Collision;
    sub collision { 'original' }
}

my $collision_warnings = warnings {

    package My::Collision;
    DBIx::QuickORM->import(rename => {column => 'collision'}, only => ['column']);
};

like(
    $collision_warnings,
    [qr/Subroutine My::Collision::collision redefined/],
    'an import collision emits the ordinary redefine warning',
);

DBIx::QuickORM->unimport_from('My::Collision');

ok(!My::Collision->can('collision'), 'cleanup does not restore a CODE slot overwritten by import');

done_testing;
