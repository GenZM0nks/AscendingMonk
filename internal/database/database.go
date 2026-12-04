package database

import (
	"context"
	"database/sql"
	"fmt"
	"time"

	// Register the PostgreSQL driver with database/sql.
	_ "github.com/jackc/pgx/v5/stdlib"
)

var database *sql.DB // Remove this global and refactor if / when we build a service layer

// Connect initializes the PostgreSQL connection using
// PostgreSQL environment variables.
func Connect() error {
	db, err := sql.Open("pgx", "")
	if err != nil {
		return fmt.Errorf("failed to initialize PostgreSQL connection")
	}

	ctx, cancel := context.WithTimeout(
		context.Background(),
		10*time.Second,
	)
	defer cancel()

	if pingErr := db.PingContext(ctx); pingErr != nil {
		if closeErr := db.Close(); closeErr != nil {
			return fmt.Errorf(
				"failed to connect to PostgreSQL and close database handle",
			)
		}

		return fmt.Errorf("failed to connect to PostgreSQL")
	}

	database = db

	return nil
}

// Close closes the database connection if `database` is initialized,
// blocking new requests and shutting down.
func Close() error {
	if database != nil {
		return database.Close()
	}

	return nil
}

// Query executes a parameterized query (like a SELECT), `query`,  using `args`
// and returns as many rows as match it.
func Query(query string, args ...any) (*sql.Rows, error) {
	if database == nil {
		return nil, fmt.Errorf("Database not initialized. Call Connect()")
	}

	return database.Query(query, args...)
}

// QueryRow executes a parameterized query (like a SELECT), `query`, using `args“
// which returns a single row
func QueryRow(query string, args ...any) *sql.Row {
	return database.QueryRow(query, args...)
}

// Execute executes a parameterized (INSERT, UPDATE, DELETE) query, `query`, using `args`
// without returning any rows
func Execute(query string, args ...any) (sql.Result, error) {
	if database == nil {
		return nil, fmt.Errorf("Database not initialized. Call Connect()")
	}

	return database.Exec(query, args...)
}

// SetDatabase sets the database instance in this file to _database.
func SetDatabase(_database *sql.DB) {
	database = _database
}
