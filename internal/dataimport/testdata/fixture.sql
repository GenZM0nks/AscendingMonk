-- Synthetic SQLite database for migration testing.
-- Contains no production data or real credentials.

PRAGMA foreign_keys = ON;

BEGIN TRANSACTION;

CREATE TABLE users (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    username TEXT NOT NULL UNIQUE,
    email TEXT NOT NULL UNIQUE,
    password TEXT NOT NULL,
    created_at TIMESTAMP NOT NULL
);

CREATE TABLE pages (
    title TEXT PRIMARY KEY UNIQUE,
    url TEXT NOT NULL UNIQUE,
    language TEXT NOT NULL
        CHECK (language IN ('en', 'da')) DEFAULT 'en',
    last_updated TIMESTAMP,
    content TEXT NOT NULL
);

CREATE TABLE session_tokens (
    session_value TEXT PRIMARY KEY UNIQUE,
    csrf_value TEXT NOT NULL UNIQUE,
    created_at TIMESTAMP NOT NULL,
    user_id INTEGER NOT NULL,
    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
);

-- Users with nonconsecutive IDs and different UTC offsets.
INSERT INTO users (id, username, email, password, created_at)
VALUES
    (
        1,
        'alice',
        'alice@example.invalid',
        'synthetic_hash_alice',
        '2026-11-07 10:47:48.123456+00:00'
    ),
    (
        3,
        'bob',
        'bob@example.invalid',
        'synthetic_hash_bob',
        '2026-11-07 11:47:48.826436688+01:00'
    ),
    (
        7,
        'charlie',
        'charlie@example.invalid',
        'synthetic_hash_charlie',
        '2026-11-07 05:47:48.123456789-05:00'
    );

-- Advance the SQLite AUTOINCREMENT high-water mark.
INSERT INTO users (id, username, email, password, created_at)
VALUES (
    10,
    'deleted_user',
    'deleted@example.invalid',
    'synthetic_hash_deleted',
    '2026-11-07 12:00:00+00:00'
);

DELETE FROM users WHERE id = 10;

-- Pages with different languages and nullable timestamps.
INSERT INTO pages (title, url, language, last_updated, content)
VALUES
    (
        'Synthetic English page',
        'https://example.invalid/en',
        'en',
        '2026-11-07 12:30:00',
        'Synthetic English content'
    ),
    (
        'Synthetic Danish page',
        'https://example.invalid/da',
        'da',
        '2026-11-08 14:15:00',
        'Dansk indhold med æ, ø og å'
    ),
    (
        'Synthetic undated page',
        'https://example.invalid/undated',
        'en',
        NULL,
        'Synthetic content without a timestamp'
    );

-- Existing sessions must not be migrated.
INSERT INTO session_tokens (
    session_value,
    csrf_value,
    created_at,
    user_id
)
VALUES (
    'synthetic_session_token',
    'synthetic_csrf_token',
    '2026-11-07 12:00:00+00:00',
    1
);

COMMIT;
