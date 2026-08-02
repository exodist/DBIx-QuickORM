# Test origin: AI
use strict;
use warnings;

use Test2::V0;

use DBIx::QuickORM::Connection;
use DBIx::QuickORM::ORM;

like(
    dies { DBIx::QuickORM::ORM->new(row_manager => 'Legacy::Rows') },
    qr/'manager' and 'row_manager'.*removed/,
    'ORM rejects the removed row_manager constructor parameter',
);

like(
    dies { DBIx::QuickORM::Connection->new(manager => 'Legacy::Manager') },
    qr/'manager' and 'row_manager'.*removed/,
    'Connection rejects the removed manager constructor parameter',
);

done_testing;
