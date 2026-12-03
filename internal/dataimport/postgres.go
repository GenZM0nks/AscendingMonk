package dataimport

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
)

func writeTarget(
	ctx context.Context,
	db *sql.DB,
	data SourceData,
) (returnErr error) {
	if data.UserHighWater < 0 ||
		data.UserHighWater == math.MaxInt64 {
		return fmt.Errorf("invalid user identity high-water mark")
	}

	tx, err := db.BeginTx(ctx, &sql.TxOptions{
		Isolation: sql.LevelReadCommitted,
	})
	if err != nil {
		return fmt.Errorf("failed to begin PostgreSQL transaction")
	}

	defer func() {
		if err := tx.Rollback(); err != nil &&
			!errors.Is(err, sql.ErrTxDone) {
			returnErr = errors.Join(
				returnErr,
				fmt.Errorf("failed to roll back PostgreSQL transaction"),
			)
		}
	}()

	if err := lockTarget(ctx, tx); err != nil {
		return err
	}

	if err := requireEmptyTarget(ctx, tx); err != nil {
		return err
	}

	if err := insertUsers(ctx, tx, data.Users); err != nil {
		return err
	}

	if err := insertPages(ctx, tx, data.Pages); err != nil {
		return err
	}

	if err := verifyTargetCounts(ctx, tx, data); err != nil {
		return err
	}

	if err := restartUserIdentity(
		ctx, tx, data.UserHighWater,
	); err != nil {
		return err
	}

	if err := tx.Commit(); err != nil {
		return fmt.Errorf(
			"PostgreSQL commit failed; verify target state before retrying",
		)
	}

	return nil
}

func lockTarget(ctx context.Context, tx *sql.Tx) error {
	_, err := tx.ExecContext(ctx, `
		LOCK TABLE
			public.users,
			public.pages,
			public.session_tokens
		IN ACCESS EXCLUSIVE MODE NOWAIT
	`)
	if err != nil {
		return fmt.Errorf("failed to acquire exclusive target locks")
	}

	return nil
}

func requireEmptyTarget(
	ctx context.Context,
	tx *sql.Tx,
) error {
	var populated bool

	err := tx.QueryRowContext(ctx, `
		SELECT
			EXISTS (SELECT 1 FROM public.users)
			OR EXISTS (SELECT 1 FROM public.pages)
			OR EXISTS (SELECT 1 FROM public.session_tokens)
	`).Scan(&populated)

	if err != nil {
		return fmt.Errorf("failed to inspect PostgreSQL target")
	}

	if populated {
		return fmt.Errorf("PostgreSQL target is not empty")
	}

	return nil
}

func insertUsers(
	ctx context.Context,
	tx *sql.Tx,
	users []User,
) (returnErr error) {
	stmt, err := tx.PrepareContext(ctx, `
		INSERT INTO public.users (
			id, username, email, password, created_at
		)
		VALUES ($1, $2, $3, $4, $5)
	`)
	if err != nil {
		return fmt.Errorf("failed to prepare user insertion")
	}

	defer func() {
		if err := stmt.Close(); err != nil {
			returnErr = errors.Join(
				returnErr,
				fmt.Errorf("failed to close user insertion statement"),
			)
		}
	}()

	for _, user := range users {
		_, err := stmt.ExecContext(
			ctx,
			user.ID,
			user.Username,
			user.Email,
			user.Password,
			user.CreatedAt,
		)
		if err != nil {
			return fmt.Errorf(
				"failed to insert user ID %d",
				user.ID,
			)
		}
	}

	return nil
}

func insertPages(
	ctx context.Context,
	tx *sql.Tx,
	pages []Page,
) (returnErr error) {
	stmt, err := tx.PrepareContext(ctx, `
		INSERT INTO public.pages (
			title, url, language, last_updated, content
		)
		VALUES ($1, $2, $3, $4, $5)
	`)
	if err != nil {
		return fmt.Errorf("failed to prepare page insertion")
	}

	defer func() {
		if err := stmt.Close(); err != nil {
			returnErr = errors.Join(
				returnErr,
				fmt.Errorf("failed to close page insertion statement"),
			)
		}
	}()

	for i, page := range pages {
		_, err := stmt.ExecContext(
			ctx,
			page.Title,
			page.URL,
			page.Language,
			page.LastUpdated,
			page.Content,
		)
		if err != nil {
			return fmt.Errorf(
				"failed to insert page at position %d",
				i+1,
			)
		}
	}

	return nil
}

func verifyTargetCounts(
	ctx context.Context,
	tx *sql.Tx,
	data SourceData,
) error {
	var users, pages, sessions int64

	err := tx.QueryRowContext(ctx, `
		SELECT
			(SELECT COUNT(*) FROM public.users),
			(SELECT COUNT(*) FROM public.pages),
			(SELECT COUNT(*) FROM public.session_tokens)
	`).Scan(&users, &pages, &sessions)

	if err != nil {
		return fmt.Errorf("failed to verify PostgreSQL row counts")
	}

	if users != int64(len(data.Users)) {
		return fmt.Errorf("imported user count does not match source")
	}

	if pages != int64(len(data.Pages)) {
		return fmt.Errorf("imported page count does not match source")
	}

	if sessions != 0 {
		return fmt.Errorf("unexpected session records in target")
	}

	return nil
}

func restartUserIdentity(
	ctx context.Context,
	tx *sql.Tx,
	highWater int64,
) error {
	nextID := highWater + 1

	query := fmt.Sprintf(
		"ALTER SEQUENCE public.users_id_seq RESTART WITH %d",
		nextID,
	)

	if _, err := tx.ExecContext(ctx, query); err != nil {
		return fmt.Errorf("failed to restart user identity sequence")
	}

	return nil
}
