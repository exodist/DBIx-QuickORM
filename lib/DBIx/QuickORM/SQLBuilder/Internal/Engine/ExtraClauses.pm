# Derived from SQL::Abstract 2.000001; mechanically renamed for QuickORM on 2026-07-22.
# Original authorship and license terms are retained below and in LICENSES.
package DBIx::QuickORM::SQLBuilder::Internal::Engine::ExtraClauses;

use strict;
use warnings;
use Role::Tiny;

=pod

=encoding UTF-8

=head1 NAME

DBIx::QuickORM::SQLBuilder::Internal::Engine::ExtraClauses - Internal full-statement SQL structures

=head1 DESCRIPTION

Private static behavior composed into
L<DBIx::QuickORM::SQLBuilder::Internal::Engine>. It provides maintained
full-statement structures derived from SQL::Abstract's ExtraClauses behavior.
It is not a plugin API and cannot be applied to another SQL producer.

=head1 SYNOPSIS

    my $engine = DBIx::QuickORM::SQLBuilder::Internal::Engine->new;
    my ($sql, @bind) = $engine->select({
        select => '*',
        from   => 'person',
        where  => {active => 1},
    });

=head1 PRIVATE METHODS

The methods in this role install and implement private engine structures.
They are not extension points.

=cut

sub _install_extra_clauses {
    my ($self) = @_;

    my @clauses = $self->_qorm_engine_clauses_of('select');
    return $self if grep { $_ eq 'setop' } @clauses;

    my @before_setop;
    CLAUSE: foreach my $idx (0 .. $#clauses) {
        if ($clauses[$idx] eq 'order_by') {
            @before_setop = @clauses[0 .. $idx - 1];
            splice(@clauses, $idx, 0, qw(setop group_by having));
            last CLAUSE;
        }
    }

    die "Huh?" unless @before_setop;
    push @clauses => qw(limit offset);
    $self->_qorm_engine_clauses_of(select => @clauses);

    $self->_qorm_engine_clauses_of(
        update => sub {
            my ($self, @clauses) = @_;
            splice(@clauses, 2, 0, 'from');
            @clauses;
        }
    );

    $self->_qorm_engine_clauses_of(
        delete => sub {
            my ($self, @clauses) = @_;
            splice(@clauses, 1, 0, 'using');
            @clauses;
        }
    );

    $self->_qorm_engine_clauses_of(
        insert => sub {
            my ($self, @clauses) = @_;
            my $idx = 0;
            $idx++ until $idx > $#clauses || $clauses[$idx] eq 'returning';
            splice(@clauses, $idx, 0, 'on_conflict');
            @clauses;
        }
    );

    $self->_register_extra_clauses(
        (
            map +(
                "${_}er" => [
                    do {
                        my $x = $_;
                        (map +($_ => "_${x}_${_}"), qw(join from_list alias));
                    }
                ]
            ),
            qw(expand render)
        ),
        binop_expander   => [as   => '_expand_op_as'],
        renderer         => [as   => '_render_as'],
        expander         => [cast => '_expand_cast'],
        clause_expanders => [
            'select.group_by' => sub { $_[0]->expand_expr({-list => $_[2]}, -ident) },
            'select.having'   => sub { $_[0]->expand_expr($_[2]) },
            'select.limit'    => '_expand_select_clause_pagination',
            'select.offset'   => '_expand_select_clause_pagination',
            'update.from'     => '_expand_from_list',
            "update.target", '_extra_expand_update_clause_target',
            "update.update", '_extra_expand_update_clause_target',
            'delete.using'     => '_expand_from_list',
            'insert.rowvalues' => sub {
                +(from => $_[0]->expand_expr({-values => $_[2]}));
            },
            'insert.select' => sub {
                +(from => $_[0]->expand_expr({-select => $_[2]}));
            },
            'insert.on_conflict' => '_expand_insert_clause_on_conflict',
        ],
        clause_renderer => [
            'select.select'      => '_render_select_clause_select',
            'insert.on_conflict' => '_render_insert_clause_on_conflict',
        ],
    );

    $self->_qorm_engine_expander(old_from => $self->_qorm_engine_clause_expander('select.from'));
    $self->_qorm_engine_wrap_clause_expander(
        'select.from',
        sub {
            my ($orig) = @_;
            sub {
                my ($sqla, undef, $args) = @_;
                if (ref($args) eq 'HASH') {
                    return $sqla->_expand_from_list(undef, $args);
                }
                if (ref($args) eq 'ARRAY'
                    and grep { !ref($_) and $_ =~ /^-/ } @$args)
                {
                    return $sqla->_expand_from_list(undef, $args);
                }
                return $sqla->$orig(undef, $args);
            }
        }
    );

    # set ops
    $self->_qorm_engine_wrap_expander(
        select => sub {
            my ($orig) = @_;
            return sub {
                my $engine = shift;
                return $engine->_expand_select($orig, \@before_setop, @_);
            };
        }
    );

    $self->_register_extra_clauses(
        clause_renderer => ['select.setop' => sub { $_[0]->render_aqt($_[2]) }],
        expander        => [map +($_ => '_expand_setop', "${_}_all" => '_expand_setop'), qw(union intersect except)],
        renderer        => [map +($_ => '_render_setop'),                                qw(union intersect except)],
    );

    my $setop_expander = sub {
        my $engine = shift;
        return $engine->_expand_clause_setop(@_);
    };

    $self->_qorm_engine_clause_expanders(
        map +($_ => $setop_expander),
        map "select.${_}",
        map +($_, "${_}_all", "${_}_distinct"),
        qw(union intersect except)
    );

    foreach my $stmt (qw(select insert update delete)) {
        $self->_qorm_engine_clauses_of($stmt => 'with', $self->_qorm_engine_clauses_of($stmt));
        $self->_register_extra_clauses(
            clause_expanders => [
                "${stmt}.with"           => '_expand_with',
                "${stmt}.with_recursive" => '_expand_with',
            ],
            clause_renderer => ["${stmt}.with" => '_render_with'],
        );
    }

    return $self;
}

