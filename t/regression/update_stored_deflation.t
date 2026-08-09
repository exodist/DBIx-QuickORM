# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use File::Temp qw/tempdir/;
use DBIx::QuickORM::SQLBuilder::SQLAbstractPlus;

BEGIN {
    skip_all "DBD::SQLite is required for these tests"
        unless eval { require DBD::SQLite; 1 };
}

{

    package My::UpdateBinary;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? unpack('H*', $params{value}) : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? pack('H*', $params{value}) : undef;
    }

    sub qorm_affinity { 'binary' }

    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        return 1 unless defined($left) || defined($right);
        return 0 unless defined($left) && defined($right);
        return $left eq $right;
    }
}

{

    package My::UpdateTenX;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} / 10 : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} * 10 : undef;
    }

    sub qorm_affinity { 'numeric' }

    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        no warnings 'uninitialized';
        return $left == $right;
    }
}

{

    package My::StatefulGuardTenX;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $DEFLATIONS = 0;

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return defined($params{value}) ? $params{value} / 10 : undef;
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return undef unless defined $params{value};
        return ($params{value} * 10) + $DEFLATIONS++;
    }

    sub qorm_affinity { 'numeric' }

    sub qorm_value_type { 'inflated' }

    sub qorm_compare {
        my ($class, $left, $right) = @_;
        no warnings 'uninitialized';
        return $left == $right;
    }
}

{

    package My::StatefulPrimaryKey;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::Type';

    our $DEFLATIONS = 0;

    sub qorm_inflate {
        my $class  = shift;
        my %params = @_;
        return $params{value};
    }

    sub qorm_deflate {
        my $class  = shift;
        my %params = @_;
        return $params{value} . '-' . ++$DEFLATIONS;
    }

    sub qorm_affinity   { 'string' }
    sub qorm_value_type { 'inflated' }
}

{

    package My::UnmarkedGuardBuilder;
    use Object::HashBase;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder';

    sub _delegate {
        my $self = shift;
        return DBIx::QuickORM::SQLBuilder::SQLAbstractPlus->new(dialect => $self->dialect);
    }

    sub _without_assignments {
        my $self = shift;
        my ($envelope) = @_;
        delete $_->{write_assignment} for @{$envelope->{bind}};
        return $envelope;
    }

    sub qorm_update {
        my $self = shift;
        return $self->_without_assignments($self->_delegate->qorm_update(@_));
    }

    sub qorm_insert {
        my $self = shift;
        return $self->_without_assignments($self->_delegate->qorm_insert(@_));
    }

    sub qorm_analyze_guard {
        my $self = shift;
        return $self->_delegate->qorm_analyze_guard(@_);
    }

    sub _qorm_capability_names { qw/guard_analysis insert mandatory_criteria update/ }
}

{

    package My::AmbiguousPrimaryKeyBuilder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstractPlus';

    sub qorm_update {
        my $self         = shift;
        my $envelope     = $self->SUPER::qorm_update(@_);
        my ($assignment) = grep { $_->{write_assignment} && ($_->{field} // '') eq 'track_id' } @{$envelope->{bind}};
        return $envelope unless $assignment;

        my $after_assignments = 1 + (sort { $b <=> $a } map { $_->{param} } grep { $_->{write_assignment} } @{$envelope->{bind}})[0];
        $_->{param}++ for grep { $_->{param} >= $after_assignments } @{$envelope->{bind}};
        push @{$envelope->{bind}} => {
            %$assignment,
            param => $after_assignments,
            value => $assignment->{value} + 1,
        };
        $envelope->{statement} =~ s/(\s+WHERE\s+)/, "track_id" = ?$1/;
        return $envelope;
    }
}

use DBIx::QuickORM;

my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/update-deflation.sqlite";

{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE tracks (track_id INTEGER PRIMARY KEY, title TEXT, rating INTEGER, payload BLOB)');
    $dbh->do('CREATE TABLE stateful_tracks (track_id INTEGER PRIMARY KEY, title TEXT, rating INTEGER)');
    $dbh->do('CREATE TABLE typed_keys (track_id TEXT PRIMARY KEY, title TEXT)');
    $dbh->do('CREATE TABLE untrusted_identity (track_id INTEGER PRIMARY KEY, title TEXT)');
    $dbh->do(q{INSERT INTO tracks (track_id, title, rating) VALUES (1, 'one', 60), (2, 'two', 50)});
    $dbh->do(q{INSERT INTO stateful_tracks (track_id, title, rating) VALUES (1, 'stateful', 60)});
    $dbh->do(<<'    SQL');
        CREATE TRIGGER move_untrusted_identity
        AFTER INSERT ON untrusted_identity
        BEGIN
            UPDATE untrusted_identity SET track_id = NEW.track_id + 100 WHERE track_id = NEW.track_id;
        END
    SQL
    $dbh->disconnect;
}

db update_deflation_db => sub {
    dialect 'SQLite';
    db_name 'main';
    connect sub { DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0}) };
};

