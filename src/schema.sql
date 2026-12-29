PRAGMA application_id = 1514877745;
PRAGMA user_version = 2;
CREATE TABLE notes (
  rowid INTEGER PRIMARY KEY,
  path TEXT NOT NULL UNIQUE,
  id TEXT NOT NULL,
  title TEXT NOT NULL,
  date TEXT NOT NULL,
  fingerprint INTEGER NOT NULL,
  kind TEXT NOT NULL DEFAULT ''
);
CREATE INDEX note_ids ON notes(id);
CREATE VIRTUAL TABLE docs USING fts5(title, body);
CREATE TABLE tags (note INTEGER REFERENCES notes ON DELETE CASCADE, tag TEXT COLLATE NOCASE);
CREATE INDEX tag_index ON tags(tag, note);
CREATE TABLE headings (note INTEGER REFERENCES notes ON DELETE CASCADE, subject TEXT);
CREATE TABLE links (note INTEGER REFERENCES notes ON DELETE CASCADE, target TEXT);
CREATE INDEX backlinks ON links(target, note);
CREATE TABLE tasks (note INTEGER REFERENCES notes ON DELETE CASCADE, line INTEGER, done INTEGER, text TEXT);
CREATE INDEX task_source ON tasks(note);
CREATE INDEX heading_source ON headings(note);
CREATE INDEX tag_source ON tags(note);
CREATE INDEX link_source ON links(note);
CREATE TRIGGER remove_doc AFTER DELETE ON notes BEGIN
    DELETE FROM docs WHERE rowid = old.rowid;
END;
