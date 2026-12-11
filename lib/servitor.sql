CREATE TABLE IF NOT EXISTS control (
    project TEXT PRIMARY KEY NOT NULL, paused INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS controller_drain (
    project TEXT PRIMARY KEY NOT NULL,
    state TEXT NOT NULL CHECK(state IN ('requested','completed'))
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
CREATE TABLE IF NOT EXISTS workflow_subscriptions (
    id INTEGER PRIMARY KEY,
    project TEXT NOT NULL,
    selection TEXT NOT NULL,
    subscription TEXT NOT NULL,
    digest TEXT NOT NULL,
    body TEXT NOT NULL,
    cursor INTEGER NOT NULL,
    through_sequence INTEGER
);
CREATE UNIQUE INDEX IF NOT EXISTS workflow_subscription_live
    ON workflow_subscriptions(project,selection,subscription) WHERE through_sequence IS NULL;
CREATE TABLE IF NOT EXISTS workflow_subscription_receipts (
    subscription INTEGER NOT NULL REFERENCES workflow_subscriptions(id),
    sequence INTEGER NOT NULL,
    instance TEXT,
    state TEXT NOT NULL CHECK(state IN ('ignored','pending','started','blocked')),
    detail TEXT,
    error TEXT,
    retry_at INTEGER,
    PRIMARY KEY(subscription,sequence)
);
CREATE TABLE IF NOT EXISTS workflow_brief_starts (
    project TEXT NOT NULL,
    instance TEXT NOT NULL,
    selection TEXT NOT NULL,
    definition TEXT NOT NULL,
    inputs TEXT NOT NULL,
    PRIMARY KEY(project,instance)
);
CREATE TABLE IF NOT EXISTS workflow_composer_starts (
    project TEXT NOT NULL,
    operation TEXT NOT NULL,
    instance TEXT NOT NULL,
    definition TEXT NOT NULL,
    request TEXT NOT NULL,
    inputs TEXT NOT NULL,
    PRIMARY KEY(project,operation)
);
ALTER TABLE workflow_composer_starts ADD COLUMN definitions TEXT;
ALTER TABLE workflow_composer_starts ADD COLUMN state TEXT NOT NULL DEFAULT 'queued'
    CHECK(state IN ('queued','started','blocked'));
ALTER TABLE workflow_composer_starts ADD COLUMN error TEXT;
ALTER TABLE workflow_composer_starts ADD COLUMN retry_at INTEGER;
CREATE INDEX workflow_composer_queue ON workflow_composer_starts(project,state,retry_at);
PRAGMA user_version=7;
