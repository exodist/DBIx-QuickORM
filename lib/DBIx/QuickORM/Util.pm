package DBIx::QuickORM::Util;
use strict;
use warnings;

our $VERSION = '0.000029';

# Dynamically scoped while ORM call sites capture and reuse concrete SQL-type
# lookups. This keeps bookkeeping out of the public Type callback arguments.
our $CONFLATE_SQL_TYPE_CAPTURE;
our $CONFLATE_SQL_TYPE_RESOLUTION;

use Data::Dumper;
use Scalar::Util qw/blessed refaddr/;
use Sub::Util qw/set_subname subname/;
use Carp qw/croak confess/;
use Role::Tiny ();

# Module::Pluggable installs a public search_path sub into this package. Alias
# it to the internal _find_paths name and delete it from the package stash so
# it is neither mistaken for nor exportable as a Util function.
use Module::Pluggable sub_name => '_find_mods';

BEGIN {
    *_find_paths = \&search_path;
    no strict 'refs';
    delete ${\%{__PACKAGE__ . "\::"}}{search_path};
}

use Importer Importer => 'import';

our @EXPORT_OK = qw{
    load_class
    load_class_for_method
    find_modules
    merge_hash_of_objs
    clone_hash_of_objs
    clone_plain_data
    column_key
    debug
    normalize_bool
    valid_raw_primary_key
    parse_conflate_args
    mask
    unmask
    masked
    literal_write_value
    is_real_sql_default
    named_sub
    validate_method_name
    validate_declared_name
    warn_safely
    stringify_safely
    screen_dbi_result
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Util - Internal utility functions for DBIx::QuickORM.

=head1 DESCRIPTION

A grab-bag of utility functions used internally by L<DBIx::QuickORM>.
Nothing is exported by default; request the functions you need by name.

=head1 SYNOPSIS

    use DBIx::QuickORM::Util qw/load_class column_key/;

    my $class = load_class('Some::Class') or die "Error: $@";
    my $key   = column_key(@column_names);

=cut

sub column_key { return join ', ' => sort @_ }

sub is_real_sql_default {
    my ($raw) = @_;

    return 0 unless defined $raw;
    (my $value = $raw) =~ s/^\s+//;
    $value =~ s/\s+$//;
    return 0 if $value eq '';
    return 0 if uc($value) eq 'NULL';
    return 1;
}

sub valid_raw_primary_key {
    my ($key) = @_;
    return 0 unless ref($key) eq 'ARRAY' && @$key;
    return 0 if grep { !defined($_) || ref($_) } @$key;
    return 1;
}

sub named_sub {
    my ($name, $code) = @_;
    my $current = subname($code) // '__ANON__';
    return $code unless $current =~ m{(?:^|::)__ANON__\z};
    return set_subname($name => $code);
}

sub warn_safely {
    my ($message) = @_;
    my $ok;
    {
        local $@;
        $ok = eval {
            warn $message;
            1;
        };
    }
    return $ok ? 1 : 0;
}

sub stringify_safely {
    my ($value, $label) = @_;
    $label //= 'Exception';

    my ($string, $ok, $error);
    {
        local $@;
        $ok    = eval { $string = "$value"; 1 };
        $error = $@;
    }
    return $string if $ok;

    my ($reason, $reason_ok);
    {
        local $@;
        $reason_ok = eval { $reason = "$error"; 1 };
    }
    $reason = 'the failure reason could not be stringified either' unless $reason_ok;

    return "$label could not be stringified: $reason";
}

sub screen_dbi_result {
    my ($dbh, $result, $fallback) = @_;

    return undef if defined $result;

    $fallback //= 'the driver reported neither success nor an error';

    # Defensive raw-driver calls may report a rejection only by returning
    # nothing and setting their own error state. An empty error state describes
    # nothing, while an errstr of '0' is a message the driver really recorded.
    my $reported = $dbh->errstr;
    return $reported if defined($reported) && length($reported);
    return $fallback;
}

sub validate_method_name {
    my ($method, $label) = @_;
    croak "Invalid $label name"
        if !defined($method)
        || ref($method)
        || $method !~ m{\A[A-Za-z_][A-Za-z0-9_]*\z};
    return;
}

sub validate_declared_name {
    my ($value, $attribute, $context) = @_;
    return if defined($value) && !ref($value) && length($value);
    croak "The '$attribute' attribute must be a defined, nonempty, non-reference string" . ($context // '');
}

# True when a write value (an insert/update/cas/upsert column value) is an
# intentional SQL literal rather than data to bind: a scalar ref of SQL
# (\'NOW()'), an arrayref whose first element is a scalar ref of SQL plus its
# bind values ([\'col + ?', $n]), or a producer-owned literal expression.
# Everything else is data.
sub literal_write_value {
    my ($val) = @_;
    return 1
        if blessed($val)
        && $val->isa('DBIx::QuickORM::SQLBuilder::LiteralExpression');
    my $ref = ref($val) or return 0;
    return 1 if $ref eq 'SCALAR';
    return 1 if $ref eq 'ARRAY' && ref($val->[0]) eq 'SCALAR';
    return 0;
}

sub clone_plain_data {
    my ($value, $seen) = @_;

    return $value unless ref($value);
    return $value if blessed($value);

    $seen //= {};
    my $addr = refaddr($value);
    return $seen->{$addr} if exists $seen->{$addr};

    my $type = ref($value);
    if ($type eq 'ARRAY') {
        my $copy = [];
        $seen->{$addr} = $copy;
        @$copy = map { clone_plain_data($_, $seen) } @$value;
        return $copy;
    }

    if ($type eq 'HASH') {
        my $copy = {};
        $seen->{$addr} = $copy;
        $copy->{$_}    = clone_plain_data($value->{$_}, $seen) for keys %$value;
        return $copy;
    }

    if ($type eq 'SCALAR' || $type eq 'REF') {
        my $copy;
        my $copy_ref = \$copy;
        $seen->{$addr} = $copy_ref;
        $copy = clone_plain_data($$value, $seen);
        return $copy_ref;
    }

    return $value;
}

sub load_class {
    my ($class, $prefix) = @_;

    if ($prefix) {
        $class = "${prefix}::${class}" unless $class =~ s/^\+// or $class =~ m/^$prefix\b/;
    }

    my $file = $class;
    $file =~ s{::}{/}g;
    $file .= ".pm";

    eval { require $file; $class };
}

sub load_class_for_method {
    my ($class, $method) = @_;
    return $class if $class->can($method);
    return load_class($class);
}

sub find_modules {
    my (@prefixes) = @_;

    __PACKAGE__->_find_paths(new => @prefixes);
    return __PACKAGE__->_find_mods();
}

sub merge_hash_of_objs {
    my ($hash_a, $hash_b, $merge_params) = @_;

    $hash_a       //= {};
    $hash_b       //= {};
    $merge_params //= {};

    my %out;
    my %seen;

    for my $name (keys %$hash_a, keys %$hash_b) {
        next if $seen{$name}++;

        my $has_a = exists $hash_a->{$name};
        my $has_b = exists $hash_b->{$name};
        my $a     = $hash_a->{$name};
        my $b     = $hash_b->{$name};

        if ($has_a && $has_b) {
            # "Second wins": dispatch on $b (the winner), not $a. Building an
            # ARRAY/HASH result off $b while branching on ref($a) crashed on a
            # mixed-type merge (e.g. a user override replacing an introspected
            # scalar-ref with a blessed type, or vice versa). Only fall back to
            # $a->merge when both sides are blessed and can be merged.
            if    (!defined $b)        { $out{$name} = $b }       # Explicit undef in second wins
            elsif (blessed($b))        { $out{$name} = blessed($a)       ? $a->merge($b, %$merge_params) : $b->clone(%$merge_params) }
            elsif (ref($b) eq 'HASH')  { $out{$name} = ref($a) eq 'HASH' ? {%$a, %$b}                    : {%$b} }
            elsif (ref($b) eq 'ARRAY') { $out{$name} = [@$b] }    # Second array wins
            else                       { $out{$name} = $b }       # Second value wins

            next;
        }

        my $v  = $has_a ? $a : $b;
        my $r  = ref($v);
        my $bl = blessed($v);
        if    ($bl)           { $out{$name} = $v->clone(%$merge_params) }
        elsif ($r eq 'ARRAY') { $out{$name} = [@$v] }
        elsif ($r eq 'HASH')  { $out{$name} = clone_hash_of_objs($v, $merge_params) }
        else                  { $out{$name} = $v }
    }

    return \%out;
}

sub clone_hash_of_objs {
    my ($hash, $clone_params) = @_;

    croak "Need a hashref, got '$hash'" unless ref($hash) eq 'HASH';

    my %out;
    my %seen;

    for my $name (keys %$hash) {
        my $val = $hash->{$name};
        if (blessed($val)) {
            $out{$name} = $hash->{$name}->clone(%$clone_params);
            next;
        }

        my $r = ref($val);
        if ($r eq 'ARRAY') {
            $out{$name} = [@$val];
        }
        elsif ($r eq 'HASH') {
            $out{$name} = clone_hash_of_objs($val, $clone_params);
        }
        else {
            $out{$name} = $val;
        }
    }

    return \%out;
}

sub debug {
    local $Data::Dumper::Sortkeys      = 1;
    local $Data::Dumper::Terse         = 1;
    local $Data::Dumper::Quotekeys     = 0;
    local $Data::Dumper::Deepcopy      = 1;
    local $Data::Dumper::Trailingcomma = 1;
    my $out = Dumper(@_);
    return $out if defined wantarray;
    print $out;
}

sub normalize_bool {
    my ($value, $name) = @_;
    $name //= 'Boolean value';
    croak "$name must be either 0 or 1"
        if !defined($value) || ref($value) || $value !~ m/\A[01]\z/;
    return $value ? 1 : 0;
}

sub masked { my ($it) = @_; blessed($it) && $it->isa('DBIx::QuickORM::Util::Mask') ? 1 : 0 }

sub unmask { my ($it) = @_; masked($it) ? $it->qorm_unmask : $it }

sub mask {
    require DBIx::QuickORM::Util::Mask;
    return DBIx::QuickORM::Util::Mask->new(@_);
}

sub parse_conflate_args {
    my ($proto, %params);
    $proto = shift if @_ % 2;

    if (@_ > 1 && defined($_[0]) && Role::Tiny::does_role($_[0], 'DBIx::QuickORM::Role::Type')) {
        # A type class name OR a blessed type instance followed by a value:
        # $Type->qorm_inflate($raw) and $instance->qorm_inflate($raw) both mean
        # (class/instance => class, value => $raw).
        (@params{qw/class value/}) = (shift(@_), shift(@_));
        %params = (%params, @_);
    }
    else {
        %params = @_;
    }

    if ($proto) {
        if (blessed($proto)) {
            $params{value} //= $proto;
        }
        else {
            my $ref = ref($proto);
            my $is_class;
            if ($ref) {
                $is_class = 0;
            }
            else {
                # %INC alone misses a type class declared inline and never
                # loaded from a file, so ask the package itself as well.
                my $file = "$proto.pm";
                $file =~ s{::}{/}g;
                $is_class = $INC{$file} ? 1 : 0;
                $is_class ||= Role::Tiny::does_role($proto, 'DBIx::QuickORM::Role::Type')          ? 1 : 0;
                $is_class ||= $proto =~ m{^[A-Za-z_]\w*(?:::\w+)*$} && $proto->can('qorm_inflate') ? 1 : 0;
            }

            if ($is_class) {
                $params{class} //= $proto;
            }
            else {
                $params{value} //= $proto;
            }
        }
    }

    confess "'value' argument must be present unless called on an instance of a type class" unless exists $params{value};

    $params{class} //= blessed($params{value}) // caller;
    _complete_conflate_metadata(\%params);
    return \%params;
}

=pod

=head1 PRIVATE FUNCTIONS

=over 4

=item _complete_conflate_metadata(\%params)

Fill undefined affinity and concrete SQL-type metadata from the supplied
source and field, reusing dynamically scoped SQL-type resolution when present.

=back

=cut

sub _complete_conflate_metadata {
    my ($params) = @_;

    my $source = $params->{source};
    my $field  = $params->{field};
    return unless defined($source) && defined($field);

    my $sql_type_resolved = 0;
    my $matching_resolution;
    if (my $resolution = $CONFLATE_SQL_TYPE_RESOLUTION) {
        my $resolved_source = $resolution->{source};
        my $resolved_field  = $resolution->{field};
        my $same_source;
        if (ref($source)) {
            $same_source = ref($resolved_source) && refaddr($source) == refaddr($resolved_source);
        }
        elsif (defined($resolved_source) && !ref($resolved_source)) {
            $same_source = $source eq $resolved_source;
        }

        $matching_resolution = $resolution
            if $same_source
            && defined($resolved_field)
            && $field eq $resolved_field;

        if ($matching_resolution && $resolution->{resolved}) {
            $params->{sql_type} = $resolution->{sql_type} unless defined($params->{sql_type});
            $sql_type_resolved = 1;
        }
    }

    if (!defined($params->{affinity}) && defined($params->{dialect})) {
        $params->{affinity} = $source->field_affinity($field, $params->{dialect});
    }
    if (!defined($params->{sql_type}) && !$sql_type_resolved && (!ref($source) || blessed($source)) && $source->can('field_sql_type')) {
        $params->{sql_type} = $source->field_sql_type($field);
        if (my $capture = $CONFLATE_SQL_TYPE_CAPTURE) {
            %$capture = (
                source   => $source,
                field    => $field,
                resolved => 1,
                sql_type => $params->{sql_type},
            );
        }
        if ($matching_resolution) {
            $matching_resolution->{resolved} = 1;
            $matching_resolution->{sql_type} = $params->{sql_type};
        }
    }

    return;
}

1;

__END__

=head1 EXPORTS

=over 4

=item $class_or_false = load_class($class)

=item $class_or_false = load_class($class, $prefix)

Loads the class, optionally prefixing it with C<$prefix> (a leading C<+>
on C<$class> suppresses the prefix). On success it returns the class
name. On failure it returns false and C<$@> is set to the error.

=item $class_or_false = load_class_for_method($class, $method)

Return an inline or already loaded class when it provides C<$method>;
otherwise load its module. A successfully loaded class is returned even when
it does not provide the method so the caller can report its own contract
diagnostic. Load failures return false and leave the exception in C<$@>.

=item $string = column_key(@column_names)

Returns a stable key string for a set of column names by sorting them
and joining with C<', '>. The same set of names always yields the same
key regardless of input order.

=item $bool = valid_raw_primary_key(\@values)

Return true for a nonempty raw primary-key tuple containing only defined plain
scalars.

=item $bool = is_real_sql_default($value)

Return true when the value describes a meaningful SQL server default. Undef,
blank strings, and a bare case-insensitive C<NULL> are not real defaults;
quoted C<NULL>, numeric literals, functions, and other SQL expressions are.

=item $code = named_sub($name, $code)

Give an anonymous coderef the supplied fully qualified name while preserving
the existing name of a named sub.

=item $emitted = warn_safely($message)

Emit a warning without allowing a fatal warning handler to replace the
operation being diagnosed. Returns false when the warning handler threw.

=item $string = stringify_safely($value)

=item $string = stringify_safely($value, $label)

Stringify any value, including one whose string overload throws, without
letting that failure escape. On failure the return is
C<"$label could not be stringified: REASON">, where C<$label> defaults to
C<Exception>.

=item $error = screen_dbi_result($dbh, $result, $fallback)

Describe a rejection a DBI call reported only by returning nothing and recording
it in the handle's own error state: undef when C<$result> is defined, otherwise
the handle's C<errstr>, or C<$fallback> when the driver describes nothing at all.
Only for calls that cannot return undef on success, because a successful undef
return is reported as a failure.

=item validate_method_name($method, $label)

Croak unless C<$method> is a plain Perl method identifier.

=item validate_declared_name($value, $attribute)

=item validate_declared_name($value, $attribute, $context)

Croak unless C<$value> is a defined, nonempty, non-reference string naming a
declared C<$attribute>. C<'0'> is a valid name. Callers name the attribute they
actually received, because C<name> and C<db_name> default from each other.
C<$context> is appended to the message when the declaration knows where it was
defined.

=item @modules = find_modules(@prefixes)

Returns the list of installed modules found under the given namespace
prefixes.

=item $hashref = merge_hash_of_objs($hash_a, $hash_b, \%merge_params)

Merges two hashes whose values may be objects, array refs, hash refs, or
plain scalars. Blessed values are merged via their C<merge> method;
otherwise the second hash's value wins. C<\%merge_params> is passed
through to C<merge>/C<clone>. Returns a new hash ref.

=item $hashref = clone_hash_of_objs($hash, \%clone_params)

Returns a deep clone of a hash whose values may be objects, array refs,
or nested hash refs. Blessed values are cloned via their C<clone>
method, receiving C<\%clone_params>.

=item $copy = clone_plain_data($value)

Recursively copy unblessed hash, array, scalar, and reference data while
preserving cycles. Blessed values and other reference kinds are treated as
atomic.

=item $string = debug(@args)

=item debug(@args)

Dumps its arguments using L<Data::Dumper> with sorted, terse output. In
non-void context it returns the dump string; in void context it prints
the dump.

=item $bool = normalize_bool($value, $name)

Validate a plain C<0> or C<1> without invoking object overload and return its
normalized boolean value. C<$name> is used in the caller-facing diagnostic.

=item $params = parse_conflate_args(@args)

=item $params = parse_conflate_args($proto, @args)

Normalizes the flexible argument forms accepted by the type-conflation
interface into a single hash ref. Resolves C<class>, C<value>, C<affinity>, and
concrete C<sql_type> from the supplied prototype and key/value arguments. Croaks
unless a C<value> can be determined. A bare string prototype is taken as a
class when it names a loaded module or when the package itself reports the
type interface, so a type class declared inline is recognized as readily as
one loaded from a file. Affinity and SQL type derive independently from source
metadata when their values are undefined; SQL type remains unknown when a
partial source does not supply C<field_sql_type>. Explicitly supplied defined
values win.

=item $mask = mask(string => $str, generator => sub { ... }, class => $class, mask_class => $class)

Build a L<DBIx::QuickORM::Util::Mask> - a lazily-built wrapper that hides a
heavy object from dumps and stack traces. An optional C<class> names what the
generator returns so type checks need no build. See that module for details.

=item $bool = masked($thing)

True if C<$thing> is a mask.

=item $obj = unmask($thing)

Returns the wrapped object (building it if needed) for a mask, or C<$thing>
unchanged otherwise.

=item $bool = literal_write_value($val)

True when a write value (an insert/update/cas/upsert column value) is an
intentional SQL literal rather than data to bind: a scalar ref of SQL such
as C<\'NOW()'>, or an arrayref whose first element is a scalar ref of SQL
plus its bind values such as C<[\'col + ?', $n]>, or a producer-owned
L<DBIx::QuickORM::SQLBuilder::LiteralExpression>. Everything else is data.

=back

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