sub _register_extra_clauses {
    my ($self, @pairs) = @_;
    while (my ($method, $cases) = splice(@pairs, 0, 2)) {
        $method = "_qorm_engine_$method";
        my @cases = @$cases;
        while (my ($name, $case) = splice(@cases, 0, 2)) {
            $self->$method($name, $case);
        }
    }
    return $self;
}

sub _expand_select {
    my ($self, $orig, $before_setop, @args) = @_;
    my $exp = $self->$orig(@args);
    return $exp unless my $setop = (my $sel = $exp->{-select})->{setop};
    if (my @keys = grep $sel->{$_}, @$before_setop) {
        my %inner;
        @inner{@keys} = delete @{$sel}{@keys};
        unshift @{(values(%$setop))[0]{queries}},
            {-select => \%inner};
    }
    return $exp;
}

sub _expand_select_clause_pagination {
    my ($self, $clause, $value) = @_;
    return +($clause => $self->expand_expr({-bind => [undef, $value]}));
}

sub _render_select_clause_select {
    my ($self, undef, $select, $args) = @_;
    my $rendered = $self->render_aqt($select, 1);
    return undef unless defined($rendered->[0]) && length($rendered->[0]);

    return $self->join_query_parts(
        ' ',
        {-keyword => 'select'},
        ($args->{distinct} ? {-keyword => 'distinct'} : ()),
        $rendered,
    );
}

sub _expand_from_list {
    my ($self, undef, $args) = @_;
    if (ref($args) eq 'HASH') {
        return $args if $args->{-from_list};
        return {-from_list => [$self->expand_expr($args)]};
    }
    my @list;
    my @args = ref($args) eq 'ARRAY' ? @$args : ($args);

    # A relation named '0' is a legal quoted identifier, so this loop ends on
    # an exhausted list, never on a falsey entry.
    while (defined(my $entry = shift @args)) {
        if (!ref($entry) and $entry =~ /^-(.*)/) {
            if ($1 eq 'as') {
                $list[-1] = $self->expand_expr({-as => [$list[-1], map +(ref($_) eq 'ARRAY' ? @$_ : $_), shift(@args)]});
                next;
            }
            $entry = {$entry => shift @args};
        }
        my $aqt = $self->expand_expr($entry, -ident);
        if ($aqt->{-join} and not $aqt->{-join}{from}) {
            $aqt->{-join}{from} = pop @list;
        }
        push @list, $aqt;
    }
    return $list[0] if @list == 1;
    return {-from_list => \@list};
}

