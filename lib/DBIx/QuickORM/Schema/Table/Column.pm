package DBIx::QuickORM::Schema::Table::Column;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;

use DBIx::QuickORM::Affinity qw{
    validate_affinity
    affinity_from_type
};
use DBIx::QuickORM::Util qw/is_real_sql_default load_class validate_declared_name/;
use DBIx::QuickORM::Util::Type qw/assert_column_type/;
use Scalar::Util qw/blessed/;
use Role::Tiny ();

use Object::HashBase qw{
    +name
    <sql_default
    <perl_default
    <perl_on_update
    <omit
    <order
    <nullable
    <identity
    <generated
    <fills_on_insert
    +affinity
    <type
    <created
    <compiled
    +db_name
    <sql_type
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Schema::Table::Column - Metadata for a single table column.

=head1 DESCRIPTION

Holds the schema metadata for one column: its name, ordinal position,
nullability, identity flag, defaults, type, and storage affinity. The
affinity is resolved lazily from an explicit value, a scalar-ref type name,
or a type object, and cached. Concrete C<sql_type> metadata preserves the
database declaration independently of the semantic Type handler.

User-provided columns and introspected columns can be combined with C<merge>,
where the other column's values win.

=head1 SYNOPSIS

    my $col = DBIx::QuickORM::Schema::Table::Column->new(
        name  => 'id',
        order => 1,
        type  => \'integer',
    );

    my $affinity = $col->affinity;

=head1 ATTRIBUTES

=over 4

=item name

The column's ORM (schema) name. Defaults to C<db_name>.

=item db_name

The column's name in the database. Defaults to C<name>.

=item sql_default

The column's SQL-level default.

=item perl_default

A Perl-side default generator coderef. It is called in list context during
insert/upsert preparation: no values skip this Column, one value supplies it
(including C<undef> for SQL NULL), and multiple values are an error.

=item perl_on_update

A Perl-side update-value generator coderef. It is called in list context when
QuickORM prepares an update and the caller did not supply this Column: no
values skip it, one value supplies it (including C<undef> for SQL NULL), and
multiple values are an error. A database-generated Column cannot carry this
metadata because QuickORM never writes such a Column.

=item omit

True if the column should be omitted from default fetches.

=item order

The column's ordinal position in the table.

=item nullable

True if the column accepts NULL.

=item identity

True if the column is an identity / auto-increment column.

=item generated

True if the column's value is computed by the database (a stored or virtual
C<GENERATED> column). Generated columns are readable on fetch but are excluded
from C<INSERT> and C<UPDATE> column lists, and setting one via the row layer
croaks.

=item fills_on_insert

True when omitting this column from an insert may let the database fill it.
Identity, generated, and real server-default columns set this automatically;
an explicit true or false value overrides the derived metadata.

=item affinity

Storage affinity; resolved from C<type> on demand if not given.

=item type

The column type: a scalar ref naming a SQL type, or a type object.

=item sql_type

The concrete database declaration, such as C<BINARY(16)> or C<timestamp(6)>.
A scalar-ref C<type> supplies this automatically unless the constructor was
given a C<sql_type> key. Supplying that key with undef records an honestly
unknown declaration and suppresses derivation. The declarative schema DSL
drops C<meta(sql_type =E<gt> undef)> as absent before constructing the Column,
so its scalar-ref type still supplies the declaration.

=item created

Human-readable note of where the column was defined.

=item compiled

Cached compiled form of the column.

=back

=cut

