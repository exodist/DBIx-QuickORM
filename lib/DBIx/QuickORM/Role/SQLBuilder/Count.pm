package DBIx::QuickORM::Role::SQLBuilder::Count;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Role::Tiny;

requires qw{
    qorm_select
    _qorm_capability_names
    _qorm_extend_envelope
    _qorm_quote_identifier
    _qorm_trusted_expression
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::Count - Semantic matched-row counting.

=head1 DESCRIPTION

This producer feature turns a semantic count request into a SELECT aggregate.
Handle supplies an optional primary-source identity for distinct counting; the
producer owns identifier quoting and the aggregate expression.
Consumers provide selection, capability, envelope-extension, identifier, and
trusted-expression hooks through the base producer contract.

=head1 SYNOPSIS

    package My::Builder;
    use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract';
    use Role::Tiny::With qw/with/;
    with 'DBIx::QuickORM::Role::SQLBuilder::Count';

    package main;
    my $builder = My::Builder->new;

=head1 PUBLIC METHODS

=over 4

=item $envelope = $builder->qorm_count(%params)

Build a count query. C<count_identity>, when present, contains a source,
optional qualifier, and field list. This implementation supports one identity
field and croaks for missing or compound identities. C<group_by> and C<having>
are not supported by this semantic count operation.

=back

=cut

sub qorm_count {
    my $self   = shift;
    my %params = @_;

    croak "count() with a 'group_by' clause is not currently supported" if defined $params{group_by};
    croak "count() with a 'having' clause is not currently supported"   if defined $params{having};

    my $identity   = delete $params{count_identity};
    my $expression = 'COUNT(*)';
    if ($identity) {
        croak "Count identity must be a hashref" unless ref($identity) eq 'HASH';
        my $source = $identity->{source}
            or croak "Count identity has no source";
        my $fields = $identity->{fields};
        croak "Cannot count distinct rows on a source without a primary key"
            unless ref($fields) eq 'ARRAY' && @$fields;
        croak "Cannot count distinct rows on a source with a compound primary key"
            if @$fields > 1;

        my $field  = $source->field_db_name($fields->[0]);
        my $quoted = $self->_qorm_quote_identifier($field, single => 1);
        $quoted = $self->_qorm_quote_identifier($identity->{qualifier}, single => 1) . ".$quoted"
            if defined $identity->{qualifier};
        $expression = "COUNT(DISTINCT $quoted)";
    }

    my $alias = $self->_qorm_quote_identifier('count', single => 1);
    my $sql   = "$expression AS $alias";
    $params{fields}   = [$self->_qorm_trusted_expression($sql)];
    $params{distinct} = undef;
    my $envelope = $self->qorm_select(%params);
    return $self->_qorm_extend_envelope($envelope, result_name => 'count');
}

around _qorm_capability_names => sub {
    my $orig = shift;
    my $self = shift;
    return ($self->$orig(@_), 'count');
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
