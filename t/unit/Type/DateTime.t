# Test origin: AI
use Test2::V0 '!meta', '!pass';
use DBI;
use Data::Dumper;
use File::Temp qw/tempdir/;

BEGIN {
    skip_all "DBD::SQLite, DateTime, and DateTime::Format::SQLite are required"
        unless eval { require DBD::SQLite; require DateTime; require DateTime::Format::SQLite; 1 };
}

use DBIx::QuickORM::Util qw/mask unmask masked/;
use DBIx::QuickORM::Type::DateTime;
require DBIx::QuickORM;

my $C = 'DBIx::QuickORM::Type::DateTime';

# ---- Util::Mask: lazy build, stringify-without-build, dump-hidden ----
subtest mask_basics => sub {
    my $built = 0;
    my $m     = mask(string => "display-only", generator => sub { $built++; bless {v => 42}, 'Foo::Wrapped' });

    is("$m",   "display-only", "stringifies to the display string");
    is($built, 0,              "generator NOT run by stringification");
    ok(masked($m),              "masked() is true for a mask");
    ok(!$m->qorm_mask_inflated, "not inflated yet");

    my $obj = unmask($m);
    is($built,    1,              "generator ran once on first use");
    is(ref($obj), 'Foo::Wrapped', "got the wrapped object");
    ok($m->qorm_mask_inflated, "now inflated");

    unmask($m);
    is($built, 1, "memoized - generator not run again");

    is("$m", "display-only", "still stringifies to the display string after inflation");

    unlike(Dumper($m), qr/Foo::Wrapped|v.*42/, "wrapped object stays out of Data::Dumper output");

    ok(!masked("plain"), "masked() false for a non-mask");
    is(unmask("plain"), "plain", "unmask() passes non-masks through");
};

# ---- DateTime type over a real SQLite db ----
my $dir = tempdir(CLEANUP => 1);
my $dsn = "dbi:SQLite:dbname=$dir/dt.sqlite";
{
    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    $dbh->do('CREATE TABLE events (id INTEGER PRIMARY KEY, created DATETIME)');
    $dbh->do('CREATE TABLE moments (id INTEGER PRIMARY KEY, d DATE, t TIME, y YEAR, ts DATETIME)');
    $dbh->do("INSERT INTO events (created) VALUES ('2020-01-02 03:04:05')");
    $dbh->disconnect;
}

my $con = DBIx::QuickORM->quick(credentials => {dsn => $dsn}, auto_types => ['DateTime']);

subtest lazy_inflate => sub {
    my ($row) = $con->handle('events')->all;
    my $v = $row->field('created');

    ok(masked($v),                                "datetime column inflated to a mask");
    ok($v->isa('DBIx::QuickORM::Type::DateTime'), "isa the type (no build needed)");
    ok(!$v->qorm_mask_inflated,                   "isa(type) did not build the DateTime");

    is("$v", '2020-01-02 03:04:05', "stringifies to the database string");
    ok(!$v->qorm_mask_inflated, "stringify did not build the DateTime");

    is($v->year, 2020, "delegates a method to the DateTime (builds it now)");
    ok($v->qorm_mask_inflated, "now built");
    ok($v->isa('DateTime'),    "isa('DateTime') via delegation");

    is("$v", '2020-01-02 03:04:05', "still the database string after the DateTime was built and used");
};

subtest deflate_without_build => sub {
    my ($row) = $con->handle('events')->all;
    my $v = $row->field('created');
    ok(!$v->qorm_mask_inflated, "fresh value not built");

    is($row->raw_field('created'), '2020-01-02 03:04:05', "deflates to the database string");
    ok(!$v->qorm_mask_inflated, "deflate did NOT build the DateTime");
};

subtest undef_conversions => sub {
    is($C->qorm_inflate(class => $C, value => undef), undef, "undef inflates to undef (SQL NULL)");
    is($C->qorm_deflate(class => $C, value => undef), undef, "undef deflates to undef (SQL NULL)");
};

