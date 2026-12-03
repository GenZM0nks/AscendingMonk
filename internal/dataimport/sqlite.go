// Package dataimport implements SQLite-to-PostgreSQL data migration.
package dataimport

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"time"
)

// User represents an existing SQLite user.
type User struct {
	ID        int64
	Username  string
	Email     string
	Password  string
	CreatedAt time.Time
}

// Page represents an existing SQLite page.
type Page struct {
	Title       string
	URL         string
	Language    string
	LastUpdated *time.Time
	Content     string
}

// SourceData contains the records selected for migration.
type SourceData struct {
	Users         []User
	Pages         []Page
	UserHighWater int64
}

// ReadSource reads and validates data in a single SQLite transaction.
func ReadSource(ctx context.Context, db *sql.DB) (data SourceData, returnErr error) {
	tx, err := db.BeginTx(ctx, &sql.TxOptions{ReadOnly: true})
	if err != nil {
		return SourceData{}, fmt.Errorf("failed to begin SQLite transaction")
	}

	defer func() {
		if rollbackErr := tx.Rollback(); rollbackErr != nil &&
			!errors.Is(rollbackErr, sql.ErrTxDone) {
			data = SourceData{}
			returnErr = errors.Join(
				returnErr,
				fmt.Errorf("failed to roll back SQLite transaction"),
			)
		}

	}()

	users, err := readUsers(ctx, tx)
	if err != nil {
		return SourceData{}, err
	}

	pages, err := readPages(ctx, tx)
	if err != nil {
		return SourceData{}, err
	}

	highWater, err := readUserHighWater(ctx, tx)
	if err != nil {
		return SourceData{}, err
	}

	if err := tx.Commit(); err != nil {
		return SourceData{}, fmt.Errorf("failed to complete SQLite transaction")
	}

	return SourceData{
		Users:         users,
		Pages:         pages,
		UserHighWater: highWater,
	}, nil
}

func readUsers(ctx context.Context, tx *sql.Tx) (result []User, returnErr error) {
	rows, err := tx.QueryContext(ctx, `
		SELECT id, username, email, password,
		       CAST(created_at AS TEXT)
		FROM users
		ORDER BY id
	`)
	if err != nil {
		return nil, fmt.Errorf("failed to query SQLite users")
	}

	defer func() {
		if closeErr := rows.Close(); closeErr != nil {
			result = nil
			returnErr = errors.Join(
				returnErr,
				fmt.Errorf("failed to close SQLite user rows"),
			)
		}
	}()

	var users []User

	for rows.Next() {
		var user User
		var createdAt sql.NullString

		if scanErr := rows.Scan(
			&user.ID,
			&user.Username,
			&user.Email,
			&user.Password,
			&createdAt,
		); scanErr != nil {
			return nil, fmt.Errorf("failed to read SQLite user")
		}

		if !createdAt.Valid {
			return nil, fmt.Errorf(
				"user ID %d has a NULL creation timestamp",
				user.ID,
			)
		}

		user.CreatedAt, err = parseUserTimestamp(createdAt.String)
		if err != nil {
			return nil, fmt.Errorf(
				"user ID %d: %w", user.ID, err,
			)
		}

		users = append(users, user)
	}

	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("failed while reading SQLite users")
	}

	return users, nil
}

func readPages(ctx context.Context, tx *sql.Tx) (result []Page, returnErr error) {
	rows, err := tx.QueryContext(ctx, `
		SELECT title, url, language,
		       CAST(last_updated AS TEXT), content
		FROM pages
		ORDER BY title
	`)
	if err != nil {
		return nil, fmt.Errorf("failed to query SQLite pages")
	}

	defer func() {
		if err := rows.Close(); err != nil {
			result = nil
			returnErr = errors.Join(
				returnErr,
				fmt.Errorf("failed to close SQLite page rows"),
			)
		}
	}()

	var pages []Page

	for rows.Next() {
		var page Page
		var lastUpdated sql.NullString

		if err := rows.Scan(
			&page.Title,
			&page.URL,
			&page.Language,
			&lastUpdated,
			&page.Content,
		); err != nil {
			return nil, fmt.Errorf("failed to read SQLite page")
		}

		if page.Language != "en" && page.Language != "da" {
			return nil, fmt.Errorf("unsupported page language")
		}

		if lastUpdated.Valid {
			parsed, err := parsePageTimestamp(lastUpdated.String)
			if err != nil {
				return nil, err
			}

			page.LastUpdated = &parsed
		}

		pages = append(pages, page)
	}

	if err := rows.Err(); err != nil {
		return nil, fmt.Errorf("failed while reading SQLite pages")
	}

	return pages, nil
}

func readUserHighWater(ctx context.Context, tx *sql.Tx) (int64, error) {
	var highWater int64

	err := tx.QueryRowContext(ctx, `
		SELECT MAX(
			COALESCE(
				(SELECT MAX(seq) FROM sqlite_sequence WHERE name = 'users'),
				0
			),
			COALESCE((SELECT MAX(id) FROM users), 0)
		)
	`).Scan(&highWater)

	if err != nil {
		return 0, fmt.Errorf("failed to read SQLite user high-water mark")
	}

	return highWater, nil
}
