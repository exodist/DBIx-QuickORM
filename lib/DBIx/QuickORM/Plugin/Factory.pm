package DBIx::QuickORM::Plugin::Factory;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Digest::SHA qw/sha256_hex/;
use Scalar::Util qw/blessed refaddr/;
use Sub::Util qw/set_subname/;
use mro ();
use Object::HashBase qw{
    +defaults
};

use DBIx::QuickORM::PluginMixin ();
use DBIx::QuickORM::Util qw/load_class load_class_for_method named_sub validate_method_name/;

my @KINDS  = qw/Connection Handle Row Iterator JoinRow/;
my %NATIVE = (
    Connection => 'DBIx::QuickORM::Connection',
    Handle     => 'DBIx::QuickORM::Handle',
    Row        => 'DBIx::QuickORM::Row',
    Iterator   => 'DBIx::QuickORM::Iterator',
    JoinRow    => 'DBIx::QuickORM::Join::Row',
);
my %RESERVED = map { $_ => 1 } qw{
    new
    init
    P
    can
    isa
    DOES
    AUTOLOAD
    DESTROY
    QORM_MIXIN_BASE
    QORM_MIXIN_KIND
    QORM_MIXIN_PREFIXES
    QORM_MIXIN_CLASSES
    QORM_MIXIN_COMPOSITION
};

my %CLASS_FOR_KEY;
my %KEY_FOR_CLASS;
my %CLASS_META;
my %MIXIN_LOAD_ERROR;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Plugin::Factory - Runtime Mixin subclass registry and selector.

=head1 DESCRIPTION

The process-global registry builds immutable subclasses from an application
base and ordered QuickORM Mixins. Factory instances hold only one ORM's
configured default specifications; generated-class identity and metadata are
shared throughout the process.

Build-time plugin objects are independent. Runtime composition neither creates
plugin instances nor invokes C<munge>.

=head1 SYNOPSIS

    my $class = DBIx::QuickORM::Handle->P('Audit');
    my $next  = $handle->P('Audit');

=head1 ATTRIBUTES

=over 4

=item defaults

Optional configured C<Connection>, C<Handle>, C<Row>, and C<Iterator>
composition specifications.

=back

=cut

