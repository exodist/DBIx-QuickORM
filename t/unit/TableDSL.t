# Test origin: AI
use Test2::V0 '!meta', '!pass';

BEGIN {
    require DBIx::QuickORM::Row;

    package Test::QORM::TableDSL::BaseRow;
    our @ISA = ('DBIx::QuickORM::Row');
    sub column { 'inherited row method' }

    $INC{'Test/QORM/TableDSL/BaseRow.pm'} = __FILE__;
}

{

    package Test::QORM::TableDSL::Widget;
    use DBIx::QuickORM type => 'table';

    use DBIx::QuickORM::TableDSL widgets => sub {
        column id => sub {
            primary_key;
            affinity 'numeric';
        };
        column updated => sub {
            on_update sub { return 'dsl update value' };
        };
    };

    sub column    { 'row method' }
    sub on_update { 'row update method' }
}

{

    package Test::QORM::TableDSL::Preferred;
    use DBIx::QuickORM type => 'table';

    use DBIx::QuickORM::TableDSL widgets => sub {
        row_class '+Test::QORM::TableDSL::BaseRow';
        column id => sub {
            primary_key;
            affinity 'numeric';
        };
    };
}

{

    package Test::QORM::TableDSL::ExplicitBegin;
    use DBIx::QuickORM type => 'table';

    BEGIN {
        table widgets => sub {
            row_class '+Test::QORM::TableDSL::BaseRow';
            column id => sub {
                primary_key;
                affinity 'numeric';
            };
        };
    }
}

isa_ok(
    'Test::QORM::TableDSL::Widget',
    ['DBIx::QuickORM::Row'],
    'the standalone table package is a row class',
);

is(
    Test::QORM::TableDSL::Widget->column,
    'row method',
    'a method declared after TableDSL is not removed or shadowed',
);
is(
    Test::QORM::TableDSL::Widget->on_update,
    'row update method',
    'a Row method named on_update remains independent of the earlier DSL declaration',
);

ok(
    !Test::QORM::TableDSL::Widget->can('affinity'),
    'the temporary table DSL is gone before later compilation continues',
);
ok(!Test::QORM::TableDSL::Widget->can('touch_on_update'), 'TableDSL removes the touch_on_update wrapper');

my $first  = Test::QORM::TableDSL::Widget->qorm_table;
my $second = Test::QORM::TableDSL::Widget->qorm_table;

is($first->{name},                                                     'widgets',                      'TableDSL passes the table name to the existing builder');
is($first->{row_class},                                                'Test::QORM::TableDSL::Widget', 'the package is installed as the row class');
is($first->{meta}->{columns}->{updated}->{meta}->{perl_on_update}->(), 'dsl update value',             'the earlier DSL on_update declaration produced Column metadata');
ref_is_not($first, $second, 'qorm_table still returns a deep clone');

for my $class (qw/Test::QORM::TableDSL::Preferred Test::QORM::TableDSL::ExplicitBegin/) {
    isa_ok($class, ['Test::QORM::TableDSL::BaseRow'], "$class uses the configured row base");
    is($class->column, 'inherited row method', "$class reveals the inherited method after cleanup");
    ok(!$class->can('affinity'), "$class removes the remaining temporary DSL");

    my $table = $class->qorm_table;
    is(
        $table,
        hash {
            field name      => 'widgets';
            field row_class => $class;
            field meta      => hash {
                field primary_key => ['id'];
                field columns     => hash {
                    field id => hash {
                        field meta => hash {
                            field affinity => 'numeric';
                            etc();
                        };
                        etc();
                    };
                    end();
                };
                etc();
            };
            etc();
        },
        "$class produces the expected finalized table metadata",
    );
}

my $missing_builder_ok = eval q{
    package Test::QORM::TableDSL::MissingBuilder;
    use DBIx::QuickORM::TableDSL missing => sub {};
    1;
};
my $missing_builder_err = $@;

ok(!$missing_builder_ok, 'TableDSL rejects a package without the table builder import');
like(
    $missing_builder_err,
    qr/requires 'use DBIx::QuickORM type => "table"' first, leaving 'builder' under its own name/,
    'the missing-import error identifies the prerequisite and the required name',
);

my $renamed_builder_ok = eval q{
    package Test::QORM::TableDSL::RenamedBuilder;
    use DBIx::QuickORM type => 'table', rename => {builder => 'qorm_builder'};
    use DBIx::QuickORM::TableDSL renamed => sub {};
    1;
};
my $renamed_builder_err = $@;

ok(!$renamed_builder_ok, 'TableDSL rejects a package that renamed the builder import');
like(
    $renamed_builder_err,
    qr/leaving 'builder' under its own name/,
    'the renamed-builder error names what the import must leave in place',
);

my $wrong_type_ok = eval q{
    package Test::QORM::TableDSL::WrongType;
    use DBIx::QuickORM;
    use DBIx::QuickORM::TableDSL wrong => sub {};
    1;
};
my $wrong_type_err = $@;

ok(!$wrong_type_ok, 'TableDSL rejects a builder imported for another type');
like(
    $wrong_type_err,
    qr/imported type 'orm'/,
    'the wrong-type error distinguishes itself from a missing import',
);

# Both forms load a row class with require. These two units make the same base
# loadable at runtime, textually before the declaration, so the only difference
# between them is the phase the declaration runs in.
my $compile_time_ok = eval q{
    package Test::QORM::TableDSL::CompileBase;
    our @ISA = ('DBIx::QuickORM::Row');
    $INC{'Test/QORM/TableDSL/CompileBase.pm'} = __FILE__;

    package Test::QORM::TableDSL::CompileTable;
    use DBIx::QuickORM type => 'table';
    use DBIx::QuickORM::TableDSL compile_late => sub {
        row_class '+Test::QORM::TableDSL::CompileBase';
        column id => sub { primary_key; affinity 'numeric' };
    };
    1;
};
my $compile_time_err = $@;

ok(!$compile_time_ok, 'TableDSL cannot reach a row base that becomes loadable at runtime');
like(
    $compile_time_err,
    qr/Could not load (?:row )?class '\+?Test::QORM::TableDSL::CompileBase'/,
    'the error reports the compile-time row-class loading boundary',
);

my $runtime_ok = eval q{
    package Test::QORM::TableDSL::RuntimeBase;
    our @ISA = ('DBIx::QuickORM::Row');
    $INC{'Test/QORM/TableDSL/RuntimeBase.pm'} = __FILE__;

    package Test::QORM::TableDSL::RuntimeTable;
    use DBIx::QuickORM type => 'table';
    table runtime_late => sub {
        row_class '+Test::QORM::TableDSL::RuntimeBase';
        column id => sub { primary_key; affinity 'numeric' };
    };
    1;
};
my $runtime_err = $@;

ok($runtime_ok, 'the runtime table() form reaches the same row base') or diag($runtime_err);
is(
    Test::QORM::TableDSL::RuntimeTable->qorm_table->{row_class},
    'Test::QORM::TableDSL::RuntimeTable',
    'the runtime form finalized the table it could not finalize at compile time',
);
isa_ok(
    'Test::QORM::TableDSL::RuntimeTable',
    ['Test::QORM::TableDSL::RuntimeBase'],
    'the runtime form reached the row base the compile-time form could not load',
);

done_testing;
