package DBIx::QuickORM::SchemaBuilder::Table;
use strict;
use warnings;

our $VERSION = '0.000033';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;

use Object::HashBase qw{
    <orm
    <name
    +fields
    +indexes
    +pk
    +row_class
    +built
    +fill
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SchemaBuilder::Table - Describe a table: its fields, indexes, and key.

=head1 DESCRIPTION

The description of a table, as plain data the dialect turns into SQL. This
base holds what every table has. A subclass creates the table:
L<DBIx::QuickORM::SchemaBuilder::Table::Temp> as a temporary table, which is
what C<< $orm->temp_table >> returns or passes to its block.

C<add_field>, C<add_index>, C<primary_key>, C<row_class>, and C<fill> return
the builder, so calls chain, and croak once the table is built.

=head1 SYNOPSIS

    my $t = $orm->temp_table(sub {
        my $t = shift;
        $t->add_field(id   => orm_type => 'UUID', primary_key => 1);
        $t->add_field(name => db_type => 'varchar(255)', unique => 1);
        $t->add_field(rank => db_type => 'integer');
        $t->add_index('rank');
    });

=head1 ATTRIBUTES

=over 4

=item $orm = $builder->orm

=item $name = $builder->name

The ORM, and the table's name. Both required.

=back

=cut

my %FIELD_OPTS = map { $_ => 1 } qw/db_type orm_type references unique primary_key identity default generated/;
my %INDEX_OPTS = map { $_ => 1 } qw/name unique using/;
my %DB_TYPE    = map { $_ => 1 } qw/postgresql mysql mariadb sqlite duckdb/;

sub init {
    my $self = shift;
    croak "A table builder needs the 'orm'" unless $self->{+ORM};
    croak "A table builder needs a 'name'"  unless defined($self->{+NAME}) && length($self->{+NAME});
    $self->{+FIELDS}  = [];
    $self->{+INDEXES} = [];
}

=head1 PUBLIC METHODS

=over 4

=item $builder->add_field($name, %opts)

=item $builder->add_field(\$column_sql)

=item $builder->add_field(sql($column_sql, @binds))

Adds a column. The literal forms are used as written, with an C<sql()>
marker's binds (L<DBIx::QuickORM::Value>) written in as literals. A literal
column has no name in the builder, so C<primary_key> and C<add_index> cannot
name it.

=over 4

=item db_type => $type

=item db_type => {postgresql => $type, mysql => $type, mariadb => $type, sqlite => $type, duckdb => $type}

The column type as the database spells it. The hash gives one per database:
MariaDB uses C<mysql> when it has no C<mariadb> entry, never the reverse.
Without one for the database in use, the C<orm_type> gives the column type
(L<DBIx::QuickORM::Role::Type/db_type_for>), or the build croaks.

=item orm_type => $type

The field's type class, as in C<new>'s C<types> (C<JSON>, or C<+My::Type>).

=item primary_key => 1

The field is part of the primary key, in the order fields are added. Or call
the C<primary_key> method instead, but not both.

=item identity => 1

The database numbers the column. See L<DBIx::QuickORM::Manual::TempTables>
for each database's rules.

=item unique => 1

The column is unique, enforced by the database.

=item default => $value | \$sql | sql(...)

The column's default. A plain value is quoted as a value. A reference to SQL
or an C<sql()> marker is an SQL expression, such as C<\'CURRENT_TIMESTAMP'>.

=item generated => \$sql | sql(...)

The SQL expression that computes the column, such as C<\'price * qty'>.
DuckDB computes it on read, the others store it.

=item references => {$table => $field}

A foreign key in the map only: the database is not told, so it enforces
nothing. C<follow_fk> and joins use it.

=back

=back

=cut

sub add_field {
    my $self = shift;
    $self->_check_open('add_field');

    my $first = shift;
    if (ref($first)) {
        croak "add_field() takes a field name and options, \\\$sql, or an sql() marker" unless ref($first) eq 'SCALAR' || $self->_is_sql($first);
        croak "add_field() with literal SQL takes nothing else" if @_;
        push @{$self->{+FIELDS}} => {sql => $first};
        return $self;
    }

    croak "add_field() needs a field name" unless defined($first) && length($first);
    croak "add_field('$first') takes options in pairs" if @_ % 2;
    my %opts = @_;
    my @bad  = sort grep { !$FIELD_OPTS{$_} } keys %opts;
    croak "add_field('$first') got unknown option(s): " . join(', ' => @bad) if @bad;
    croak "The field '$first' is already added"                              if grep { ($_->{name} // '') eq $first } @{$self->{+FIELDS}};

    if (ref(my $db_type = $opts{db_type})) {
        croak "add_field('$first'): 'db_type' must be a string or a hashref of database => type" unless ref($db_type) eq 'HASH';
        my @keys = sort grep { !$DB_TYPE{$_} } keys %$db_type;
        croak "add_field('$first'): 'db_type' names unknown database(s): " . join(', ' => @keys) . "; known: " . join(', ' => sort keys %DB_TYPE) if @keys;
    }
    if (exists $opts{references}) {
        my $refs = $opts{references};
        croak "add_field('$first'): 'references' must be {table => field}" unless ref($refs) eq 'HASH' && keys(%$refs) == 1;
    }
    croak "add_field('$first'): 'generated' must be \\\$sql or an sql() marker" if exists($opts{generated}) && !(ref($opts{generated}) eq 'SCALAR' || $self->_is_sql($opts{generated}));

    push @{$self->{+FIELDS}} => {%opts, name => $first};
    return $self;
}

=pod

=over 4

=item $builder->add_index(@fields)

=item $builder->add_index(\@fields, name => $name, unique => $bool, using => $type)

Adds an index. Its default name is the table's name with C<_idx_N>. C<using>
picks the index type (C<btree>, C<hash>, C<gin>, and so on) on PostgreSQL and
MySQL, and croaks at build on SQLite and DuckDB, which have none.

=item $builder->primary_key(@fields)

Sets the primary key, in place of C<< primary_key => 1 >> on fields.

=item $builder->row_class($class_or_undef)

The table's row class, as in C<row_classes>. Undef gives hashrefs.

=item $builder->fill($handle)

=item $builder->fill(\[$select_sql, @binds])

Fills the table from the query's rows once it is created
(C<INSERT INTO ... SELECT>). From a handle, the columns match by name: each
field the handle selects must be a field of the table (a table handle's
C<fields> always includes its primary key). A join, or a handle over SQL
without C<fields>, croaks: give a C<SELECT> instead, whose columns match by
position, in the order fields were added. A handle with a background mode
croaks at build.

=back

=cut

sub add_index {
    my $self = shift;
    $self->_check_open('add_index');
    my ($fields, %opts) = ref($_[0]) eq 'ARRAY' ? @_ : ([@_]);
    croak "add_index() needs at least one field" unless @$fields;
    my @bad = sort grep { !$INDEX_OPTS{$_} } keys %opts;
    croak "add_index() got unknown option(s): " . join(', ' => @bad) . "; it takes 'name', 'unique', and 'using'" if @bad;
    croak "add_index(): 'using' must be an index type name, such as 'btree'"                                      if exists($opts{using}) && !(defined($opts{using}) && $opts{using} =~ m/^\w+\z/);
    push @{$self->{+INDEXES}} => {%opts, fields => [@$fields]};
    return $self;
}

sub primary_key {
    my $self = shift;
    $self->_check_open('primary_key');
    croak "primary_key() needs at least one field" unless @_;
    $self->{+PK} = [@_];
    return $self;
}

sub row_class {
    my $self = shift;
    $self->_check_open('row_class');
    croak "row_class() takes one class name or undef" unless @_ == 1;
    $self->{+ROW_CLASS} = $_[0];
    return $self;
}

sub fill {
    my $self = shift;
    $self->_check_open('fill');
    croak "fill() takes one handle or \\[\$select_sql, \@binds]" unless @_ == 1 && ref($_[0]);
    croak "fill() was called already" if $self->{+FILL};
    $self->{+FILL} = $_[0];
    return $self;
}

=pod

=over 4

=item \%spec = $builder->spec

The description as plain data: C<fields>, C<indexes>, C<pk> (undef for
none), and C<row_class> only when C<row_class()> was called (its value may be
undef). Each field's C<db_type> is as given.

=back

=cut

sub spec {
    my $self   = shift;
    my @fields = @{$self->{+FIELDS}};
    my @marked = map { $_->{name} } grep { $_->{primary_key} } @fields;
    croak "The primary key is given both by primary_key() and by 'primary_key' on fields" if @marked && $self->{+PK};
    my $pk    = $self->{+PK} // (@marked ? \@marked : undef);
    my %named = map { defined($_->{name}) ? ($_->{name} => 1) : () } @fields;
    for my $f (@{$pk // []}, map { @{$_->{fields}} } @{$self->{+INDEXES}}) {
        croak "The table names the field '$f', which was not added" unless $named{$f};
    }
    return {
        fields  => [map { +{%$_} } @fields],
        indexes => [map { +{%$_, fields => [@{$_->{fields}}]} } @{$self->{+INDEXES}}],
        pk      => $pk ? [@$pk] : undef,
        (exists($self->{+ROW_CLASS}) ? (row_class => $self->{+ROW_CLASS}) : ()),
    };
}

=head1 PRIVATE METHODS

=over 4

=item $builder->_check_open($method)

Croaks once the builder is built.

=item $bool = $builder->_is_sql($value)

True for an C<sql()> marker.

=item $what = $builder->_fill

What C<fill> was given, or undef.

=item $builder->_finish(\&create)

For a subclass's C<build>: croaks when the builder was built already, or has
no fields, then runs C<create> and marks the builder built. Returns what
C<create> returns.

=back

=cut

sub _check_open {
    my $self = shift;
    my ($method) = @_;
    croak "$method() cannot change a table that was built already" if $self->{+BUILT};
}

sub _fill { $_[0]->{+FILL} }

sub _finish {
    my $self = shift;
    my ($create) = @_;
    croak "This table builder was built already" if $self->{+BUILT};
    croak "A table needs at least one field" unless @{$self->{+FIELDS}};
    my $out = $create->();
    $self->{+BUILT} = 1;
    return $out;
}

sub _is_sql { blessed($_[1]) && $_[1]->isa('DBIx::QuickORM::Value') && $_[1]->kind eq 'sql' ? 1 : 0 }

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