sub _expand_join {
    my ($self, undef, $args) = @_;
    my %proto = (
        ref($args) eq 'HASH'
        ? %$args
        : (to => @$args)
    );
    if (my $as = delete $proto{as}) {
        $proto{to} = $self->expand_expr({-as => [{-from_list => $proto{to}}, $as]});
    }
    if (defined($proto{using}) and ref(my $using = $proto{using}) ne 'HASH') {
        $proto{using} = [
            map [$self->expand_expr($_, -ident)],
            ref($using) eq 'ARRAY' ? @$using : $using
        ];
    }
    my %ret = (
        type => delete $proto{type},
        to   => $self->expand_expr({-from_list => delete $proto{to}}, -ident)
    );
    %ret = (
        %ret,
        map +($_ => $self->expand_expr($proto{$_}, -ident)),
        sort keys %proto
    );
    return +{-join => \%ret};
}

sub _render_from_list {
    my ($self, undef, $list) = @_;
    return $self->join_query_parts(', ', @$list);
}

sub _render_join {
    my ($self, undef, $args) = @_;

    my @parts = (
        $args->{from},
        {-keyword => join '_', ($args->{type} || ()), 'join'},
        (
            map +(
                  $_->{-ident} || $_->{-as}
                ? $_
                : ('(', $self->render_aqt($_, 1), ')')
            ),
            map +(@{$_->{-from_list} || []} == 1 ? $_->{-from_list}[0] : $_),
            $args->{to}
        ),
        (
            $args->{on}
            ? (
                {-keyword => 'on'},
                $args->{on},
                )
            : ()
        ),
        (
            $args->{using}
            ? (
                {-keyword => 'using'},
                '(', $args->{using}, ')',
                )
            : ()
        ),
    );
    return $self->join_query_parts(' ', @parts);
}

sub _expand_op_as {
    my ($self, undef, $vv, $k) = @_;
    my @vv = (ref($vv) eq 'ARRAY' ? @$vv : $vv);
    my $ik = $self->expand_expr($k, -ident);
    return +{-as => [$ik, $self->expand_expr($vv[0], -ident)]}
        if @vv == 1 and ref($vv[0]) eq 'HASH';

    my @as = map $self->expand_expr($_, -ident), @vv;
    return {-as => [$ik, $self->expand_expr({-alias => \@as})]};
}

sub _render_as {
    my ($self, undef, $args) = @_;
    my ($thing, $alias) = @$args;
    return $self->join_query_parts(
        ' ',
        $thing,
        {-keyword => 'as'},
        $alias,
    );
}

sub _render_alias {
    my ($self, undef, $args) = @_;
    my ($as, @cols) = @$args;
    return (
        @cols
        ? $self->join_query_parts(
            '',
            $as,
            '(',
            $self->join_query_parts(
                ', ',
                @cols
            ),
            ')',
            )
        : $self->render_aqt($as)
    );
}

sub _extra_expand_update_clause_target {
    my ($self, undef, $target) = @_;
    +(target => $self->_expand_from_list(undef, $target));
}

sub _expand_cast {
    my ($self, undef, $thing) = @_;
    return {-func => [cast => $thing]} if ref($thing) eq 'HASH';
    my ($cast, $to) = @{$thing};
    +{
        -func => [
            cast => {
                -as => [
                    $self->expand_expr($cast),
                    $self->expand_expr($to, -ident),
                ]
            }
        ]
    };
}

sub _expand_insert_clause_on_conflict {
    my ($self, undef, $conflict) = @_;
    return $conflict if $conflict->{do_nothing};
    return {literal => $self->expand_expr($conflict->{literal})}
        if $conflict->{literal};
    return {
        target => $self->expand_expr({-list => $conflict->{target}}, -ident),
        set    => $self->_expand_update_set_values(undef, $conflict->{set}),
    };
}

sub _render_insert_clause_on_conflict {
    my ($self, undef, $conflict) = @_;
    return $self->join_query_parts(' ', {-keyword => 'on conflict do nothing'})
        if $conflict->{do_nothing};
    return $self->join_query_parts(
        ' ',
        {-keyword => 'on conflict'},
        $conflict->{literal},
    ) if $conflict->{literal};
    return $self->join_query_parts(
        ' ',
        {-keyword => 'on conflict'},
        '(',
        $conflict->{target},
        ')',
        {-keyword => 'do update set'},
        $conflict->{set},
    );
}