subtest subtype_selection => sub {
    is($C->_subtype('DATE'),                   'date',     "DATE selects date formatting");
    is($C->_subtype('date not null'),          'date',     "a decorated date declaration selects date formatting");
    is($C->_subtype('YEAR(4)'),                'year',     "YEAR selects direct year formatting");
    is($C->_subtype('time(6)'),                'time',     "TIME selects clock-time formatting");
    is($C->_subtype('timetz'),                 'timetz',   "explicit timetz selects offset-aware time formatting");
    is($C->_subtype('time without time zone'), 'time',     "a decorated time declaration selects clock-time formatting");
    is($C->_subtype('timestamp'),              'datetime', "timestamp stays on full datetime formatting");
    is($C->_subtype('timestamptz'),            'datetime', "timestamptz stays on full datetime formatting");
    is($C->_subtype('datetime'),               'datetime', "datetime stays on full datetime formatting");
    is($C->_subtype('unrecognized'),           'datetime', "an unknown declaration uses full datetime formatting");
    is($C->_subtype(undef),                    'datetime', "missing SQL metadata uses full datetime formatting");
};

subtest formatter_dispatch => sub {
    my @calls;
    my $fmt = mock {} => (
        add => [
            parse_date => sub {
                push @calls => 'parse_date';
                return DateTime->new(year => 2020, month => 1, day => 2);
            },
            parse_time => sub {
                push @calls => 'parse_time';
                return DateTime->new(year => 1, hour => 3, minute => 4, second => 5);
            },
            parse_timetz => sub {
                push @calls => 'parse_timetz';
                return DateTime->new(year => 1, hour => 3, minute => 4, second => 5, time_zone => '-0500');
            },
            parse_datetime => sub {
                push @calls => 'parse_datetime';
                return DateTime->new(year => 2021);
            },
            format_date => sub {
                push @calls => 'format_date';
                return 'formatted-date';
            },
            format_time => sub {
                push @calls => 'format_time';
                return 'formatted-time';
            },
            format_timetz => sub {
                push @calls => 'format_timetz';
                return 'formatted-timetz';
            },
            format_datetime => sub {
                push @calls => 'format_datetime';
                return 'formatted-datetime';
            },
        ],
    );

    $C->_parse_dt($fmt, 'date',     'raw');
    $C->_parse_dt($fmt, 'time',     'raw');
    $C->_parse_dt($fmt, 'timetz',   'raw');
    $C->_parse_dt($fmt, 'datetime', 'raw');

    my $dt = DateTime->new(year => 1999);
    is($C->_format_dt($fmt, 'date',     $dt), 'formatted-date',     "date formatting uses format_date");
    is($C->_format_dt($fmt, 'time',     $dt), 'formatted-time',     "time formatting uses format_time");
    is($C->_format_dt($fmt, 'timetz',   $dt), 'formatted-timetz',   "timetz formatting uses format_timetz");
    is($C->_format_dt($fmt, 'datetime', $dt), 'formatted-datetime', "full formatting uses format_datetime");
    is(
        \@calls,
        [qw/parse_date parse_time parse_timetz parse_datetime format_date format_time format_timetz format_datetime/],
        "each subtype dispatches to its formatter-family operation",
    );
};

subtest timetz_falls_back_to_time_operations => sub {
    my @calls;
    my $fmt = mock {} => (
        add => [
            parse_time => sub {
                push @calls => 'parse_time';
                return DateTime->new(year => 1, hour => 3, minute => 4, second => 5);
            },
            format_time => sub {
                push @calls => 'format_time';
                return 'formatted-time';
            },
        ],
    );

    $C->_parse_dt($fmt, 'timetz', 'raw');
    is($C->_format_dt($fmt, 'timetz', DateTime->new(year => 1999)), 'formatted-time',             'timetz formatting falls back to format_time');
    is(\@calls,                                                     [qw/parse_time format_time/], 'timetz conversion falls back to ordinary time operations as a pair');
};