sub init {
    my $self     = shift;
    my $defaults = $self->{+DEFAULTS} // {};
    croak "'defaults' must be a hashref"
        unless ref($defaults) eq 'HASH';

    my %parsed;
    for my $kind (qw/Connection Handle Iterator/) {
        my $spec = $defaults->{$kind} // $defaults->{lc($kind)} // [];
        $parsed{$kind} = $self->_parse_spec($kind, $spec);
        $self->_resolve_records($kind, $parsed{$kind}->{plugins}, required => 1);
    }

    my $row_spec = $defaults->{Row} // $defaults->{row} // [];
    $parsed{Row} = $self->_parse_spec(Row => $row_spec);
    for my $prefix (@{$parsed{Row}->{plugins}}) {
        my $row  = $self->_resolve_mixin($prefix, Row     => required => 0);
        my $join = $self->_resolve_mixin($prefix, JoinRow => required => 0);
        croak "Runtime row plugin '$prefix' provides neither " . $self->_mixin_name($prefix, 'Row') . " nor " . $self->_mixin_name($prefix, 'JoinRow')
            unless $row || $join;
    }

    $self->{+DEFAULTS} = \%parsed;
    return;
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $class = $factory->configured_class($kind, $base)

Return the application base composed with this ORM's configured Mixins.

=item $class_or_object = DBIx::QuickORM::Plugin::Factory->compose($invocant, ...)

Implement class and safe-instance C<P()> composition.

=item @prefixes = DBIx::QuickORM::Plugin::Factory->plugin_prefixes($candidate)

=item @mixins = DBIx::QuickORM::Plugin::Factory->mixin_classes($candidate)

=item $base = DBIx::QuickORM::Plugin::Factory->base_class($candidate)

=item $kind = DBIx::QuickORM::Plugin::Factory->kind($candidate)

=item $map = DBIx::QuickORM::Plugin::Factory->explicit_composition($candidate)

Inspect immutable generated-class metadata. An uncomposed supported class
reports itself as its base and has empty composition lists.

=item $bool = DBIx::QuickORM::Plugin::Factory->does_mixin($candidate, $mixin)

Return true only for a blessed object carrying the exact Mixin.

=item DBIx::QuickORM::Plugin::Factory->run_lifecycle($object, $event, $previous)

Run the generated class's C<init>, C<recompose>, or C<reinit> callbacks in
Mixin order. Callback return values are ignored.

=item DBIx::QuickORM::Plugin::Factory->assert_method_growth($base, $method, $description)

Croak before adding a base-class method which an already published generated
descendant would mask.

=back

=cut

sub configured_class {
    my $self = shift;
    my ($kind, $base) = @_;
    $self->_validate_kind($kind);

    my $spec = $kind eq 'JoinRow'
        ? {
        plugins => $self->{+DEFAULTS}->{Row}->{plugins},
        compose => {},
        }
        : $self->{+DEFAULTS}->{$kind} // {plugins => [], compose => {}};
    ($base, $spec) = $self->_flatten_generated_base($kind, $base, $spec);
    my $records = $self->_resolve_records(
        $kind,
        $spec->{plugins},
        required => $kind eq 'Row' || $kind eq 'JoinRow' ? 0 : 1,
    );
    unless (@$records || keys %{$spec->{compose}}) {
        $self->_validate_base($kind, $base)
            unless $kind eq 'Iterator';
        return $base;
    }
    return $self->_generated_class($kind, $base, $records, $spec->{compose});
}

sub compose {
    my $class = shift;
    my ($invocant, @args) = @_;
    croak 'P() must not be called in void context'
        unless defined wantarray;
    croak 'P() requires at least one plugin or a nonempty composition hash'
        unless @args;

    my $compose_add = ref($args[0]) eq 'HASH' ? shift @args : {};
    croak 'P({}) requires at least one plugin'
        if !keys(%$compose_add) && !@args;

    my $invocant_class = blessed($invocant) // $invocant;
    croak 'P() requires a blessed QuickORM object or class name'
        if !defined($invocant_class) || ref($invocant_class) || !length($invocant_class);

    my $current = $CLASS_META{$invocant_class};
    my $kind    = $current ? $current->{kind} : $class->_kind_for_class($invocant_class);
    my $base    = $current ? $current->{base} : $invocant_class;
    $class->_validate_base($kind, $base);
    croak "$kind instances cannot be composed with P(); compose and select the class before construction"
        if blessed($invocant)
        && $kind ne 'Handle'
        && $kind ne 'Row';

    my @prefixes = (
        $current ? @{$current->{prefixes}} : (),
        @{$class->_normalize_prefixes(\@args)},
    );
    @prefixes = @{$class->_normalize_prefixes(\@prefixes)};
    my %compose = (
        $current ? %{$current->{compose_input}} : (),
        %$compose_add,
    );

    my $records = $class->_resolve_records($kind, \@prefixes, required => 1);
    my $target  = $class->_generated_class($kind, $base, $records, \%compose);
    return $invocant if $target eq $invocant_class;
    return $target unless blessed($invocant);

    if ($kind eq 'Handle') {
        my $next = bless({%$invocant}, $target);
        $next->init;
        $class->run_lifecycle($next, recompose => $invocant);
        return $next;
    }
    if ($kind eq 'Row') {
        return $invocant->connection->_recompose_row($invocant, $target);
    }

    croak "Internal error: unsupported $kind instance composition";
}

sub plugin_prefixes {
    my $class       = shift;
    my ($candidate) = @_;
    my $meta        = $class->_candidate_meta($candidate);
    return $meta ? @{$meta->{prefixes}} : ();
}

sub mixin_classes {
    my $class       = shift;
    my ($candidate) = @_;
    my $meta        = $class->_candidate_meta($candidate);
    return $meta ? @{$meta->{mixins}} : ();
}

sub base_class {
    my $class       = shift;
    my ($candidate) = @_;
    my $package     = blessed($candidate) // $candidate;
    my $meta        = $class->_candidate_meta($candidate);
    return $meta ? $meta->{base} : $package;
}

sub kind {
    my $class       = shift;
    my ($candidate) = @_;
    my $package     = blessed($candidate) // $candidate;
    my $meta        = $class->_candidate_meta($candidate);
    return $meta ? $meta->{kind} : $class->_kind_for_class($package);
}

sub explicit_composition {
    my $class       = shift;
    my ($candidate) = @_;
    my $meta        = $class->_candidate_meta($candidate);
    return $meta ? {%{$meta->{compose_input}}} : {};
}

sub does_mixin {
    my $class = shift;
    my ($candidate, $mixin) = @_;
    return 0 unless blessed($candidate);
    return 0 unless defined($mixin) && !ref($mixin);
    my $meta = $CLASS_META{blessed($candidate)} or return 0;
    return scalar(grep { $_ eq $mixin } @{$meta->{mixins}}) ? 1 : 0;
}

sub run_lifecycle {
    my $class = shift;
    my ($object, $event, $previous) = @_;
    croak "Unknown Mixin lifecycle event '$event'"
        unless $event eq 'init' || $event eq 'recompose' || $event eq 'reinit';
    my $meta = $CLASS_META{blessed($object) // ''} or return $object;
    for my $callback (@{$meta->{lifecycle}->{$event}}) {
        $event eq 'init'
            ? $callback->($object)
            : $callback->($object, $previous);
    }
    return $object;
}

sub assert_method_growth {
    my $class = shift;
    my ($base, $method, $description) = @_;
    validate_method_name($method, 'runtime method');

    for my $generated (sort keys %CLASS_META) {
        my $meta = $CLASS_META{$generated};
        next unless $class->_class_is_a($meta->{base}, $base);
        my $provider = $meta->{direct_methods}->{$method} or next;
        croak "Cannot install $description method '$method' on '$base': generated descendant " . "'$generated' already supplies it through $provider";
    }
    return;
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $class = $factory->_generated_class(...)

=item $factory->_install_composition(...)

=item $factory->_install_attributes(...)

=item $factory->_apply_mixins(...)

=item $factory->_install_does(...)

=item $factory->_install_result_constructor_guard(...)

=item $factory->_install_iterator_constructor(...)

=item $factory->_install_metadata_accessors(...)

=item ($attributes, $lifecycle) = $factory->_aggregate_metadata(...)

=item $factory->_validate_mixin_attribute(...)

=item ($base, $spec) = $factory->_flatten_generated_base(...)

=item $composition = $factory->_resolve_composition(...)

=item $key = $factory->_cache_key(...)

=item $records = $factory->_resolve_records(...)

=item $record = $factory->_resolve_mixin(...)

=item $spec = $factory->_parse_spec(...)

=item $prefixes = $factory->_normalize_prefixes(...)

=item $name = $factory->_mixin_name(...)

=item $factory->_validate_base(...)

=item $factory->_validate_kind(...)

=item $kind = $factory->_kind_for_class(...)

=item $bool = $factory->_class_is_a(...)

=item @slots = $factory->_object_hashbase_slots($class)

=item $code = $factory->_find_method(...)

=item $code = $factory->_direct_code(...)

=item $factory->_install_method(...)

=item $code = $factory->_named_code(...)

=item $factory->_assert_unreserved(...)

=item $metadata = $factory->_candidate_meta(...)

Resolve, validate, build, cache, and inspect generated subclasses without
calling overridable object introspection methods.

=back

=cut

sub _generated_class {
    my $self = shift;
    my ($kind, $base, $records, $compose_input) = @_;
    $self->_validate_base($kind, $base);

    my ($attributes, $lifecycle) = $self->_aggregate_metadata($base, $records, $compose_input);
    my $composition = $self->_resolve_composition($compose_input, $records);
    my $key         = $self->_cache_key($kind, $base, $records, $attributes, $composition);
    return $CLASS_FOR_KEY{$key} if $CLASS_FOR_KEY{$key};

    my $digest    = sha256_hex($key);
    my $generated = "DBIx::QuickORM::Plugin::Generated::${kind}::$digest";
    croak "Generated Mixin class digest collision for '$generated'"
        if $KEY_FOR_CLASS{$generated}
        && $KEY_FOR_CLASS{$generated} ne $key;

    {
        no strict 'refs';
        @{"${generated}::ISA"} = ($base);
    }

    my %direct;
    $self->_install_attributes($generated, $attributes, \%direct);
    $self->_install_composition($generated, $composition, \%direct);
    $self->_apply_mixins($generated, $records, \%direct);

    my @mixins = map { $_->{mixin} } @$records;
    $self->_install_does($generated, $base, \@mixins);
    $self->_install_result_constructor_guard($generated, $kind);
    $self->_install_iterator_constructor($generated, $kind, \%direct);

    my $meta = {
        key      => $key,
        kind     => $kind,
        base     => $base,
        prefixes => [map { $_->{prefix} } @$records],
        mixins   => \@mixins,
        records  => [
            map {
                { %$_ }
            } @$records
        ],
        compose_input  => {%$compose_input},
        composition    => $composition,
        attributes     => $attributes,
        lifecycle      => $lifecycle,
        direct_methods => \%direct,
    };
    $CLASS_META{$generated}    = $meta;
    $KEY_FOR_CLASS{$generated} = $key;
    $self->_install_metadata_accessors($generated, $meta);
    return $CLASS_FOR_KEY{$key} = $generated;
}

sub _install_composition {
    my $self = shift;
    my ($generated, $composition, $direct) = @_;
    for my $method (sort keys %$composition) {
        $self->_install_method($generated, $method, $composition->{$method}->{code});
        $direct->{$method} = "explicit composition '$method'";
    }
    return;
}

sub _install_attributes {
    my $self = shift;
    my ($generated, $attributes, $direct) = @_;
    Object::HashBase->do_import($generated, @{$attributes->{specs}});
    if (@{$attributes->{specs}}) {
        for my $name (@{$attributes->{order}}) {
            my $cap = $attributes->{capabilities}->{$name};
            $direct->{$name}       = "Mixin attribute '$name'" if $cap->{reader};
            $direct->{"set_$name"} = "Mixin attribute '$name'" if $cap->{writer};
            $direct->{uc($name)}   = "Mixin attribute '$name'";
        }
    }
    return;
}

sub _apply_mixins {
    my $self = shift;
    my ($generated, $records, $direct) = @_;
    for my $record (@$records) {
        my $mixin  = $record->{mixin};
        my $meta   = DBIx::QuickORM::PluginMixin->_metadata($mixin);
        my %method = map { $_ => 1 } keys %{$meta->{inject}}, keys %{$meta->{override}};
        for my $method (sort keys %method) {
            my $effective = $self->_find_method($generated, $method);
            if (!$effective && $meta->{inject}->{$method}) {
                my $code = $self->_named_code("${generated}::$method", $meta->{inject}->{$method});
                $self->_install_method($generated, $method, $code);
                $direct->{$method} = "Mixin '$mixin' injection";
            }
            elsif ($effective && $meta->{override}->{$method}) {
                my $override = $meta->{override}->{$method};
                my $code     = set_subname(
                    "${generated}::$method" => sub {
                        return $override->($effective, @_);
                    },
                );
                $self->_install_method($generated, $method, $code);
                $direct->{$method} = "Mixin '$mixin' override";
            }
        }
    }
    return;
}

sub _install_does {
    my $self = shift;
    my ($generated, $base, $mixins) = @_;
    my %is_mixin  = map { $_ => 1 } @$mixins;
    my $base_does = $self->_find_method($base, 'DOES');
    my $does      = set_subname(
        "${generated}::DOES" => sub {
            my ($candidate, $check) = @_;
            return 1 if $is_mixin{$check};
            return $base_does
                ? $base_does->($candidate, $check)
                : UNIVERSAL::DOES($candidate, $check);
        },
    );
    $self->_install_method($generated, DOES => $does);
    return;
}

sub _install_result_constructor_guard {
    my $self = shift;
    my ($generated, $kind) = @_;
    return unless $kind eq 'Row' || $kind eq 'JoinRow';

    my $new = set_subname(
        "${generated}::new" => sub {
            croak "Generated $kind classes are constructed by QuickORM result factories, not through new()";
        },
    );
    $self->_install_method($generated, new => $new);
    return;
}

sub _install_iterator_constructor {
    my $self = shift;
    my ($generated, $kind, $direct) = @_;
    return unless $kind eq 'Iterator';

    my $constructor = $self->_find_method($generated, 'from_generator')
        or croak "Iterator Mixin composition base for '$generated' has no from_generator()";
    my $wrapper = set_subname(
        "${generated}::from_generator" => sub {
            my $class  = shift;
            my $object = $constructor->($class, @_);
            croak "Iterator constructor for '$generated' must return an object of that class"
                unless blessed($object) && $object->isa($generated);
            DBIx::QuickORM::Plugin::Factory->run_lifecycle($object, init => undef);
            return $object;
        },
    );
    $self->_install_method($generated, from_generator => $wrapper);
    $direct->{from_generator} = 'generated Iterator lifecycle constructor';
    return;
}

sub _install_metadata_accessors {
    my $self = shift;
    my ($generated, $meta) = @_;
    my %method = (
        QORM_MIXIN_BASE        => sub { $meta->{base} },
        QORM_MIXIN_KIND        => sub { $meta->{kind} },
        QORM_MIXIN_PREFIXES    => sub { @{$meta->{prefixes}} },
        QORM_MIXIN_CLASSES     => sub { @{$meta->{mixins}} },
        QORM_MIXIN_COMPOSITION => sub { +{%{$meta->{compose_input}}} },
    );
    for my $name (keys %method) {
        my $code = set_subname("${generated}::$name" => $method{$name});
        $self->_install_method($generated, $name, $code);
    }
    return;
}

sub _aggregate_metadata {
    my $self = shift;
    my ($base, $records, $compose) = @_;
    my (%capabilities, @order, %provider, %attribute_method, %lifecycle);
    $lifecycle{$_} = [] for qw/init recompose reinit/;

    my %base_slot = map { $_ => 1 } $self->_object_hashbase_slots($base);
    for my $record (@$records) {
        my $mixin = $record->{mixin};
        my $meta  = DBIx::QuickORM::PluginMixin->_metadata($mixin);
        croak "Runtime Mixin '$mixin' did not use DBIx::QuickORM::PluginMixin"
            unless $meta;

        for my $method (keys %{$meta->{inject}}, keys %{$meta->{override}}) {
            $self->_assert_unreserved($method, "Mixin '$mixin'");
        }

        for my $name (@{$meta->{attr_order}}) {
            my $attribute = $meta->{attributes}->{$name};
            $self->_validate_mixin_attribute(
                $base,
                \%base_slot,
                $compose,
                $records,
                $mixin,
                $name,
                $attribute,
                \%attribute_method,
            );

            unless ($capabilities{$name}) {
                push @order => $name;
                $capabilities{$name} = {reader => 0, writer => 0};
                $provider{$name}     = [];
            }
            $capabilities{$name}->{reader} ||= $attribute->{reader};
            $capabilities{$name}->{writer} ||= $attribute->{writer};
            push @{$provider{$name}} => $mixin;
        }

        for my $event (keys %lifecycle) {
            my $callback = $meta->{lifecycle}->{$event} or next;
            push @{$lifecycle{$event}} => $callback;
        }
    }

    my @specs = map {
        my $cap = $capabilities{$_};
              $cap->{reader} && $cap->{writer} ? $_
            : $cap->{reader}                   ? "<$_"
            : ">$_"
    } @order;

    return (
        {
            order        => \@order,
            specs        => \@specs,
            capabilities => \%capabilities,
            providers    => \%provider,
        },
        \%lifecycle,
    );
}

sub _validate_mixin_attribute {
    my $self = shift;
    my ($base, $base_slot, $compose, $records, $mixin, $name, $attribute, $attribute_method) = @_;
    my @methods = (
        uc($name),
        $attribute->{reader} ? ($name)       : (),
        $attribute->{writer} ? ("set_$name") : (),
    );

    croak "Mixin attribute '$name' from '$mixin' collides with application-base attribute '$name'"
        if $base_slot->{$name};
    for my $method (@methods) {
        $self->_assert_unreserved($method, "Mixin attribute '$name' from '$mixin'");
        croak "Mixin attribute '$name' from '$mixin' collides with base method '$method'"
            if $self->_find_method($base, $method);
        croak "Mixin attribute '$name' from '$mixin' collides with explicit composition method '$method'"
            if exists $compose->{$method};
        # Two Mixins declaring one attribute name would silently share a single
        # storage slot, so a prior claim on any generated method is a collision
        # even when both Mixins spell the attribute identically.
        my $prior = $attribute_method->{$method};
        croak "Mixin attribute '$name' from '$mixin' generates method '$method', " . "which collides with Mixin attribute '$prior->{name}' from '$prior->{mixin}'"
            if $prior;
        $attribute_method->{$method} = {
            name  => $name,
            mixin => $mixin,
        };
        for my $other (@$records) {
            my $other_meta = DBIx::QuickORM::PluginMixin->_metadata($other->{mixin});
            next unless $other_meta;
            croak "Mixin attribute '$name' from '$mixin' collides with method declaration '$method' from '$other->{mixin}'"
                if $other_meta->{inject}->{$method}
                || $other_meta->{override}->{$method};
        }
    }
    return;
}

sub _flatten_generated_base {
    my $self = shift;
    my ($kind, $base, $spec) = @_;
    my @plugins = @{$spec->{plugins}};
    my %compose = %{$spec->{compose}};

    while (my $meta = $CLASS_META{$base}) {
        croak "Cannot use generated $meta->{kind} class '$base' as a $kind composition base"
            unless $meta->{kind} eq $kind;
        unshift @plugins => @{$meta->{prefixes}};
        %compose = (%{$meta->{compose_input}}, %compose);
        $base    = $meta->{base};
    }

    return (
        $base,
        {
            plugins => $self->_normalize_prefixes(\@plugins),
            compose => \%compose,
        },
    );
}

sub _resolve_composition {
    my $self = shift;
    my ($input, $records) = @_;
    my %active = map { $_->{mixin} => 1 } @$records;
    my %out;

    for my $method (sort keys %$input) {
        validate_method_name($method, 'composition method');
        $self->_assert_unreserved($method, 'Explicit composition');
        my $value = $input->{$method};
        if (ref($value) eq 'CODE') {
            $out{$method} = {
                code     => $self->_named_code("explicit::$method", $value),
                identity => "C:" . refaddr($value),
            };
            next;
        }

        croak "Composition for '$method' must be a coderef or fully qualified active-Mixin method name"
            if !defined($value)
            || ref($value)
            || $value !~ m{\A(.+)::([A-Za-z_][A-Za-z0-9_]*)\z};
        my ($package, $name) = ($1, $2);
        croak "Composition method '$value' is not defined by an active Mixin"
            unless $active{$package};
        my $code = $self->_direct_code($package, $name)
            or croak "Composition method '$value' is not defined directly by active Mixin '$package'";
        $out{$method} = {
            code     => $code,
            identity => "S:" . length($value) . ":$value:" . refaddr($code),
        };
    }
    return \%out;
}

sub _cache_key {
    my $self = shift;
    my ($kind, $base, $records, $attributes, $composition) = @_;
    my @parts = ($kind, $base);
    push @parts => map { "P:$_->{prefix}:$_->{mixin}" } @$records;
    for my $name (@{$attributes->{order}}) {
        my $cap = $attributes->{capabilities}->{$name};
        push @parts => "A:$name:$cap->{reader}:$cap->{writer}";
    }
    for my $method (sort keys %$composition) {
        push @parts => "C:$method:$composition->{$method}->{identity}";
    }
    for my $record (@$records) {
        my $meta = DBIx::QuickORM::PluginMixin->_metadata($record->{mixin});
        for my $type (qw/inject override/) {
            push @parts => map { "$type:$_:" . refaddr($meta->{$type}->{$_}) } sort keys %{$meta->{$type}};
        }
        for my $event (qw/init recompose reinit/) {
            my $code = $meta->{lifecycle}->{$event} or next;
            push @parts => "L:$event:" . refaddr($code);
        }
    }
    return join "\x1e" => map { length($_) . ":$_" } @parts;
}

sub _resolve_records {
    my $self = shift;
    my ($kind, $prefixes, %params) = @_;
    my (@records, %seen_mixin);
    for my $prefix (@$prefixes) {
        my $record = $self->_resolve_mixin(
            $prefix,
            $kind,
            required => $params{required},
        );
        next unless $record;
        next if $seen_mixin{$record->{mixin}}++;
        push @records => $record;
    }
    return \@records;
}

sub _resolve_mixin {
    my $self = shift;
    my ($prefix, $kind, %params) = @_;
    my $mixin = $self->_mixin_name($prefix, $kind);
    return {prefix => $prefix, mixin => $mixin}
        if DBIx::QuickORM::PluginMixin->_metadata($mixin);

    my $loaded;
    my $error = $MIXIN_LOAD_ERROR{$mixin};
    unless (defined $error) {
        $loaded = load_class($mixin);
        $error  = $@;
    }
    if (!$loaded) {
        my $file = $mixin;
        $file =~ s{::}{/}g;
        $file .= '.pm';
        if ($error =~ m{Can't locate \Q$file\E in \@INC}) {
            $MIXIN_LOAD_ERROR{$mixin} = $error;
            return undef unless $params{required};
        }
        croak "Could not load runtime plugin '$prefix' Mixin '$mixin': $error";
    }
    croak "Runtime plugin '$prefix' class '$mixin' must use DBIx::QuickORM::PluginMixin"
        unless DBIx::QuickORM::PluginMixin->_metadata($mixin);
    return {prefix => $prefix, mixin => $mixin};
}

sub _parse_spec {
    my $self = shift;
    my ($kind, $spec) = @_;
    croak "$kind runtime plugin configuration must be an arrayref"
        unless ref($spec) eq 'ARRAY';
    my @parts   = @$spec;
    my $compose = ref($parts[0]) eq 'HASH' ? shift @parts : {};
    croak "$kind runtime plugin composition must be a leading hashref"
        if grep { ref($_) } @parts;
    return {
        plugins => $self->_normalize_prefixes(\@parts),
        compose => {%$compose},
    };
}

sub _normalize_prefixes {
    my $self = shift;
    my ($specs) = @_;
    croak 'Plugin list must be an arrayref'
        unless ref($specs) eq 'ARRAY';

    my (@out, %seen);
    for my $spec (@$specs) {
        croak 'Runtime plugin specifications must be class-name strings'
            if !defined($spec) || ref($spec) || !length($spec);
        my $input  = $spec;
        my $prefix = $spec;

        if ($prefix =~ s/^\+//) {
            $prefix = "+$prefix"
                unless $prefix =~ s/^DBIx::QuickORM::Plugin:://;
        }
        elsif ($prefix =~ m{\ADBIx::QuickORM::Plugin::}) {
            $prefix =~ s{\ADBIx::QuickORM::Plugin::}{};
        }
        croak "Runtime plugin specification '$input' has no plugin package name"
            if !length($prefix) || $prefix eq '+';
        croak "Runtime plugin specification '$input' must not end in '::'"
            if $prefix =~ m{::\z};
        next if $seen{$prefix}++;
        push @out => $prefix;
    }
    return \@out;
}

sub _mixin_name {
    my $self = shift;
    my ($prefix, $kind) = @_;
    my $class = $prefix;
    $class =~ s/^\+//;
    $class = "DBIx::QuickORM::Plugin::$class"
        unless $prefix =~ m{^\+};
    return "${class}::$kind";
}

sub _validate_base {
    my $self = shift;
    my ($kind, $base) = @_;
    $self->_validate_kind($kind);
    croak "$kind composition base must be a class name"
        if !defined($base) || ref($base) || !length($base);

    my $method = $kind eq 'Iterator' ? 'from_generator' : 'new';
    unless ($CLASS_META{$base}) {
        my $loaded = load_class_for_method($base, $method);
        my $error  = $@;
        croak "Could not load $kind Mixin composition base '$base': $error"
            unless $loaded;
    }

    my $native = $NATIVE{$kind};
    croak "$kind Mixin composition base '$base' must subclass '$native'"
        unless $self->_class_is_a($base, $native);
    return;
}

sub _validate_kind {
    my $self = shift;
    my ($kind) = @_;
    croak "Unknown runtime Mixin kind '$kind'"
        unless defined($kind) && grep { $_ eq $kind } @KINDS;
    return;
}

sub _kind_for_class {
    my $self = shift;
    my ($class) = @_;
    for my $kind (qw/JoinRow Connection Handle Iterator Row/) {
        return $kind if $self->_class_is_a($class, $NATIVE{$kind});
    }
    croak "'$class' is not a supported QuickORM Connection, Handle, Row, Iterator, or JoinRow class";
}

sub _class_is_a {
    my $self = shift;
    my ($class, $parent) = @_;
    return 0 unless defined($class) && !ref($class);
    return scalar(grep { $_ eq $parent } @{mro::get_linear_isa($class)}) ? 1 : 0;
}

sub _object_hashbase_slots {
    my $self = shift;
    my ($class) = @_;
    my (%seen, @slots);
    for my $package (reverse @{mro::get_linear_isa($class)}) {
        my $has_metadata =
               exists($Object::HashBase::VERSION{$package})
            || exists($Object::HashBase::ATTR_LIST{$package})
            || exists($Object::HashBase::ROLE_ATTRS{$package});
        next unless $has_metadata;
        croak "'$package' uses Object::HashBase metadata too old to enumerate attributes"
            if 0.004 > ($Object::HashBase::VERSION{$package} // 0);
        my $own   = $Object::HashBase::ATTR_LIST{$package}  // [];
        my $roles = $Object::HashBase::ROLE_ATTRS{$package} // [];
        push @slots => grep { !$seen{$_}++ } @$roles, @$own;
    }
    return @slots;
}

sub _find_method {
    my $self = shift;
    my ($class, $method) = @_;
    no strict 'refs';
    for my $package (@{mro::get_linear_isa($class)}) {
        my $stash = \%{"${package}::"};
        next unless exists $stash->{$method};
        my $entry = \$stash->{$method};
        my $code =
            ref($entry) eq 'GLOB'
            ? *{$$entry}{CODE}
            : UNIVERSAL::can($package, $method);
        return $code if $code;
    }
    my $universal = \%UNIVERSAL::;
    return undef unless exists $universal->{$method};
    my $entry = \$universal->{$method};
    return ref($entry) eq 'GLOB'
        ? *{$$entry}{CODE}
        : UNIVERSAL::can('UNIVERSAL', $method);
}

sub _direct_code {
    my $self = shift;
    my ($package, $method) = @_;
    no strict 'refs';
    return *{"${package}::$method"}{CODE};
}

sub _install_method {
    my $self = shift;
    my ($package, $method, $code) = @_;
    no strict 'refs';
    no warnings qw/redefine prototype/;
    *{"${package}::$method"} = $code;
    return;
}

sub _named_code {
    my $self = shift;
    my ($name, $code) = @_;
    return named_sub($name, $code);
}

sub _assert_unreserved {
    my $self = shift;
    my ($method, $provider) = @_;
    croak "$provider may not provide reserved structural method '$method'"
        if $RESERVED{$method};
    return;
}

sub _candidate_meta {
    my $self        = shift;
    my ($candidate) = @_;
    my $package     = blessed($candidate) // $candidate;
    return undef unless defined($package) && !ref($package);
    return $CLASS_META{$package};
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
