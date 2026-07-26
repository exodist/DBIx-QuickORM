package DBIx::QuickORM::SQLBuilder::LiteralExpression;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use DBIx::QuickORM::Util qw/clone_plain_data/;

sub new;
use Object::HashBase qw{
    +sql
    +binds
    +sql_builder
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::LiteralExpression - Producer-owned trusted SQL value

=head1 DESCRIPTION

Immutable value returned by a SQL builder's C<literal> method. It carries
trusted SQL, producer-owned structured binds, and the exact producer that owns
its language. Applications normally construct it through a connection-owned
builder rather than calling this class directly.

=head1 SYNOPSIS

    my $expr = $handle->sql_builder->literal(
        sql   => 'coalesce(?, value)',
        binds => [{value => 10}],
    );

=head1 ATTRIBUTES

=over 4

=item sql

The trusted SQL text.

=item binds

The private structured bind list.

=item sql_builder

The producer instance which owns the expression. The expression retains this
producer so it remains usable until the expression itself is discarded.

=back

=head1 PUBLIC METHODS

=over 4

=item $expression = $class->new(%params)

Validate trusted SQL and retain the structured binds already isolated by the
owning producer.

=item $sql = $expr->sql

Return the trusted SQL text.

=item $binds = $expr->binds

Return a fresh copy of the structured bind list.

=item $builder = $expr->sql_builder

Return the exact builder instance which constructed this value.

=back

=cut

sub new {
    my $class  = shift;
    my %params = @_;

    my $sql = $params{sql};
    croak 'Literal expression SQL must be a defined plain scalar'
        if !defined($sql) || ref($sql);
    my $binds = $params{binds} // [];
    croak "Literal expression 'binds' must be an arrayref"
        unless ref($binds) eq 'ARRAY';
    croak 'Literal expression needs a SQL builder'
        unless $params{sql_builder};

    for my $spec (@$binds) {
        croak 'Literal expression bind specifications must be hashrefs'
            unless ref($spec) eq 'HASH';
        croak "Literal expression bind 'bind_args' must be an arrayref"
            if exists($spec->{bind_args}) && ref($spec->{bind_args}) ne 'ARRAY';
    }

    return bless(
        {
            SQL()         => $sql,
            BINDS()       => $binds,
            SQL_BUILDER() => $params{sql_builder},
        },
        $class,
    );
}

sub sql { $_[0]->{+SQL} }

sub binds {
    my $self = shift;
    return [
        map {
            my %copy = %$_;
            $copy{bind_args} = [@{$copy{bind_args}}] if $copy{bind_args};
            $copy{value}     = clone_plain_data($copy{value});
            \%copy;
        } @{$self->{+BINDS}}
    ];
}

sub sql_builder {
    my $self = shift;
    return $self->{+SQL_BUILDER} // croak 'Literal expression has no SQL builder';
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $binds = $expr->_binds

Return the producer-private immutable bind list without copying it.

=back

=cut

sub _binds {
    my $self = shift;
    return $self->{+BINDS};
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
