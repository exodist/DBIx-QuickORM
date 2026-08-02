package DBIx::QuickORM::Util::Mask;
use strict;
use warnings;

our $VERSION = '0.000029';

use Scalar::Util qw/blessed/;
use Sub::Util qw/set_subname/;
use Carp qw/croak/;
$Carp::Internal{(__PACKAGE__)}++;

use constant STR          => 0;
use constant GEN          => 1;
use constant INFLATED_REF => 2;
use constant CLASS        => 3;

use overload(
    fallback => 1,
    '""'     => sub { no overloading; $_[0]->[STR] },    # never inflates - always the display string
    '0+'     => sub { 0 + $_[0]->qorm_unmask },
    '<=>'    => sub {
        my ($self, $other, $swap) = @_;
        $other = $other->qorm_unmask if blessed($other) && $other->isa(__PACKAGE__);
        my $value = $self->qorm_unmask;
        return $swap ? $other <=> $value : $value <=> $other;
    },
    'bool' => sub { 1 },                                 # a mask is always a defined wrapper
    '%{}'  => sub { $_[0]->qorm_unmask },                # hash deref delegates to the wrapped object
    '@{}'  => sub {
        shift;
        croak "Cannot dereference a masked value as an array; call qorm_unmask to get the wrapped object first";
    },
);

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Util::Mask - Lazily-built wrapper that hides a heavy object
from dumps and stack traces while delegating to it.

=head1 DESCRIPTION

Wraps an object so it does not bloat L<Data::Dumper> output or L<Carp> stack
traces (a single masked L<DateTime>, for example, would otherwise dump
hundreds of lines), while still behaving like the object for method calls.

The wrapped object is built lazily: the generator is not run until the value
is actually used (a method call, numification, etc.). Stringification is the
exception - it returns a fixed display string and never triggers the
generator, so printing a value is always cheap.

The real object lives inside the generator closure, never in a visible slot,
so it stays hidden from dumps even after it has been built.

Hash dereference delegates to the wrapped object. Array dereference croaks
instead of exposing the Mask's private array slots; call C<qorm_unmask> first
when the wrapped object itself is an array reference.

An optional C<class> names the exact class the generator will return. When it
is given and that class is loaded, C<isa> is answered from the class alone -
true or false - so a type check never forces a build. Declare it only when the
generator's return class is known exactly; without it (or before the class is
loaded) C<isa> falls back to building and asking the object.

=head1 SYNOPSIS

    use DBIx::QuickORM::Util::Mask;

    my $mask = DBIx::QuickORM::Util::Mask->new(
        string     => "2026-05-24 12:00:00",   # what it stringifies to
        generator  => sub { expensive_parse(...) },
        class      => 'DateTime',              # optional, what the generator returns
        mask_class => 'My::Subclass',          # optional, defaults to this class
    );

    print "$mask";        # the display string, nothing is built
    $mask->isa('DateTime');  # true, still nothing is built
    $mask->some_method;   # builds the object (once) and delegates

=cut

sub new {
    my $class  = shift;
    my %params = @_;

    my $raw = $params{generator} or croak "'generator' is required";
    croak "'generator' must be a coderef" unless ref($raw) eq 'CODE';
    croak "'string' is required"          unless defined $params{string};

    my $mask_class = $params{mask_class} // $class;

    croak "'class' must be a class name" if defined($params{class}) && ref($params{class});

    # Memoize inside the closure so the built object never lives in a visible
    # slot (keeps it out of dumps even after inflation). INFLATED_REF points at
    # the same lexical flag so callers can peek without forcing a build.
    my $built = 0;
    my $obj;
    my $gen = sub {
        $built ||= do { $obj = $raw->(); 1 };
        $obj;
    };

    return bless(["$params{string}", $gen, \$built, $params{class}], $mask_class);
}

=pod

=head1 PUBLIC METHODS

=over 4

=item $obj = $mask->qorm_unmask

The wrapped object, building it on first use.

=item $string = $mask->qorm_mask_string

The display string, never building anything.

=item $bool = $mask->qorm_mask_inflated

True once the wrapped object has been built.

=item $class = $mask->qorm_mask_class

The declared class of the wrapped object, or undef when none was declared.

=item $bool = $mask->isa($class)

=item $sub = $mask->can($method)

Report the mask's own class and methods first, then the wrapped object's.
C<can> returns a delegating coderef for a method only the wrapped object has.
The internal C<CARP_TRACE> probe is never delegated because Carp performs that
probe while constructing an exception; inflating there would expose or build
the value merely because another operation failed.

=back

=cut

sub qorm_unmask        { no overloading; $_[0]->[GEN]->() }
sub qorm_mask_string   { no overloading; $_[0]->[STR] }
sub qorm_mask_inflated { no overloading; ${$_[0]->[INFLATED_REF]} ? 1 : 0 }
sub qorm_mask_class    { no overloading; $_[0]->[CLASS] }

sub isa {
    my $self = shift;

    return 1 if $self->UNIVERSAL::isa(@_);
    return 0 unless blessed($self);

    # A declared wrapped class answers either way without running the
    # generator; that is the whole point of declaring it. Perl answers false
    # for every question about a class whose package does not exist yet,
    # including its own name, so an unloaded declared class cannot answer and
    # the build path takes over.
    my $class;
    {
        no overloading;
        $class = $self->[CLASS];
    }
    if ($class) {
        return $class->isa(@_) ? 1 : 0 if $class->isa($class);
    }

    my $obj = $self->qorm_unmask // return 0;
    return $obj->isa(@_);
}

sub can {
    my $self = shift;

    if (my $sub = $self->UNIVERSAL::can(@_)) { return $sub }
    return undef unless blessed($self);

    my ($meth) = @_;
    return undef if defined($meth) && $meth eq 'CARP_TRACE';

    my $obj = $self->qorm_unmask // return undef;
    return undef unless $obj->can($meth);

    return set_subname($meth => sub { my $s = shift; $s->qorm_unmask->$meth(@_) });
}

our $AUTOLOAD;

sub AUTOLOAD {
    my $self = shift;

    (my $meth = $AUTOLOAD) =~ s/.*:://;
    return if $meth eq 'DESTROY';

    my $class = blessed($self) // $self;
    croak qq{Can't locate object method "$meth" via package "$class"}
        unless blessed($self);

    my $obj = $self->qorm_unmask;
    my $sub = $obj->can($meth)
        or croak qq{Can't locate object method "$meth" via package "$class"};

    unshift @_ => $obj;
    goto &$sub;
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