sub _expand_alias {
    my ($self, undef, $args) = @_;
    if (ref($args) eq 'HASH' and my $alias = $args->{-alias}) {
        $args = $alias;
    }
    my @parts = map $self->expand_expr($_, -ident),
        ref($args) eq 'ARRAY' ? @{$args} : $args;
    return $parts[0] if @parts == 1;
    return {-alias => \@parts};
}

sub _expand_with {
    my ($self, $name, $with) = @_;
    my (undef, $type) = split '_', $name;
    if (ref($with) eq 'HASH') {
        return +{
            %$with,
            queries => [
                map +[
                    $self->expand_expr({-alias => $_->[0]}, -ident),
                    $self->expand_expr($_->[1]),
                ],
                @{$with->{queries}}
            ]
        };
    }
    my @with = @$with;
    my @exp;
    while (my ($alias, $query) = splice @with, 0, 2) {
        push @exp, [
            $self->expand_expr({-alias => $alias}, -ident),
            $self->expand_expr($query)
        ];
    }
    return +(with => {($type ? (type => $type) : ()), queries => \@exp});
}

sub _render_with {
    my ($self, undef, $with) = @_;
    my $q_part = $self->join_query_parts(
        ', ',
        map {
            my ($alias, $query) = @$_;
            $self->join_query_parts(
                ' ',
                $alias,
                {-keyword => 'as'},
                $query,
            )
        } @{$with->{queries}}
    );
    return $self->join_query_parts(
        ' ',
        {-keyword => join '_', 'with', ($with->{type} || '')},
        $q_part,
    );
}

sub _expand_setop {
    my ($self, $setop, $args) = @_;
    my $is_all = $setop =~ s/_all$//;
    +{
        "-${setop}" => {
            ($is_all ? (type => 'all') : ()),
            (
                ref($args) eq 'ARRAY'
                ? (queries => [map $self->expand_expr($_), @$args])
                : (
                    %$args,
                    queries => [map $self->expand_expr($_), @{$args->{queries}}]
                )
            ),
        }
    };
}

sub _render_setop {
    my ($self, $setop, $args) = @_;
    $self->join_query_parts(
        {-keyword => ' ' . join('_', $setop, ($args->{type} || ())) . ' '},
        @{$args->{queries}}
    );
}

sub _expand_clause_setop {
    my ($self, $setop, $args) = @_;
    my ($op, $type) = split '_', $setop;
    +(
        setop => $self->expand_expr({
            "-${op}" => {
                ($type ? (type => $type) : ()),
                queries => (ref($args) eq 'ARRAY' ? $args : [$args])
            }
        })
    );
}

1;

__END__

=head1 INTERNAL STATEMENT STRUCTURES

The absorbed engine role provides structural joins and aliases; GROUP BY,
HAVING, set operations, LIMIT, and OFFSET for SELECT; FROM for UPDATE; USING
for DELETE; ON CONFLICT for INSERT; and WITH or WITH RECURSIVE for all four
statement families.

Direct engine and facade callers may use the native SELECT C<limit> and
C<offset> nodes. QuickORM uses the native SELECT C<distinct> and INSERT
C<on_conflict> nodes through its producer facade, while its shared integration
renders pagination after engine bind normalization. These structures are
private implementation details rather than a plugin or application extension
API.

=head1 SOURCE

This role is derived from SQL::Abstract::Plugin::ExtraClauses 2.000001. The
exact archive, checksum, imported files, omissions, and namespace changes are
recorded in the distribution's Internal SQL builder import manifest. The
original license is retained in the distribution.

SQL::Abstract upstream is available at
L<https://metacpan.org/dist/SQL-Abstract>. The DBIx::QuickORM repository is at
L<https://github.com/exodist/DBIx-QuickORM>.

=head1 MAINTAINERS

=over 4

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 AUTHORS

=over 4

=item Nathan Wiger and SQL::Abstract contributors

=item Chad Granum E<lt>exodist7@gmail.comE<gt>

=back

=head1 COPYRIGHT

Original SQL::Abstract portions are copyright their respective authors and
are available under the same terms as Perl 5.

DBIx::QuickORM changes are copyright Chad Granum
E<lt>exodist7@gmail.comE<gt> and are available under the same terms as Perl
itself.

See L<https://dev.perl.org/licenses/>.

=cut
