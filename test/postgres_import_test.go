package test

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"reflect"
	"testing"

	"github.com/GenZM0nks/AscendingMonk/internal/dataimport"
	_ "github.com/jackc/pgx/v5/stdlib"
	_ "github.com/mattn/go-sqlite3"
)

func openImportTarget(t *testing.T) *sql.DB {
	t.Helper()

	return openTestDatabase(t, importTestDatabase)
}

func openImportSource(t *testing.T) *sql.DB {
	t.Helper()

	db, err := sql.Open("sqlite3", ":memory:")
	if err != nil {
		t.Fatal(err)
	}

	db.SetMaxOpenConns(1)

	t.Cleanup(func() {
		if closeErr := db.Close(); closeErr != nil {
			t.Error("failed to close SQLite test database")
		}
	})

	fixture, err := os.ReadFile(
		"../internal/dataimport/testdata/fixture.sql",
	)
	if err != nil {
		t.Fatal(err)
	}

	if _, err := db.Exec(string(fixture)); err != nil {
		t.Fatal(err)
	}

	return db
}

func assertImportCounts(
	t *testing.T,
	db *sql.DB,
	wantUsers, wantPages, wantSessions int,
) {
	t.Helper()

	var users, pages, sessions int

	err := db.QueryRow(`
		SELECT
			(SELECT COUNT(*) FROM public.users),
			(SELECT COUNT(*) FROM public.pages),
			(SELECT COUNT(*) FROM public.session_tokens)
	`).Scan(&users, &pages, &sessions)

	if err != nil {
		t.Fatal("failed to verify target counts")
	}

	if users != wantUsers ||
		pages != wantPages ||
		sessions != wantSessions {
		t.Fatalf(
			"unexpected counts: users=%d pages=%d sessions=%d",
			users, pages, sessions,
		)
	}
}

func assertImportedUsers(
	t *testing.T,
	db *sql.DB,
	expected []dataimport.User,
) {
	t.Helper()

	rows, err := db.Query(`
		SELECT id, username, email, password, created_at
		FROM public.users
		ORDER BY id
	`)
	if err != nil {
		t.Fatal("failed to read imported users")
	}
	defer func() {
		if err := rows.Close(); err != nil {
			t.Error("failed to close imported user rows")
		}
	}()
	var actual []dataimport.User

	for rows.Next() {
		var user dataimport.User

		err := rows.Scan(
			&user.ID,
			&user.Username,
			&user.Email,
			&user.Password,
			&user.CreatedAt,
		)
		if err != nil {
			t.Fatal("failed to scan imported user")
		}

		user.CreatedAt = user.CreatedAt.UTC()
		actual = append(actual, user)
	}

	if err := rows.Err(); err != nil {
		t.Fatal("failed while reading imported users")
	}

	if !reflect.DeepEqual(expected, actual) {
		t.Fatal("imported user fields differ from source")
	}
}

func assertImportedPages(
	t *testing.T,
	db *sql.DB,
	expected []dataimport.Page,
) {
	t.Helper()

	// Look up pages by primary key rather than relying
	// on identical SQLite and PostgreSQL sort ordering.
	for _, want := range expected {
		var got dataimport.Page
		var updated sql.NullTime

		err := db.QueryRow(`
			SELECT title, url, language, last_updated, content
			FROM public.pages
			WHERE title = $1
		`, want.Title).Scan(
			&got.Title,
			&got.URL,
			&got.Language,
			&updated,
			&got.Content,
		)
		if err != nil {
			t.Fatal("failed to read imported page")
		}

		if updated.Valid {
			value := updated.Time.UTC()
			got.LastUpdated = &value
		}

		if !reflect.DeepEqual(want, got) {
			t.Fatal("imported page fields differ from source")
		}
	}
}

