package test

import (
	"context"
	"database/sql"
	"net"
	"net/url"
	"os"
	"testing"
	"time"

	"github.com/GenZM0nks/AscendingMonk/internal/database"

	// Register the PostgreSQL driver with database/sql.
	_ "github.com/jackc/pgx/v5/stdlib"
)

const (
	appTestDatabase    = "ascendingmonk_app_test"
	importTestDatabase = "ascendingmonk_import_test"
)

// SetupTestDatabase prepares the application test database.
func SetupTestDatabase(t *testing.T) *sql.DB {
	t.Helper()

	db := openTestDatabase(t, appTestDatabase)

	database.SetDatabase(db)

	t.Cleanup(func() {
		database.SetDatabase(nil)
	})

	return db
}

func openTestDatabase(t *testing.T, databaseName string) *sql.DB {
	t.Helper()

	if databaseName != appTestDatabase &&
		databaseName != importTestDatabase {
		t.Fatal("database is not an approved Go test database")
	}

	password := os.Getenv("TEST_POSTGRES_PASSWORD")
	if password == "" {
		t.Fatal("TEST_POSTGRES_PASSWORD is required")
	}

	dsn := url.URL{
		Scheme: "postgres",
		User: url.UserPassword(
			"ascendingmonk_test",
			password,
		),
		Host: net.JoinHostPort("127.0.0.1", "5433"),
		Path: "/" + databaseName,
	}

	query := dsn.Query()
	query.Set("sslmode", "disable")
	dsn.RawQuery = query.Encode()

	db, err := sql.Open("pgx", dsn.String())
	if err != nil {
		t.Fatal("failed to open PostgreSQL test database")
	}

	t.Cleanup(func() {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close PostgreSQL test database")
		}
	})

	ctx, cancel := context.WithTimeout(
		context.Background(),
		10*time.Second,
	)
	defer cancel()

	var actualDatabase, actualUser string

	err = db.QueryRowContext(ctx, `
		SELECT current_database(), current_user
	`).Scan(&actualDatabase, &actualUser)

	if err != nil {
		t.Fatal("failed to connect to PostgreSQL test database")
	}

	if actualDatabase != databaseName ||
		actualUser != "ascendingmonk_test" {
		t.Fatal("could not verify test database identity")
	}

	resetTestDatabase(t, db)

	t.Cleanup(func() {
		resetTestDatabase(t, db)
	})

	return db
}

func resetTestDatabase(t *testing.T, db *sql.DB) {
	t.Helper()

	ctx, cancel := context.WithTimeout(
		context.Background(),
		10*time.Second,
	)
	defer cancel()

	_, err := db.ExecContext(ctx, `
		TRUNCATE TABLE
			public.session_tokens,
			public.pages,
			public.users
		RESTART IDENTITY
	`)

	if err != nil {
		t.Fatal("failed to reset PostgreSQL test database")
	}
}