sub name    { $_[0]->{+NAME}    //= $_[0]->{+DB_NAME} }
sub db_name { $_[0]->{+DB_NAME} //= $_[0]->{+NAME} }

sub init {
    my $self = shift;

    my $debug = $self->{+CREATED} ? " (defined in $self->{+CREATED})" : "";

    # Validate what the caller supplied before the two names default from each
    # other, so an invalid 'db_name' is not copied into 'name' and reported
    # against an attribute the caller never set.
    validate_declared_name($self->{+NAME}, 'name', $debug)
        if defined($self->{+NAME}) || !defined($self->{+DB_NAME});
    validate_declared_name($self->{+DB_NAME}, 'db_name', $debug) if defined $self->{+DB_NAME};

    $self->{+DB_NAME} //= $self->{+NAME};
    $self->{+NAME}    //= $self->{+DB_NAME};

    croak "Column must have an order number${debug}" unless $self->{+ORDER};
    croak "'$self->{+AFFINITY}' is not a valid affinity${debug}"
        if $self->{+AFFINITY} && !validate_affinity($self->{+AFFINITY});
    croak "'perl_default' must be a coderef${debug}"
        if defined($self->{+PERL_DEFAULT}) && ref($self->{+PERL_DEFAULT}) ne 'CODE';
    croak "'perl_on_update' must be a coderef${debug}"
        if defined($self->{+PERL_ON_UPDATE}) && ref($self->{+PERL_ON_UPDATE}) ne 'CODE';
    croak "A database-generated column cannot have a 'perl_on_update' hook${debug}"
        if defined($self->{+PERL_ON_UPDATE}) && $self->{+GENERATED};

    $self->{+FILLS_ON_INSERT} //= 1
        if $self->{+IDENTITY}
        || $self->{+GENERATED}
        || is_real_sql_default($self->{+SQL_DEFAULT});

    $self->{+SQL_TYPE} = ${$self->{+TYPE}}
        if ref($self->{+TYPE}) eq 'SCALAR' && !exists($self->{+SQL_TYPE});

    return unless defined $self->{+TYPE};
    return if ref($self->{+TYPE}) eq 'SCALAR';

    my $type = $self->{+TYPE};
    croak "'$type' is not a valid column type${debug}" if ref($type) && !blessed($type);

    unless (Role::Tiny::does_role($type, 'DBIx::QuickORM::Role::Type')) {
        $type = load_class($type, 'DBIx::QuickORM::Type')
            or croak "Could not load column type '$self->{+TYPE}'${debug}: $@";
    }

    $self->{+TYPE} = assert_column_type($type, "Column type '$type'");
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $name = $col->name

The column's ORM (schema) name.

=item $name = $col->db_name

The column's name in the database.

=item $affinity = $col->affinity($dialect)

Return the column's storage affinity, resolving and caching it from the type
when not set explicitly. Croaks when no affinity is set and none can be
derived from the type.

=cut

sub affinity {
    my $self = shift;
    my ($dialect) = @_;

    return $self->{+AFFINITY} if $self->{+AFFINITY};

    my $debug = $self->{+CREATED} ? " (defined in $self->{+CREATED})" : "";
    my $type  = $self->{+TYPE} or croak "No affinity specified, and no type provided${debug}";

    if (ref($type) eq 'SCALAR') {
        $self->{+AFFINITY} //= affinity_from_type($$type);

        croak "'affinity' was not provided, and could not be derived from type '$$type'${debug}"
            unless $self->{+AFFINITY};

        croak "'$self->{+AFFINITY}' is not a valid affinity${debug}"
            unless validate_affinity($self->{+AFFINITY});

        return $self->{+AFFINITY};
    }

    croak "'$type' is not a valid type${debug}" unless $type->DOES('DBIx::QuickORM::Role::Type');

    return $type->qorm_affinity(
        column   => $self,
        dialect  => $dialect,
        sql_type => $self->{+SQL_TYPE},
    );
}

=pod

=item $col = $col->merge($other, %params)

Return a new column combining this column with another (and any extra
params), where the other column's values and the params win.

=cut

sub merge {
    my $self = shift;
    my ($other, %params) = @_;

    return ref($self)->new(%$self, %$other, %params);
}

=pod

=item $copy = $col->clone(%params)

Return a copy of this column with any passed params overriding its values.

=back

=cut

sub clone {
    my $self   = shift;
    my %params = @_;

    return ref($self)->new(%$self, %params);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $affinity_or_undef = $col->_projection_affinity($dialect)

Return affinity metadata when the column has enough information to provide
it. Projection shape remains usable when an application-created column omits
both affinity and type metadata.

=back

=cut

sub _projection_affinity {
    my $self = shift;
    return $self->{+AFFINITY} if defined $self->{+AFFINITY};
    return undef unless defined $self->{+TYPE};
    return $self->affinity(@_);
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
