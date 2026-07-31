package DBIx::QuickORM::LiteralSource;
use strict;
use warnings;

our $VERSION = '0.000029';

use Role::Tiny::With qw/with/;
use Carp qw/croak/;
sub new;
use Object::HashBase qw{
    <sql
    <complete_statement
    <alias
};

with 'DBIx::QuickORM::Role::Source';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::LiteralSource - A raw SQL fragment used as a query source.

=head1 DESCRIPTION

A source (see L<DBIx::QuickORM::Role::Source>) backed by a trusted literal SQL
string rather than a table, view, or join. It retains the raw text, whether the
text is a complete statement, and its requested alias as separate structural
facts. The selected SQL builder decides how to render or reject those facts.

By default the SQL is a B<FROM target> such as C<users> or C<users AS u>, not a
complete C<SELECT> statement. Pass C<complete_statement => 1> and optionally
C<alias> when the text is a complete statement. The C<subquery> convenience
option sets both values:

    my $src = DBIx::QuickORM::LiteralSource->new($full_select, subquery => 'recent');

The source does not interpolate the alias. Capable builders quote it as an
identifier when rendering the derived table.

Literal sources carry no schema metadata: they expose no fields, no primary
key, and no row class, so the field/key accessors return nothing and the
source is not cachable. C<fields_to_fetch> is C<['*']>. They are also not
writable: an insert, upsert, update, delete, or compare-and-set through one
croaks before any SQL is built.

=head1 SYNOPSIS

    # FROM-fragment (table name)
    my $source = DBIx::QuickORM::LiteralSource->new("users");

    # Full statement wrapped as a derived table
    my $sub = DBIx::QuickORM::LiteralSource->new(
        "SELECT * FROM users WHERE active = 1",
        complete_statement => 1,
        alias              => 'active_users',
    );

=head1 ATTRIBUTES

=over 4

=item sql

The trusted raw SQL text.

=item complete_statement

True when C<sql> is a complete statement that must be wrapped before use as a
source.

=item alias

Optional source alias. Complete statements default to C<subquery>.

=back

=head1 PUBLIC METHODS

=over 4

=item $source = DBIx::QuickORM::LiteralSource->new($sql, %params)

Construct a structural literal source. C<$sql> may be a plain scalar or scalar
reference; the value is copied. C<subquery> is shorthand for a complete
statement and supplies its alias, with an empty value or C<1> selecting the
default alias.

=back

=cut

sub new {
    my $class = shift;
    my ($literal, %params) = @_;

    my $sql;
    if (my $ref = ref($literal)) {
        croak "'$literal' is not a scalar reference" unless $ref eq 'SCALAR';
        $sql = $$literal;
    }
    else {
        $sql = $literal;
    }

    croak 'Literal source SQL must be a defined plain scalar'
        if !defined($sql) || ref($sql);

    if (exists $params{subquery}) {
        my $subquery = delete $params{subquery};
        croak "Cannot combine 'subquery' with 'complete_statement' or 'alias'"
            if exists($params{complete_statement}) || exists($params{alias});
        $params{complete_statement} = 1;
        $params{alias} =
            !defined($subquery) || !length($subquery) || $subquery eq '1'
            ? 'subquery'
            : $subquery;
    }

    croak 'Literal source alias must be a defined plain scalar'
        if exists($params{alias})
        && (!defined($params{alias}) || ref($params{alias}));

    my $complete = $params{complete_statement} ? 1 : 0;
    my $alias    = $params{alias};
    $alias //= 'subquery' if $complete;

    return bless(
        {
            SQL()                => $sql,
            COMPLETE_STATEMENT() => $complete,
            (defined($alias) ? (ALIAS() => $alias) : ()),
        },
        $class,
    );
}

# {{{ Role::Source interface

# No primary key, so Role::Source's cachable default already returns 0.

sub source_orm_name { 'LITERAL' }

# No fields, no primary key, and no row class, so no write through this source
# can be correct; writes croak before statement construction.
sub is_writable { 0 }

sub fields_list_all { ['*'] }
sub fields_to_fetch { ['*'] }

sub field_affinity { 'string' }

sub field_type     { }
sub fields_to_omit { }
sub has_field      { }
sub primary_key    { }
sub row_class      { }

sub field_db_name  { my ($self, $name) = @_; return $name }
sub field_orm_name { my ($self, $name) = @_; return $name }

sub field_is_generated { 0 }

sub source_has_aliases { 0 }

# }}} Role::Source interface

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