subtest timetz_specialized_operations_must_be_paired => sub {
    for my $partial (
        {
            name    => 'parse_timetz without format_timetz',
            methods => [
                parse_timetz => sub {
                    fail('unpaired parse_timetz is not used');
                    return DateTime->new(year => 1);
                },
            ],
        },
        {
            name    => 'format_timetz without parse_timetz',
            methods => [
                format_timetz => sub {
                    fail('unpaired format_timetz is not used');
                    return 'unpaired-format';
                },
            ],
        },
        )
    {
        subtest $partial->{name} => sub {
            my @calls;
            my $fmt = mock {} => (
                add => [
                    parse_time => sub {
                        push @calls => 'parse_time';
                        return DateTime->new(year => 1, hour => 3, minute => 4, second => 5);
                    },
                    format_time => sub {
                        push @calls => 'format_time';
                        return 'formatted-time';
                    },
                    @{$partial->{methods}},
                ],
            );

            $C->_parse_dt($fmt, 'timetz', 'raw');
            is($C->_format_dt($fmt, 'timetz', DateTime->new(year => 1999)), 'formatted-time',             'timetz formatting uses the ordinary time operation');
            is(\@calls,                                                     [qw/parse_time format_time/], 'timetz conversion uses ordinary time operations in both directions');
        };
    }
};

subtest postgresql_timetz_round_trip => sub {
    skip_all 'DateTime::Format::Pg is not available'
        unless eval { require DateTime::Format::Pg; 1 };

    my $dialect = mock {} => (
        add => [datetime_formatter => sub { 'DateTime::Format::Pg' }],
    );
    my $value = $C->qorm_inflate(
        class    => $C,
        dialect  => $dialect,
        sql_type => 'timetz',
        value    => '12:34:56-05',
    );
    my $dt = unmask($value);

    is($dt->time_zone->name, '-0500', 'PostgreSQL timetz parsing preserves its UTC offset');
    is(
        $C->qorm_deflate(
            class    => $C,
            dialect  => $dialect,
            sql_type => 'timetz',
            value    => $value,
        ),
        '12:34:56-0500',
        'PostgreSQL timetz formatting retains the offset through the public conversion path',
    );
};

subtest fallback_parsing_and_formatting => sub {
    my $fmt = mock {};

    is($C->_parse_dt($fmt, 'date', '2024-02-03')->ymd('-'), '2024-02-03', "date fallback parses strict ISO");
    like(
        dies { $C->_parse_dt($fmt, 'date', '2024-02-03 trailing') },
        qr/not a valid ISO date/,
        "date fallback rejects trailing data",
    );

    my $time = $C->_parse_dt($fmt, 'time', '12:34:56.123456789');
    is([$time->hour, $time->minute, $time->second],              [12, 34, 56], "time fallback parses the clock portion");
    is($time->nanosecond,                                        123456789,    "time fallback preserves nanosecond precision");
    is($C->_parse_iso_time('12:34:56.5')->nanosecond,            500000000,    "a short fraction is right-padded to nanoseconds");
    is($C->_parse_iso_time('12:34:56.123456789012')->nanosecond, 123456789,    "an overlong fraction is truncated to nanoseconds");

    my $fractional = DateTime->new(
        year       => 1,
        hour       => 12,
        minute     => 34,
        second     => 56,
        nanosecond => 123456000,
    );
    is($C->_format_dt($fmt, 'time', $fractional), '12:34:56.123456', "time fallback trims trailing fractional zeroes");
    is($C->_format_dt($fmt, 'date', $fractional), '0001-01-01',      "date fallback emits strict ISO");
    is($C->_format_dt($fmt, 'year', $fractional), 1,                 "year formatting returns the bare year");
    is($C->_parse_dt($fmt, 'year', '2026')->year, 2026, "year parsing never reaches a datetime formatter");
};

