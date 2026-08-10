package DBIx::QuickORM::Role::SQLBuilder::InternalJSON;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Role::Tiny;
use DBIx::QuickORM::Dialect ();
use DBIx::QuickORM::SQLBuilder::Internal::SemanticBind;
use DBIx::QuickORM::Type::JSON;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Role::SQLBuilder::InternalJSON - Internal semantic JSON language

=head1 DESCRIPTION

Adds Internal's C<-json>, C<-json_extract>, C<-json_extract_text>,
C<-json_path_exists>, and C<-json_contains> expression nodes. Structured path
steps and semantic operations are rendered by the connection's dialect.

=head1 SYNOPSIS

    my ($sql, @bind) = $builder->render_expr({
        -json_extract_text => ['payload', ['customer', 'name']],
    });

    my ($where, @bind) = $builder->where({
        -json_path_exists => ['payload', ['customer', 'name']],
    });

=head1 PUBLIC LANGUAGE

=over 4

=item C<< {-json => $perl_value} >>

Bind one Perl value as canonical JSON. An undefined value is encoded as JSON
C<null>; use an ordinary undefined value when SQL C<NULL> is intended.

=item C<< {-json_extract => [$document, \@path]} >>

=item C<< {-json_extract_text => [$document, \@path]} >>

Extract a structured path as JSON or as a text/scalar value.

=item C<< {-json_path_exists => [$document, \@path]} >>

Test whether a path exists. A present JSON null is distinct from a missing
path.

=item C<< {-json_contains => [$document, $perl_value]} >>

Test semantic containment where the bound dialect supports it. SQLite and
DuckDB currently croak; PostgreSQL requires JSONB support.

=back

=cut

around new => sub {
    my $orig  = shift;
    my $class = shift;
    my $self  = $class->$orig(@_);

    $self->{expand}->{json}               = '_qorm_expand_json';
    $self->{expand}->{json_extract}       = '_qorm_expand_json_extract';
    $self->{expand}->{json_extract_text}  = '_qorm_expand_json_extract_text';
    $self->{expand}->{json_path_exists}   = '_qorm_expand_json_path_exists';
    $self->{expand}->{json_contains}      = '_qorm_expand_json_contains';
    $self->{render}->{qorm_json}          = '_qorm_render_json';
    $self->{render}->{qorm_json_path}     = '_qorm_render_json_path';
    $self->{render}->{qorm_json_contains} = '_qorm_render_json_contains';
    return $self;
};

around _format_insert_and_update_data => sub {
    my $orig = shift;
    my $self = shift;
    my ($data, $source) = @_;

    my (%json, %ordinary);
    for my $field (keys %$data) {
        my $value = $data->{$field};
        if (ref($value) eq 'HASH' && keys(%$value) == 1 && exists($value->{'-json'})) {
            $json{$field} = $self->_qorm_expand_json($field, $value->{'-json'}, 1);
        }
        else {
            $ordinary{$field} = $value;
        }
    }

    my $formatted = $self->$orig(\%ordinary, $source);
    @{$formatted}{keys %json} = values %json;
    return $formatted;
};

around _qorm_capability_names => sub {
    my $orig      = shift;
    my $self      = shift;
    my @caps      = $self->$orig(@_);
    my $dialect   = $self->dialect;
    my %operation = (
        json_values       => 'values',
        json_extract      => 'extract',
        json_extract_text => 'extract_text',
        json_path_exists  => 'path_exists',
    );
    push @caps => grep { $dialect->supports_json_operation($operation{$_}) } qw/json_values json_extract json_extract_text json_path_exists/
        if $dialect;
    push @caps => 'json_containment'
        if $dialect && $dialect->supports_json_operation('containment');
    return @caps;
};

=pod

=head1 PRIVATE METHODS

=over 4

=item $aqt = $builder->_qorm_expand_json(...)

=item $aqt = $builder->_qorm_expand_json_extract(...)

=item $aqt = $builder->_qorm_expand_json_extract_text(...)

=item $aqt = $builder->_qorm_expand_json_path_exists(...)

=item $aqt = $builder->_qorm_expand_json_contains(...)

Validate public nodes and produce private render nodes.

=item $part = $builder->_qorm_render_json(...)

=item $part = $builder->_qorm_render_json_path(...)

=item $part = $builder->_qorm_render_json_contains(...)

Render private nodes through the bound dialect.

=item ($handled, $value) = $builder->_qorm_translate_where_operator(...)

Translate a JSON document field without treating path steps or JSON values as
ORM field names.

=item $aqt = $builder->_qorm_expand_json_path_node(...)

=item $aqt = $builder->_qorm_expand_json_document(...)

Validate and expand the document and structured path of a JSON operation.

=item ($handled, $value) = $builder->_qorm_translate_field_expression(...)

Apply the same translation to JSON nodes used as select expressions.

=back

=cut

