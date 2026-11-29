package main

import "testing"

func validConfig() config {
	return config{
		SQLitePath: "test.sqlite",
		PGHost:     "postgres",
		PGPort:     "5432",
		PGDatabase: "ascendingmonk_test",
		PGUser:     "test_user",
		PGPassword: "synthetic_test_password",
		PGSSLMode:  "disable",
	}
}

func TestConfigValidate(t *testing.T) {
	tests := []struct {
		name    string
		modify  func(*config)
		wantErr bool
	}{
		{
			name:    "valid configuration",
			modify:  func(_ *config) {},
			wantErr: false,
		},
		{
			name:    "missing SQLite path",
			modify:  func(cfg *config) { cfg.SQLitePath = "" },
			wantErr: true,
		},
		{
			name:    "missing PostgreSQL host",
			modify:  func(cfg *config) { cfg.PGHost = "" },
			wantErr: true,
		},
		{
			name:    "missing PostgreSQL port",
			modify:  func(cfg *config) { cfg.PGPort = "" },
			wantErr: true,
		},
		{
			name:    "missing database name",
			modify:  func(cfg *config) { cfg.PGDatabase = "" },
			wantErr: true,
		},
		{
			name:    "missing username",
			modify:  func(cfg *config) { cfg.PGUser = "" },
			wantErr: true,
		},
		{
			name:    "missing password",
			modify:  func(cfg *config) { cfg.PGPassword = "" },
			wantErr: true,
		},
		{
			name:    "missing SSL mode",
			modify:  func(cfg *config) { cfg.PGSSLMode = "" },
			wantErr: true,
		},
		{
			name:    "non-numeric port",
			modify:  func(cfg *config) { cfg.PGPort = "abc" },
			wantErr: true,
		},
		{
			name:    "port below valid range",
			modify:  func(cfg *config) { cfg.PGPort = "0" },
			wantErr: true,
		},
		{
			name:    "port above valid range",
			modify:  func(cfg *config) { cfg.PGPort = "65536" },
			wantErr: true,
		},
		{
			name:    "unsupported SSL mode",
			modify:  func(cfg *config) { cfg.PGSSLMode = "invalid" },
			wantErr: true,
		},
		{
			name:    "SSL fallback not permitted",
			modify:  func(cfg *config) { cfg.PGSSLMode = "prefer" },
			wantErr: true,
		},
		{
			name:    "verified SSL connection",
			modify:  func(cfg *config) { cfg.PGSSLMode = "verify-full" },
			wantErr: false,
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			cfg := validConfig()
			tt.modify(&cfg)

			err := cfg.validate()

			if (err != nil) != tt.wantErr {
				t.Errorf("validate() error = %v, wantErr = %v",
					err, tt.wantErr)
			}
		})
	}
}

func TestLoadConfig(t *testing.T) {
	t.Setenv("SQLITE_PATH", "test.sqlite")
	t.Setenv("PGHOST", "postgres")
	t.Setenv("PGPORT", "5432")
	t.Setenv("PGDATABASE", "ascendingmonk_test")
	t.Setenv("PGUSER", "test_user")
	t.Setenv("PGPASSWORD", "synthetic_test_password")
	t.Setenv("PGSSLMODE", "disable")

	cfg, err := loadConfig()
	if err != nil {
		t.Fatalf("loadConfig() failed: %v", err)
	}

	if cfg != validConfig() {
		t.Error("loaded configuration does not match expected configuration")
	}
}
