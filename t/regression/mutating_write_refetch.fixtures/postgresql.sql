CREATE TABLE notes (
    id    INTEGER PRIMARY KEY,
    token TEXT NOT NULL,
    stamp TEXT
);

CREATE FUNCTION notes_set_stamp() RETURNS trigger AS $$
BEGIN
    NEW.stamp := 'DB:' || NEW.token;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER notes_bu BEFORE UPDATE ON notes
    FOR EACH ROW EXECUTE PROCEDURE notes_set_stamp();
