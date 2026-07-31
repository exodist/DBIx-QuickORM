package DBIx::QuickORM::Test::SQLite;
use strict;
use warnings;

use Carp qw/croak/;
use Importer Importer => 'import';
use Test2::V0 ();

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Test::SQLite - Direct SQLite test database helpers

=head1 DESCRIPTION

Provides the common direct-SQLite setup used by tests which need one small,
private database without a multi-flavor C<DBIx::QuickDB> matrix.

=head1 SYNOPSIS

    use lib 't/lib';
    use DBIx::QuickORM::Test::SQLite;

    my $dsn = make_sqlite_db(example => sub {
        my ($dbh) = @_;
        $dbh->do('CREATE TABLE example (id INTEGER PRIMARY KEY)');
    });

    my $dbh = sqlite_dbh($dsn);

=cut

BEGIN {
    my $have_sqlite = eval { require DBD::SQLite; 1 };
    Test2::V0::skip_all('DBD::SQLite is required for this test') unless $have_sqlite;
}

our @EXPORT = qw{
    make_sqlite_db
    sqlite_dbh
};

my @TEMP_FILES;

=pod

=head1 EXPORTS

=head2 sqlite_dbh($dsn)

Connect to a test SQLite DSN with exceptions enabled and driver diagnostics
disabled.

=cut

sub sqlite_dbh {
    my ($dsn) = @_;
    croak 'A SQLite DSN is required' unless defined($dsn) && length($dsn);

    require DBI;
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    die "Could not connect to temporary SQLite database '$dsn'" unless $dbh;
    return $dbh;
}

=pod

=head2 make_sqlite_db($basename, $setup_cb)

Create a temporary file-backed SQLite database, invoke C<$setup_cb> with its
connected DBI handle, disconnect it, and return the DSN. The temporary file
remains alive for the test process and is removed at process exit.

=cut

sub make_sqlite_db {
    my ($basename, $setup_cb) = @_;
    croak 'A temporary SQLite basename is required'
        unless defined($basename) && $basename =~ m/^[-A-Za-z0-9_.]+$/;
    croak 'A SQLite setup callback is required' unless ref($setup_cb) eq 'CODE';

    require File::Temp;
    my $file = File::Temp->new(
        TEMPLATE => "$basename-XXXXXX",
        SUFFIX   => '.sqlite',
        TMPDIR   => 1,
        UNLINK   => 1,
    );
    my $filename = $file->filename;
    close($file) or die "Could not close temporary SQLite file '$filename': $!";
    push @TEMP_FILES => $file;

    my $dsn = "dbi:SQLite:dbname=$filename";
    my $dbh = sqlite_dbh($dsn);
    $setup_cb->($dbh);
    $dbh->disconnect or die "Could not disconnect temporary SQLite database '$filename'";

    return $dsn;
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

This program is free software; you can redistribute it and/or modify it under
the same terms as Perl itself.

See L<https://dev.perl.org/licenses/>

=cut
