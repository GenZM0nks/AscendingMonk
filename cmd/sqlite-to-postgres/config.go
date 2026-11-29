package main

import (
	"fmt"
	"os"
	"strconv"
	"strings"
)

type config struct {
	SQLitePath string
	PGHost     string
	PGPort     string
	PGDatabase string
	PGUser     string
	PGPassword string
	PGSSLMode  string
}

func loadConfig() (config, error) {
	cfg := config{
		SQLitePath: os.Getenv("SQLITE_PATH"),
		PGHost:     os.Getenv("PGHOST"),
		PGPort:     os.Getenv("PGPORT"),
		PGDatabase: os.Getenv("PGDATABASE"),
		PGUser:     os.Getenv("PGUSER"),
		PGPassword: os.Getenv("PGPASSWORD"),
		PGSSLMode:  os.Getenv("PGSSLMODE"),
	}

	if err := cfg.validate(); err != nil {
		return config{}, err
	}

	return cfg, nil
}

func (cfg config) validate() error {
	required := []struct {
		name  string
		value string
	}{
		{"SQLITE_PATH", cfg.SQLitePath},
		{"PGHOST", cfg.PGHost},
		{"PGPORT", cfg.PGPort},
		{"PGDATABASE", cfg.PGDatabase},
		{"PGUSER", cfg.PGUser},
		{"PGPASSWORD", cfg.PGPassword},
		{"PGSSLMODE", cfg.PGSSLMode},
	}

	for _, variable := range required {
		if strings.TrimSpace(variable.value) == "" {
			return fmt.Errorf("%s is required", variable.name)
		}
	}

	port, err := strconv.Atoi(cfg.PGPort)
	if err != nil || port < 1 || port > 65535 {
		return fmt.Errorf("PGPORT must be between 1 and 65535")
	}

	switch cfg.PGSSLMode {
	case "disable", "require", "verify-ca", "verify-full":
		// Supported SSL modes.
	default:
		return fmt.Errorf("unsupported PGSSLMODE")
	}

	return nil
}
