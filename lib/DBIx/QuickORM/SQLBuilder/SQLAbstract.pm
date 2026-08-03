package DBIx::QuickORM::SQLBuilder::SQLAbstract;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/literal_write_value/;
use parent 'DBIx::QuickORM::SQLBuilder::SQLAbstract::Adapter';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::SQLAbstract - Native SQL::Abstract query language.

=head1 DESCRIPTION

This builder exposes the deliberately adopted native L<SQL::Abstract>
language with the integration required by QuickORM: ORM/database field-name
translation, mandatory identity criteria, bind metadata, and execution
envelopes.

Its initial contract is single-table C<SELECT>, C<INSERT>, C<UPDATE>,
C<DELETE>, and condition rendering. Native SQL::Abstract conditions and
ordering are accepted. QuickORM extensions such as pagination, distinct
selection, grouping, structural sources, count, dialect-assisted upsert, and
literal write values are intentionally absent. Choose
L<DBIx::QuickORM::SQLBuilder::SQLAbstractPlus> for those stable extensions.

=head1 SYNOPSIS

    use DBIx::QuickORM::SQLBuilder::SQLAbstract;

    my $builder = DBIx::QuickORM::SQLBuilder::SQLAbstract->new;
    my $handle = $connection->handle('people')->sql_builder($builder);
    my @rows = $handle->where({surname => 'smith'})->all;

=head1 PUBLIC METHODS

=over 4

=item $sql = $builder->qorm_select(%params)

=item $sql = $builder->qorm_insert(%params)

=item $sql = $builder->qorm_update(%params)

=item $sql = $builder->qorm_delete(%params)

=item $sql = $builder->qorm_where(%params)

Build a single-table operation using native SQL::Abstract values. Unsupported
QuickORM clauses or structural sources croak before SQL is returned.

=cut

sub qorm_select {
    my $self = shift;
    return $self->_qorm_native_operation(select => @_);
}

sub qorm_insert {
    my $self = shift;
    return $self->_qorm_native_operation(insert => @_);
}

sub qorm_update {
    my $self = shift;
    return $self->_qorm_native_operation(update => @_);
}

sub qorm_delete {
    my $self = shift;
    return $self->_qorm_native_operation(delete => @_);
}

sub qorm_where {
    my $self = shift;
    return $self->_qorm_native_operation(where => @_);
}

=pod

=back

=head1 PRIVATE METHODS

=over 4

=item @names = $builder->_qorm_capability_names

Report the deliberately narrow native SQL::Abstract capability set.

=item $envelope = $builder->_qorm_native_operation($operation, %params)

Apply the narrow source and clause contract before delegating to the shared
integration method.

=cut

sub _qorm_capability_names {
    my $self = shift;
    return $self->_qorm_sqlabstract_capability_names;
}

=pod

=item $builder->_assert_native_source($source)

Require an ordinary table or view source.

=item $builder->_assert_no_extension_clauses($operation, \%params)

Reject pagination, distinct, and grouping clauses which are not in this
builder's adopted native contract.

=item $data = $builder->_format_insert_and_update_data(\%data)

Reject QuickORM literal-write forms, then retain the integration role's
C<-value> wrapping so reference-valued column data remains an ordinary bind.

=back

=cut

sub _qorm_native_operation {
    my $self      = shift;
    my $operation = shift;
    my %params    = @_;

    $self->_assert_native_source($params{source});
    # Aggregate support may replace the SELECT grouping guard; WHERE and write
    # operations must continue rejecting grouping clauses.
    $self->_assert_no_extension_clauses($operation => \%params)
        if $operation eq 'select' || $operation eq 'where';
    my $method = "DBIx::QuickORM::Role::SQLBuilder::SQLAbstractIntegration::qorm_$operation";
    return $self->$method(%params);
}

sub _assert_native_source {
    my $self = shift;
    my ($source) = @_;

    croak ref($self) . ' supports only table or view sources'
        unless blessed($source) && $source->isa('DBIx::QuickORM::Schema::Table');
    return;
}

sub _assert_no_extension_clauses {
    my $self = shift;
    my ($operation, $params) = @_;

    croak ref($self) . " does not support limit"
        if defined $params->{limit};
    croak ref($self) . " does not support offset"
        if defined $params->{offset};
    croak ref($self) . " does not support distinct"
        if $params->{distinct};
    croak ref($self) . " does not support group_by"
        if defined $params->{group_by};
    croak ref($self) . " does not support having"
        if defined $params->{having};
    return;
}

sub _format_insert_and_update_data {
    my $self = shift;
    my ($data, $source) = @_;
    for my $field (keys %$data) {
        croak ref($self) . ' does not support literal write values'
            if literal_write_value($data->{$field});
    }
    return $self->SUPER::_format_insert_and_update_data($data, $source);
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
