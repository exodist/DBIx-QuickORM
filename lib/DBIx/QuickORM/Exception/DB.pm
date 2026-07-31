package DBIx::QuickORM::Exception::DB;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Exporter qw/import/;

use parent 'DBIx::QuickORM::Exception';
use Object::HashBase qw{
    <category
    <sqlstate
    <dberr
    <operation
    <dbi_method
    <statement
    <source_name
    <transaction_never_began
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Exception::DB - Portable classified database exception.

=head1 DESCRIPTION

Represents a database failure from a known QuickORM runtime boundary. One class
covers every category; use the C<is_*> predicates instead of engine-specific
message matching. Bind values are never retained, but driver messages and
literal SQL may still contain sensitive values.

=head1 SYNOPSIS

    use Scalar::Util qw/blessed/;

    unless (eval { $users->insert({email => $email}); 1 }) {
        my $error = $@;
        handle_duplicate($error)
            if blessed($error)
            && $error->isa('DBIx::QuickORM::Exception::DB')
            && $error->is_unique_violation;
        die $error;
    }

=head1 ATTRIBUTES

=over 4

=item category

Portable category. Defaults to C<unknown>.

=item sqlstate

SQLSTATE captured when the database call failed, if available.

=item dberr

Native driver error code captured when the database call failed, if available.

=item operation

Stable QuickORM operation name such as C<prepare>, C<execute>, or C<commit>.

=item dbi_method

Method requested through C<dbh_call>, otherwise undef.

=item statement

SQL statement text, otherwise undef. Bind values are not included.

=item source_name

Display name of the query source, otherwise undef.

=item transaction_never_began

True only when a failed transaction-start boundary was confirmed not to have
opened a database transaction. Retry helpers use this provenance separately
from the portable error category.

=back

=cut

=pod

=head1 EXPORTS

=over 4

=item CATEGORY_UNIQUE_VIOLATION

=item CATEGORY_FOREIGN_KEY_VIOLATION

=item CATEGORY_NOT_NULL_VIOLATION

=item CATEGORY_CHECK_VIOLATION

=item CATEGORY_DEADLOCK

=item CATEGORY_SERIALIZATION_FAILURE

=item CATEGORY_CONNECTION_LOST

=item CATEGORY_LOCK_TIMEOUT

=item CATEGORY_UNKNOWN

Category strings for direct construction or comparison. They are optional and
are never exported by default.

=back

=cut

use constant CATEGORY_UNIQUE_VIOLATION      => 'unique_violation';
use constant CATEGORY_FOREIGN_KEY_VIOLATION => 'foreign_key_violation';
use constant CATEGORY_NOT_NULL_VIOLATION    => 'not_null_violation';
use constant CATEGORY_CHECK_VIOLATION       => 'check_violation';
use constant CATEGORY_DEADLOCK              => 'deadlock';
use constant CATEGORY_SERIALIZATION_FAILURE => 'serialization_failure';
use constant CATEGORY_CONNECTION_LOST       => 'connection_lost';
use constant CATEGORY_LOCK_TIMEOUT          => 'lock_timeout';
use constant CATEGORY_UNKNOWN               => 'unknown';

our @EXPORT_OK = qw{
    CATEGORY_UNIQUE_VIOLATION
    CATEGORY_FOREIGN_KEY_VIOLATION
    CATEGORY_NOT_NULL_VIOLATION
    CATEGORY_CHECK_VIOLATION
    CATEGORY_DEADLOCK
    CATEGORY_SERIALIZATION_FAILURE
    CATEGORY_CONNECTION_LOST
    CATEGORY_LOCK_TIMEOUT
    CATEGORY_UNKNOWN
};

my @CATEGORIES = qw{
    unique_violation
    foreign_key_violation
    not_null_violation
    check_violation
    deadlock
    serialization_failure
    connection_lost
    lock_timeout
    unknown
};

my %VALID_CATEGORY = map { $_ => 1 } @CATEGORIES;
my %TRANSIENT      = map { $_ => 1 } qw{
    deadlock
    serialization_failure
    connection_lost
    lock_timeout
};

=pod

=head1 PUBLIC METHODS

=over 4

=item $bool = $error->is_unique_violation

=item $bool = $error->is_foreign_key_violation

=item $bool = $error->is_not_null_violation

=item $bool = $error->is_check_violation

=item $bool = $error->is_deadlock

=item $bool = $error->is_serialization_failure

=item $bool = $error->is_connection_lost

=item $bool = $error->is_lock_timeout

=item $bool = $error->is_unknown

True when the exception has the corresponding category.

=item $bool = $error->is_transient

True for deadlock, serialization failure, connection loss, or lock timeout.
This describes the condition; it does not by itself authorize transaction
replay.

=back

=cut

sub is_unique_violation      { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_UNIQUE_VIOLATION      ? 1 : 0 }
sub is_foreign_key_violation { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_FOREIGN_KEY_VIOLATION ? 1 : 0 }
sub is_not_null_violation    { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_NOT_NULL_VIOLATION    ? 1 : 0 }
sub is_check_violation       { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_CHECK_VIOLATION       ? 1 : 0 }
sub is_deadlock              { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_DEADLOCK              ? 1 : 0 }
sub is_serialization_failure { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_SERIALIZATION_FAILURE ? 1 : 0 }
sub is_connection_lost       { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_CONNECTION_LOST       ? 1 : 0 }
sub is_lock_timeout          { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_LOCK_TIMEOUT          ? 1 : 0 }
sub is_unknown               { my $self = shift; return $self->{+CATEGORY} eq CATEGORY_UNKNOWN               ? 1 : 0 }
sub is_transient             { my $self = shift; return $TRANSIENT{$self->{+CATEGORY}}                       ? 1 : 0 }

=pod

=head1 PRIVATE METHODS

=over 4

=item $error->init

Normalize selector syntax, validate category and scalar metadata, then run the
base exception initialization.

=item @names = $error->_valid_fields

Return the base and database constructor field names.

=item $record = $error->_fork_record

Return a versioned, JSON-safe scalar snapshot for forked-query transport.

=item $error = DBIx::QuickORM::Exception::DB->_from_fork_record($record)

Validate a forked-query transport record and reconstruct the exception.

=item $error->_mark_transaction_never_began

Record confirmed pre-boundary transaction provenance on this exception.

=back

=cut

sub init {
    my $self = shift;

    my @selected;
    for my $category (@CATEGORIES) {
        my $value = delete $self->{$category};
        push @selected => $category if $value;
    }

    croak 'Multiple category selectors are true: ' . join(', ', @selected) if @selected > 1;
    croak "Cannot combine 'category' with a true category selector"        if exists($self->{+CATEGORY}) && @selected;
    $self->{+CATEGORY} = $selected[0]                                      if @selected;
    $self->{+CATEGORY}                //= CATEGORY_UNKNOWN;
    $self->{+TRANSACTION_NEVER_BEGAN} //= 0;

    $self->SUPER::init;

    croak "Unknown database exception category '$self->{+CATEGORY}'" unless $VALID_CATEGORY{$self->{+CATEGORY}};
    for my $field (qw/sqlstate dberr operation dbi_method statement source_name/) {
        croak "'$field' must be a plain scalar" if defined($self->{$field}) && ref($self->{$field});
    }
    croak "'transaction_never_began' must be boolean"
        unless $self->{+TRANSACTION_NEVER_BEGAN} eq '0' || $self->{+TRANSACTION_NEVER_BEGAN} eq '1';

    return;
}

sub _valid_fields {
    my $self = shift;
    return $self->SUPER::_valid_fields, qw/category sqlstate dberr operation dbi_method statement source_name transaction_never_began/;
}

sub _mark_transaction_never_began {
    my $self = shift;
    $self->{+TRANSACTION_NEVER_BEGAN} = 1;
    return $self;
}

sub _fork_record {
    my $self = shift;

    return {
        version => 1,
        fields  => {
            message     => $self->message,
            location    => $self->location,
            retry_count => $self->retry_count,
            context     => $self->context,
            category    => $self->category,
            sqlstate    => $self->sqlstate,
            # DBI error codes may be dualvars whose boolean magic makes
            # Cpanel::JSON::XS encode 1 as a JSON boolean object. Force the
            # documented plain scalar before fork transport.
            dberr                   => defined($self->dberr) ? '' . $self->dberr : undef,
            operation               => $self->operation,
            dbi_method              => $self->dbi_method,
            statement               => $self->statement,
            source_name             => $self->source_name,
            transaction_never_began => $self->transaction_never_began,
        },
    };
}

sub _from_fork_record {
    my $class = shift;
    my ($record) = @_;

    croak "Invalid forked database exception record" unless ref($record) eq 'HASH';
    croak "Unknown forked database exception record fields"
        if grep { $_ ne 'version' && $_ ne 'fields' } keys %$record;
    croak "Unsupported forked database exception record version"
        unless defined($record->{version}) && !ref($record->{version}) && $record->{version} eq '1';

    my $fields = $record->{fields};
    croak "Invalid forked database exception fields" unless ref($fields) eq 'HASH';

    my @names = qw{
        message location retry_count context category sqlstate dberr
        operation dbi_method statement source_name transaction_never_began
    };
    my %valid   = map  { $_ => 1 } @names;
    my @missing = grep { !exists $fields->{$_} } @names;
    my @unknown = grep { !$valid{$_} } keys %$fields;
    croak "Incomplete forked database exception fields" if @missing;
    croak "Unknown forked database exception fields"    if @unknown;

    return $class->new(%$fields);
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
