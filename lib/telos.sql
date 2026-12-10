CREATE TABLE IF NOT EXISTS specs (
    id TEXT PRIMARY KEY NOT NULL,
    project TEXT NOT NULL,
    title TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    current_revision INTEGER NOT NULL,
    FOREIGN KEY (id, current_revision) REFERENCES spec_revisions(spec_id, revision)
        DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX IF NOT EXISTS telos_specs_project ON specs(project, created_at, id);

CREATE TABLE IF NOT EXISTS spec_revisions (
    spec_id TEXT NOT NULL REFERENCES specs(id),
    revision INTEGER NOT NULL CHECK (revision > 0),
    body TEXT NOT NULL,
    published_at INTEGER NOT NULL,
    PRIMARY KEY (spec_id, revision)
);

CREATE TABLE IF NOT EXISTS work_items (
    id TEXT PRIMARY KEY NOT NULL,
    spec_id TEXT NOT NULL,
    spec_revision INTEGER NOT NULL,
    created_at INTEGER NOT NULL,
    current_revision INTEGER NOT NULL,
    state TEXT NOT NULL DEFAULT 'open' CHECK (state IN ('open', 'accepted', 'superseded')),
    FOREIGN KEY (spec_id, spec_revision) REFERENCES spec_revisions(spec_id, revision),
    FOREIGN KEY (id, current_revision) REFERENCES work_revisions(work_id, revision)
        DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX IF NOT EXISTS telos_work_source ON work_items(spec_id, spec_revision, state);

CREATE TABLE IF NOT EXISTS work_revisions (
    work_id TEXT NOT NULL REFERENCES work_items(id),
    revision INTEGER NOT NULL CHECK (revision > 0),
    instructions TEXT NOT NULL,
    criteria TEXT NOT NULL,
    created_at INTEGER NOT NULL,
    PRIMARY KEY (work_id, revision)
);

CREATE TABLE IF NOT EXISTS executions (
    seq INTEGER PRIMARY KEY,
    project TEXT NOT NULL,
    id TEXT NOT NULL,
    work_id TEXT NOT NULL,
    work_revision INTEGER NOT NULL,
    queue_id TEXT,
    run_id TEXT,
    provider TEXT,
    model TEXT,
    started_at INTEGER,
    ended_at INTEGER,
    status TEXT NOT NULL DEFAULT 'pending'
        CHECK (status IN ('pending', 'running', 'succeeded', 'failed', 'cancelled')),
    UNIQUE (project, id),
    FOREIGN KEY (work_id, work_revision) REFERENCES work_revisions(work_id, revision),
    CHECK (started_at IS NULL OR ended_at IS NULL OR started_at <= ended_at)
);
CREATE INDEX IF NOT EXISTS telos_executions_work ON executions(work_id, seq);

CREATE TABLE IF NOT EXISTS evidence (
    id TEXT PRIMARY KEY NOT NULL,
    execution INTEGER NOT NULL REFERENCES executions(seq),
    kind TEXT NOT NULL,
    ref TEXT NOT NULL,
    note TEXT
);
CREATE INDEX IF NOT EXISTS telos_evidence_execution ON evidence(execution);

CREATE TABLE IF NOT EXISTS acceptances (
    work_id TEXT PRIMARY KEY NOT NULL,
    work_revision INTEGER NOT NULL,
    decided_at INTEGER NOT NULL,
    rationale TEXT NOT NULL,
    FOREIGN KEY (work_id, work_revision) REFERENCES work_revisions(work_id, revision)
);

CREATE TABLE IF NOT EXISTS acceptance_evidence (
    work_id TEXT NOT NULL REFERENCES acceptances(work_id),
    evidence_id TEXT NOT NULL REFERENCES evidence(id),
    PRIMARY KEY (work_id, evidence_id)
);

CREATE VIEW IF NOT EXISTS telos_work AS
    SELECT s.project, w.id, w.spec_id, w.spec_revision, w.created_at, w.state,
           w.current_revision, r.revision, r.instructions, r.criteria,
           r.created_at AS revision_created_at,
           'telos:work:' || w.id || ':' || r.revision AS ref
    FROM work_items w JOIN specs s ON s.id=w.spec_id
    JOIN work_revisions r ON r.work_id=w.id;

CREATE TABLE IF NOT EXISTS acceptance_authorities (
    work_id TEXT PRIMARY KEY NOT NULL REFERENCES acceptances(work_id),
    authority TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS spec_publications (
    project TEXT NOT NULL,
    operation_id TEXT NOT NULL,
    spec_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    PRIMARY KEY (project, operation_id),
    FOREIGN KEY (spec_id, revision) REFERENCES spec_revisions(spec_id, revision)
);
CREATE TABLE IF NOT EXISTS work_revision_tags (
    work_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    tags TEXT NOT NULL,
    PRIMARY KEY (work_id, revision),
    FOREIGN KEY (work_id, revision) REFERENCES work_revisions(work_id, revision)
);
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
CREATE TABLE IF NOT EXISTS telos_migrations (name TEXT PRIMARY KEY NOT NULL);
CREATE TABLE IF NOT EXISTS delivery_admissions (
    seq INTEGER PRIMARY KEY,
    project TEXT NOT NULL,
    id TEXT NOT NULL,
    interview TEXT NOT NULL,
    approval TEXT NOT NULL,
    proposal TEXT NOT NULL,
    spec_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    target TEXT NOT NULL,
    state TEXT NOT NULL DEFAULT 'queued'
        CHECK(state IN ('queued','delivered','satisfied','blocked','superseded')),
    source TEXT,
    reason TEXT,
    UNIQUE(project,id),
    UNIQUE(project,interview),
    UNIQUE(project,spec_id,revision),
    FOREIGN KEY(spec_id,revision) REFERENCES spec_revisions(spec_id,revision)
);
CREATE INDEX IF NOT EXISTS delivery_admissions_project ON delivery_admissions(project,state,seq);
CREATE TABLE IF NOT EXISTS publications (
    sequence INTEGER PRIMARY KEY,
    project TEXT NOT NULL,
    spec_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    operation_id TEXT,
    instance TEXT,
    visit INTEGER,
    approval TEXT,
    admission TEXT,
    UNIQUE(project,spec_id,revision),
    FOREIGN KEY(spec_id,revision) REFERENCES spec_revisions(spec_id,revision)
);
CREATE INDEX IF NOT EXISTS publications_by_project ON publications(project,sequence);
PRAGMA user_version=6;
