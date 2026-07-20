package DBIx::QuickORM::Test::RowScopeProbe;
use strict;
use warnings;

use Scalar::Util qw/weaken/;

use Importer Importer => 'import';
our @EXPORT_OK = qw/scope_summary weak_state/;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Test::RowScopeProbe - Read-only RowScope test observations.

=head1 DESCRIPTION

Provides narrow, private observations for retention tests. It cannot create or
change state.

=head1 SYNOPSIS

    my $summary = scope_summary($scope);
    my $weak    = weak_state($scope, $row);

=head1 EXPORTS

=over 4

=item $summary = scope_summary($scope)

Returns a by-value scope summary.

=cut

sub scope_summary {
    my ($scope) = @_;
    return $scope->_diagnostic_summary;
}

=pod

=item $weak_ref = weak_state($scope, $row)

Returns a scalarref containing the current RowState as a weak reference.

=back

=cut

sub weak_state {
    my ($scope, $row) = @_;
    my $state = $scope->_diagnostic_state($row);
    weaken($state) if $state;
    return \$state;
}

1;

__END__

=head1 SOURCE

This module is part of the DBIx::QuickORM test suite.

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
