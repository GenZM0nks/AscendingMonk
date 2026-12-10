.DEFAULT_GOAL := help

POSTGRES_COMPOSE := docker compose \
	-p ascendingmonk-postgres \
	--env-file .env.postgres \
	-f compose.postgres.yaml

DEV_COMPOSE := $(POSTGRES_COMPOSE) \
	-f compose.dev.yaml

TEST_COMPOSE := docker compose \
	-p ascendingmonk-test \
	--env-file .env.test \
	-f compose.test.yaml \
	-f compose.e2e.yaml

.PHONY: help db-start db-provision \
	migrate-validate migrate-up migrate-status \
	run start status stop down logs \
	test e2e-setup e2e-test test-stop swagger

# Available commands

help:
	@echo "AscendingMonk local development"
	@echo ""
	@echo "Database setup:"
	@echo "  make db-start          Start PostgreSQL"
	@echo "  make db-provision      Provision database roles"
	@echo "  make migrate-validate  Validate Goose migrations"
	@echo "  make migrate-up        Apply pending migrations"
	@echo "  make migrate-status    Show migration status"
	@echo ""
	@echo "Daily development:"
	@echo "  make run               Build and start the application"
	@echo "  make start             Start existing containers"
	@echo "  make status            Show container status"
	@echo "  make stop              Stop development containers"
	@echo "  make down              Remove containers, retain data"
	@echo "  make logs              Show recent development logs"
	@echo ""
	@echo "Testing and documentation:"
	@echo "  make test              Run the Go test suite"
	@echo "  make e2e-setup         Provision the E2E environment"
	@echo "  make e2e-test          Run Playwright E2E tests"
	@echo "  make test-stop         Stop automated testing environment"
	@echo "  make swagger           Generate Swagger documentation"

# Database setup

db-start:
	$(POSTGRES_COMPOSE) up -d --wait postgres

db-provision:
	bash scripts/provision-postgres.sh

migrate-validate:
	$(POSTGRES_COMPOSE) run --rm goose validate

migrate-up:
	$(POSTGRES_COMPOSE) run --rm goose up

migrate-status:
	$(POSTGRES_COMPOSE) run --rm goose status

# Daily development

run:
	$(DEV_COMPOSE) up -d --build --force-recreate ascendingmonk

start:
	$(DEV_COMPOSE) up -d postgres ascendingmonk

status:
	$(DEV_COMPOSE) ps

stop:
	$(DEV_COMPOSE) stop ascendingmonk postgres

down:
	$(DEV_COMPOSE) down

logs:
	$(DEV_COMPOSE) logs --tail=50 ascendingmonk postgres

# Testing

test:
	bash scripts/run-go-tests.sh

e2e-setup:
	bash scripts/provision-e2e-test.sh

e2e-test:
	npx --no-install playwright test \
		--config=config/playwright/playwright.ci.config.ts \
		--workers=1 \
		--reporter=list

test-stop:
	$(TEST_COMPOSE) stop

# Documentation

swagger:
	swag init -g cmd/main/main.go -o docs/