func TestPostgresImportSuccess(t *testing.T) {
	source := openImportSource(t)
	target := openImportTarget(t)

	ctx := context.Background()

	expected, err := dataimport.ReadSource(ctx, source)
	if err != nil {
		t.Fatal(err)
	}

	result, err := dataimport.Import(ctx, source, target)
	if err != nil {
		t.Fatal(err)
	}

	if result.Users != 3 ||
		result.Pages != 3 ||
		result.NextUserID != 11 {
		t.Fatalf("unexpected import result: %+v", result)
	}

	assertImportCounts(t, target, 3, 3, 0)
	assertImportedUsers(t, target, expected.Users)
	assertImportedPages(t, target, expected.Pages)

	var id int64

	err = target.QueryRow(`
		INSERT INTO public.users (
			username, email, password
		)
		VALUES (
			'new_synthetic_user',
			'new@example.invalid',
			'synthetic_hash'
		)
		RETURNING id
	`).Scan(&id)

	if err != nil {
		t.Fatal("failed to insert user after migration")
	}

	if id != 11 {
		t.Fatalf("expected generated ID 11, got %d", id)
	}
}

func TestPostgresImportRejectsRepeatedImport(t *testing.T) {
	source := openImportSource(t)
	target := openImportTarget(t)

	ctx := context.Background()

	expected, err := dataimport.ReadSource(ctx, source)
	if err != nil {
		t.Fatal(err)
	}

	if _, importErr := dataimport.Import(ctx, source, target); importErr != nil {
		t.Fatal(importErr)
	}

	_, err = dataimport.Import(ctx, source, target)

	if err == nil || err.Error() != "PostgreSQL target is not empty" {
		t.Fatal("expected populated target to be rejected")
	}

	assertImportCounts(t, target, 3, 3, 0)
	assertImportedUsers(t, target, expected.Users)
	assertImportedPages(t, target, expected.Pages)
}

func TestPostgresImportRollsBackFailedInsertion(t *testing.T) {
	source := openImportSource(t)
	target := openImportTarget(t)

	// PostgreSQL rejects NUL characters in text values.
	// SQLite permits them. This forces a target-side
	// failure after user insertion has taken place.
	_, err := source.Exec(`
		UPDATE pages
		SET content = 'invalid' || char(0) || 'content'
		WHERE language = 'da'
	`)
	if err != nil {
		t.Fatal(err)
	}

	ctx := context.Background()

	if _, readErr := dataimport.ReadSource(ctx, source); readErr != nil {
		t.Fatal("source should pass source-side validation")
	}

	if _, importErr := dataimport.Import(ctx, source, target); importErr == nil {
		t.Fatal("expected PostgreSQL insertion to fail")
	}

	assertImportCounts(t, target, 0, 0, 0)

	var lastValue int64
	var isCalled bool

	err = target.QueryRow(`
		SELECT last_value, is_called
		FROM public.users_id_seq
	`).Scan(&lastValue, &isCalled)

	if err != nil {
		t.Fatal("failed to inspect identity sequence")
	}

	if lastValue != 1 || isCalled {
		t.Fatal("identity sequence changed during failed import")
	}
}

func TestPostgresImportIdentityRestartRollback(t *testing.T) {
	target := openImportTarget(t)
	ctx := context.Background()

	tx, err := target.BeginTx(ctx, nil)
	if err != nil {
		t.Fatal("failed to begin transaction")
	}
	defer func() {
		if rollbackErr := tx.Rollback(); rollbackErr != nil &&
			!errors.Is(rollbackErr, sql.ErrTxDone) {
			t.Error("failed to roll back test transaction")
		}
	}()
	_, err = tx.ExecContext(ctx, `
		ALTER SEQUENCE public.users_id_seq
		RESTART WITH 11
	`)
	if err != nil {
		t.Fatal("failed to restart identity sequence")
	}

	var lastValue int64
	var isCalled bool

	err = tx.QueryRowContext(ctx, `
		SELECT last_value, is_called
		FROM public.users_id_seq
	`).Scan(&lastValue, &isCalled)

	if err != nil {
		t.Fatal("failed to inspect restarted sequence")
	}

	if lastValue != 11 || isCalled {
		t.Fatal("unexpected sequence state before rollback")
	}

	if rollbackErr := tx.Rollback(); rollbackErr != nil {
		t.Fatal("failed to roll back transaction")
	}

	err = target.QueryRowContext(ctx, `
		SELECT last_value, is_called
		FROM public.users_id_seq
	`).Scan(&lastValue, &isCalled)

	if err != nil {
		t.Fatal("failed to inspect sequence after rollback")
	}

	if lastValue != 1 || isCalled {
		t.Fatal("identity sequence restart was not rolled back")
	}
}
