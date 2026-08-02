# Test origin: AI
use Test2::V0;

# DBIx::QuickORM::Role::Row supplies fallback insert/insert_or_save/save/delete
# for classes that compose the role without inheriting DBIx::QuickORM::Row.
# insert and save both reject an immutable (detached) row through
# _assert_mutable; delete skipped the guard, so a role-only class would write
# through a detached snapshot.

use DBIx::QuickORM::Role::Row;

{

    package t::RoleOnlySource;
    sub new         { bless {}, shift }
    sub primary_key { ['id'] }
}

{

    package t::RoleOnlyRow;
    use Carp qw/croak/;

    BEGIN {
        no strict 'refs';
        for my $stub (
            qw{
            _state check_sync discard field field_is_desynced fields force_sync
            inflated_field is_desynced is_invalid is_valid literal_field
            pending_field pending_fields raw_field raw_fields raw_pending_field
            raw_pending_fields raw_stored_field raw_stored_fields refresh
            stored_field stored_fields update
            }
            )
        {
            *{__PACKAGE__ . "::$stub"} = sub { };
        }
    }

    sub new         { bless {}, shift }
    sub source      { t::RoleOnlySource->new }
    sub in_storage  { 1 }
    sub has_pending { 1 }

    sub connection      { croak "the write reached the connection" }
    sub _assert_mutable { croak "Detached row snapshots are immutable" }

    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Row';
}

my $row = t::RoleOnlyRow->new;

like(
    dies { $row->insert },
    qr/Detached row snapshots are immutable/,
    "the role's insert rejects an immutable row"
);

like(
    dies { $row->save },
    qr/Detached row snapshots are immutable/,
    "the role's save rejects an immutable row"
);

like(
    dies { $row->delete },
    qr/Detached row snapshots are immutable/,
    "the role's delete rejects an immutable row"
);

done_testing;