orm update_deflation_orm => sub {
    db 'update_deflation_db';
    autofill sub { };
    schema update_deflation_schema => sub {
        table tracks => sub {
            column track_id => sub { primary_key; affinity 'numeric' };
            column title    => sub { affinity 'string' };
            column rating   => sub { type 'My::UpdateTenX' };
            column payload  => sub { type 'My::UpdateBinary' };
        };
        table stateful_tracks => sub {
            column track_id => sub { primary_key; affinity 'numeric' };
            column title    => sub { affinity 'string' };
            column rating   => sub { type 'My::StatefulGuardTenX' };
        };
        table typed_keys => sub {
            column track_id => sub { primary_key; type 'My::StatefulPrimaryKey' };
            column title    => sub { affinity 'string' };
        };
        table untrusted_identity => sub {
            mutates_on_write 1;
            column track_id => sub { primary_key; affinity 'numeric' };
            column title    => sub { affinity 'string' };
        };
    };
};

sub connect_orm {
    return orm('update_deflation_orm')->connect;
}

sub db_rating {
    my ($id)    = @_;
    my $dbh     = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($value) = $dbh->selectrow_array('SELECT rating FROM tracks WHERE track_id = ?', undef, $id);
    $dbh->disconnect;
    return $value;
}

sub db_payload {
    my ($id)    = @_;
    my $dbh     = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($value) = $dbh->selectrow_array('SELECT payload FROM tracks WHERE track_id = ?', undef, $id);
    $dbh->disconnect;
    return $value;
}

subtest bound_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);

    is($row->field('rating'), 6, 'the fetched value inflates');
    $row->update({rating => 7});

    is($row->field('rating'),            7,  'the updated field is immediately correct');
    is($row->raw_stored_field('rating'), 70, 'STORED holds the value sent to the database');
    is(db_rating(1),                     70, 'the database holds the deflated value');
};

subtest bulk_cached_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 2);

    $con->handle('tracks')->where({track_id => 2})->update({rating => 9});

    is($row->field('rating'),            9,  'a cached row reflects the bulk update');
    is($row->raw_stored_field('rating'), 90, 'the bulk path caches the deflated value');
    is(db_rating(2),                     90, 'the bulk update sent the deflated value');
};

subtest bound_primary_key_update_uses_set_bind => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 2);

    $con->handle('tracks')->row($row)->update({track_id => 20});

    is($row->raw_stored_field('track_id'), 20,    'the cached primary key is the new SET value');
    is(db_rating(20),                      90,    'the database row moved to the new primary key');
    is(db_rating(2),                       undef, 'the old guarded primary key no longer exists');
    ref_is(
        $con->by_id(tracks => 20)->row_identity,
        $row->row_identity,
        'the identity cache moved to the new primary key',
    );
};

subtest cas_win => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);
    $row->update({rating => 6});

    my $result = $row->cas({rating => 6}, {rating => 4});
    ok($result, 'CAS won');
    is($row->field('rating'),            4,  'CAS leaves the inflated field correct');
    is($row->raw_stored_field('rating'), 40, 'CAS caches the deflated value');
    is(db_rating(1),                     40, 'CAS sent the deflated value');
};

subtest ordinary_typed_cas_guard_retains_raw_observation => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);
    $row->update({title => 'typed-guard-ready', rating => 6});

    my $first;
    my $warnings = warnings {
        $first = $row->cas({rating => 6}, {title => 'typed-guard-observed', rating => 6});
    };
    ok($first, 'ordinary CAS with a typed equality guard wins');
    like(join("\n", @$warnings), qr/do not advance any guard column/, 'an equal typed assignment and guard compare in database format and warn');
    is($row->raw_stored_field('rating'), 60, 'the winning ordinary guard retains the exact deflated database value');

    my $second = $row->cas(['rating'], {rating => 7});
    ok($second, 'a later raw-state CAS uses the retained database-format guard and wins');
    is($row->raw_stored_field('rating'), 70, 'the later CAS stores its deflated assignment');
    is(db_rating(1),                     70, 'the row and database remain synchronized across both guard forms');
};

