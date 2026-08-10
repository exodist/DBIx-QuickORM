package DBIx::QuickORM::Role::SQLBuilder;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed refaddr/;
use Sub::Util qw/set_subname/;
use Role::Tiny;
use DBIx::QuickORM::Util qw/clone_plain_data/;

use Object::HashBase qw{
    <dialect
    +_qorm_connection_token
    +_qorm_derived_quoting
    +_qorm_explicit_quote_char
    +_qorm_explicit_name_sep
    <_qorm_debug
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder - Transport contract for SQL builders.

=head1 DESCRIPTION

A SQL builder is a language-owning SQL producer. A handle passes its opaque
condition, ordering, and expression values to the selected builder. The
builder validates those values and returns an execution envelope containing
SQL and structured bind specifications. Each operation owns a fresh envelope
hash, bind array, and bind-spec hashes which QuickORM may annotate during
execution.

Consuming this role does not promise support for any operation. The role
provides every C<qorm_*> entry point with a stable unsupported-operation
exception, so read-only and otherwise partial builders override only the
operations they implement. Construction belongs to the consuming class; the
role does not supply a C<new> method.

=head1 SYNOPSIS

    package My::SelectBuilder;
    use Object::HashBase;
    use Role::Tiny::With;
    with 'DBIx::QuickORM::Role::SQLBuilder';

    sub qorm_select {
        my $self = shift;
        my %params = @_;
        return $self->qorm_envelope(
            {
                statement => 'SELECT 1',
                bind      => [],
                source    => $params{source},
            },
        );
    }

    sub _qorm_capability_names { ('select') }

    package main;
    my $builder = My::SelectBuilder->new;

=head1 ATTRIBUTES

=over 4

=item dialect

The connection's active L<DBIx::QuickORM::Dialect>. It is read-only to public
callers and may be unset on a directly constructed builder until a connection
adopts it.

=item _qorm_debug

The owning connection's private validation setting. Connection adoption
overwrites it; directly constructed producers leave it false.

=back

=head1 PUBLIC METHODS

=over 4

=item $sql = $builder->qorm_select(%params)

=item $sql = $builder->qorm_insert(%params)

=item $sql = $builder->qorm_update(%params)

=item $sql = $builder->qorm_delete(%params)

=item $sql = $builder->qorm_where(%params)

=item $value = $builder->qorm_and($left, $right)

=item $value = $builder->qorm_or($left, $right)

=item $sql = $builder->qorm_upsert(%params)

=item $sql = $builder->qorm_count(%params)

Build or compose using the producer's language. The defaults croak and name
the concrete producer and unsupported operation.

=cut

for my $operation (qw/select insert update delete where and or upsert count/) {
    no strict 'refs';
    my $name = "qorm_$operation";
    *$name = set_subname $name => sub {
        my $self = shift;
        my $name = blessed($self) || $self;
        croak "$name does not support $operation";
    };
}

=pod

=item $caps = $builder->qorm_capabilities

Return a fresh hashref whose true keys name supported semantic capabilities.
Mutating the returned hash does not change the builder.

=item $bool = $builder->qorm_supports($capability)

Return true when the builder reports the named capability.

Builders attached to a connection read its active dialect from the C<dialect>
attribute. A directly constructed, unattached builder may leave the attribute
unset while using portable operations.

=cut

sub qorm_capabilities {
    my $self = shift;
    return +{map { $_ => 1 } $self->_qorm_capability_names};
}

sub qorm_supports {
    my $self = shift;
    my ($name) = @_;
    return 0 unless defined $name;
    return $self->qorm_capabilities->{$name} ? 1 : 0;
}

=pod

=item $builder->qorm_assert_no_criteria(\%params)

Return when no mandatory criteria are present. A producer which cannot render
L<DBIx::QuickORM::SQLBuilder::Criteria> should call this before building SQL;
the method croaks when non-empty criteria would otherwise be ignored.

=cut

sub qorm_assert_no_criteria {
    my $self = shift;
    my ($params) = @_;

    croak 'SQL builder parameters must be a hashref' unless ref($params) eq 'HASH';
    my $criteria = $params->{criteria};
    return unless $criteria;
    croak "Invalid mandatory criteria value"
        unless blessed($criteria) && $criteria->isa('DBIx::QuickORM::SQLBuilder::Criteria');
    return if $criteria->is_empty;
    croak((blessed($self) || $self) . ' does not support mandatory criteria');
}

=pod

=item $envelope = $builder->qorm_envelope(\%envelope)

Return the producer-owned execution envelope unchanged. When the builder is
owned by a debug-enabled connection, validate it first. Producers must not
reuse its mutable transport containers after returning them.

=item $envelope = $builder->qorm_validate_envelope(\%envelope)

Explicitly validate an execution envelope and return the exact input reference.
This method is useful in producer tests and conformance tools. QuickORM's
execution boundary uses a non-overridable package implementation instead of
dispatching through this convenience method.

C<statement>, C<bind>, and C<source> are required. C<statement> must be a
plain defined scalar, and C<bind> must be an arrayref of hashrefs with unique
positive integer C<param> values. The array itself need not be in parameter
order; C<param> identifies the DBI placeholder position. A bind's optional
C<bind_args> must be an arrayref. Envelope and bind containers must be plain
and untied.

QuickORM recognizes C<value>, C<type>, and C<field> in each bind. A
C<< type => 'field' >> bind is deflated using the named source field;
C<'raw'> means the value is already in database form, and C<'untyped'> has no
field semantics. Omitting C<type> is valid for a custom envelope, but no field
deflation is then performed. C<bind_args> are passed after the value to
C<bind_param>. C<< write_assignment => 1 >> marks a bind as the complete plain
value assigned to its C<field>; expression and predicate binds must omit it.
Repeated marked assignments for one field are a stored observation only when
their exact database-format scalar values agree; differing values or any
referential repetition are unobserved because a conditional statement may
execute either assignment. Without this provenance QuickORM treats the written
field as unobserved rather than publishing application-form input as raw Row
state. A primary-key write must be marked or supplied by a trusted database
observation so Row identity can be maintained.
C<< guard_observation => 1 >> marks the exact bind for a necessarily-true CAS
guard equality so QuickORM can retain the database-format value it compared.
An ordinary C<undef> equality is an exact SQL C<IS NULL> observation and needs
no bind marker.

=cut

sub qorm_envelope {
    my $self = shift;
    my ($input) = @_;

    DBIx::QuickORM::Role::SQLBuilder::_qorm_validate_envelope($self, $input)
        if $self->{+_QORM_DEBUG};
    return $input;
}

sub qorm_validate_envelope {
    my $self = shift;
    return DBIx::QuickORM::Role::SQLBuilder::_qorm_validate_envelope($self, @_);
}

sub _qorm_validate_envelope {
    my $self = shift;
    my ($input) = @_;

    croak "SQL builder returned an execution envelope that is not a hashref"
        unless ref($input) eq 'HASH';
    croak "SQL builder returned a tied execution envelope"
        if tied(%$input);

    croak "SQL builder execution envelope has no 'statement'"
        unless exists $input->{statement};
    my $statement = $input->{statement};
    croak "SQL builder execution envelope 'statement' must be a defined plain scalar"
        if !defined($statement) || ref($statement);

    croak "SQL builder execution envelope has no 'source'"
        unless exists $input->{source} && defined $input->{source};

    my $bind = $input->{bind};
    croak "SQL builder execution envelope 'bind' must be an arrayref"
        unless ref($bind) eq 'ARRAY';
    croak "SQL builder execution envelope 'bind' must not be tied"
        if tied(@$bind);

    my %seen;
    for my $spec (@$bind) {
        croak "SQL builder bind specification must be a hashref"
            unless ref($spec) eq 'HASH';
        croak "SQL builder bind specification must not be tied"
            if tied(%$spec);
        croak "SQL builder bind specification contains reserved 'sent_value' bookkeeping"
            if exists $spec->{sent_value};
        my $param = $spec->{param};
        croak "SQL builder bind specification needs a positive integer 'param'"
            unless defined($param) && !ref($param) && $param =~ /\A[1-9][0-9]*\z/;
        croak "SQL builder bind specification repeats parameter '$param'"
            if $seen{$param}++;
        if (exists $spec->{bind_args}) {
            my $bind_args = $spec->{bind_args};
            croak "SQL builder bind specification 'bind_args' must be an arrayref"
                unless ref($bind_args) eq 'ARRAY';
            croak "SQL builder bind specification 'bind_args' must not be tied"
                if tied(@$bind_args);
        }
        if (exists $spec->{write_assignment}) {
            croak "SQL builder bind specification 'write_assignment' must be exactly 1"
                unless defined($spec->{write_assignment})
                && !ref($spec->{write_assignment})
                && $spec->{write_assignment} eq '1';
            croak "SQL builder bind specification with 'write_assignment' needs a field bind"
                unless defined($spec->{field})
                && (($spec->{type} // '') eq 'field' || ($spec->{type} // '') eq 'raw');
        }
        if (exists $spec->{guard_observation}) {
            croak "SQL builder bind specification 'guard_observation' must be exactly 1"
                unless defined($spec->{guard_observation})
                && !ref($spec->{guard_observation})
                && $spec->{guard_observation} eq '1';
            croak "SQL builder bind specification with 'guard_observation' needs a field bind"
                unless defined($spec->{field})
                && (($spec->{type} // '') eq 'field' || ($spec->{type} // '') eq 'raw');
        }
    }

    return $input;
}

=pod

=item $orm_row = $builder->qorm_row_to_orm($source, \%row)

Return a fresh hashref whose known database-column keys are translated to ORM
names. Unknown keys pass through. The method croaks if two fetched keys would
map to the same ORM key instead of silently discarding one value.

=item $criteria = $builder->qorm_analyze_guard($source, $condition)

Optionally return a L<DBIx::QuickORM::SQLBuilder::Criteria> containing ordinary
equality facts that are necessarily true when the producer's own condition
matches. The default returns C<undef>, meaning that no facts are known. A
producer must omit uncertain facts; this analysis is advisory and never
changes the condition sent to the database.

The base result-name mapper does not need a dialect, but custom producers may
read the bound C<dialect> attribute for driver-specific result names or
language semantics.

=back

=cut

sub qorm_row_to_orm {
    my $self = shift;
    my ($source, $row) = @_;

    croak "Fetched row must be a hashref" unless ref($row) eq 'HASH';
    return {%$row} unless $source && $source->can('field_orm_name');
    return {%$row}
        if $source->can('source_has_aliases') && !$source->source_has_aliases;

    my (%out, %from);
    for my $db_name (keys %$row) {
        my $orm_name = $source->field_orm_name($db_name);
        croak "Fetched result keys '$db_name' and '$from{$orm_name}' both map to ORM field '$orm_name'"
            if exists $out{$orm_name};
        $out{$orm_name}  = $row->{$db_name};
        $from{$orm_name} = $db_name;
    }

    return \%out;
}

sub qorm_analyze_guard {
    my $self = shift;
    return undef;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item @names = $builder->_qorm_capability_names

Return the producer's true semantic capability names. Custom producers
override this method to describe the operations and extensions they implement.

=item $token = $builder->_qorm_owner_token

Return the private connection-ownership token, if the builder is adopted.

=item $bool = $builder->_qorm_debug_enabled

Return the owning connection's private validation setting.

=item $builder->_qorm_bind_dialect($dialect, $connection)

Adopt an unowned builder for a connection. An already owned builder must be
bound to the same connection and exact dialect object.

=item $builder->_qorm_rebind_dialect($dialect, $connection)

Replace the dialect after reconnect for the owning connection.

=item $builder->_qorm_dialect_rebound($old, $new)

Optional implementation hook invoked when the dialect changes.

=item $copy = $builder->_qorm_connection_copy

Return an unbound copy suitable for adoption by a new connection. The outer
hash and all nested unblessed hashes, arrays, scalars, and references are
copied automatically. Blessed objects and other opaque references remain
shared.

=item $copy->_qorm_isolate_connection_copy($prototype)

Implementation hook which performs the recursive plain-data isolation after a
prototype's outer hash has been copied. An override must preserve that
isolation contract.

=item $builder->_qorm_record_explicit_quoting(\%params)

Record whether C<quote_char> and C<name_sep> were explicit constructor
arguments and enable the shared dialect-derived quoting refresh.

=item $dialect = $builder->_qorm_require_dialect($operation)

Return the active dialect or croak with a named operation when the builder is
unbound.

=item $builder->_qorm_apply_identifier_quoting(%params)

Apply dialect-derived C<quote_char> and C<name_sep> values to the concrete
producer's declared storage.

=item $envelope = $builder->_qorm_execution_envelope(\%input)

Return an envelope unchanged, centrally validating it when the builder belongs
to a debug-enabled connection. Handle calls the base implementation directly
so a producer override cannot weaken execution validation.

=item $envelope = $builder->_qorm_extend_envelope(\%input, %extensions)

Copy only an envelope's outer extension map, add the extensions, and apply the
debug validator when enabled.

=cut

sub _qorm_capability_names {
    my $self = shift;
    return ();
}

sub _qorm_owner_token {
    my $self = shift;
    return $self->{+_QORM_CONNECTION_TOKEN};
}

sub _qorm_debug_enabled {
    my $self = shift;
    return $self->{+_QORM_DEBUG} ? 1 : 0;
}

sub _qorm_bind_dialect {
    my $self = shift;
    my ($dialect, $connection) = @_;

    croak 'A SQL builder dialect must be a DBIx::QuickORM::Dialect object'
        unless blessed($dialect) && $dialect->isa('DBIx::QuickORM::Dialect');
    croak 'A SQL builder can only be owned by a DBIx::QuickORM::Connection'
        unless blessed($connection) && $connection->isa('DBIx::QuickORM::Connection');
    my $connection_token = $connection->_sql_builder_owner_token;
    my $owner_token      = $self->{+_QORM_CONNECTION_TOKEN};
    croak 'SQL builder instance is already owned by another connection'
        if $owner_token && refaddr($owner_token) != refaddr($connection_token);

    my $current = $self->{+DIALECT};
    croak 'SQL builder instance is already bound to another dialect'
        if $current && refaddr($current) != refaddr($dialect);

    $self->{+_QORM_CONNECTION_TOKEN} = $connection_token;
    $self->{+DIALECT}                = $dialect;
    $self->{+_QORM_DEBUG}            = $connection->debug;
    $self->_qorm_dialect_rebound($current, $dialect) unless $current;
    return $self;
}

sub _qorm_rebind_dialect {
    my $self = shift;
    my ($dialect, $connection) = @_;

    croak 'A SQL builder dialect must be a DBIx::QuickORM::Dialect object'
        unless blessed($dialect) && $dialect->isa('DBIx::QuickORM::Dialect');

    my $connection_token =
        blessed($connection) && $connection->isa('DBIx::QuickORM::Connection')
        ? $connection->_sql_builder_owner_token
        : undef;
    my $owner_token     = $self->{+_QORM_CONNECTION_TOKEN};
    my $owns_connection = $connection_token && $owner_token;
    $owns_connection &&= refaddr($owner_token) == refaddr($connection_token);
    croak 'Only the owning connection can rebind a SQL builder dialect'
        unless $owns_connection;

    my $current = $self->{+DIALECT};
    $self->{+DIALECT}     = $dialect;
    $self->{+_QORM_DEBUG} = $connection->debug;
    $self->_qorm_dialect_rebound($current, $dialect);
    return $self;
}

sub _qorm_dialect_rebound {
    my $self = shift;
    my (undef, $dialect) = @_;
    return unless $self->{+_QORM_DERIVED_QUOTING};

    my %params;
    $params{quote_char} = $dialect->identifier_quote_char
        unless $self->{+_QORM_EXPLICIT_QUOTE_CHAR};
    $params{name_sep} = $dialect->identifier_name_separator
        unless $self->{+_QORM_EXPLICIT_NAME_SEP};
    $self->_qorm_apply_identifier_quoting(%params) if keys %params;
    return;
}

sub _qorm_connection_copy {
    my $self = shift;

    my %copy = %$self;
    delete @copy{DIALECT(), _QORM_CONNECTION_TOKEN(), _QORM_DEBUG()};
    my $output = bless \%copy, ref($self);
    $output->_qorm_isolate_connection_copy($self);
    return $output;
}

sub _qorm_isolate_connection_copy {
    my $self = shift;
    my $seen = {};
    $self->{$_} = clone_plain_data($self->{$_}, $seen)
        for keys %$self;
    return;
}

sub _qorm_record_explicit_quoting {
    my $self = shift;
    my ($params) = @_;

    croak 'SQL builder quoting parameters must be a hashref'
        unless ref($params) eq 'HASH';
    $self->{+_QORM_DERIVED_QUOTING} = 1;
    $self->{+_QORM_EXPLICIT_QUOTE_CHAR} =
        exists($params->{quote_char}) && defined($params->{quote_char}) ? 1 : 0;
    $self->{+_QORM_EXPLICIT_NAME_SEP} =
        exists($params->{name_sep}) && defined($params->{name_sep}) ? 1 : 0;
    return $self;
}

sub _qorm_require_dialect {
    my $self = shift;
    my ($operation) = @_;
    return $self->{+DIALECT} if $self->{+DIALECT};
    croak((blessed($self) || $self) . " requires a dialect for $operation");
}

sub _qorm_apply_identifier_quoting {
    my $self = shift;
    croak ref($self) . ' records dialect-derived quoting but does not implement _qorm_apply_identifier_quoting';
}

sub _qorm_execution_envelope {
    my $self = shift;
    my ($input) = @_;

    return $input unless $self->{+_QORM_DEBUG};
    return DBIx::QuickORM::Role::SQLBuilder::_qorm_validate_envelope($self, $input);
}

sub _qorm_extend_envelope {
    my $self = shift;
    my ($input, %extensions) = @_;

    my $validated = DBIx::QuickORM::Role::SQLBuilder::_qorm_execution_envelope($self, $input);
    my $output    = {%$validated, %extensions};
    return DBIx::QuickORM::Role::SQLBuilder::_qorm_execution_envelope($self, $output);
}

=pod

=back

=cut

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
