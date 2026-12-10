package main

import (
	"context"
	"database/sql"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func createTestSQLite(t *testing.T) string {
	t.Helper()

	path := filepath.Join(t.TempDir(), "test #database.sqlite")

	db, err := sql.Open("sqlite3", path)
	if err != nil {
		t.Fatalf("failed to open test database: %v", err)
	}

	defer func() {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close test database")
		}
	}()

	_, err = db.Exec(`
		CREATE TABLE test_data (
			id INTEGER PRIMARY KEY,
			value TEXT NOT NULL
		);

		INSERT INTO test_data (id, value)
		VALUES (1, 'synthetic test data');
	`)
	if err != nil {
		t.Fatalf("failed to initialize test database: %v", err)
	}

	return path
}

func TestOpenSQLite(t *testing.T) {
	path := createTestSQLite(t)

	db, err := openSQLite(context.Background(), path)
	if err != nil {
		t.Fatalf("openSQLite() failed: %v", err)
	}

	defer func() {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close test database")
		}
	}()

	var value string

	err = db.QueryRow(`
		SELECT value
		FROM test_data
		WHERE id = 1
	`).Scan(&value)
	if err != nil {
		t.Fatalf("failed to read test data: %v", err)
	}

	if value != "synthetic test data" {
		t.Errorf("unexpected value: %q", value)
	}
}

func TestOpenSQLiteRejectsWrites(t *testing.T) {
	path := createTestSQLite(t)

	db, err := openSQLite(context.Background(), path)
	if err != nil {
		t.Fatalf("openSQLite() failed: %v", err)
	}

	defer func() {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close test database")
		}

	}()
	_, err = db.Exec(`
		INSERT INTO test_data (id, value)
		VALUES (2, 'unexpected write')
	`)

	if err == nil {
		t.Fatal("expected write to read-only database to fail")
	}

	var count int

	err = db.QueryRow("SELECT COUNT(*) FROM test_data").Scan(&count)
	if err != nil {
		t.Fatalf("failed to count rows: %v", err)
	}

	if count != 1 {
		t.Errorf("expected 1 row, got %d", count)
	}
}

func TestOpenSQLiteMissingFile(t *testing.T) {
	path := filepath.Join(t.TempDir(), "missing.sqlite")

	db, err := openSQLite(context.Background(), path)
	if db != nil {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close test database")
		}
	}

	if err == nil {
		t.Fatal("expected missing database to cause an error")
	}

	if err.Error() != "SQLite source file does not exist" {
		t.Fatalf("unexpected error: %v", err)
	}

	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("expected database file to remain nonexistent")
	}
}

func TestOpenSQLiteEmptyPath(t *testing.T) {
	db, err := openSQLite(context.Background(), "")
	if err == nil {
		if err := db.Close(); err != nil {
			t.Error("failed to close test database")
		}
		t.Fatal("expected empty path to cause an error")
	}
}

func TestPostgresDSN(t *testing.T) {
	cfg := validConfig()

	dsn := postgresDSN(cfg)

	uri, err := url.Parse(dsn)
	if err != nil {
		t.Fatal("failed to parse PostgreSQL DSN")
	}

	if uri.Scheme != "postgres" {
		t.Error("unexpected URI scheme")
	}

	if uri.Hostname() != cfg.PGHost {
		t.Error("unexpected PostgreSQL hostname")
	}

	if uri.Port() != cfg.PGPort {
		t.Error("unexpected PostgreSQL port")
	}

	if uri.Path != "/"+cfg.PGDatabase {
		t.Error("unexpected PostgreSQL database name")
	}

	if uri.User.Username() != cfg.PGUser {
		t.Error("unexpected PostgreSQL username")
	}

	password, present := uri.User.Password()
	if !present || password != cfg.PGPassword {
		t.Error("unexpected PostgreSQL password")
	}

	if uri.Query().Get("sslmode") != cfg.PGSSLMode {
		t.Error("unexpected PostgreSQL SSL mode")
	}
}

func TestPostgresDSNSpecialCharacters(t *testing.T) {
	cfg := validConfig()
	cfg.PGUser = "test@user"
	cfg.PGPassword = "synthetic@password:#?/%"

	uri, err := url.Parse(postgresDSN(cfg))
	if err != nil {
		t.Fatal("failed to parse PostgreSQL DSN")
	}

	if uri.User.Username() != cfg.PGUser {
		t.Error("username was not preserved")
	}

	password, present := uri.User.Password()
	if !present || password != cfg.PGPassword {
		t.Error("password was not preserved")
	}
}

func TestPostgresDSNIPv6(t *testing.T) {
	cfg := validConfig()
	cfg.PGHost = "::1"

	uri, err := url.Parse(postgresDSN(cfg))
	if err != nil {
		t.Fatal("failed to parse PostgreSQL DSN")
	}

	if uri.Hostname() != cfg.PGHost {
		t.Error("IPv6 hostname was not preserved")
	}

	if uri.Port() != cfg.PGPort {
		t.Error("unexpected PostgreSQL port")
	}
}

func TestOpenPostgresInvalidConfig(t *testing.T) {
	cfg := validConfig()
	cfg.PGHost = ""

	db, err := openPostgres(context.Background(), cfg)
	if err == nil {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close test database")
		}
		t.Fatal("expected invalid configuration to be rejected")
	}

	if !strings.Contains(err.Error(), "PGHOST") {
		t.Error("expected PostgreSQL host validation error")
	}

	if strings.Contains(err.Error(), cfg.PGPassword) {
		t.Error("error message exposed PostgreSQL password")
	}
}

func TestOpenSQLiteRejectsDirectory(t *testing.T) {
	path := t.TempDir()

	db, err := openSQLite(context.Background(), path)
	if db != nil {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close test database")
		}
	}

	if err == nil {
		t.Fatal("expected directory to be rejected")
	}

	if err.Error() != "SQLite source must be a regular file" {
		t.Fatalf("unexpected error: %v", err)
	}
}
