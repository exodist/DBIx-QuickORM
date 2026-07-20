package DBIx::QuickORM::Util::DBError;
use strict;
use warnings;

our $VERSION = '0.000029';

use Importer Importer => 'import';

our @EXPORT_OK = qw{
    db_error_category
    db_error_category_from_message
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Util::DBError - Pure database-error classification helpers.

=head1 DESCRIPTION

Classifies captured SQLSTATE values, native driver codes, and narrowly scoped
database messages. The helpers use only scalar input and do not load database
drivers or issue SQL.

=head1 SYNOPSIS

    use DBIx::QuickORM::Util::DBError qw/db_error_category/;

    my $category = db_error_category(
        'SQLite',
        dberr  => 2067,
        message => 'UNIQUE constraint failed: users.email',
    );

=head1 EXPORTS

=over 4

=item $category = db_error_category($dialect_name, %metadata)

Classify captured C<sqlstate>, C<dberr>, and C<message> values. SQLite and the
MySQL family prefer their native code; other dialects prefer SQLSTATE. Returns
C<unknown> when no supported category matches.

=item $category = db_error_category_from_message($dialect_name, $message)

Classify a plain driver message from a known database-operation boundary.
Messages from arbitrary application code must not be passed to this helper.

=back

=cut

my %SQLSTATE_CATEGORY = (
    '23502' => 'not_null_violation',
    '23503' => 'foreign_key_violation',
    '23505' => 'unique_violation',
    '23514' => 'check_violation',
    '40001' => 'serialization_failure',
    '40P01' => 'deadlock',
    '55P03' => 'lock_timeout',
);

my %NATIVE_CATEGORY = (
    SQLite => {
        5    => 'lock_timeout',
        6    => 'lock_timeout',
        261  => 'lock_timeout',
        262  => 'lock_timeout',
        275  => 'check_violation',
        517  => 'lock_timeout',
        518  => 'lock_timeout',
        773  => 'lock_timeout',
        787  => 'foreign_key_violation',
        1299 => 'not_null_violation',
        1555 => 'unique_violation',
        2067 => 'unique_violation',
        2579 => 'unique_violation',
    },
    MySQL => {
        1022 => 'unique_violation',
        1048 => 'not_null_violation',
        1053 => 'connection_lost',
        1062 => 'unique_violation',
        1169 => 'unique_violation',
        1205 => 'lock_timeout',
        1213 => 'deadlock',
        1216 => 'foreign_key_violation',
        1217 => 'foreign_key_violation',
        1364 => 'not_null_violation',
        1451 => 'foreign_key_violation',
        1452 => 'foreign_key_violation',
        1586 => 'unique_violation',
        1927 => 'connection_lost',
        2002 => 'connection_lost',
        2003 => 'connection_lost',
        2006 => 'connection_lost',
        2013 => 'connection_lost',
        3819 => 'check_violation',
        4025 => 'check_violation',
    },
);

my %DIALECT_MESSAGES = (
    SQLite => [
        [qr/UNIQUE constraint failed/i                         => 'unique_violation'],
        [qr/PRIMARY KEY (?:constraint failed|must be unique)/i => 'unique_violation'],
        [qr/FOREIGN KEY constraint failed/i                    => 'foreign_key_violation'],
        [qr/NOT NULL constraint failed/i                       => 'not_null_violation'],
        [qr/CHECK constraint failed/i                          => 'check_violation'],
        [qr/database (?:is|table is) locked/i                  => 'lock_timeout'],
    ],
    MySQL => [
        [qr/Deadlock found/i                                                  => 'deadlock'],
        [qr/Lock wait timeout exceeded/i                                      => 'lock_timeout'],
        [qr/Duplicate entry/i                                                 => 'unique_violation'],
        [qr/foreign key constraint fails|Cannot (?:add|delete).*foreign key/i => 'foreign_key_violation'],
        [qr/cannot be null/i                                                  => 'not_null_violation'],
        [qr/Check constraint .* is violated|CONSTRAINT .* failed/i            => 'check_violation'],
        [qr/server has gone away|Lost connection/i                            => 'connection_lost'],
    ],
);

my @COMMON_MESSAGES = (
    [qr/\bdeadlock\b/i                                                                                                                               => 'deadlock'],
    [qr/could not serialize|serialization failure|restart transaction due to conflict/i                                                              => 'serialization_failure'],
    [qr/lock wait timeout|lock timeout|could not obtain lock|database (?:is|table is) locked/i                                                       => 'lock_timeout'],
    [qr/server has gone away|lost connection|connection (?:reset|closed|timed out)|broken pipe|server closed the connection|terminating connection/i => 'connection_lost'],
    [qr/unique constraint|duplicate (?:key|entry)|must be unique|not unique|violates (?:primary key|unique) constraint/i                             => 'unique_violation'],
    [qr/foreign key constraint|violates foreign key/i                                                                                                => 'foreign_key_violation'],
    [qr/not.?null constraint|null value in column|cannot be null|may not be null|violates not-null/i                                                 => 'not_null_violation'],
    [qr/check constraint|violates check/i                                                                                                            => 'check_violation'],
);

sub db_error_category {
    my ($dialect, %metadata) = @_;

    my $family = _dialect_family($dialect);
    my $map    = defined($dialect) ? $NATIVE_CATEGORY{$dialect} : undef;
    $map //= $NATIVE_CATEGORY{$family};
    if ($map) {
        my $dberr = $metadata{dberr};
        if (defined($dberr) && length($dberr)) {
            my $category = $map->{$dberr};
            return $category if $category;
        }
    }

    my $sqlstate = $metadata{sqlstate};
    if (defined($sqlstate) && length($sqlstate)) {
        return 'connection_lost' if $sqlstate =~ m{\A08};
        my $category = $SQLSTATE_CATEGORY{uc($sqlstate)};
        return $category if $category;
    }

    return db_error_category_from_message($dialect, $metadata{message});
}

sub db_error_category_from_message {
    my ($dialect, $message) = @_;

    return 'unknown' unless defined($message) && length($message);

    my $family           = _dialect_family($dialect);
    my $dialect_patterns = defined($dialect) ? $DIALECT_MESSAGES{$dialect} : undef;
    $dialect_patterns //= $DIALECT_MESSAGES{$family};
    my @patterns = (
        @{$dialect_patterns // []},
        @COMMON_MESSAGES,
    );

    for my $pair (@patterns) {
        return $pair->[1] if $message =~ $pair->[0];
    }

    return 'unknown';
}

=pod

=head1 PRIVATE METHODS

=over 4

=item $family = _dialect_family($dialect_name)

Return the leading dialect family so vendor subclasses share classification
tables with their parent dialect.

=back

=cut

sub _dialect_family {
    my ($dialect) = @_;
    return '' unless defined $dialect;
    $dialect =~ s{::.*\z}{};
    return $dialect;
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