subtest mysql_time_fraction_round_trip => sub {
    skip_all 'DateTime::Format::MySQL is not available'
        unless eval { require DateTime::Format::MySQL; 1 };

    my $time = DateTime->new(
        year       => 1,
        hour       => 12,
        minute     => 34,
        second     => 56,
        nanosecond => 123456000,
    );
    my $raw = $C->_format_dt('DateTime::Format::MySQL', 'time', $time);
    is($raw, '12:34:56.123456', 'the MySQL formatter preserves TIME(6) microseconds');
    is(
        $C->_parse_dt('DateTime::Format::MySQL', 'time', $raw)->nanosecond,
        123456000,
        'the ISO parser fallback restores the formatter precision',
    );
};

subtest unsupported_time_durations => sub {
    like(
        dies { $C->_parse_iso_time('-01:00:00') },
        qr/negative or beyond-24-hour TIME durations are not supported/,
        "negative MySQL TIME durations get a specific diagnostic",
    );
    like(
        dies { $C->_parse_iso_time('24:00:00') },
        qr/beyond-24-hour TIME durations are not supported/,
        "beyond-24-hour MySQL TIME durations get a specific diagnostic",
    );
    like(
        dies { $C->_parse_iso_time('23:60:00') },
        qr/hours 00-23, minutes\/seconds 00-59/,
        "invalid clock minutes get the constrained clock diagnostic",
    );
    like(
        dies { $C->_parse_iso_time('23:59:59 trailing') },
        qr/not a valid clock time/,
        "time fallback rejects trailing data",
    );
};

subtest sqlite_subtype_round_trip => sub {
    my $dt = DateTime->new(
        year   => 2022,
        month  => 11,
        day    => 12,
        hour   => 6,
        minute => 7,
        second => 8,
    );
    my $row = $con->handle('moments')->insert({d => $dt, t => $dt, y => $dt, ts => $dt});

    is(unmask($row->field('d'))->ymd('-'), '2022-11-12', "DATE round-trips as a date");
    is(unmask($row->field('t'))->hms(':'), '06:07:08',   "TIME round-trips as a clock time");
    is(unmask($row->field('y'))->year,     2022,         "YEAR round-trips as a bare year");
    is(unmask($row->field('ts'))->year,    2022,         "DATETIME retains full datetime behavior");

    my $dbh = DBI->connect($dsn, '', '', {RaiseError => 1, PrintError => 0});
    my ($date, $time, $year, $datetime) = $dbh->selectrow_array(
        'SELECT d, t, y, ts FROM moments WHERE id = ?',
        undef,
        $row->field('id'),
    );
    $dbh->disconnect;

    is($date,     '2022-11-12',          "DATE stores only the date");
    is($time,     '06:07:08',            "TIME stores only the clock time");
    is($year,     '2022',                "YEAR stores only the year");
    is($datetime, '2022-11-12 06:07:08', "DATETIME stores the full value");
};

subtest round_trip => sub {
    my $new = $con->insert(events => {created => '1999-12-31 23:59:59'});
    my $id  = $new->field('id');

    my $got = $con->by_id(events => $id)->field('created');
    is("$got", '1999-12-31 23:59:59', "inserted datetime round-trips");
};

subtest clone_uses_raw_datetime_values => sub {
    my ($row) = $con->handle('events')->where({id => 1})->all;
    my $clone;

    ok(lives { $clone = $row->clone }, "a row with a lazy DateTime mask can be cloned");
    is($clone->raw_pending_field('created'), '2020-01-02 03:04:05', "the clone stages the raw datetime string");
    is("" . $clone->field('created'),        '2020-01-02 03:04:05', "the clone inflates its own datetime value");

    my $null = $con->insert(events => {created => undef});
    ok(lives { $clone = $null->clone },             "a row with a NULL typed field can be cloned");
    ok(exists($clone->pending_raw_data->{created}), "the clone retains the NULL field");
    is($clone->raw_pending_field('created'), undef, "the cloned NULL remains raw SQL NULL");
};

done_testing;
