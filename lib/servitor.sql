CREATE TABLE IF NOT EXISTS control (
    project TEXT PRIMARY KEY NOT NULL, paused INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS instance_policy (
    project TEXT NOT NULL, instance TEXT NOT NULL, policy TEXT NOT NULL,
    PRIMARY KEY (project,instance)
);
CREATE TABLE IF NOT EXISTS actions (
    id TEXT PRIMARY KEY NOT NULL, project TEXT NOT NULL, instance TEXT NOT NULL, sequence INTEGER NOT NULL,
    state TEXT NOT NULL, data TEXT NOT NULL, blocker TEXT, retry_at INTEGER,
    UNIQUE (project,instance,sequence)
);
CREATE INDEX IF NOT EXISTS actions_project ON actions(project,state,retry_at);
CREATE TABLE IF NOT EXISTS events (
    sequence INTEGER PRIMARY KEY, project TEXT NOT NULL, action TEXT NOT NULL REFERENCES actions(id),
    previous TEXT, state TEXT NOT NULL, event TEXT NOT NULL, detail TEXT, at INTEGER NOT NULL
);
CREATE INDEX IF NOT EXISTS events_project ON events(project,sequence);
CREATE TABLE IF NOT EXISTS task_workspaces (
    project TEXT NOT NULL, task TEXT NOT NULL, config TEXT NOT NULL,
    owner TEXT, revision TEXT, state TEXT NOT NULL DEFAULT 'open', blocker TEXT, retry_at INTEGER,
    PRIMARY KEY(project,task)
);
CREATE TABLE IF NOT EXISTS decisions (
    action TEXT PRIMARY KEY REFERENCES actions(id),
    project TEXT NOT NULL, subject TEXT NOT NULL, outcome TEXT NOT NULL,
    work_ref TEXT, spec_id TEXT, spec_revision INTEGER, observed_spec_revision INTEGER,
    policy_digest TEXT NOT NULL, authority TEXT NOT NULL, attempt TEXT, evidence TEXT,
    applicability TEXT NOT NULL
);
CREATE INDEX IF NOT EXISTS decisions_subject ON decisions(project,subject);
CREATE TABLE IF NOT EXISTS decision_basis (
    action TEXT NOT NULL REFERENCES decisions(action), operation TEXT NOT NULL,
    PRIMARY KEY(action,operation)
);
PRAGMA user_version=3;
