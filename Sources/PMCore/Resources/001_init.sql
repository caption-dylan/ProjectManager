PRAGMA foreign_keys = ON;
PRAGMA journal_mode = WAL;
PRAGMA busy_timeout = 5000;
BEGIN IMMEDIATE;

CREATE TABLE app_settings (
    key TEXT PRIMARY KEY NOT NULL,
    value TEXT NOT NULL,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);

CREATE TABLE project (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    name TEXT NOT NULL CHECK (length(trim(name)) > 0),
    folder_name TEXT NOT NULL CHECK (length(trim(folder_name)) > 0),
    root_path_snapshot TEXT,
    relative_path TEXT,
    source_type TEXT NOT NULL CHECK (source_type IN ('SCANNED','MANUAL','CONFIG_ONLY')),
    directory_state TEXT NOT NULL DEFAULT 'UNLINKED'
        CHECK (directory_state IN ('UNLINKED','PRESENT','MISSING','CONFLICT')),
    remark TEXT NOT NULL DEFAULT '',
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX uq_project_folder ON project(folder_name);
CREATE INDEX idx_project_name ON project(name COLLATE NOCASE, id);

CREATE TABLE project_excluded_directory (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    root_path TEXT NOT NULL,
    relative_path TEXT NOT NULL,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(root_path, relative_path)
);

CREATE TABLE project_repository (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    type TEXT NOT NULL CHECK (type IN ('API','ADMIN_API')),
    git_url TEXT,
    relative_path TEXT,
    clone_status TEXT NOT NULL DEFAULT 'NOT_CLONED' CHECK (clone_status IN
        ('NOT_CLONED','CLONING','SUCCESS','FAILURE','MISSING','NOT_GIT','CONFLICT')),
    clone_error TEXT,
    clone_log_path TEXT,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(project_id, type)
);

CREATE TABLE project_endpoint (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    environment TEXT NOT NULL CHECK (environment IN ('TEST','PROD')),
    type TEXT NOT NULL CHECK (type IN ('API','ADMIN_API','RUOYI_ADMIN','THINKPHP_ADMIN','H5','XXL_JOB','OTHER')),
    name TEXT NOT NULL,
    url TEXT NOT NULL,
    username TEXT,
    password TEXT,
    browser TEXT CHECK (browser IN ('CHROME','SAFARI')),
    remark TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_endpoint_project ON project_endpoint(project_id, environment, sort_num, id);

CREATE TABLE project_database (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    environment TEXT NOT NULL CHECK (environment IN ('TEST','PROD')),
    type TEXT NOT NULL CHECK (type IN ('MYSQL','REDIS','MONGODB','CLICKHOUSE')),
    name TEXT NOT NULL DEFAULT '',
    host TEXT NOT NULL,
    port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
    username TEXT,
    password TEXT,
    db_index INTEGER CHECK (db_index >= 0),
    extra_config TEXT NOT NULL DEFAULT '{}',
    remark TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (type = 'REDIS' OR db_index IS NULL)
);
CREATE INDEX idx_database_project ON project_database(project_id, environment, sort_num, id);

CREATE TABLE project_database_schema (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    database_id INTEGER NOT NULL REFERENCES project_database(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK (length(name) > 0),
    label TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(database_id, name)
);
CREATE INDEX idx_schema_sort ON project_database_schema(database_id, sort_num, id);

CREATE TABLE project_resource (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    environment TEXT NOT NULL CHECK (environment IN ('TEST','PROD')),
    name TEXT NOT NULL,
    content TEXT NOT NULL DEFAULT '',
    remark TEXT NOT NULL DEFAULT '',
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE INDEX idx_resource_project ON project_resource(project_id, environment, sort_num, id);

CREATE TABLE jenkins_server (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    project_id INTEGER NOT NULL REFERENCES project(id) ON DELETE CASCADE,
    base_url TEXT NOT NULL,
    view_url TEXT,
    username TEXT NOT NULL,
    password TEXT NOT NULL,
    auth_mode TEXT NOT NULL DEFAULT 'basic' CHECK (auth_mode IN ('basic','form')),
    allow_http INTEGER NOT NULL DEFAULT 0 CHECK (allow_http IN (0,1)),
    browser TEXT CHECK (browser IN ('CHROME','SAFARI')),
    retired INTEGER NOT NULL DEFAULT 0 CHECK (retired IN (0,1)),
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE UNIQUE INDEX uq_server_identity ON jenkins_server(project_id, base_url);

CREATE TABLE project_endpoint_login_config (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    endpoint_id INTEGER REFERENCES project_endpoint(id) ON DELETE CASCADE,
    server_id INTEGER REFERENCES jenkins_server(id) ON DELETE CASCADE,
    custom_enabled INTEGER NOT NULL DEFAULT 0 CHECK (custom_enabled IN (0,1)),
    login_path TEXT,
    username_selector TEXT,
    password_selector TEXT,
    submit_selector TEXT,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK ((endpoint_id IS NOT NULL AND server_id IS NULL) OR
           (endpoint_id IS NULL AND server_id IS NOT NULL)),
    UNIQUE(endpoint_id),
    UNIQUE(server_id)
);

CREATE TABLE jenkins_job (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    server_id INTEGER NOT NULL REFERENCES jenkins_server(id) ON DELETE CASCADE,
    repository_type TEXT NOT NULL CHECK (repository_type IN ('API','ADMIN_API')),
    job_name TEXT NOT NULL CHECK (length(job_name) > 0),
    job_url TEXT,
    branch_enabled INTEGER NOT NULL DEFAULT 0 CHECK (branch_enabled IN (0,1)),
    branch_parameter_name TEXT,
    binding_state TEXT NOT NULL DEFAULT 'PENDING' CHECK (binding_state IN ('PENDING','VALID','INVALID')),
    queue_timeout INTEGER NOT NULL DEFAULT 600 CHECK (queue_timeout >= 0),
    build_timeout INTEGER NOT NULL DEFAULT 0 CHECK (build_timeout >= 0),
    poll_interval INTEGER NOT NULL DEFAULT 2 CHECK (poll_interval > 0),
    connect_timeout INTEGER NOT NULL DEFAULT 10 CHECK (connect_timeout > 0),
    request_timeout INTEGER NOT NULL DEFAULT 60 CHECK (request_timeout > 0),
    retired INTEGER NOT NULL DEFAULT 0 CHECK (retired IN (0,1)),
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (branch_enabled = 0 OR (branch_parameter_name IS NOT NULL AND length(branch_parameter_name) > 0)),
    UNIQUE(server_id, job_name)
);
CREATE UNIQUE INDEX uq_job_slot ON jenkins_job(server_id, repository_type) WHERE retired = 0;
-- Service additionally enforces at most one active binding per project/repository_type,
-- even if several Jenkins server rows exist.

CREATE TABLE jenkins_job_parameter (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    job_id INTEGER NOT NULL REFERENCES jenkins_job(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK (length(name) > 0),
    type TEXT NOT NULL DEFAULT 'STRING',
    value TEXT,
    options_json TEXT NOT NULL DEFAULT '[]',
    required INTEGER NOT NULL DEFAULT 0 CHECK (required IN (0,1)),
    sort_num INTEGER NOT NULL DEFAULT 0,
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    UNIQUE(job_id, name)
);

CREATE TABLE jenkins_build_record (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    job_id INTEGER NOT NULL REFERENCES jenkins_job(id) ON DELETE CASCADE,
    project_name_snapshot TEXT NOT NULL,
    repository_type_snapshot TEXT NOT NULL CHECK (repository_type_snapshot IN ('API','ADMIN_API')),
    server_url_snapshot TEXT NOT NULL,
    job_name_snapshot TEXT NOT NULL,
    queue_id INTEGER CHECK (queue_id >= 0),
    queue_url TEXT,
    build_number INTEGER CHECK (build_number >= 0),
    build_url TEXT,
    branch TEXT,
    status TEXT NOT NULL CHECK (status IN ('SUBMITTING','QUEUED','RUNNING','SUCCESS','FAILURE','ABORTED','CANCELLED','UNSTABLE','NOT_BUILT','ERROR','UNKNOWN')),
    result TEXT,
    is_active INTEGER NOT NULL DEFAULT 1 CHECK (is_active IN (0,1)),
    error_code TEXT,
    error_message TEXT,
    log_offset INTEGER NOT NULL DEFAULT 0 CHECK (log_offset >= 0),
    log_file_length INTEGER NOT NULL DEFAULT 0 CHECK (log_file_length >= 0),
    log_path TEXT NOT NULL UNIQUE,
    submit_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    start_time TEXT,
    end_time TEXT,
    notification_sent INTEGER NOT NULL DEFAULT 0 CHECK (notification_sent IN (0,1)),
    create_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    update_time TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (status NOT IN ('SUBMITTING','QUEUED','RUNNING') OR is_active = 1),
    CHECK (status NOT IN ('SUCCESS','FAILURE','ABORTED','CANCELLED','UNSTABLE','NOT_BUILT','ERROR') OR is_active = 0)
);
CREATE UNIQUE INDEX uq_active_remote_job ON jenkins_build_record(server_url_snapshot, job_name_snapshot) WHERE is_active = 1;
CREATE INDEX idx_build_history ON jenkins_build_record(job_id, submit_time DESC, id DESC);
CREATE INDEX idx_build_active ON jenkins_build_record(is_active, id);
CREATE INDEX idx_build_queue ON jenkins_build_record(server_url_snapshot, queue_id);
CREATE UNIQUE INDEX uq_remote_build ON jenkins_build_record(server_url_snapshot, job_name_snapshot, build_number) WHERE build_number IS NOT NULL;

INSERT INTO app_settings(key, value) VALUES
    ('project_root_path',''),
    ('appearance_mode','system'),
    ('jenkins_script_mode','builtin'),
    ('jenkins_script_path',''),
    ('default_browser','CHROME'),
    ('default_terminal','TERMINAL'),
    ('default_cli','SHELL'),
    ('custom_cli_command',''),
    ('project_grid_mode','adaptive');

PRAGMA user_version = 1;
COMMIT;
