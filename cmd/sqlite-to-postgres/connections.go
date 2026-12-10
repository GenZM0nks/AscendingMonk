package main

import (
	"context"
	"database/sql"
	"fmt"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"strings"
)

func sqliteReadOnlyDSN(path string) (string, error) {
	if strings.TrimSpace(path) == "" {
		return "", fmt.Errorf("SQLite path is required")
	}

	absolutePath, err := filepath.Abs(path)
	if err != nil {
		return "", fmt.Errorf("failed to resolve SQLite path")
	}

	uriPath := filepath.ToSlash(absolutePath)

	// Windows drive-letter paths require a leading slash
	// when represented as file URIs.
	if !strings.HasPrefix(uriPath, "/") {
		uriPath = "/" + uriPath
	}

	uri := url.URL{
		Scheme: "file",
		Path:   uriPath,
	}

	query := uri.Query()
	query.Set("mode", "ro")
	uri.RawQuery = query.Encode()

	return uri.String(), nil
}

func validateSQLiteSource(path string) error {
	if strings.TrimSpace(path) == "" {
		return fmt.Errorf("SQLite path is required")
	}

	info, err := os.Stat(path)
	if err != nil {
		if os.IsNotExist(err) {
			return fmt.Errorf("SQLite source file does not exist")
		}

		return fmt.Errorf("failed to inspect SQLite source file")
	}

	if !info.Mode().IsRegular() {
		return fmt.Errorf("SQLite source must be a regular file")
	}

	return nil
}

func openSQLite(ctx context.Context, path string) (*sql.DB, error) {
	if err := validateSQLiteSource(path); err != nil {
		return nil, err
	}

	dsn, err := sqliteReadOnlyDSN(path)
	if err != nil {
		return nil, err
	}

	db, err := sql.Open("sqlite3", dsn)
	if err != nil {
		return nil, fmt.Errorf("failed to open SQLite database")
	}

	db.SetMaxOpenConns(1)

	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("failed to connect to SQLite database")
	}

	return db, nil
}

func postgresDSN(cfg config) string {
	uri := url.URL{
		Scheme: "postgres",
		User:   url.UserPassword(cfg.PGUser, cfg.PGPassword),
		Host:   net.JoinHostPort(cfg.PGHost, cfg.PGPort),
		Path:   "/" + cfg.PGDatabase,
	}

	query := uri.Query()
	query.Set("sslmode", cfg.PGSSLMode)
	uri.RawQuery = query.Encode()

	return uri.String()
}

func openPostgres(ctx context.Context, cfg config) (*sql.DB, error) {
	if err := cfg.validate(); err != nil {
		return nil, err
	}

	db, err := sql.Open("pgx", postgresDSN(cfg))
	if err != nil {
		return nil, fmt.Errorf("failed to initialize PostgreSQL connection")
	}

	db.SetMaxOpenConns(1)

	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("failed to connect to PostgreSQL database")
	}

	return db, nil
}
