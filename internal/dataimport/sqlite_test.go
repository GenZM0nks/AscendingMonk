package dataimport

import (
	"context"
	"database/sql"
	"os"
	"testing"

	_ "github.com/mattn/go-sqlite3"
)

func openFixture(t *testing.T) *sql.DB {
	t.Helper()

	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}

	db.SetMaxOpenConns(1)

	t.Cleanup(func() {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close SQLite fixture")
		}
	})

	fixture, err := os.ReadFile("testdata/fixture.sql")
	if err != nil {
		t.Fatal(err)
	}

	if _, err := db.Exec(string(fixture)); err != nil {
		t.Fatal(err)
	}

	return db
}

func TestReadSource(t *testing.T) {
	db := openFixture(t)

	data, err := ReadSource(context.Background(), db)
	if err != nil {
		t.Fatal(err)
	}

	if len(data.Users) != 3 {
		t.Fatalf("expected 3 users, got %d", len(data.Users))
	}

	if len(data.Pages) != 3 {
		t.Fatalf("expected 3 pages, got %d", len(data.Pages))
	}

	if data.UserHighWater != 10 {
		t.Fatalf("unexpected high-water mark: %d", data.UserHighWater)
	}

	assertSourceUsers(t, data.Users)
	assertSourcePages(t, data.Pages)
}

func assertSourceUsers(t *testing.T, users []User) {
	t.Helper()

	expectedIDs := []int64{1, 3, 7}

	for i, user := range users {
		if user.ID != expectedIDs[i] {
			t.Fatalf("unexpected user ID: %d", user.ID)
		}
	}

	if users[0].Password != "synthetic_hash_alice" {
		t.Fatal("password hash was not preserved")
	}
}

func assertSourcePages(t *testing.T, pages []Page) {
	t.Helper()

	var nullTimestamps int
	var foundDanishPage bool

	for _, page := range pages {
		if page.LastUpdated == nil {
			nullTimestamps++
		}

		if page.Language == "da" {
			foundDanishPage = true

			if page.Content != "Dansk indhold med æ, ø og å" {
				t.Fatal("Danish content was not preserved")
			}
		}
	}

	if nullTimestamps != 1 {
		t.Fatalf("expected 1 NULL page timestamp, got %d", nullTimestamps)
	}

	if !foundDanishPage {
		t.Fatal("Danish page was not found")
	}
}

func TestReadSourceRejectsInvalidUserTimestamp(t *testing.T) {
	db := openFixture(t)

	_, err := db.Exec(`
		UPDATE users
		SET created_at = 'invalid'
		WHERE id = 1
	`)
	if err != nil {
		t.Fatal(err)
	}

	if _, err := ReadSource(context.Background(), db); err == nil {
		t.Fatal("expected invalid user timestamp to be rejected")
	}
}

func TestReadSourceRejectsInvalidPageTimestamp(t *testing.T) {
	db := openFixture(t)

	_, err := db.Exec(`
		UPDATE pages
		SET last_updated = 'invalid'
		WHERE language = 'da'
	`)
	if err != nil {
		t.Fatal(err)
	}

	if _, err := ReadSource(context.Background(), db); err == nil {
		t.Fatal("expected invalid page timestamp to be rejected")
	}
}

func TestReadSourceRejectsMissingSchema(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}

	defer func() {
		if err := db.Close(); err != nil {
			t.Error("failed to close test database")
		}
	}()
	if _, err := ReadSource(context.Background(), db); err == nil {
		t.Fatal("expected missing schema to be rejected")
	}
}

func TestReadSourceRejectsNullUserTimestamp(t *testing.T) {
	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}
	defer func() {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close test database")
		}
	}()
	_, err = db.Exec(`
		CREATE TABLE users (
			id INTEGER PRIMARY KEY AUTOINCREMENT,
			username TEXT NOT NULL UNIQUE,
			email TEXT NOT NULL UNIQUE,
			password TEXT NOT NULL,
			created_at TIMESTAMP
		);

		INSERT INTO users (
			id, username, email, password, created_at
		)
		VALUES (
			1,
			'synthetic_user',
			'user@example.invalid',
			'synthetic_hash',
			NULL
		);
	`)
	if err != nil {
		t.Fatal(err)
	}

	_, err = ReadSource(context.Background(), db)

	if err == nil {
		t.Fatal("expected NULL user timestamp to be rejected")
	}

	if err.Error() != "user ID 1 has a NULL creation timestamp" {
		t.Fatalf("unexpected error: %v", err)
	}
}
