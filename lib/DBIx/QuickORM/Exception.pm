package DBIx::QuickORM::Exception;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;

use overload(
    'bool'   => sub { 1 },
    '""'     => sub { $_[0]->qorm_exception_string },
    fallback => 1,
);

use Object::HashBase qw{
    <message
    <location
    <retry_count
    <context
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Exception - Base value for native QuickORM exceptions.

=head1 DESCRIPTION

Carries a readable message and optional source location. Native retry helpers
may append propagation context to the same exception reference; the original
failure fields remain unchanged. Native exception objects are always true in
boolean context, even when their message is empty or C<0>.

=head1 SYNOPSIS

    my $error = DBIx::QuickORM::Exception->new(
        message => 'Operation failed',
    );

    print "$error\n";

=head1 ATTRIBUTES

=over 4

=item message

Human-readable error text without its trailing Perl source location.

=item location

Optional trailing C<at FILE line N> location.

=item retry_count

Number of callback retries performed before this exception escaped a native
retry helper. Defaults to zero.

=item context

Append-only retry context, with entries separated by newlines.

=back

=head1 PUBLIC METHODS

=over 4

=item $bool = $error->is_transient

False for a generic QuickORM exception. Database exceptions override this for
the categories that may succeed when repeated.

=item $string = $error->qorm_exception_string

Return the message, location, and any appended retry context. This is also the
string-overload result.

=back

=cut

sub is_transient { 0 }

sub qorm_exception_string {
    my $self = shift;
    my $out  = $self->{+MESSAGE};
    $out .= $self->{+LOCATION} if defined $self->{+LOCATION};
    return $self->_string_with_context($out);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $error->init

Validate construction and separate a trailing Perl location from the message.

=item $error->_add_retry_context(%params)

Increment C<retry_count> and append one context entry in place. Internal retry
helpers use this only after making their final policy decision.

=item @names = $error->_valid_fields

Return constructor field names accepted by this class.

=item $error->_validate_fields

Reject unknown constructor fields.

=item $error->_validate_retry_count($count)

Validate a non-negative integer retry count.

=item $string = $error->_string_with_context($string)

Append each stored context entry to a prepared exception string.

=back

=cut

sub init {
    my $self = shift;

    $self->_validate_fields;

    croak "'message' is a required attribute" unless defined $self->{+MESSAGE};
    croak "'message' must be a plain string"  if ref $self->{+MESSAGE};
    croak "'location' must be a plain string" if defined($self->{+LOCATION}) && ref($self->{+LOCATION});
    croak "'context' must be a plain string"  if defined($self->{+CONTEXT})  && ref($self->{+CONTEXT});

    $self->{+RETRY_COUNT} //= 0;
    $self->_validate_retry_count($self->{+RETRY_COUNT});

    unless (defined $self->{+LOCATION}) {
        $self->{+LOCATION} = $1 if $self->{+MESSAGE} =~ s{^.*\K(\s+at\s+\S.*?\s+line\s+\d+\.?\s*)\z}{}s;
    }

    return;
}

sub _add_retry_context {
    my $self = shift;
    my (%params) = @_;

    my $count = $params{retry_count} // 0;
    my $entry = $params{context};
    $self->_validate_retry_count($count);
    croak "Retry context is required" unless defined($entry) && length($entry);
    croak "Retry context must be a plain string" if ref $entry;

    $self->{+RETRY_COUNT} += $count;
    $self->{+CONTEXT} =
        defined($self->{+CONTEXT}) && length($self->{+CONTEXT})
        ? "$self->{+CONTEXT}\n$entry"
        : $entry;

    return $self;
}

sub _valid_fields {
    my $self = shift;
    return qw/message location retry_count context/;
}

sub _validate_fields {
    my $self    = shift;
    my %valid   = map       { $_ => 1 } $self->_valid_fields;
    my @unknown = sort grep { !$valid{$_} } keys %$self;
    croak 'Unknown exception field(s): ' . join(', ', @unknown) if @unknown;
    return;
}

sub _validate_retry_count {
    my $self    = shift;
    my ($count) = @_;
    my $valid   = defined($count) && !ref($count) && $count =~ m{\A(?:0|[1-9][0-9]*)\z};
    croak "'retry_count' must be a non-negative integer" unless $valid;
    return;
}

sub _string_with_context {
    my $self = shift;
    my ($out) = @_;

    my $context = $self->{+CONTEXT};
    return $out unless defined($context) && length($context);

    $out .= "\n" unless $out =~ m{\n\z};
    $out .= join "\n" => map { "Retry context: $_" } split m{\n} => $context;
    return $out;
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