subtest ordinary_null_cas_guard_is_exact_without_a_bind => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 20);
    $row->update({title => undef, rating => 5});

    my $first;
    my $first_warnings = warnings {
        $first = $row->cas({title => undef}, {rating => 6});
    };
    ok($first, 'a CAS with an ordinary NULL equality guard wins');
    like(join("\n", @$first_warnings), qr/do not advance any guard column/, 'an untouched NULL guard still warns');
    ok(exists($row->raw_stored_fields->{title}), 'the winning IS NULL predicate retains an exact guard observation');
    is($row->raw_stored_field('title'), undef, 'the retained NULL guard stays raw undef');

    my $second;
    my $second_warnings = warnings {
        $second = $row->cas({title => undef}, {title => 'advanced'});
    };
    ok($second, 'a CAS can advance from an ordinary NULL guard');
    is($second_warnings, [], 'advancing from NULL does not emit the non-advancing warning');
};

subtest unmarked_custom_guard_is_cleared_instead_of_redeflated => sub {
    my $con     = connect_orm();
    my $builder = My::UnmarkedGuardBuilder->new;
    my $row     = $con->handle('stateful_tracks')->by_id(1);
    $My::StatefulGuardTenX::DEFLATIONS = 0;

    my $first;
    my $first_warnings = warnings {
        $first = $con->handle($row)->sql_builder($builder)->cas({rating => 6}, {title => 'first'});
    };
    ok($first, 'the custom producer CAS wins with its ordinary typed guard');
    like(join("\n", @$first_warnings), qr/do not advance any guard column/, 'missing exact guard provenance warns conservatively');
    is($My::StatefulGuardTenX::DEFLATIONS, 1, 'the executed guard is deflated exactly once');
    ok(!exists($row->raw_stored_fields->{rating}), 'an unmarked ordinary guard is cleared instead of synthesized');
    ok(!exists($row->raw_stored_fields->{title}),  'an unmarked CAS assignment is not published from application input');
    is($row->raw_field('rating'), 60,      'lazy readback restores the database-format guard value');
    is($row->raw_field('title'),  'first', 'lazy readback restores the unmarked CAS assignment');

    my $second;
    my $second_warnings = warnings { $second = $row->cas(['rating'], {title => 'second'}) };
    ok($second, 'a later raw-state CAS wins with the lazily observed guard');
    like(join("\n", @$second_warnings), qr/do not advance any guard column/, 'the later unchanged raw guard still warns');
};

subtest unmarked_custom_writes_are_not_raw_observations => sub {
    my $con     = connect_orm();
    my $builder = My::UnmarkedGuardBuilder->new;
    my $handle  = $con->handle('stateful_tracks');
    my $row     = $handle->by_id(1);

    $My::StatefulGuardTenX::DEFLATIONS = 0;
    $con->handle($row)->sql_builder($builder)->update({rating => 7});
    is($My::StatefulGuardTenX::DEFLATIONS, 1, 'an unmarked custom update deflates its typed value exactly once');
    ok(!exists($row->raw_stored_fields->{rating}), 'an unmarked custom update clears its unproven typed value');
    is($handle->where({track_id => 1})->data_only->one->{rating}, 70, 'the custom update stored its deflated value');
    is($row->raw_field('rating'),                                 70, 'lazy readback restores the custom update value');

    $My::StatefulGuardTenX::DEFLATIONS = 0;
    my $inserted = $handle->sql_builder($builder)->insert({track_id => 2, title => 'inserted', rating => 8});
    is($My::StatefulGuardTenX::DEFLATIONS, 1, 'an unmarked custom insert deflates its typed value exactly once');
    ok(!exists($inserted->raw_stored_fields->{rating}), 'an unmarked custom insert does not publish application data as raw state');
    is($handle->where({track_id => 2})->data_only->one->{rating}, 80, 'the custom insert stored its deflated value');
    is($inserted->raw_field('rating'),                            80, 'lazy readback restores the custom insert value');

    my @updates;
    $con->add_query_hook(
        sub {
            my $event = shift;
            push @updates => $event->{statement} if $event->{statement} =~ m{\AUPDATE}i;
        },
    );
    like(
        dies { $con->handle($row)->sql_builder($builder)->update({track_id => 3}) },
        qr/primary-key.*assignment provenance/,
        'an unmarked custom update cannot relocate Row identity from application input',
    );
    is(\@updates, [], 'the rejected unmarked primary-key update sends no UPDATE');

    @updates = ();
    like(
        dies { $con->handle($row)->sql_builder($builder)->cas({rating => 7}, {track_id => 3}) },
        qr/primary-key.*assignment provenance/,
        'an unmarked custom CAS cannot relocate Row identity from application input',
    );
    is(\@updates, [], 'the rejected unmarked primary-key CAS sends no UPDATE');
    ok($handle->by_id(1), 'the rejected unmarked primary-key writes leave the Row at its original identity');

    my $untrusted = $con->handle('untrusted_identity')->sql_builder($builder);
    like(
        dies { $untrusted->insert({track_id => 7, title => 'would-move'}) },
        qr/primary-key.*assignment provenance/,
        'untrusted RETURNING cannot establish an unmarked inserted identity',
    );
    is($con->handle('untrusted_identity')->count, 0, 'the untrusted identity preflight runs before the trigger can move the key');
};

