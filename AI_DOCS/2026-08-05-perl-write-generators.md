# Perl write-generator result contract

## Trigger

The update-hook design introduced `perl_on_update`, but existing
`perl_default` callbacks had an incompatible scalar-context contract. A bare
return collapsed to `undef`, multiple returns silently collapsed to the final
value, and the metadata gate used truthiness. Keeping those differences would
make two similarly named write generators behave differently and make skip
semantics impossible for Perl defaults.

## Decision

All Perl write generators use one list-context result contract:

- no values skip the field;
- exactly one value supplies it, including `undef` as SQL NULL and false
  values as ordinary data;
- multiple values croak before SQL;
- an explicit caller field wins by key existence and suppresses the relevant
  callback;
- a plain value uses the normal Type validation/deflation pipeline, while a
  recognized literal-write value uses the existing literal SQL pipeline.

The final generated payload, rather than the caller's initial payload, decides
whether an insert is empty and whether a literal requires immediate readback.
This permits an empty input hash when generators supply the write and ensures a
generated literal is never published as though it were stored data.

Defined generator metadata must be a coderef. A shared Handle helper owns
result normalization so `perl_default` and `perl_on_update` cannot drift.
Generators run during statement preparation; conditional writes may not use a
generated value, and callback side effects do not prove that an arm executed.

## Compatibility

This deliberately changes `perl_default`: a bare `return` now skips instead of
writing NULL, while `return undef` still writes NULL. Multiple results now fail
instead of silently using scalar-context collapse. Zero and the empty string
remain real generated values.
