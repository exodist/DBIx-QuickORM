CREATE TABLE notes (
    id    INTEGER PRIMARY KEY,
    token TEXT NOT NULL,
    stamp TEXT
);

CREATE TRIGGER notes_upd AFTER UPDATE OF token ON notes
BEGIN
    UPDATE notes SET stamp = 'DB:' || NEW.token WHERE id = NEW.id;
END;
