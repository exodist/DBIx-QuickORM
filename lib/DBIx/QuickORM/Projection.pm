package DBIx::QuickORM::Projection;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use DBIx::QuickORM::Util qw/clone_plain_data/;

use Object::HashBase qw{
    +records
    +lookup
    +complete
    +unknown
};

my @ASPECTS = qw/name source source_field expression type affinity sql_type computed/;
my %ASPECT  = map { $_ => 1 } @ASPECTS;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Projection - Internal description of a SELECT result shape.

=head1 DESCRIPTION

A Projection is an immutable, producer-neutral description of the ordered
outputs selected by a Handle. Known outputs retain their stable ORM-facing
name, originating source metadata, and a structured expression for the SQL
producer. Opaque outputs remain in order but make the complete result shape
non-enumerable.

This class is an internal value object, not a public extension point.

=head1 SYNOPSIS

    my $projection = DBIx::QuickORM::Projection->new(
        records => [
            {
                name       => 'id',
                source     => $table,
                expression => {source => $table, field => 'id'},
                type       => $table->field_type('id'),
                affinity   => $table->field_affinity('id'),
                sql_type   => $table->field_sql_type('id'),
            },
        ],
    );

=head1 ATTRIBUTES

=over 4

=item records

An ordered arrayref of output records. This constructor input is copied.

=item complete

True when every output has a known stable name. Defaults to true only when all
records are named.

=back

=cut

sub init {
    my $self = shift;

    my $records = $self->{+RECORDS} // [];
    croak "'records' must be an arrayref"
        unless ref($records) eq 'ARRAY';

    my (@copy, %lookup, %unknown);
    my $enumerable = 1;
    for my $record (@$records) {
        croak 'Each projection record must be a hashref'
            unless ref($record) eq 'HASH';

        my $copy = clone_plain_data($record);
        if (exists $copy->{name} && defined $copy->{name}) {
            croak 'Projection output names must be plain scalars'
                if ref($copy->{name});
            croak "Duplicate projection output name '$copy->{name}'"
                if exists $lookup{$copy->{name}};
            $lookup{$copy->{name}} = scalar @copy;
        }
        else {
            $enumerable = 0;
        }

        for my $aspect (@ASPECTS) {
            $unknown{$aspect} = 1 unless exists $copy->{$aspect};
        }

        push @copy => $copy;
    }

    my $complete =
        exists($self->{+COMPLETE})
        ? ($self->{+COMPLETE} ? 1 : 0)
        : $enumerable;
    croak 'A complete projection may not contain an unnamed output'
        if $complete && !$enumerable;

    $self->{+RECORDS}  = \@copy;
    $self->{+LOOKUP}   = \%lookup;
    $self->{+COMPLETE} = $complete;
    $self->{+UNKNOWN}  = \%unknown;
    return;
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $projection = DBIx::QuickORM::Projection->opaque($fields)

Construct an incomplete Projection which retains an array field list in order,
or retains one non-array producer-language field specification.

=item $records = $projection->records

Return a fresh copy of the ordered output records.

=item $names = $projection->names

Return the ordered known output names. A complete projection returns one name
per record.

=item $width_or_undef = $projection->width

Return the exact output width when the projection is complete, otherwise
C<undef>.

=item $bool = $projection->is_complete

True when every output has a stable enumerable name.

=item $bool = $projection->has_output($name)

True when the projection contains the exact known output name.

=item $record_or_undef = $projection->output($name)

Return a fresh copy of the named output record, or C<undef>.

=item $bool = $projection->aspect_is_known($aspect)

True when every output record supplies the named aspect. This is independent
of whether the full list of output names is enumerable.

=item $type_or_undef = $projection->type($name)

=item $affinity_or_undef = $projection->affinity($name)

=item $sql_type_or_undef = $projection->sql_type($name)

Return known Type, affinity, or concrete SQL-type metadata for the exact output
name.

=back

=cut

sub opaque {
    my $class    = shift;
    my ($fields) = @_;
    my @fields   = ref($fields) eq 'ARRAY' ? @$fields : ($fields);
    return $class->new(
        records  => [map { +{expression => $_} } @fields],
        complete => 0,
    );
}

sub records { clone_plain_data($_[0]->{+RECORDS}) }

sub names {
    my $self = shift;
    return [map { $_->{name} } grep { defined $_->{name} } @{$self->{+RECORDS}}];
}

sub width {
    my $self = shift;
    return undef unless $self->{+COMPLETE};
    return scalar @{$self->{+RECORDS}};
}

sub is_complete { $_[0]->{+COMPLETE} ? 1 : 0 }

sub has_output {
    my $self = shift;
    my ($name) = @_;
    return 0 unless defined $name;
    return exists $self->{+LOOKUP}->{$name} ? 1 : 0;
}

sub output {
    my $self = shift;
    my ($name) = @_;
    return undef unless defined $name;
    my $idx = $self->{+LOOKUP}->{$name};
    return undef unless defined $idx;
    return clone_plain_data($self->{+RECORDS}->[$idx]);
}

sub aspect_is_known {
    my $self = shift;
    my ($aspect) = @_;
    croak "Unknown projection aspect '$aspect'"
        unless defined($aspect) && $ASPECT{$aspect};
    return $self->{+UNKNOWN}->{$aspect} ? 0 : 1;
}

sub type {
    my $self   = shift;
    my ($name) = @_;
    my $record = $self->output($name) or return undef;
    return $record->{type};
}

sub affinity {
    my $self   = shift;
    my ($name) = @_;
    my $record = $self->output($name) or return undef;
    return $record->{affinity};
}

sub sql_type {
    my $self   = shift;
    my ($name) = @_;
    my $record = $self->output($name) or return undef;
    return $record->{sql_type};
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
