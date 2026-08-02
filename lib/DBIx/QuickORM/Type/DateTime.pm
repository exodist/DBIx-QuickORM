package DBIx::QuickORM::Type::DateTime;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Scalar::Util qw/blessed/;
use DBIx::QuickORM::Util qw/parse_conflate_args load_class/;

use parent 'DBIx::QuickORM::Util::Mask';

use Role::Tiny::With qw/with/;
with 'DBIx::QuickORM::Role::Type';

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Type::DateTime - Lazy DateTime inflate/deflate type.

=head1 DESCRIPTION

A L<DBIx::QuickORM::Role::Type> implementation for date/time columns. The
inflated value is a L<DBIx::QuickORM::Util::Mask> wrapping a L<DateTime>:
the DateTime is B<not> built until the value is actually used (a method call,
etc.), so reading and re-storing a column you never inspect costs nothing.

Stringification always returns the original database string - it never builds
the DateTime - so printing a value is cheap and predictable.

The affinity is C<string>, and parsing/formatting comes from the dialect's
C<datetime_formatter>. The concrete SQL declaration selects the formatter
operation: C<date> uses the date operations, C<time> uses the time operations,
explicitly typed C<timetz> uses offset-aware timetz operations when available,
C<year> is handled directly, and all other types use the full datetime
operations. Missing subtype-specific formatter operations fall back to the
ordinary time operations or strict ISO forms as applicable.

A time value models a clock time from C<00:00:00> through C<23:59:59>, with an
optional fractional second. MySQL also permits negative and beyond-24-hour
C<TIME> durations; those cannot be represented by this type and croak when the
DateTime is first built by actual use. Leave a duration column untyped or
provide a custom duration type.

For row assignment, C<qorm_value_type> classifies an unblessed scalar as raw;
blessed DateTime and mask values are recognized as inflated by the row layer.

=cut

sub qorm_affinity { 'string' }

sub qorm_value_type {
    my $class  = shift;
    my $params = parse_conflate_args(class => $class, @_);
    return 'raw' unless ref($params->{value});
    return undef;
}

sub qorm_inflate {
    my $params = parse_conflate_args(@_);
    my $val    = $params->{value};
    return undef unless defined $val;

    my $class = $params->{class} // __PACKAGE__;

    # Already a lazy mask - leave it alone.
    return $val if blessed($val) && $val->isa('DBIx::QuickORM::Util::Mask');

    my $dialect = $params->{dialect} or croak "The DateTime type requires a dialect to inflate";
    my $fmt     = $class->_formatter($dialect);
    my $subtype = $class->_subtype($params->{sql_type});

    my ($string, $generator, $wrapped_class);
    if (blessed($val) && $val->isa('DateTime')) {
        my $dt = $val;
        $string        = $class->_format_dt($fmt, $subtype, $dt);
        $generator     = sub { $dt };
        $wrapped_class = ref($dt);
    }
    else {
        my $raw = "$val";
        $string    = $raw;
        $generator = sub { $class->_parse_dt($fmt, $subtype, $raw) };
    }

    return DBIx::QuickORM::Util::Mask->new(
        string     => $string,
        generator  => $generator,
        class      => $wrapped_class,
        mask_class => $class,
    );
}

sub qorm_deflate {
    my $params = parse_conflate_args(@_);
    my $val    = $params->{value};
    my $class  = $params->{class} // __PACKAGE__;
    return undef unless defined $val;

    # A mask we never built -> its stored db string, no parse needed.
    if (blessed($val) && $val->isa('DBIx::QuickORM::Util::Mask')) {
        return $val->qorm_mask_string unless $val->qorm_mask_inflated;
        $val = $val->qorm_unmask;
    }

    # A plain string is already in database form.
    return "$val" unless blessed($val);

    # A real DateTime object -> format it for the database.
    my $dialect = $params->{dialect} or croak "The DateTime type requires a dialect to deflate a DateTime object";
    my $subtype = $class->_subtype($params->{sql_type});
    return $class->_format_dt($class->_formatter($dialect), $subtype, $val);
}

sub qorm_compare {
    my $class = shift;
    my ($a, $b) = @_;
    # Equality contract: true when the two values are the same.
    return $class->_compare_key($a) eq $class->_compare_key($b);
}

