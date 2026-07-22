package DBIx::QuickORM::SQLBuilder::Criteria;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/clone_plain_data/;

sub new;

use Object::HashBase qw{
    <_records
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::Criteria - Mandatory equality criteria for a query.

=head1 DESCRIPTION

This internal value carries equality constraints that QuickORM itself knows
must hold, such as row identity and relationship keys. It is separate from the
selected builder's public condition language. Builders must render every
criterion as an outermost conjunction with the user's condition.

Criteria are immutable. Construction and public access isolate records and
DBI bind arguments; trusted producer internals may read the private immutable
records without another copy.

=head1 SYNOPSIS

    my $criteria = DBIx::QuickORM::SQLBuilder::Criteria->new(
        equalities => [
            {
                field          => 'id',
                value          => 42,
                representation => 'raw',
            },
        ],
    );

=head1 ATTRIBUTES

=over 4

=item _records

The private equality-record storage. Public access uses C<equalities>, which
returns defensive copies.

=back

=head1 PUBLIC METHODS

=over 4

=item $criteria = DBIx::QuickORM::SQLBuilder::Criteria->new(equalities => \@records)

Construct criteria from equality records. Each record requires a plain scalar
C<field> and accepts C<ordinary> or C<raw> as its C<representation>.

=cut

sub new {
    my $class  = shift;
    my %params = @_;

    my $input = $params{equalities} // [];
    croak "Criteria 'equalities' must be an arrayref" unless ref($input) eq 'ARRAY';

    my @equalities = map { $class->_copy_equality($_) } @$input;
    return $class->_new_records(\@equalities);
}

=pod

=item $criteria = DBIx::QuickORM::SQLBuilder::Criteria->from_hash(\%values, %params)

Construct one equality per hash key. C<representation> defaults to C<ordinary>.
An optional C<fields> arrayref selects and orders the keys.

=cut

sub from_hash {
    my $class = shift;
    my ($values, %params) = @_;
    croak "Criteria values must be a hashref" unless ref($values) eq 'HASH';

    my $fields = $params{fields} // [sort keys %$values];
    croak "Criteria 'fields' must be an arrayref" unless ref($fields) eq 'ARRAY';
    croak "Criteria field '$_' is absent from the values hash"
        for grep { !exists $values->{$_} } @$fields;
    my $representation = $params{representation} // 'ordinary';
    return $class->new(
        equalities => [
            map {
                +{
                    field          => $_,
                    value          => $values->{$_},
                    representation => $representation,
                }
            } @$fields
        ],
    );
}

=pod

=item $records = $criteria->equalities

Return a fresh arrayref containing fresh equality records.

=item $bool = $criteria->is_empty

Return true when there are no equality records.

=back

=cut

sub equalities {
    my $self = shift;
    return [map { ref($self)->_clone_equality($_) } @{$self->{+_RECORDS}}];
}

sub is_empty {
    my $self = shift;
    return @{$self->{+_RECORDS}} ? 0 : 1;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $copy = $class->_copy_equality(\%record)

Validate and copy one equality record.

=item $criteria = $class->_new_records(\@validated)

Construct from already validated immutable records.

=item $copy = $class->_clone_equality(\%record)

Return a defensive copy of a validated equality record.

=item $records = $criteria->_equalities

Return the private immutable record array for trusted QuickORM internals.

=item $criteria = $criteria->_with_criteria($other)

Return criteria containing both objects' already validated immutable records.

=back

=cut

sub _copy_equality {
    my $class = shift;
    my ($record) = @_;

    croak "Each criterion must be a hashref" unless ref($record) eq 'HASH';
    my $field = $record->{field};
    croak "Each criterion needs a defined plain scalar 'field'"
        if !defined($field) || ref($field);

    my $representation = $record->{representation} // 'ordinary';
    croak "Criterion representation must be 'ordinary' or 'raw'"
        unless $representation eq 'ordinary' || $representation eq 'raw';
    croak "Criterion 'bind_args' must be an arrayref"
        if exists($record->{bind_args}) && ref($record->{bind_args}) ne 'ARRAY';

    return {
        field          => $field,
        value          => clone_plain_data($record->{value}),
        representation => $representation,
        (exists($record->{bind_args}) ? (bind_args => [@{$record->{bind_args}}]) : ()),
    };
}

sub _new_records {
    my $class = shift;
    my ($records) = @_;
    return bless {_RECORDS() => $records}, $class;
}

sub _clone_equality {
    my $class = shift;
    my ($record) = @_;
    return {
        %$record,
        value => clone_plain_data($record->{value}),
        (exists($record->{bind_args}) ? (bind_args => [@{$record->{bind_args}}]) : ()),
    };
}

sub _equalities {
    my $self = shift;
    return $self->{+_RECORDS};
}

sub _with_criteria {
    my $self = shift;
    my ($other) = @_;
    croak "Invalid mandatory criteria value"
        unless blessed($other) && $other->isa(__PACKAGE__);
    return ref($self)->_new_records(
        [@{$self->{+_RECORDS}}, @{$other->{+_RECORDS}}],
    );
}

1;

__END__

=head1 SOURCE

The source code repository for DBIx::QuickORM can be found at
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
