package DBIx::QuickORM::Exception::Aggregate;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/refaddr/;

use parent 'DBIx::QuickORM::Exception';
use Object::HashBase qw{
    <primary
    <outcome
    <operation
};

use constant ERRORS => 'errors';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Exception::Aggregate - Multiple failures from one operation.

=head1 DESCRIPTION

Preserves two or more independent exception values in chronological order. It
is not a database exception and is never transient by default.

=head1 SYNOPSIS

    if ($error->isa('DBIx::QuickORM::Exception::Aggregate')) {
        warn $error->primary;
        warn $_ for @{$error->errors};
    }

=head1 ATTRIBUTES

=over 4

=item primary

The exact value most responsible for the unresolved requested operation. It is
also present in C<errors>.

=item errors

Arrayref of every exact error value in chronological order. The accessor
returns a shallow copy.

=item outcome

Optional transaction outcome: C<committed>, C<rolled_back>, or C<unknown>.

=item operation

Optional operation associated with the primary error.

=back

=head1 PUBLIC METHODS

=over 4

=item $errors = $error->errors

Return a shallow copy of the chronological errors.

=item $string = $error->qorm_exception_string

Return a readable numbered list that identifies the primary error.

=back

=cut

sub errors { my $self = shift; return [@{$self->{+ERRORS}}] }

sub qorm_exception_string {
    my $self = shift;

    my $out = $self->{+MESSAGE};
    $out .= "; outcome is $self->{+OUTCOME}"     if defined $self->{+OUTCOME};
    $out .= "; operation is $self->{+OPERATION}" if defined $self->{+OPERATION};
    $out .= ':';

    my $number        = 0;
    my $primary_found = 0;
    for my $error (@{$self->{+ERRORS}}) {
        $number++;
        my $string;
        local $@;
        my $ok           = eval { $string = "$error"; 1 };
        my $string_error = $@;
        $string = "Error could not be stringified: $string_error" unless $ok;
        $string =~ s{\s+\z}{};
        $string =~ s{\n}{\n     }g;
        my $primary = '';
        unless ($primary_found) {
            $primary_found = $self->_same_error($error, $self->{+PRIMARY});
            $primary       = ' [primary]' if $primary_found;
        }
        $out .= "\n  $number. $string$primary";
    }

    $out .= $self->{+LOCATION} if defined $self->{+LOCATION};
    return $self->_string_with_context($out);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $error->init

Validate the error list, primary member, outcome, and operation.

=item @names = $error->_valid_fields

Return the base and aggregate constructor field names.

=item $bool = $error->_same_error($left, $right)

Compare references by identity and scalar errors by defined string value.

=back

=cut

sub init {
    my $self = shift;

    my $errors = $self->{+ERRORS};
    croak "'errors' must be an array reference containing at least two errors"
        unless ref($errors) eq 'ARRAY' && @$errors >= 2;
    croak "'primary' is a required attribute" unless exists $self->{+PRIMARY};
    croak "'primary' must also be present in 'errors'"
        unless grep { $self->_same_error($_, $self->{+PRIMARY}) } @$errors;

    $self->{+ERRORS} = [@$errors];
    $self->{+MESSAGE} //= 'Operation produced ' . @$errors . ' errors';

    my $outcome       = $self->{+OUTCOME};
    my $valid_outcome = !defined($outcome) || (!ref($outcome) && $outcome =~ m{\A(?:committed|rolled_back|unknown)\z});
    croak "Invalid aggregate outcome '$outcome'" unless $valid_outcome;
    croak "'operation' must be a plain scalar" if defined($self->{+OPERATION}) && ref($self->{+OPERATION});

    $self->SUPER::init;
    return;
}

sub _valid_fields {
    my $self = shift;
    return $self->SUPER::_valid_fields, qw/primary errors outcome operation/;
}

sub _same_error {
    my $self = shift;
    my ($left, $right) = @_;

    return refaddr($left) == refaddr($right) if ref($left) && ref($right);
    return 0                                 if ref($left) || ref($right);
    return 1                                 if !defined($left) && !defined($right);
    return 0                                 if !defined($left) || !defined($right);
    return $left eq $right ? 1 : 0;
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