sub qorm_register_type {
    my $self = shift;
    my ($types, $affinities) = @_;

    my $class = ref($self) || $self;

    $types->{$_} //= $class for qw/datetime timestamp timestamptz date time year/;

    # Match on the column's SQL type (not its name), so variants like
    # "timestamp without time zone" or "timestamp(6)" are picked up too.
    push @{$affinities->{string}} => sub {
        my %params = @_;
        my $type   = $params{type};
        $type = $$type if ref($type) eq 'SCALAR';
        return undef unless defined $type;
        return $class if $type =~ m/\b(?:datetime|timestamptz|timestamp|date|time|year)\b/i;
        return undef;
    };
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $key = $type->_compare_key($value)

Return the database string used for dialect-free equality comparisons.

=item $formatter = $type->_formatter($dialect)

Load and return the dialect's configured DateTime formatter.

=item $subtype = $type->_subtype($sql_type)

Classify a concrete SQL declaration as date, time, timetz, year, or datetime.

=item $string = $type->_format_dt($formatter, $subtype, $datetime)

Format a DateTime value according to its concrete SQL subtype.

=item $datetime = $type->_parse_dt($formatter, $subtype, $string)

Parse a stored value according to its concrete SQL subtype.

=item $datetime = $type->_parse_year($string)

Parse a YEAR value without a dialect formatter.

=item $datetime = $type->_parse_iso_date($string)

Parse a strict ISO date when the dialect formatter has no date operation.

=item $datetime = $type->_parse_iso_time($string)

Parse a strict clock time when the dialect formatter has no time operation.

=back

=cut

# A dialect-free comparison key: a never-built mask uses its stored db string,
# anything else is stringified.
sub _compare_key {
    my $class = shift;
    my ($val) = @_;
    return '' unless defined $val;
    return $val->qorm_mask_string if blessed($val) && $val->isa('DBIx::QuickORM::Util::Mask');
    return "$val";
}

sub _formatter {
    my $class     = shift;
    my ($dialect) = @_;
    my $fmt       = $dialect->datetime_formatter;
    load_class($fmt) or croak "Could not load datetime formatter '$fmt': $@";
    return $fmt;
}

sub _subtype {
    my $class = shift;
    my ($sql_type) = @_;
    return 'datetime' unless defined $sql_type;

    my $subtype = lc($sql_type);
    $subtype =~ s/^\s+//;
    $subtype =~ s/\s+$//;

    return 'date'   if $subtype =~ m/^date\b/;
    return 'year'   if $subtype =~ m/^year\b/;
    return 'timetz' if $subtype =~ m/^timetz\b/;
    return 'time'   if $subtype =~ m/^time\b/;
    return 'datetime';
}

sub _format_dt {
    my $class = shift;
    my ($fmt, $subtype, $dt) = @_;

    return $dt->year if $subtype eq 'year';

    if ($subtype eq 'date') {
        return $fmt->format_date($dt) if $fmt->can('format_date');
        return $dt->ymd('-');
    }

    if ($subtype eq 'timetz') {
        return $fmt->format_timetz($dt)
            if $fmt->can('format_timetz') && $fmt->can('parse_timetz');
        $subtype = 'time';
    }

    if ($subtype eq 'time') {
        return $fmt->format_time($dt) if $fmt->can('format_time');

        my $hms = $dt->hms(':');
        my $ns  = $dt->nanosecond;
        return $hms unless $ns;

        (my $fraction = sprintf('%09d', $ns)) =~ s/0+$//;
        return "$hms.$fraction";
    }

    return $fmt->format_datetime($dt);
}

sub _parse_dt {
    my $class = shift;
    my ($fmt, $subtype, $raw) = @_;

    return $class->_parse_year($raw) if $subtype eq 'year';

    if ($subtype eq 'date') {
        return $fmt->parse_date($raw) if $fmt->can('parse_date');
        return $class->_parse_iso_date($raw);
    }

    if ($subtype eq 'timetz') {
        return $fmt->parse_timetz($raw)
            if $fmt->can('format_timetz') && $fmt->can('parse_timetz');
        $subtype = 'time';
    }

    if ($subtype eq 'time') {
        return $fmt->parse_time($raw) if $fmt->can('parse_time');
        return $class->_parse_iso_time($raw);
    }

    return $fmt->parse_datetime($raw);
}

sub _parse_year {
    my $class = shift;
    my ($raw) = @_;
    croak "'$raw' is not a valid YEAR value" unless $raw =~ m/^\s*(\d{1,4})\s*$/;

    require DateTime;
    return DateTime->new(year => $1 + 0);
}

sub _parse_iso_date {
    my $class = shift;
    my ($raw) = @_;
    croak "'$raw' is not a valid ISO date (YYYY-MM-DD)"
        unless $raw =~ m/^\s*(\d{4})-(\d{2})-(\d{2})\s*$/;

    require DateTime;
    return DateTime->new(year => $1 + 0, month => $2 + 0, day => $3 + 0);
}

sub _parse_iso_time {
    my $class = shift;
    my ($raw) = @_;

    my ($hour, $minute, $second, $fraction) = $raw =~ m/^\s*(\d{2}):(\d{2}):(\d{2})(?:\.(\d+))?\s*$/
        or croak "'$raw' is not a valid clock time (HH:MM:SS); negative or beyond-24-hour TIME durations are not supported by the DateTime type -- leave the column untyped or use a custom duration type";

    croak "'$raw' is not a valid clock time (hours 00-23, minutes/seconds 00-59); beyond-24-hour TIME durations are not supported by the DateTime type -- leave the column untyped or use a custom duration type"
        if $hour > 23 || $minute > 59 || $second > 59;

    my $nanosecond =
        defined($fraction) && length($fraction)
        ? 0 + substr($fraction . ('0' x 9), 0, 9)
        : 0;

    require DateTime;
    return DateTime->new(
        year       => 1,
        hour       => $hour + 0,
        minute     => $minute + 0,
        second     => $second + 0,
        nanosecond => $nanosecond,
    );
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
