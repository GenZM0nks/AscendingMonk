// Package main implements the standalone SQLite-to-PostgreSQL data importer.
package main

import (
	"context"
	"log"
	"os"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"
	_ "github.com/mattn/go-sqlite3"
)

const connectionTimeout = 10 * time.Second

func main() {
	log.Println("SQLite-to-PostgreSQL importer")

	if err := run(); err != nil {
		log.Printf("Importer failed: %v", err)
		os.Exit(1)
	}
}

func run() error {
	cfg, err := loadConfig()
	if err != nil {
		return err
	}

	log.Println("Configuration validated successfully")

	ctx := context.Background()

	sqliteCtx, cancelSQLite := context.WithTimeout(
		ctx, connectionTimeout,
	)

	sqliteDB, err := openSQLite(sqliteCtx, cfg.SQLitePath)
	cancelSQLite()

	if err != nil {
		return err
	}
	defer sqliteDB.Close()

	log.Println("SQLite connection established (read-only)")

	postgresCtx, cancelPostgres := context.WithTimeout(
		ctx, connectionTimeout,
	)

	postgresDB, err := openPostgres(postgresCtx, cfg)
	cancelPostgres()

	if err != nil {
		return err
	}
	defer postgresDB.Close()

	log.Println("PostgreSQL connection established")
	log.Println("Connection checks completed; no data imported")

	return nil
}
