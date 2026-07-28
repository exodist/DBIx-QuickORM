package DBIx::QuickORM::Util::Hooks;
use strict;
use warnings;

our $VERSION = '0.000029';

use Carp qw/croak/;
use Sub::Util qw/subname/;
use Importer Importer => 'import';
use DBIx::QuickORM::Util qw/screen_dbi_result stringify_safely warn_safely/;

our @EXPORT_OK = qw{
    normalize_hook_list
    run_connect_hooks
    run_disconnect_hooks
    run_query_hooks
};

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::Util::Hooks - Ordered lifecycle and query hook utilities.

=head1 DESCRIPTION

Normalizes the three small QuickORM hook lists and invokes them with consistent
ordering, diagnostics, and failure policy. This is intentionally not a general
event system.

=head1 SYNOPSIS

    my $hooks = normalize_hook_list(on_query => $callback);
    run_query_hooks($hooks, $event);

=head1 EXPORTS

=over 4

=item $hooks = normalize_hook_list($name, $input, allow_sql => $bool)

Return a fresh arrayref after validating one hook entry or an arrayref of
entries. SQL strings are accepted only when C<allow_sql> is true.

=item run_connect_hooks($hooks, $dbh, $context)

Run ordered connect hooks. SQL entries use C<< $dbh->do >>. A failure croaks
with its list position and entry provenance.

=item run_disconnect_hooks($hooks, $dbh, $context)

Run every ordered disconnect hook, warning and continuing after failures.

=item run_query_hooks($hooks, $event)

Run every ordered query coderef, warning and continuing after failures.

=back

=cut

sub normalize_hook_list {
    my ($name, $input, %params) = @_;
    croak 'normalize_hook_list() requires a hook name'
        unless defined($name) && !ref($name) && length($name);

    return [] unless defined $input;

    my @entries = ref($input) eq 'ARRAY' ? @$input : ($input);
    my @out;
    for my $entry (@entries) {
        if (ref($entry) eq 'CODE') {
            push @out => $entry;
            next;
        }
        if ($params{allow_sql} && defined($entry) && !ref($entry) && length($entry)) {
            push @out => $entry;
            next;
        }
        my $expected = $params{allow_sql} ? 'a nonempty SQL string or coderef' : 'a coderef';
        croak "$name hook entries must be $expected";
    }
    return \@out;
}

sub run_connect_hooks {
    my ($hooks, $dbh, $context) = @_;
    _run_lifecycle_hooks(
        name     => 'on_connect',
        hooks    => $hooks,
        dbh      => $dbh,
        context  => $context,
        on_error => sub { croak $_[0] },
    );
    return;
}

sub run_disconnect_hooks {
    my ($hooks, $dbh, $context) = @_;
    _run_lifecycle_hooks(
        name     => 'on_disconnect',
        hooks    => $hooks,
        dbh      => $dbh,
        context  => $context,
        on_error => sub { warn_safely($_[0]) },
    );
    return;
}

sub run_query_hooks {
    my ($hooks, $event) = @_;
    my @hooks    = @$hooks;
    my $position = 0;
    for my $hook (@hooks) {
        $position++;
        my $ok;
        my $error;
        {
            local $@;
            $ok = eval {
                $hook->($event);
                1;
            };
            $error = $@;
        }
        next if $ok;
        warn_safely("on_query hook $position (" . _hook_label($hook) . ') failed: ' . stringify_safely($error));
    }
    return;
}

sub _run_lifecycle_hooks {
    my %params   = @_;
    my $position = 0;
    for my $hook (@{$params{hooks}}) {
        $position++;
        my $ok;
        my $error;
        {
            local $@;
            $ok = eval {
                if (ref($hook) eq 'CODE') {
                    $hook->($params{dbh}, $params{context});
                }
                else {
                    my $result  = $params{dbh}->do($hook);
                    my $refused = screen_dbi_result($params{dbh}, $result, 'DBI returned no result');
                    croak $refused if defined $refused;
                }
                1;
            };
            $error = $@;
        }
        next if $ok;
        $params{on_error}->("$params{name} hook $position (" . _hook_label($hook) . ') failed: ' . stringify_safely($error));
    }
    return;
}

sub _hook_label {
    my ($hook) = @_;
    return "SQL '$hook'" unless ref($hook);

    my $name = subname($hook) // '__ANON__';
    return $name =~ /(?:^|::)__ANON__\z/
        ? 'anonymous coderef'
        : "coderef $name";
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
