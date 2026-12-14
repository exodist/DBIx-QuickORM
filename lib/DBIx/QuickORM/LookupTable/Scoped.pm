package DBIx::QuickORM::LookupTable::Scoped;
use strict;
use warnings;

our $VERSION = '0.000038';

use Role::Tiny::With;

use parent 'DBIx::QuickORM::LookupTable';
use Object::HashBase qw{
    +depth
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::LookupTable::Scoped - Guard transaction boundaries, with no row cache.

=head1 DESCRIPTION

This is the lookup table for C<< lookup => 'Scoped' >>. It caches nothing, so
rows work much as they do in L<DBIx::Class>. Its only checks are at transaction
boundaries.

=head1 SYNOPSIS

See L<DBIx::QuickORM::Manual::DocSchema> for the schema this project's
documentation uses.

=for highlighter language=perl

    my $orm = DBIx::QuickORM->new(credentials => \%credentials, lookup => 'Scoped');

    my $ann = $orm->insert(users => {name => 'Ann'});
    my $id  = $ann->field('id');

    my $one = $orm->find(users => $id);
    my $two = $orm->find(users => $id);    # new row data: both are canonical

B<NOTES:>

=over 4

=item 1.

Every read returns new row data. Every copy of a row is canonical, except in the cases below.

=item 2.

Row data from outside a transaction is not canonical inside it. If you write with it under C<enforce_canon>, the default in a transaction, the write croaks.

=item 3.

Row data from a transaction or savepoint that rolled back is not canonical anywhere. Writing with it will croak until you refresh it, even with C<enforce_canon> off.

=item 4.

When a savepoint commits, its rows pass to the enclosing level. When the root transaction commits, they become outside rows.

=item 5.

A stale copy is still canonical, so a write from an older copy of a row is not caught.

=item 6.

Row data read before a transaction is canonical again once it ends, even when the transaction changed that row.

=item 7.

Rows read around the lookup table (with C<no_cache()> or C<bare()>) are canonical outside a transaction. Inside one, they count as read before it began.

=item 8.

The lookup table does not catch raw row data from another connection, or from a connection a forked child inherited.

=item 9.

The ORM croaks if C<retain_cache> is true, and C<cache> options always miss.

=item 10.

Use L<DBIx::QuickORM::LookupTable::Identity> (the default) where these risks matter.

=back

For more details see L<DBIx::QuickORM::Manual::Caching/"LOOKUP TABLES">.

=cut

sub init {
    my $self = shift;
    $self->SUPER::init();
    $self->{+DEPTH} = 0;
}

=head1 ATTRIBUTES AND METHODS

This class has the methods of L<DBIx::QuickORM::Role::LookupTable>. The ones
that drop rows (C<gone()>, C<forget()>, C<clear()>, C<remove_table()>) do
nothing, since the lookup table holds nothing. The methods below differ from
the role's description.

=cut

sub caches { 0 }

sub lookup { undef }

sub gone         { }
sub forget       { }
sub clear        { }
sub remove_table { }

sub is_canon { $_[0]->canon_status($_[1], $_[2]) ? 0 : 1 }

sub ingest       { $_[0]->_tag($_[2]) }
sub store        { $_[0]->_tag($_[2]) }
sub update_entry { $_[0]->_tag($_[4]) }

sub ingest_many {
    my $self = shift;
    my ($table, $rows) = @_;
    $self->_tag($_) for @$rows;
    return $rows;
}

=pod

=over 4

=item $status = $lookup->canon_status($table, \%row_data)

Returns undef while the row data is canonical. Otherwise it returns a hashref whose C<cause> says why not.

B<Arguments:>

=over 4

=item 1.

$table - Required: The table name.

=item 2.

\%row_data - Required: The row hash.

=back

    my $txn    = $orm->txn;
    my $before = $orm->canon_status(users => $ann);    # {cause => 'txn'}

    my $read = $orm->find(users => $id);
    my $in   = $orm->canon_status(users => $read);     # undef
    $txn->rollback;

    my $after = $orm->canon_status(users => $ann);     # undef: outside again
    my $dead  = $orm->canon_status(users => $read);    # {cause => 'rolled_back'}

B<What each cause means:>

=over 4

=item * C<deleted>, C<not_in_db> - The row's L<DBIx::QuickORM::RowState> marks it so.

=item * C<txn> - The row data is from outside the open transaction.

=item * C<rolled_back> - The row data is from a transaction or savepoint that rolled back, or whose outcome is unknown.

=back

=back

=cut

sub canon_status {
    my $self = shift;
    my ($table, $data) = @_;

    my $stored = $self->_stored_status($data);
    return $stored if $stored;

    # Outside a transaction all row data is canonical, even data another connection's open transaction stored.
    # Inside one, the row state's token for the level that stored it says where it is from. Row data never stored
    # in a transaction, and data from before the open transaction, are both "outside". A rolled-back token was
    # reported above.
    return undef unless $self->{+DEPTH};
    my $token = DBIx::QuickORM::RowState->_stored_token($data);
    return {cause => 'txn'} if !$token || $token->{outside};
    return undef;
}

# {{{ Transaction events

# The row state keeps the level tokens. Only the depth is needed here.
sub begin_root       { $_[0]->{+DEPTH}++; return }
sub push_level       { $_[0]->{+DEPTH}++; return }
sub rollback_level   { $_[0]->{+DEPTH}--; return }
sub commit_level     { $_[0]->{+DEPTH}--; return }
sub clear_txn_levels { }

# }}} Transaction events

sub _tag {
    my $self = shift;
    my ($data) = @_;

    # An eager mark, not _defer_stored(): canon_status() reads the level token mid-transaction.
    $self->{+ROW_STATES}->mark_stored($data) if $self->{+DEPTH};
    return $data;
}

with 'DBIx::QuickORM::Role::LookupTable';

1;

__END__

=head1 SOURCE

The source code repository for DBIx-QuickORM can be found at
L<https://github.com/exodist/DBIx-QuickORM>.

=head1 MAINTAINERS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 AUTHORS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 COPYRIGHT

Copyright Chad Granum E<lt>exodist7@gmail.comE<gt>.

This program is free software; you can redistribute it and/or
modify it under the same terms as Perl itself.

See L<https://dev.perl.org/licenses/>

=cut
