package database

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net"
	"time"

	"github.com/jackc/pgx/v5/pgconn"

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
		connectionErr := classifyConnectionError(pingErr)

		if db.Close() != nil {
			return errors.Join(
				connectionErr,
				errors.New("failed to close database handle"),
			)
		}

		return connectionErr
	}

	database = db

	return nil
}

// classifyConnectionError returns a safe diagnostic without exposing
// the underlying connection error or sensitive connection details.
func classifyConnectionError(err error) error {
	var pgErr *pgconn.PgError

	if errors.As(err, &pgErr) {
		switch pgErr.Code {
		case "28P01":
			return errors.New("PostgreSQL password authentication failed")
		case "28000":
			return errors.New("PostgreSQL authorization failed")
		case "3D000":
			return errors.New("PostgreSQL database does not exist")
		}
	}

	if errors.Is(err, context.DeadlineExceeded) {
		return errors.New("PostgreSQL connection timed out")
	}

	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return errors.New("PostgreSQL connection timed out")
	}

	return errors.New("failed to connect to PostgreSQL")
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
