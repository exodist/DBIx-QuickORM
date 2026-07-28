package DBIx::QuickORM::PluginMixin;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/named_sub validate_method_name/;

my %MIXIN;
my %HELPER = map { $_ => 1 } qw{
    inject
    override
    init
    recompose
    reinit
    mixin_metadata
    does_mixin
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::PluginMixin - Declare runtime QuickORM Mixin behavior.

=head1 DESCRIPTION

This module records the small set of declarations used when QuickORM builds a
runtime subclass. Mixins are not roles: only declared attributes, injections,
overrides, and lifecycle callbacks are copied into generated classes.

=head1 SYNOPSIS

    package DBIx::QuickORM::Plugin::Audit::Handle;

    use DBIx::QuickORM::PluginMixin qw{
        <actor
        context
    };

    inject audit_label => sub {
        my $self = shift;
        return $self->actor;
    };

    override one => sub {
        my $orig = shift;
        my $self = shift;
        return $orig->($self, @_);
    };

    init sub {
        my $self = shift;
        $self->set_context({});
    };

=head1 ATTRIBUTES

Import arguments declare Object::HashBase attributes on generated subclasses.
C<E<lt>name> supplies a reader, C<E<gt>name> supplies a writer, and C<name>
supplies both.

=head1 EXPORTS

=over 4

=item inject

=item override

Declare a method used when the target method is respectively absent or
present. A declaration accepts one name and coderef, or names of subs defined
directly in the Mixin package.

=item init

=item recompose

=item reinit

Declare callbacks for fresh construction, instance C<P()> composition, and
same-class successor construction.

=item mixin_metadata

Return the declaring Mixin's metadata. This is primarily an inspection aid.

=item does_mixin

Return true only when a blessed generated QuickORM object includes the named
Mixin.

=back

=cut

sub import {
    my $class  = shift;
    my @attrs  = @_;
    my $caller = caller;

    croak "'$caller' already imported DBIx::QuickORM::PluginMixin"
        if $MIXIN{$caller};

    $MIXIN{$caller} = {
        attributes => {},
        attr_order => [],
        inject     => {},
        override   => {},
        lifecycle  => {
            init      => undef,
            recompose => undef,
            reinit    => undef,
        },
    };

    $class->_declare_attributes($caller, @attrs);
    $class->_install_helpers($caller);
    return;
}

sub does_mixin {
    my ($candidate, $mixin) = @_;
    return 0 unless blessed($candidate);
    require DBIx::QuickORM::Plugin::Factory;
    return DBIx::QuickORM::Plugin::Factory->does_mixin($candidate, $mixin);
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $metadata = DBIx::QuickORM::PluginMixin->_metadata($package)

=item $metadata = DBIx::QuickORM::PluginMixin->_metadata_copy($package)

=item DBIx::QuickORM::PluginMixin->_declare_attributes(...)

=item DBIx::QuickORM::PluginMixin->_declare_methods(...)

=item DBIx::QuickORM::PluginMixin->_declare_lifecycle(...)

=item DBIx::QuickORM::PluginMixin->_install_helpers(...)

=item $code = DBIx::QuickORM::PluginMixin->_direct_code(...)

Maintain and validate immutable Mixin declarations.

=back

=cut

sub _metadata {
    my $class = shift;
    my ($package) = @_;
    return $MIXIN{$package};
}

sub _declare_attributes {
    my $class = shift;
    my ($package, @specs) = @_;

    for my $spec (@specs) {
        croak "Invalid Mixin attribute specification"
            if !defined($spec)
            || ref($spec)
            || $spec !~ m{\A([<>]?)([A-Za-z_][A-Za-z0-9_]*)\z};
        my ($mode, $name) = ($1, $2);
        croak "Mixin attribute '$name' conflicts with a declaration helper"
            if $HELPER{$name} || $HELPER{"set_$name"};
        croak "Mixin attribute '$name' is declared more than once in '$package'"
            if $MIXIN{$package}->{attributes}->{$name};

        $MIXIN{$package}->{attributes}->{$name} = {
            reader => $mode eq '>' ? 0 : 1,
            writer => $mode eq '<' ? 0 : 1,
        };
        push @{$MIXIN{$package}->{attr_order}} => $name;
    }
    return;
}

sub _declare_methods {
    my $class = shift;
    my ($package, $type, @args) = @_;
    croak "$type() requires a method name or names"
        unless @args;

    my @declarations;
    if (@args == 2 && ref($args[1]) eq 'CODE') {
        push @declarations => [$args[0], $args[1]];
    }
    else {
        croak "$type() accepts either one name and coderef or a list of sub names"
            if grep { ref($_) } @args;
        push @declarations => map { [$_, $class->_direct_code($package, $_, "$type()")] } @args;
    }

    for my $declaration (@declarations) {
        my ($method, $code) = @$declaration;
        validate_method_name($method, "$type method");
        croak "$type() for '$method' was already declared in '$package'"
            if $MIXIN{$package}->{$type}->{$method};

        $code = named_sub("${package}::$method" => $code);
        $MIXIN{$package}->{$type}->{$method} = $code;
    }
    return;
}

sub _declare_lifecycle {
    my $class = shift;
    my ($package, $type, @args) = @_;
    croak "$type() requires exactly one coderef or sub name"
        unless @args == 1;
    croak "$type() was already declared in '$package'"
        if $MIXIN{$package}->{lifecycle}->{$type};

    my $value = $args[0];
    my $code =
          ref($value) eq 'CODE' ? $value
        : !ref($value)          ? $class->_direct_code($package, $value, "$type()")
        :                         croak "$type() requires a coderef or sub name";

    $code = named_sub("${package}::__QORM_${type}" => $code);
    $MIXIN{$package}->{lifecycle}->{$type} = $code;
    return;
}

sub _install_helpers {
    my $class = shift;
    my ($package) = @_;

    my %helpers = (
        inject         => sub { $class->_declare_methods($package, inject   => @_) },
        override       => sub { $class->_declare_methods($package, override => @_) },
        init           => sub { $class->_declare_lifecycle($package, init      => @_) },
        recompose      => sub { $class->_declare_lifecycle($package, recompose => @_) },
        reinit         => sub { $class->_declare_lifecycle($package, reinit    => @_) },
        mixin_metadata => sub { $class->_metadata_copy($package) },
        does_mixin     => \&does_mixin,
    );

    no strict 'refs';
    for my $name (keys %helpers) {
        croak "Cannot install Mixin helper '$name' into '$package'; that name is already defined"
            if defined &{"${package}::$name"};
        *{"${package}::$name"} = named_sub("${package}::$name" => $helpers{$name});
    }
    return;
}

sub _metadata_copy {
    my $class     = shift;
    my ($package) = @_;
    my $meta      = $class->_metadata($package) or return undef;
    return {
        attributes => {map { $_ => {%{$meta->{attributes}->{$_}}} } keys %{$meta->{attributes}}},
        attr_order => [@{$meta->{attr_order}}],
        inject     => {%{$meta->{inject}}},
        override   => {%{$meta->{override}}},
        lifecycle  => {%{$meta->{lifecycle}}},
    };
}

sub _direct_code {
    my $class = shift;
    my ($package, $name, $label) = @_;
    validate_method_name($name, "$label sub");

    no strict 'refs';
    my $code = *{"${package}::$name"}{CODE};
    croak "$label names undefined sub '$package\::$name'"
        unless $code;
    croak "$label may not use imported declaration helper '$name'"
        if $HELPER{$name};
    return $code;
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
