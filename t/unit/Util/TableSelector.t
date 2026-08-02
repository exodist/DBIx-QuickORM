# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Util::TableSelector qw{
    normalize_table_selector
    select_table_catalog
    table_is_skipped
};

{

    package Local::DeclaredTable;

    sub new {
        my $class = shift;
        return bless {db_name => shift}, $class;
    }

    sub db_name { $_[0]->{db_name} }
}

{

    package Local::AutofillSelector;

    sub new {
        my $class = shift;
        return bless {skip => {@_}}, $class;
    }

    sub skip {
        my $self   = shift;
        my %params = @_;
        return $self->{skip}->{$params{table}} ? 1 : 0;
    }
}

subtest normalize_selectors => sub {
    my $pattern = qr/^audit_/;
    is(normalize_table_selector(undef),               undef,               'undef means unrestricted');
    is(normalize_table_selector('*'),                 undef,               'a lone wildcard means unrestricted');
    is(normalize_table_selector([]),                  [],                  'an empty array selects no tables');
    is(normalize_table_selector('users'),             ['users'],           'one table name becomes a selector list');
    is(normalize_table_selector(['users', $pattern]), ['users', $pattern], 'names and patterns retain order');

    like(
        dies { normalize_table_selector(['*', 'users']) },
        qr/cannot mix '\*' or undef/,
        'wildcard cannot be mixed with restrictions',
    );
    like(
        dies { normalize_table_selector('', name => 'tables') },
        qr/tables entries must be nonempty/,
        'the caller label is used in validation errors',
    );
};

subtest select_by_physical_alias_and_pattern => sub {
    my $people  = Local::DeclaredTable->new('users');
    my $archive = Local::DeclaredTable->new('archive_rows');
    my $catalog = [
        {db_name => 'users',      type => 'table'},
        {db_name => 'audit_log',  type => 'table'},
        {db_name => 'other_data', type => 'view'},
    ];
    my $declared = {
        People  => $people,
        Archive => $archive,
    };
    my $autofill = Local::AutofillSelector->new;

    my $selection = select_table_catalog(
        ['People', qr/^audit_/],
        $catalog,
        $declared,
        $autofill,
    );

    is(
        [map { $_->{db_name} } @{$selection->{selected_catalog}}],
        ['users', 'audit_log'],
        'declared alias and regexp select their physical catalog entries',
    );
    is($selection->{selected_declared}, {People  => $people},  'selected declarations follow the physical selection');
    is($selection->{deferred_declared}, {Archive => $archive}, 'unselected declarations remain deferred');
    is(
        $selection->{table_name_map},
        {
            users        => 'People',
            People       => 'People',
            audit_log    => 'audit_log',
            other_data   => 'other_data',
            archive_rows => 'Archive',
            Archive      => 'Archive',
        },
        'physical and declared spellings map to final ORM names',
    );
};

subtest skip_and_collision_rules => sub {
    my $catalog = [
        {db_name => 'users'},
        {db_name => 'audit_log'},
    ];
    my $autofill = Local::AutofillSelector->new(audit_log => 1);

    ok(table_is_skipped($autofill,  'audit_log'), 'skip helper recognizes an excluded spelling');
    ok(!table_is_skipped($autofill, 'users'),     'skip helper accepts an included spelling');
    like(
        dies { select_table_catalog(['audit_log'], $catalog, {}, $autofill) },
        qr/excluded by autoskip/,
        'an exact selector cannot request an autoskipped table',
    );

    my $selected = select_table_catalog([qr/.*/], $catalog, {}, $autofill);
    is([map { $_->{db_name} } @{$selected->{selected_catalog}}], ['users'], 'a pattern silently omits autoskipped tables');

    like(
        dies { select_table_catalog(['missing'], $catalog, {}, Local::AutofillSelector->new) },
        qr/Unknown table name\(s\).*'missing'/,
        'unknown exact names are reported',
    );

    my $declared = {audit_log => Local::DeclaredTable->new('users')};
    like(
        dies { select_table_catalog(['users'], $catalog, $declared, Local::AutofillSelector->new) },
        qr/already belongs to another database relation/,
        'a declared alias cannot shadow another physical relation',
    );
};

done_testing;
