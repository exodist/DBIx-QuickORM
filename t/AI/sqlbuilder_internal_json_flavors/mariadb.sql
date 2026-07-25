CREATE TABLE documents(
    id      INTEGER NOT NULL PRIMARY KEY,
    payload JSON    NOT NULL CHECK(JSON_VALID(payload))
);
