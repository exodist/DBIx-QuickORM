package DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed refaddr reftype/;
use Role::Tiny;
use DBIx::QuickORM::Util qw/clone_plain_data/;
use DBIx::QuickORM::SQLBuilder::LiteralExpression;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions - Trusted write-expression values

=head1 DESCRIPTION

Adds an unambiguous producer-owned literal SQL value. The value is distinct
from ordinary hash or array data, retains structured bind provenance, and can
only be rendered by the exact builder which created it.

=head1 SYNOPSIS

    package My::Builder;
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder::LiteralExpressions';

=head1 PUBLIC METHODS

=over 4

=item $expr = $builder->literal(sql => $sql, binds => \@binds)

Construct an immutable literal expression. C<sql> is a plain string or scalar
reference. Each bind is a plain untyped value or a hash with C<value>, optional
C<field>, C<representation> (C<ordinary> or C<raw>), and C<bind_args>.

=back

=cut

sub literal {
    my $self   = shift;
    my %params = @_;

    my @unknown = grep { $_ ne 'sql' && $_ ne 'binds' } keys %params;
    croak 'literal() has unknown key(s): ' . join(', ' => sort @unknown) if @unknown;
    croak "literal() requires 'sql'" unless exists $params{sql};

    my $sql = $params{sql};
    croak "literal() 'sql' must be a plain string or scalar reference"
        if !defined($sql) || (ref($sql) && (reftype($sql) // '') ne 'SCALAR');
    $sql = ref($sql) ? $$sql : "$sql";

    my $binds = $params{binds} // [];
    croak "literal() 'binds' must be an arrayref" unless ref($binds) eq 'ARRAY';
    my @copy = map { $self->_qorm_copy_literal_bind($_) } @$binds;

    return DBIx::QuickORM::SQLBuilder::LiteralExpression->new(
        sql         => $sql,
        binds       => \@copy,
        sql_builder => $self,
    );
}

=pod

=head1 PRIVATE METHODS

=over 4

=item ($sql, $binds) = $builder->_qorm_literal_parts($expr, $source)

Validate producer ownership and return trusted SQL plus normalized bind specs.

=item $copy = $builder->_qorm_copy_literal_bind($bind)

Validate and copy one public bind value.

=back

=cut

sub _qorm_literal_parts {
    my $self = shift;
    my ($expr, $source) = @_;

    croak 'Invalid SQL literal expression'
        unless blessed($expr) && $expr->isa('DBIx::QuickORM::SQLBuilder::LiteralExpression');
    croak 'SQL literal expression belongs to a different SQL builder'
        unless refaddr($expr->sql_builder) == refaddr($self);

    my @bind = map {
        my %spec           = %$_;
        my $representation = delete($spec{representation}) // 'ordinary';
        my $field          = delete $spec{field};
        my $type           = $representation eq 'raw' ? 'raw' : defined($field) ? 'field' : 'untyped';
        $field = $source->field_db_name($field) if defined($field) && $source;
        +{
            %spec,
            type => $type,
            (defined($field) ? (field => $field) : ()),
        };
    } @{$expr->_binds};
    return ($expr->sql, \@bind);
}

sub _qorm_copy_literal_bind {
    my $self = shift;
    my ($bind) = @_;

    return {value => $bind} unless ref($bind) eq 'HASH';
    my @unknown = grep { $_ ne 'value' && $_ ne 'field' && $_ ne 'representation' && $_ ne 'bind_args' } keys %$bind;
    croak 'literal() structured bind has unknown key(s): ' . join(', ' => sort @unknown)
        if @unknown;
    croak "literal() structured bind requires 'value'" unless exists $bind->{value};
    croak "literal() bind 'field' must be a plain scalar"
        if exists($bind->{field}) && ref($bind->{field});
    my $representation = $bind->{representation} // 'ordinary';
    croak "literal() bind representation must be 'ordinary' or 'raw'"
        unless $representation eq 'ordinary' || $representation eq 'raw';
    croak "literal() bind 'bind_args' must be an arrayref"
        if exists($bind->{bind_args}) && ref($bind->{bind_args}) ne 'ARRAY';

    return {
        value          => clone_plain_data($bind->{value}),
        representation => $representation,
        (exists($bind->{field})     ? (field     => $bind->{field})          : ()),
        (exists($bind->{bind_args}) ? (bind_args => [@{$bind->{bind_args}}]) : ()),
    };
}

around _qorm_capability_names => sub {
    my $orig = shift;
    my $self = shift;
    return ($self->$orig(@_), 'literal_expressions');
};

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
