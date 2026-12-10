package database

import (
	"context"
	"errors"
	"fmt"
	"net"
	"os"
	"testing"

	"github.com/jackc/pgx/v5/pgconn"
)

func TestClassifyConnectionError(t *testing.T) {
	const sensitiveMessage = "password=synthetic_secret"

	tests := []struct {
		name string
		err  error
		want string
	}{
		{
			name: "invalid password",
			err: &pgconn.PgError{
				Code:    "28P01",
				Message: sensitiveMessage,
			},
			want: "PostgreSQL password authentication failed",
		},
		{
			name: "authorization failure",
			err: &pgconn.PgError{
				Code:    "28000",
				Message: sensitiveMessage,
			},
			want: "PostgreSQL authorization failed",
		},
		{
			name: "missing database",
			err: &pgconn.PgError{
				Code:    "3D000",
				Message: sensitiveMessage,
			},
			want: "PostgreSQL database does not exist",
		},
		{
			name: "wrapped PostgreSQL error",
			err: fmt.Errorf(
				"connection failed: %w",
				&pgconn.PgError{
					Code:    "28P01",
					Message: sensitiveMessage,
				},
			),
			want: "PostgreSQL password authentication failed",
		},
		{
			name: "context deadline exceeded",
			err:  context.DeadlineExceeded,
			want: "PostgreSQL connection timed out",
		},
		{
			name: "wrapped deadline exceeded",
			err: fmt.Errorf(
				"connection failed: %w",
				context.DeadlineExceeded,
			),
			want: "PostgreSQL connection timed out",
		},
		{
			name: "network timeout",
			err: &net.OpError{
				Op:  "dial",
				Net: "tcp",
				Err: os.ErrDeadlineExceeded,
			},
			want: "PostgreSQL connection timed out",
		},
		{
			name: "unknown PostgreSQL error",
			err: &pgconn.PgError{
				Code:    "XX000",
				Message: sensitiveMessage,
			},
			want: "failed to connect to PostgreSQL",
		},
		{
			name: "unknown connection error",
			err:  errors.New(sensitiveMessage),
			want: "failed to connect to PostgreSQL",
		},
	}

	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			got := classifyConnectionError(tt.err)

			if got.Error() != tt.want {
				t.Fatalf(
					"expected %q, got %q",
					tt.want,
					got.Error(),
				)
			}
		})
	}
}