sub _qorm_expand_json {
    my $self = shift;
    my ($field, $value, $write_assignment) = @_;
    $field = $DBIx::QuickORM::SQLBuilder::Internal::Engine::Cur_Col_Meta
        unless $write_assignment;
    return {
        -qorm_json => [
            $field,
            $value,
            $write_assignment ? 1 : 0,
        ],
    };
}

sub _qorm_expand_json_extract {
    my $self = shift;
    my (undef, $args) = @_;
    return $self->_qorm_expand_json_path_node(extract => $args);
}

sub _qorm_expand_json_extract_text {
    my $self = shift;
    my (undef, $args) = @_;
    return $self->_qorm_expand_json_path_node(extract_text => $args);
}

sub _qorm_expand_json_path_exists {
    my $self = shift;
    my (undef, $args) = @_;
    return $self->_qorm_expand_json_path_node(path_exists => $args);
}

sub _qorm_expand_json_contains {
    my $self = shift;
    my (undef, $args) = @_;
    croak '-json_contains requires [$document, $perl_value]'
        unless ref($args) eq 'ARRAY' && @$args == 2;
    return {
        -qorm_json_contains => [
            $self->_qorm_expand_json_document($args->[0]),
            $self->_qorm_expand_json(undef, $args->[1]),
        ],
    };
}

sub _qorm_expand_json_path_node {
    my $self = shift;
    my ($operation, $args) = @_;
    croak "-json_$operation requires [\$document, \@path]"
        unless ref($args) eq 'ARRAY' && @$args == 2 && ref($args->[1]) eq 'ARRAY';
    my @path = map {
        my ($kind, $value) = DBIx::QuickORM::Dialect->_json_path_step($_);
        +{$kind => $value};
    } @{$args->[1]};
    return {
        -qorm_json_path => [
            $operation,
            $self->_qorm_expand_json_document($args->[0]),
            \@path,
        ],
    };
}

sub _qorm_expand_json_document {
    my $self = shift;
    my ($document) = @_;
    return $self->expand_expr($document) if ref $document;
    return $self->expand_expr({-ident => $document});
}

sub _qorm_render_json {
    my $self = shift;
    my (undef, $args) = @_;
    my ($field, $value, $write_assignment) = @$args;
    my $dialect = $self->_qorm_require_dialect('JSON values');
    croak "Dialect '" . $dialect->dialect_name . "' does not support JSON values"
        unless $dialect->supports_json_operation('values');

    my $encoded =
        defined($value)
        ? DBIx::QuickORM::Type::JSON->qorm_deflate(value => $value)
        : DBIx::QuickORM::Type::JSON->CJSON->encode(undef);
    my $bind = DBIx::QuickORM::SQLBuilder::Internal::SemanticBind->new(
        value            => $encoded,
        type             => 'raw',
        tracks_field     => 1,
        write_assignment => $write_assignment ? 1 : 0,
    );
    return [
        $dialect->json_bind_expression('?'),
        $self->_bindtype($field, $bind),
    ];
}

sub _qorm_render_json_path {
    my $self = shift;
    my (undef, $args) = @_;
    my ($operation, $document, $path) = @$args;
    my $dialect = $self->_qorm_require_dialect("JSON $operation");
    croak "Dialect '" . $dialect->dialect_name . "' does not support JSON $operation"
        unless $dialect->supports_json_operation($operation);

    my $document_part = $self->render_aqt($document);
    my @path_values   = $dialect->json_path_bind_values($path);
    my @path_bind     = map {
        DBIx::QuickORM::SQLBuilder::Internal::SemanticBind->new(
            value => $_,
            type  => 'untyped',
        )
    } @path_values;
    my $sql = $dialect->json_path_expression(
        document     => $document_part->[0],
        operation    => $operation,
        placeholders => [('?') x @path_bind],
    );
    return [
        $sql,
        @{$document_part}[1 .. $#$document_part],
        $self->_bindtype(undef, @path_bind),
    ];
}

sub _qorm_render_json_contains {
    my $self = shift;
    my (undef, $args) = @_;
    my $dialect = $self->_qorm_require_dialect('JSON containment');
    croak "Dialect '" . $dialect->dialect_name . "' does not support JSON containment"
        unless $dialect->supports_json_operation('containment');

    my $document = $self->render_aqt($args->[0]);
    my $value    = $self->render_aqt($args->[1]);
    return [
        $dialect->json_contains_expression($document->[0], $value->[0]),
        @{$document}[1 .. $#$document],
        @{$value}[1 .. $#$value],
    ];
}

sub _qorm_translate_where_operator {
    my $self = shift;
    my ($source, $operator, $value) = @_;

    return (1, $value) if $operator eq '-json';
    return (0) unless grep { $operator eq $_ } qw{
        -json_extract -json_extract_text -json_path_exists -json_contains
    };
    return (1, $value) unless ref($value) eq 'ARRAY' && @$value;

    my @copy = @$value;
    $copy[0] = $source->field_db_name($copy[0]) unless ref $copy[0];
    return (1, \@copy);
}

sub _qorm_translate_field_expression {
    my $self = shift;
    return $self->_qorm_translate_where_operator(@_);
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
