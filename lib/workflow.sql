CREATE TABLE IF NOT EXISTS definitions (
    project TEXT NOT NULL, id TEXT NOT NULL, revision INTEGER NOT NULL,
    initial TEXT NOT NULL, published_at INTEGER NOT NULL,
    PRIMARY KEY (project, id, revision),
    FOREIGN KEY (project,id,revision,initial) REFERENCES states(project,definition,revision,name)
        DEFERRABLE INITIALLY DEFERRED
);
CREATE TABLE IF NOT EXISTS states (
    project TEXT NOT NULL, definition TEXT NOT NULL, revision INTEGER NOT NULL,
    name TEXT NOT NULL, terminal INTEGER NOT NULL CHECK (terminal IN (0,1)),
    PRIMARY KEY (project, definition, revision, name),
    FOREIGN KEY (project,definition,revision) REFERENCES definitions(project,id,revision)
);
CREATE TABLE IF NOT EXISTS edges (
    project TEXT NOT NULL, definition TEXT NOT NULL, revision INTEGER NOT NULL,
    source TEXT NOT NULL, name TEXT NOT NULL, destination TEXT NOT NULL,
    PRIMARY KEY (project, definition, revision, source, name),
    FOREIGN KEY (project,definition,revision,source) REFERENCES states(project,definition,revision,name),
    FOREIGN KEY (project,definition,revision,destination) REFERENCES states(project,definition,revision,name)
);
CREATE TABLE IF NOT EXISTS required_refs (
    project TEXT NOT NULL, definition TEXT NOT NULL, revision INTEGER NOT NULL,
    source TEXT NOT NULL, edge TEXT NOT NULL, name TEXT NOT NULL,
    PRIMARY KEY (project, definition, revision, source, edge, name),
    FOREIGN KEY (project,definition,revision,source,edge)
        REFERENCES edges(project,definition,revision,source,name)
);
CREATE TABLE IF NOT EXISTS instances (
    project TEXT NOT NULL, id TEXT NOT NULL, definition TEXT NOT NULL, revision INTEGER NOT NULL,
    state TEXT NOT NULL, sequence INTEGER NOT NULL DEFAULT 0, started_at INTEGER NOT NULL,
    PRIMARY KEY (project, id),
    FOREIGN KEY (project,definition,revision,state) REFERENCES states(project,definition,revision,name)
);
CREATE TABLE IF NOT EXISTS instance_refs (
    project TEXT NOT NULL, instance TEXT NOT NULL, name TEXT NOT NULL, ref TEXT NOT NULL,
    PRIMARY KEY (project,instance,name),
    FOREIGN KEY (project,instance) REFERENCES instances(project,id)
);
CREATE TABLE IF NOT EXISTS transitions (
    project TEXT NOT NULL, instance TEXT NOT NULL, sequence INTEGER NOT NULL CHECK (sequence > 0),
    operation_id TEXT NOT NULL, name TEXT NOT NULL, source TEXT NOT NULL, destination TEXT NOT NULL,
    applied_at INTEGER NOT NULL,
    PRIMARY KEY (project,instance,sequence),
    UNIQUE (project,instance,operation_id),
    FOREIGN KEY (project,instance) REFERENCES instances(project,id)
);
CREATE TABLE IF NOT EXISTS transition_refs (
    project TEXT NOT NULL, instance TEXT NOT NULL, sequence INTEGER NOT NULL, name TEXT NOT NULL, ref TEXT NOT NULL,
    PRIMARY KEY (project,instance,sequence,name),
    FOREIGN KEY (project,instance,sequence) REFERENCES transitions(project,instance,sequence)
);
CREATE TABLE IF NOT EXISTS handoffs (
    project TEXT NOT NULL, instance TEXT NOT NULL, sequence INTEGER NOT NULL CHECK (sequence >= 0),
    name TEXT NOT NULL, submission_key TEXT NOT NULL, ref TEXT NOT NULL, provider TEXT NOT NULL,
    queue_id TEXT, created_at INTEGER NOT NULL,
    PRIMARY KEY (project,instance,sequence,name),
    UNIQUE (project,submission_key),
    FOREIGN KEY (project,instance) REFERENCES instances(project,id)
);
CREATE TABLE IF NOT EXISTS handoff_inputs (
    project TEXT NOT NULL, submission_key TEXT NOT NULL, kind TEXT NOT NULL CHECK (kind IN ('tag','after')),
    value TEXT NOT NULL,
    PRIMARY KEY (project,submission_key,kind,value),
    FOREIGN KEY (project,submission_key) REFERENCES handoffs(project,submission_key)
);
CREATE TABLE IF NOT EXISTS visit_reservations (
    project TEXT NOT NULL, instance TEXT NOT NULL, sequence INTEGER NOT NULL, operation_id TEXT NOT NULL, name TEXT,
    PRIMARY KEY(project,instance,sequence),
    FOREIGN KEY(project,instance) REFERENCES instances(project,id)
);
CREATE TABLE IF NOT EXISTS child_requests (
    project TEXT NOT NULL, parent TEXT NOT NULL, visit INTEGER NOT NULL,
    child TEXT NOT NULL, until_state TEXT NOT NULL,
    PRIMARY KEY(project,child),
    FOREIGN KEY(project,parent) REFERENCES instances(project,id),
    FOREIGN KEY(project,child) REFERENCES instances(project,id) DEFERRABLE INITIALLY DEFERRED
);
CREATE INDEX IF NOT EXISTS children_by_visit ON child_requests(project,parent,visit);
CREATE TABLE IF NOT EXISTS child_conditions (
    project TEXT NOT NULL, child TEXT NOT NULL, name TEXT NOT NULL, ref TEXT NOT NULL,
    PRIMARY KEY(project,child,name),
    FOREIGN KEY(project,child) REFERENCES child_requests(project,child)
);
CREATE TABLE IF NOT EXISTS child_joins (
    project TEXT NOT NULL, parent TEXT NOT NULL, visit INTEGER NOT NULL,
    operation_id TEXT NOT NULL,
    PRIMARY KEY(project,parent,visit),
    FOREIGN KEY(project,parent,operation_id) REFERENCES transitions(project,instance,operation_id)
);
CREATE TABLE IF NOT EXISTS operator_decisions (
    project TEXT NOT NULL,
    id TEXT NOT NULL,
    instance TEXT NOT NULL,
    visit INTEGER NOT NULL,
    request TEXT NOT NULL CHECK(json_valid(request)),
    operation_id TEXT,
    response TEXT,
    PRIMARY KEY(project,id),
    UNIQUE(project,instance,visit),
    FOREIGN KEY(project,instance) REFERENCES instances(project,id),
    FOREIGN KEY(project,instance,operation_id) REFERENCES transitions(project,instance,operation_id)
);
CREATE TABLE IF NOT EXISTS workflow_recovery_decisions (
    project TEXT NOT NULL,
    id TEXT NOT NULL,
    instance TEXT NOT NULL,
    visit INTEGER NOT NULL,
    request TEXT NOT NULL CHECK(json_valid(request)),
    operation_id TEXT,
    response TEXT,
    PRIMARY KEY(project,id),
    FOREIGN KEY(project,instance) REFERENCES instances(project,id)
);
PRAGMA user_version=7;
