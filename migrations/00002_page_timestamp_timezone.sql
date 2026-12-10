-- +goose Up

ALTER TABLE public.pages
ALTER COLUMN last_updated TYPE TIMESTAMPTZ
USING last_updated AT TIME ZONE 'UTC';

-- +goose Down

ALTER TABLE public.pages
ALTER COLUMN last_updated TYPE TIMESTAMP WITHOUT TIME ZONE
USING last_updated AT TIME ZONE 'UTC';