subtest ambiguous_primary_key_assignments_are_rejected => sub {
    my $con     = connect_orm();
    my $builder = My::AmbiguousPrimaryKeyBuilder->new;
    my $handle  = $con->handle('typed_keys');
    my @updates;
    $con->add_query_hook(
        sub {
            my $event = shift;
            push @updates => $event->{statement} if $event->{statement} =~ m{\AUPDATE}i;
        },
    );
    $My::StatefulPrimaryKey::DEFLATIONS = 0;

    like(
        dies { $handle->where({track_id => 'missing'})->sql_builder($builder)->update({track_id => 3}) },
        qr/primary-key.*assignment provenance/,
        'differing post-deflation assignments cannot prove the primary key written by a custom producer',
    );
    is($My::StatefulPrimaryKey::DEFLATIONS, 2,  'each marked primary-key assignment is deflated exactly once during preflight');
    is(\@updates,                           [], 'the ambiguous typed primary-key preflight sends no UPDATE');
    is($handle->count,                      0,  'the rejected preflight leaves the table empty');
};

subtest rollback_restores_stored => sub {
    connect_orm()->by_id(tracks => 1)->update({rating => 7});

    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);
    my $txn = $con->txn;

    $row->refresh;
    $row->update({rating => 3});
    is($row->field('rating'), 3, 'the transaction sees its update');

    $txn->rollback;
    is($row->field('rating'),            7,  'rollback restores the old inflated value');
    is($row->raw_stored_field('rating'), 70, 'rollback restores the old database-format value');
    is(db_rating(1),                     70, 'the database update rolled back');
};

subtest forked_bound_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);
    $row->update({rating => 6});

    {
        my $sth = $con->handle('tracks')->row($row)->forked->update({rating => 8});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'forked update returns an async handle');
    }

    is($row->field('rating'),            8,  'the parent uses the value bound by the child');
    is($row->raw_stored_field('rating'), 80, 'the relayed value is not deflated twice');
    is(db_rating(1),                     80, 'the child sent the deflated value');
};

subtest forked_primary_key_update_relocates_parent_identity => sub {
    my $con    = connect_orm();
    my $handle = $con->handle('tracks');
    my $row    = $handle->insert({track_id => 30, title => 'fork-key', rating => 4});

    {
        my $sth = $con->handle($row)->forked->update({track_id => 31});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'the primary-key update runs through the forked path');
    }

    is($row->raw_stored_field('track_id'), 31, 'the parent Row receives the child-bound primary key');
    ref_is($handle->by_id(31)->row_identity, $row->row_identity, 'the parent identity map moves to the relayed key');
    ok(!$handle->where({track_id => 30})->data_only->one, 'the old database key is gone after fork completion');
};

subtest forked_binary_update => sub {
    my $con = connect_orm();
    my $row = $con->by_id(tracks => 1);

    {
        my $sth = $con->handle('tracks')->row($row)->forked->update({payload => '00ff80'});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'forked binary update returns an async handle');
    }

    is($row->field('payload'), '00ff80', 'the parent inflates the child-bound binary value');
    is(unpack('H*', $row->raw_stored_field('payload')), '00ff80', 'the relay preserves cached binary bytes');
    is(unpack('H*', db_payload(1)),                     '00ff80', 'the child sent the binary bytes to the database');
};

subtest forked_update_without_cache => sub {
    my $definition = orm('update_deflation_orm');

    require DBIx::QuickORM::ORM;
    my $plain_orm = DBIx::QuickORM::ORM->new(
        db       => $definition->db,
        schema   => $definition->schema,
        autofill => $definition->autofill,
        dedup    => 0,
        cache    => 0,
    );
    my $con = $plain_orm->connect;
    my $row = $con->by_id(tracks => 1);

    ok(!$con->dedup, 'deduplication is disabled');
    ok(!$con->cache, 'caching is disabled');
    {
        my $sth = $con->handle('tracks')->row($row)->forked->update({rating => 9});
        ok($sth->DOES('DBIx::QuickORM::Role::Async'), 'the uncached forked update is asynchronous');
    }

    is($row->field('rating'),            9,  'the bound row is maintained without a cache');
    is($row->raw_stored_field('rating'), 90, 'the uncached row receives the child-bound value');
    is(db_rating(1),                     90, 'the uncached forked update reached the database');
};

done_testing;
