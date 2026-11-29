package dataimport

import (
	"context"
	"database/sql"
)

// Result summarizes a successfully completed import.
type Result struct {
	Users      int
	Pages      int
	NextUserID int64
}

// Import transfers validated SQLite data to an empty PostgreSQL database.
func Import(
	ctx context.Context,
	source *sql.DB,
	target *sql.DB,
) (Result, error) {
	data, err := ReadSource(ctx, source)
	if err != nil {
		return Result{}, err
	}

	if err := writeTarget(ctx, target, data); err != nil {
		return Result{}, err
	}

	return Result{
		Users:      len(data.Users),
		Pages:      len(data.Pages),
		NextUserID: data.UserHighWater + 1,
	}, nil
}
