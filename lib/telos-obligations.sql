CREATE TABLE IF NOT EXISTS obligations (
    project TEXT NOT NULL, spec TEXT NOT NULL, revision INTEGER NOT NULL,
    obligation TEXT NOT NULL, criterion TEXT NOT NULL, scope TEXT NOT NULL, fingerprint TEXT NOT NULL,
    PRIMARY KEY(project,spec,revision,obligation)
);
CREATE TABLE IF NOT EXISTS assessments (
    seq INTEGER PRIMARY KEY, project TEXT NOT NULL, spec TEXT NOT NULL, revision INTEGER NOT NULL,
    obligation TEXT NOT NULL, fingerprint TEXT NOT NULL, source TEXT NOT NULL, status TEXT NOT NULL,
    evidence TEXT NOT NULL, operation TEXT NOT NULL, UNIQUE(project,operation)
);
CREATE INDEX IF NOT EXISTS assessment_subject ON assessments(project,spec,obligation,fingerprint,source,seq);
PRAGMA user_version=1;
