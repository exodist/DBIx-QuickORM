# Derived from SQL::Abstract 2.000001; mechanically renamed for QuickORM on 2026-07-22.
# Original authorship and license terms are retained below and in LICENSES.
package DBIx::QuickORM::SQLBuilder::Internal::Engine::Tree;

use Moo;
no warnings 'qw';

use Carp;
use Sub::Quote 'quote_sub';

my $op_look_ahead  = '(?: (?= [\s\)\(\;] ) | \z)';
my $op_look_behind = '(?: (?<= [\,\s\)\(] ) | \A )';

my $quote_left  = qr/[\`\'\"\[]/;
my $quote_right = qr/[\`\'\"\]]/;

my $placeholder_re = qr/(?: \? | \$\d+ )/x;

# These SQL keywords always signal end of the current expression (except inside
# of a parenthesized subexpression).
# Format: A list of strings that will be compiled to extended syntax ie.
# /.../x) regexes, without capturing parentheses. They will be automatically
# anchored to op boundaries (excluding quotes) to match the whole token.
my @expression_start_keywords = (
    'SELECT',
    'UPDATE',
    'SET',
    'INSERT \s+ INTO',
    'DELETE \s+ FROM',
    'FROM',
    '(?:
    (?:
        (?: (?: LEFT | RIGHT | FULL ) \s+ )?
        (?: (?: CROSS | INNER | OUTER ) \s+ )?
    )?
    JOIN
  )',
    'ON',
    'WHERE',
    '(?: DEFAULT \s+ )? VALUES',
    'GROUP \s+ BY',
    'HAVING',
    'ORDER \s+ BY',
    'SKIP',
    'FETCH',
    'FIRST',
    'LIMIT',
    'OFFSET',
    'FOR',
    'UNION',
    'INTERSECT',
    'EXCEPT',
    'BEGIN \s+ WORK',
    'COMMIT',
    'ROLLBACK \s+ TO \s+ SAVEPOINT',
    'ROLLBACK',
    'SAVEPOINT',
    'RELEASE \s+ SAVEPOINT',
    'RETURNING',
);

my $expr_start_re = join("\n\t|\n", @expression_start_keywords);
$expr_start_re = qr/ $op_look_behind (?i: $expr_start_re ) $op_look_ahead /x;

# These are binary operator keywords always a single LHS and RHS
# * AND/OR are handled separately as they are N-ary
# * so is NOT as being unary
# * BETWEEN without parentheses around the ANDed arguments (which
#   makes it a non-binary op) is detected and accommodated in
#   _recurse_parse()
# * AS is not really an operator but is handled here as it's also LHS/RHS

# this will be included in the $binary_op_re, the distinction is interesting during
# testing as one is tighter than the other, plus alphanum cmp ops have different
# look ahead/behind (e.g. "x"="y" )
my @alphanum_cmp_op_keywords = (qw/< > != <> = <= >= /);
my $alphanum_cmp_op_re       = join("\n\t|\n", map { "(?: (?<= [\\w\\s] | $quote_right ) | \\A )" . quotemeta($_) . "(?: (?= [\\w\\s] | $quote_left ) | \\z )" } @alphanum_cmp_op_keywords);
$alphanum_cmp_op_re = qr/$alphanum_cmp_op_re/x;

my $binary_op_re = '(?: NOT \s+)? (?:' . join('|', qw/IN BETWEEN [RI]?LIKE REGEXP/) . ')';
$binary_op_re = join "\n\t|\n",
    "$op_look_behind (?i: $binary_op_re | AS ) $op_look_ahead",
    $alphanum_cmp_op_re,
    $op_look_behind . 'IS (?:\s+ NOT)?' . "(?= \\s+ NULL \\b | $op_look_ahead )",
    ;
$binary_op_re = qr/$binary_op_re/x;

my $rno_re = qr/ROW_NUMBER \s* \( \s* \) \s+ OVER/ix;

my $unary_op_re = 'NOT \s+ EXISTS | NOT | ' . $rno_re;
$unary_op_re = join "\n\t|\n",
    "$op_look_behind (?i: $unary_op_re ) $op_look_ahead",
    ;
$unary_op_re = qr/$unary_op_re/x;

my $asc_desc_re = qr/$op_look_behind (?i: ASC | DESC ) $op_look_ahead /x;
my $and_or_re   = qr/$op_look_behind (?i: AND | OR ) $op_look_ahead /x;

my $tokenizer_re = join(
    "\n\t|\n",
    $expr_start_re,
    $binary_op_re,
    $unary_op_re,
    $asc_desc_re,
    $and_or_re,
    $op_look_behind . ' \* ' . $op_look_ahead,
    (map { quotemeta $_ } qw/, ( )/),
    $placeholder_re,
);

# this one *is* capturing for the split below
# splits on whitespace if all else fails
# has to happen before the composing qr's are anchored (below)
$tokenizer_re = qr/ \s* ( $tokenizer_re ) \s* | \s+ /x;

# Parser states for _recurse_parse()
use constant PARSE_TOP_LEVEL => 0;
use constant PARSE_IN_EXPR   => 1;
use constant PARSE_IN_PARENS => 2;
use constant PARSE_IN_FUNC   => 3;
use constant PARSE_RHS       => 4;
use constant PARSE_LIST_ELT  => 5;

my $expr_term_re        = qr/$expr_start_re | \)/x;
my $rhs_term_re         = qr/ $expr_term_re | $binary_op_re | $unary_op_re | $asc_desc_re | $and_or_re | \, /x;
my $all_std_keywords_re = qr/ $rhs_term_re | \( | $placeholder_re /x;

# anchor everything - even though keywords are separated by the tokenizer, leakage may occur
for (
    $quote_left,
    $quote_right,
    $placeholder_re,
    $expr_start_re,
    $alphanum_cmp_op_re,
    $binary_op_re,
    $unary_op_re,
    $asc_desc_re,
    $and_or_re,
    $expr_term_re,
    $rhs_term_re,
    $all_std_keywords_re,
    )
{
    $_ = qr/ \A $_ \z /x;
}

# what can be bunched together under one MISC in an AST
my $compressable_node_re = qr/^ \- (?: MISC | LITERAL | PLACEHOLDER ) $/x;

my %indents = (
    select        => 0,
    update        => 0,
    'insert into' => 0,
    'delete from' => 0,
    from          => 1,
    where         => 0,
    join          => 1,
    'left join'   => 1,
    on            => 2,
    having        => 0,
    'group by'    => 0,
    'order by'    => 0,
    set           => 1,
    into          => 1,
    values        => 1,
    limit         => 1,
    offset        => 1,
    skip          => 1,
    first         => 1,
);

has [qw(
  newline indent_string indent_amount fill_in_placeholders placeholder_surround
)] => (is => 'ro');

has [qw( indentmap colormap )] => (is => 'ro', default => quote_sub('{}'));

# class global is in fact desired
my $merger;

sub BUILDARGS {
    my $class = shift;
    my $args  = ref $_[0] eq 'HASH' ? $_[0] : {@_};

    my $profile = delete $args->{profile};
    return $args unless $profile;

    my %profile_args = $class->_profile_args($profile);
    return $class->_merge_profile_args($args, \%profile_args);
}

sub _profile_args {
    my ($class, $profile) = @_;

    return $class->_console_profile_args if $profile eq 'console';
    return (
        fill_in_placeholders => 1,
        placeholder_surround => ['?/', ''],
        indent_string        => ' ',
        indent_amount        => 2,
        newline              => "\n",
        indentmap            => \%indents,
    ) if $profile eq 'console_monochrome';
    return $class->_html_profile_args if $profile eq 'html';
    return ()                         if $profile eq 'none';

    croak "No such profile '$profile'";
}

sub _console_profile_args {
    my $class = shift;

    my %args = (
        fill_in_placeholders => 1,
        placeholder_surround => ['?/', ''],
        indent_string        => ' ',
        indent_amount        => 2,
        newline              => "\n",
        colormap             => {},
        indentmap            => \%indents,
    );
    return %args unless eval { require Term::ANSIColor; 1 };

    my $color   = \&Term::ANSIColor::color;
    my $red     = [$color->('red'),            $color->('reset')];
    my $cyan    = [$color->('cyan'),           $color->('reset')];
    my $green   = [$color->('green'),          $color->('reset')];
    my $yellow  = [$color->('yellow'),         $color->('reset')];
    my $blue    = [$color->('blue'),           $color->('reset')];
    my $magenta = [$color->('magenta'),        $color->('reset')];
    my $b_o_w   = [$color->('black on_white'), $color->('reset')];

    $args{placeholder_surround} = [$color->('black on_magenta'), $color->('reset')];
    $args{colormap}             = {
        'begin work'            => $b_o_w,
        commit                  => $b_o_w,
        rollback                => $b_o_w,
        savepoint               => $b_o_w,
        'rollback to savepoint' => $b_o_w,
        'release savepoint'     => $b_o_w,
        select                  => $red,
        'insert into'           => $red,
        update                  => $red,
        'delete from'           => $red,
        set                     => $cyan,
        from                    => $cyan,
        where                   => $green,
        values                  => $yellow,
        join                    => $magenta,
        'left join'             => $magenta,
        on                      => $blue,
        'group by'              => $yellow,
        having                  => $yellow,
        'order by'              => $yellow,
        skip                    => $green,
        first                   => $green,
        limit                   => $green,
        offset                  => $green,
    };
    return %args;
}

sub _html_profile_args {
    my $class = shift;

    return (
        fill_in_placeholders => 1,
        placeholder_surround => ['<span class="placeholder">', '</span>'],
        indent_string        => '&nbsp;',
        indent_amount        => 2,
        newline              => "<br />\n",
        colormap             => {
            map {
                (my $name = $_) =~ s/\s+/-/g;
                ($_ => [qq|<span class="$name">|, '</span>'])
            } (
                keys %indents,
                qw(commit rollback savepoint),
                'begin work', 'rollback to savepoint', 'release savepoint',
            )
        },
        indentmap => \%indents,
    );
}

sub _merge_profile_args {
    my ($class, $args, $profile_args) = @_;

    return {%$profile_args, %$args}
        unless scalar grep { exists $args->{$_} } keys %$profile_args;

    $merger ||= do {
        require Hash::Merge;
        my $instance = Hash::Merge->new;
        $instance->specify_behavior(
            {
                SCALAR => {
                    SCALAR => sub { $_[1] },
                    ARRAY  => sub { [$_[0], @{$_[1]}] },
                    HASH   => sub { $_[1] },
                },
                ARRAY => {
                    SCALAR => sub { $_[1] },
                    ARRAY  => sub { $_[1] },
                    HASH   => sub { $_[1] },
                },
                HASH => {
                    SCALAR => sub { $_[1] },
                    ARRAY  => sub { [values %{$_[0]}, @{$_[1]}] },
                    HASH   => sub { Hash::Merge::_merge_hashes($_[0], $_[1]) },
                },
            },
            'SQLA::Tree Behavior'
        );
        $instance;
    };

    return $merger->merge($profile_args, $args);
}

sub parse {
    my ($self, $s) = @_;

    return [] unless defined $s;

    # tokenize string, and remove all optional whitespace
    my $tokens = [];
    foreach my $token (split $tokenizer_re, $s) {
        push @$tokens, $token if (defined $token
            and length $token
            and $token =~ /\S/);
    }

    return [$self->_recurse_parse($tokens, PARSE_TOP_LEVEL)];
}

sub _recurse_parse {
    my ($self, $tokens, $state) = @_;

    my @left;
    while (1) {
        return @left if $self->_parse_is_complete($tokens, $state);

        my $token = shift @$tokens;
        if ($token eq '(') {
            $self->_parse_parenthesized($tokens, \@left);
        }
        elsif ($token =~ $and_or_re) {
            $self->_parse_and_or($tokens, \@left, $token);
        }
        elsif ($token eq ',') {
            $self->_parse_list($tokens, \@left);
        }
        elsif ($token =~ $binary_op_re) {
            $self->_parse_binary_op($tokens, \@left, $token);
        }
        elsif ($token =~ $unary_op_re) {
            $self->_parse_unary_op($tokens, \@left, $token);
        }
        elsif ($token =~ $expr_start_re) {
            $self->_parse_expression_start($tokens, \@left, $token);
        }
        elsif ($token =~ $placeholder_re) {
            push @left => [-PLACEHOLDER => [$token]];
        }
        elsif (@$tokens and ($tokens->[0] eq '(' or $tokens->[0] =~ $placeholder_re)) {
            push @left => [$token => [$self->_recurse_parse($tokens, PARSE_RHS)]];
        }
        else {
            $self->_parse_literal_tokens($tokens, \@left, $token, $state);
        }

        $self->_compress_parse_nodes(\@left);
        return @left if $state == PARSE_RHS;
        $self->_parse_postfix($tokens, \@left);
    }
}

sub _parse_is_complete {
    my ($self, $tokens, $state) = @_;

    return 1 unless @$tokens;
    my $next = $tokens->[0];
    return 1 if $state == PARSE_IN_PARENS && $next eq ')';
    return 1 if $state == PARSE_IN_EXPR   && $next =~ $expr_term_re;
    return 1 if $state == PARSE_RHS       && $next =~ $rhs_term_re;
    return 1 if $state == PARSE_LIST_ELT  && ($next eq ',' or $next =~ $expr_term_re);
    return 0;
}

sub _parse_parenthesized {
    my ($self, $tokens, $left) = @_;

    my @right   = $self->_recurse_parse($tokens, PARSE_IN_PARENS);
    my $closing = shift @$tokens
        or croak "missing closing ')' around block " . $self->unparse(\@right);
    $closing eq ')'
        or croak "unexpected token '$closing' terminating block " . $self->unparse(\@right);
    push @$left => ['-PAREN' => \@right];
    return;
}

sub _parse_and_or {
    my ($self, $tokens, $left, $token) = @_;

    my $op    = uc $token;
    my @right = $self->_recurse_parse($tokens, PARSE_IN_EXPR);
    @$left = [
        $op => [
            @$left, (@right and $op eq $right[0][0])
            ? @{$right[0][1]}
            : @right
        ]
    ];
    return;
}

sub _parse_list {
    my ($self, $tokens, $left) = @_;

    my @right = $self->_recurse_parse($tokens, PARSE_LIST_ELT);
    @right = [] unless @right;
    @right = [-MISC => [@right]] if @right > 1;

    if (!@$left) {
        @$left = [-LIST => [[], @right]];
    }
    elsif ($left->[0][0] eq '-LIST') {
        push @{$left->[0][1]} => (@{$right[0]} and $right[0][0] eq '-LIST')
            ? @{$right[0][1]}
            : @right;
    }
    else {
        @$left = [-LIST => [@$left, @right]];
    }
    return;
}

sub _parse_binary_op {
    my ($self, $tokens, $left, $token) = @_;

    my $op    = uc $token;
    my @right = $self->_recurse_parse($tokens, PARSE_RHS);
    if ($op eq 'BETWEEN' and $right[0] eq '-LITERAL') {
        unshift @$tokens => $right[1][0];
        @right = $self->_recurse_parse($tokens, PARSE_IN_EXPR);
    }

    push @$left => [$op => [(@$left ? pop @$left : ''), @right]];
    return;
}

sub _parse_unary_op {
    my ($self, $tokens, $left, $token) = @_;

    my $op = uc $token;
    $op = 'ROW_NUMBER() OVER' if $op =~ /^$rno_re$/;
    my @right = $self->_recurse_parse($tokens, PARSE_RHS);
    push @$left => [$op => \@right];
    return;
}

sub _parse_expression_start {
    my ($self, $tokens, $left, $token) = @_;

    my $op    = uc $token;
    my @right = $self->_recurse_parse($tokens, PARSE_IN_EXPR);
    push @$left => [$op => \@right];
    return;
}

sub _parse_literal_tokens {
    my ($self, $tokens, $left, $token, $state) = @_;

    my @literals = [-LITERAL => [$token]];
    unshift @literals => pop @$left if @$left == 1;

    unless ($state == PARSE_RHS) {
        while (@$tokens) {
            last if $tokens->[0] =~ $all_std_keywords_re;
            last if @$tokens > 1 and $tokens->[1] eq '(';
            push @literals => [-LITERAL => [shift @$tokens]];
        }
    }

    @literals = [-MISC => [@literals]] if @literals > 1;
    push @$left => @literals;
    return;
}

sub _compress_parse_nodes {
    my ($self, $left) = @_;

    return unless @$left > 1;
    my $index = 0;
    while ($#$left > $index) {
        my $compress = $left->[$index][0] =~ $compressable_node_re;
        $compress &&= $left->[$index + 1][0] =~ $compressable_node_re;
        unless ($compress) {
            $index++;
            next;
        }

        splice @$left, $index, 2, [-MISC => [map { $_->[0] eq '-MISC' ? @{$_->[1]} : $_ } @{$left}[$index, $index + 1]]];
    }
    return;
}

sub _parse_postfix {
    my ($self, $tokens, $left) = @_;

    return unless @$tokens;
    return unless $tokens->[0] =~ $asc_desc_re;
    @$left = [('-' . uc(shift @$tokens)) => [@$left]];
    return;
}

sub format_keyword {
    my ($self, $keyword) = @_;

    if (my $around = $self->colormap->{lc $keyword}) {
        $keyword = "$around->[0]$keyword$around->[1]";
    }

    return $keyword;
}

my %starters = (
    select        => 1,
    update        => 1,
    'insert into' => 1,
    'delete from' => 1,
);

sub pad_keyword {
    my ($self, $keyword, $depth) = @_;

    my $before = '';
    if (defined $self->indentmap->{lc $keyword}) {
        $before = $self->newline . $self->indent($depth + $self->indentmap->{lc $keyword});
    }
    $before = '' if $depth == 0 and defined $starters{lc $keyword};
    return [$before, ''];
}

sub indent { ($_[0]->indent_string || '') x (($_[0]->indent_amount || 0) * $_[1]) }

sub _is_key {
    my ($self, $tree) = @_;
    $tree = $tree->[0] while ref $tree;

    defined $tree && defined $self->indentmap->{lc $tree};
}

sub fill_in_placeholder {
    my ($self, $bindargs) = @_;

    if ($self->fill_in_placeholders) {
        my $val    = shift @{$bindargs} || '';
        my $quoted = $val =~ s/^(['"])(.*)\1$/$2/;
        my ($left, $right) = @{$self->placeholder_surround};
        $val =~ s/\\/\\\\/g;
        $val =~ s/'/\\'/g;
        $val = qq('$val') if $quoted;
        return qq($left$val$right);
    }
    return '?';
}

# FIXME - terrible name for a user facing API
sub unparse {
    my ($self, $tree, $bindargs) = @_;
    $self->_unparse($tree, [@{$bindargs || []}], 0);
}

sub _unparse {
    my ($self, $tree, $bindargs, $depth) = @_;

    if (not $tree or not @$tree) {
        return '';
    }

    # FIXME - needs a config switch to disable
    $self->_parenthesis_unroll($tree);

    my ($op, $args) = @{$tree}[0, 1];

    if (!defined $op or (!ref $op and !defined $args)) {
        require Data::Dumper;
        Carp::confess(sprintf(
            "Internal error - malformed branch at depth $depth:\n%s",
            Data::Dumper::Dumper($tree)
        ));
    }

    if (ref $op) {
        return join(' ', map $self->_unparse($_, $bindargs, $depth), @$tree);
    }
    elsif ($op eq '-LITERAL') {    # literal has different sig
        return $args->[0];
    }
    elsif ($op eq '-PLACEHOLDER') {
        return $self->fill_in_placeholder($bindargs);
    }
    elsif ($op eq '-PAREN') {
        return sprintf(
            '( %s )',
            join(' ', map { $self->_unparse($_, $bindargs, $depth + 2) } @{$args})
                . (
                $self->_is_key($args)
                ? ($self->newline || '') . $self->indent($depth + 1)
                : ''
                )
        );
    }
    elsif ($op eq 'AND' or $op eq 'OR' or $op =~ $binary_op_re) {
        return join(" $op ", map $self->_unparse($_, $bindargs, $depth), @{$args});
    }
    elsif ($op eq '-LIST') {
        return join(', ', map $self->_unparse($_, $bindargs, $depth), @{$args});
    }
    elsif ($op eq '-MISC') {
        return join(' ', map $self->_unparse($_, $bindargs, $depth), @{$args});
    }
    elsif ($op =~ qr/^-(ASC|DESC)$/) {
        my $dir = $1;
        return join(' ', (map $self->_unparse($_, $bindargs, $depth), @{$args}), $dir);
    }
    else {
        my ($l, $r) = @{$self->pad_keyword($op, $depth)};

        my $rhs = $self->_unparse($args, $bindargs, $depth);

        return sprintf "$l%s$r", join(
            (ref $args eq 'ARRAY' and @{$args} == 1 and $args->[0][0] eq '-PAREN')
            ? ''    # mysql--
            : ' ',
            $self->format_keyword($op),
            (length $rhs ? $rhs : ()),
        );
    }
}

# All of these keywords allow their parameters to be specified with or without parenthesis without changing the semantics
my @unrollable_ops = (
    'ON',
    'WHERE',
    'GROUP \s+ BY',
    'HAVING',
    'ORDER \s+ BY',
    'I?LIKE',
);
my $unrollable_ops_re = join ' | ', @unrollable_ops;
$unrollable_ops_re = qr/$unrollable_ops_re/xi;

sub _parenthesis_unroll {
    my ($self, $ast) = @_;

    return unless ref $ast and ref $ast->[1];

    my $changes;
    do {
        my @children;
        $changes = 0;
        for my $child (@{$ast->[1]}) {
            my ($child_changes, @replacement) = $self->_unroll_parenthesis_child(
                $ast->[0],
                $child,
            );
            $changes += $child_changes;
            push @children => @replacement;
        }
        $ast->[1] = \@children;
    } while ($changes);
    return;
}

sub _unroll_parenthesis_child {
    my ($self, $parent_op, $child) = @_;

    return (0, $child) unless ref $child and @$child and $child->[0] eq '-PAREN';

    my $changes = 0;
    while ($parent_op ne 'IN' and @{$child->[1]} == 1 and $child->[1][0][0] eq '-PAREN') {
        $child = $child->[1][0];
        $changes++;
    }

    my $single_child_op = @{$child->[1]} == 1 ? $child->[1][0][0]           : '';
    my $child_op_argc   = $single_child_op    ? scalar @{$child->[1][0][1]} : undef;
    my $has_grandchild  = ($child_op_argc || 0 == 1)
        && ref $child->[1][0][1][0] eq 'ARRAY';
    my $single_grandchild_op =
          $has_grandchild
        ? $child->[1][0][1][0][0]
        : '';

    my $replacement = $self->_parenthesis_replacement(
        $parent_op,
        $child,
        $single_child_op,
        $child_op_argc,
        $single_grandchild_op,
    );
    return ($changes,     $child) unless $replacement;
    return ($changes + 1, @$replacement);
}

sub _parenthesis_replacement {
    my ($self, $parent_op, $child, $single_child_op, $child_op_argc, $single_grandchild_op) = @_;

    return $child->[1]
        if $parent_op =~ $unrollable_ops_re and $single_child_op ne 'SELECT';

    my $same_logic = $single_child_op eq $parent_op;
    $same_logic &&= ($parent_op eq 'AND' or $parent_op eq 'OR');
    return $child->[1][0][1] if $same_logic;

    my $simple_logic_arg = $single_child_op eq '-LITERAL';
    $simple_logic_arg ||= $single_child_op eq '-PLACEHOLDER';
    $simple_logic_arg &&= ($parent_op eq 'AND' or $parent_op eq 'OR' or $parent_op eq 'NOT');
    return $child->[1] if $simple_logic_arg;

    my $binary_logic = ($parent_op eq 'AND' or $parent_op eq 'OR');
    $binary_logic &&= $single_child_op =~ $binary_op_re;
    $binary_logic &&= $single_child_op ne 'BETWEEN';
    $binary_logic &&= $child_op_argc == 2;
    $binary_logic &&= !($single_child_op =~ $alphanum_cmp_op_re and $parent_op =~ $alphanum_cmp_op_re);
    return $child->[1] if $binary_logic;

    my $function_under_math = $single_child_op;
    $function_under_math &&= $parent_op       =~ $alphanum_cmp_op_re;
    $function_under_math &&= $single_child_op !~ $alphanum_cmp_op_re;
    $function_under_math &&= $child_op_argc == 1;
    $function_under_math &&= ($single_grandchild_op eq '-PAREN' or $single_grandchild_op eq '-LITERAL' or $single_grandchild_op eq '-PLACEHOLDER');
    return $child->[1] if $function_under_math;

    my $nested_function = $parent_op ne 'ROW_NUMBER() OVER';
    $nested_function &&= $single_child_op;
    $nested_function &&= $single_child_op ne 'NOT';
    $nested_function &&= $child_op_argc == 1;
    $nested_function &&= $single_grandchild_op eq '-PAREN';
    return $child->[1] if $nested_function;

    return undef;
}

sub _strip_asc_from_order_by {
    my ($self, $ast) = @_;

    return $ast if (ref $ast ne 'ARRAY'
        or $ast->[0] ne 'ORDER BY');

    my $to_replace;

    if (@{$ast->[1]} == 1 and $ast->[1][0][0] eq '-ASC') {
        $to_replace = [$ast->[1][0]];
    }
    elsif (@{$ast->[1]} == 1 and $ast->[1][0][0] eq '-LIST') {
        $to_replace = [grep { $_->[0] eq '-ASC' } @{$ast->[1][0][1]}];
    }

    @$_ = @{$_->[1][0]} for @$to_replace;

    $ast;
}

sub format { my $self = shift; $self->unparse($self->parse($_[0]), $_[1]) }

1;

=pod

=head1 NAME

DBIx::QuickORM::SQLBuilder::Internal::Engine::Tree - Represent SQL as an AST

=head1 SYNOPSIS

 my $sqla_tree = DBIx::QuickORM::SQLBuilder::Internal::Engine::Tree->new({ profile => 'console' });

 print $sqla_tree->format('SELECT * FROM foo WHERE foo.a > 2');

 # SELECT *
 #   FROM foo
 #   WHERE foo.a > 2

=head1 METHODS

=head2 new

 my $sqla_tree = DBIx::QuickORM::SQLBuilder::Internal::Engine::Tree->new({ profile => 'console' });

 $args = {
   profile => 'console',      # predefined profile to use (default: 'none')
   fill_in_placeholders => 1, # true for placeholder population
   placeholder_surround =>    # The strings that will be wrapped around
              [GREEN, RESET], # populated placeholders if the above is set
   indent_string => ' ',      # the string used when indenting
   indent_amount => 2,        # how many of above string to use for a single
                              # indent level
   newline       => "\n",     # string for newline
   colormap      => {
     select => [RED, RESET], # a pair of strings defining what to surround
                             # the keyword with for colorization
     # ...
   },
   indentmap     => {
     select        => 0,     # A zero means that the keyword will start on
                             # a new line
     from          => 1,     # Any other positive integer means that after
     on            => 2,     # said newline it will get that many indents
     # ...
   },
 }

Returns a new DBIx::QuickORM::SQLBuilder::Internal::Engine::Tree object.  All arguments are optional.

=head3 profiles

There are four predefined profiles, C<none>, C<console>, C<console_monochrome>,
and C<html>.  Typically a user will probably just use C<console> or
C<console_monochrome>, but if something about a profile bothers you, merely
use the profile and override the parts that you don't like.

=head2 format

 $sqlat->format('SELECT * FROM bar WHERE x = ?', [1])

Takes C<$sql> and C<\@bindargs>.

Returns a formatting string based on the string passed in

=head2 parse

 $sqlat->parse('SELECT * FROM bar WHERE x = ?')

Returns a "tree" representing passed in SQL.  Please do not depend on the
structure of the returned tree.  It may be stable at some point, but not yet.

=head2 unparse

 $sqlat->unparse($tree_structure, \@bindargs)

Transform "tree" into SQL, applying various transforms on the way.

=head2 format_keyword

 $sqlat->format_keyword('SELECT')

Currently this just takes a keyword and puts the C<colormap> stuff around it.
Later on it may do more and allow for coderef based transforms.

=head2 pad_keyword

 my ($before, $after) = @{$sqlat->pad_keyword('SELECT')};

Returns whitespace to be inserted around a keyword.

=head2 fill_in_placeholder

 my $value = $sqlat->fill_in_placeholder(\@bindargs)

Removes last arg from passed arrayref and returns it, surrounded with
the values in placeholder_surround, and then surrounded with single quotes.

=head2 indent

Returns as many indent strings as indent amounts times the first argument.

=head1 ACCESSORS

=head2 colormap

See L</new>

=head2 fill_in_placeholders

See L</new>

=head2 indent_amount

See L</new>

=head2 indent_string

See L</new>

=head2 indentmap

See L</new>

=head2 newline

See L</new>

=head2 placeholder_surround

See L</new>
