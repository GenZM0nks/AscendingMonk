# Running AscendingMonk locally with PostgreSQL

## Purpose

This guide describes how to establish and maintain a persistent local PostgreSQL development environment for AscendingMonk.

The development environment is separate from the automated testing environment and production infrastructure.

## Architecture

Two Docker Compose projects provide isolated environments for development and automated testing.

```mermaid
flowchart TB
    Browser[Developer browser]
    Tests[Go and Playwright tests]
    subgraph Dev["Compose project: ascendingmonk-postgres"]
        App[AscendingMonk application]
        PG[(PostgreSQL 17.12)]
        Goose[Goose migrations]
        Importer[SQLite data importer]
        Volume[(postgres_data volume)]
        App -->|Application role| PG
        Goose -->|Migration role| PG
        Importer -->|Migration role| PG
        PG --- Volume
    end
    subgraph Test["Compose project: ascendingmonk-test"]
        TestApp[E2E application]
        TestPG[(Test PostgreSQL)]
        TestVolume[(postgres_test_data volume)]
        TestApp --> TestPG
        TestPG --- TestVolume
    end
    Browser -->|localhost:8081| App
    Tests -->|localhost:5433| TestPG
    Tests -->|localhost:8082| TestApp
```

The development PostgreSQL instance is accessible through its internal Docker network. Its database port is not published to the host.

The automated testing environment uses a separate PostgreSQL instance, network and persistent volume. Automated tests must never target the development database.

## Prerequisites

- Docker Engine or Docker Desktop with Docker Compose
- GNU Make and Bash 4.0 or later (Git Bash on Windows)
- Go for running the Go test suite locally
- Node.js 24 and npm for Playwright E2E tests
- curl for checking application readiness and registering the synthetic E2E user

Check the Bash version with `bash --version`. On macOS, the default system
Bash is too old. Install a newer Bash and ensure it is available on `PATH`.

Run the following commands from the repository root. Run `make` to list the available targets.

Before starting, verify that Docker targets your local environment:

```bash
docker context show
docker compose ls -a
```

On Windows with Docker Desktop, the context is normally `desktop-linux`.

Do not execute the procedures in this guide against the production virtual machine.

## Initial configuration

Create the local environment file:

```bash
cp -n .env.postgres.example .env.postgres
```

Configure `.env.postgres` with the following variables:

```dotenv
POSTGRES_DB=ascendingmonk
POSTGRES_USER=postgres
POSTGRES_PASSWORD=
MIGRATION_DB_USER=ascendingmonk_migrator
MIGRATION_DB_PASSWORD=
APP_DB_USER=ascendingmonk_app
APP_DB_PASSWORD=
```

Generate three distinct, strong passwords and assign them to the corresponding password variables.

For example, if OpenSSL is available:

```bash
openssl rand -hex 24
```

Run the command separately for each password.

Hexadecimal passwords avoid characters that require additional escaping when used in the PostgreSQL connection URI constructed for Goose.

### Environment file format

The provisioning and test scripts use a shared configuration loader
(`scripts/lib/postgres-env.sh`). Environment files are read as data
rather than executed as Bash scripts.

The supported configuration format is intentionally restricted:

- Use `KEY=VALUE` assignments without quotes or surrounding whitespace.
- Blank lines and separate comment lines beginning with `#` are supported.
- All database passwords must contain only letters and digits.
- Database and role names must contain only letters, digits and underscores.
- Required values must not be empty.
- Unknown and duplicate keys are rejected.
- Shell commands, variable expansion and inline comments are not supported.
- Both LF and CRLF line endings are supported.

The loader validates the complete file before exporting its values.
Validation errors do not include configuration values.

The validated file values override inherited environment variables for
the keys present in the file. Direct Docker Compose commands, including
Make targets that invoke Compose directly, retain Compose's native
environment-variable precedence.

Avoid exporting conflicting database configuration variables in the
terminal when working with these environments.

### Database roles

The environment separates database administration, schema migration and application access.

| Role | Responsibility |
|---|---|
| `postgres` | Database administration and role provisioning |
| `ascendingmonk_migrator` | Schema migrations and data import |
| `ascendingmonk_app` | Application queries and data manipulation |
| `ascendingmonk_importer` | Optional: page imports from AscendingScraping |

The import role exists only when `IMPORTER_DB_USER` and `IMPORTER_DB_PASSWORD` are set. It may create temporary tables and read, add and update `pages`, nothing else: no deletes, no other tables and no schema changes. Provisioning owns this role and creates it again on every run, with the password from the configuration, so grants and role memberships added by hand do not survive. It refuses, and changes nothing, if a role with that name exists that provisioning did not create, or if the import role owns objects or holds privileges that provisioning cannot withdraw.

```mermaid
flowchart LR
    Admin[Administrator]
    Goose[Goose]
    Importer[Data importer]
    App[Go application]
    Admin --> AdminRole[Administration role]
    Goose --> MigrationRole[Migration role]
    Importer --> MigrationRole
    App --> AppRole[Application role]
    AdminRole -->|Administration| DB[(PostgreSQL)]
    MigrationRole -->|DDL and DML| DB
    AppRole -->|Application DML| DB
```

The application role does not need administrative or schema modification privileges.

This separation follows the principle of least privilege.

## First-time startup

### 1. Start PostgreSQL

```bash
make db-start
```

Docker creates the persistent volume if it does not already exist. The command waits for PostgreSQL to become healthy.

### 2. Provision database roles

```bash
make db-provision
```

The provisioning script creates the required roles and configures permissions. It can be executed again without recreating existing roles. It does not rotate existing passwords.

### 3. Apply schema migrations

Run these commands in order, proceeding only if each succeeds:

```bash
make migrate-validate
make migrate-up
make migrate-status
```

All available migrations should be marked as applied. Goose records applied migrations in `migration.goose_db_version`.

If the import role is configured, run `make db-provision` once more after the first migrations. The `pages` table does not exist during the first provisioning, so the import role only gets access to it on this second run.

### 4. Start the application

```bash
make run
```

Open [http://localhost:8081](http://localhost:8081).

A newly initialized database contains the application schema but no imported historical users or pages. Historical data is not required to start the application.

### Startup sequence

```mermaid
sequenceDiagram
    actor Developer
    participant Compose as Docker Compose
    participant PG as PostgreSQL
    participant Provision as Provisioning script
    participant Goose
    participant App as AscendingMonk
    Developer->>Compose: Start PostgreSQL
    Compose->>PG: Start database container
    PG-->>Compose: Healthy
    Developer->>Provision: Provision roles
    Provision->>PG: Create roles and grant permissions
    PG-->>Provision: Success
    Developer->>Goose: Apply pending migrations
    Goose->>PG: Execute schema migrations
    PG-->>Goose: Success
    Developer->>Compose: Build and start application
    Compose->>App: Start application
    App->>PG: Connect using application role
    Developer->>App: Open localhost:8081
    App-->>Developer: Web page
```

## Daily development

The Makefile provides triggers for the existing Compose configurations and scripts. Run `make` to list the commands.

| Command | Responsibility |
|---|---|
| `make run` | Build and recreate the application container, starting PostgreSQL if needed |
| `make start` | Start the environment without explicitly rebuilding the application image |
| `make status` | Show running development containers |
| `make stop` | Stop the development application and PostgreSQL |
| `make down` | Remove the development containers and their network, retaining the named volume |
| `make logs` | Show the last 50 log lines per development service |

Use `make run` after changing application code. It explicitly recreates the application container so that the newly built image is used. Use `make start` to resume an already prepared environment without requesting a rebuild.

Neither command applies schema migrations automatically. Follow the schema evolution procedure when migrations change.

The development image is tagged `ascendingmonk:local`; the E2E image is tagged `ascendingmonk:e2e`. Both use the same Dockerfile.

### Compose warnings

Commands that use only the database Compose file may report application containers as orphans. This is expected when different combinations of Compose files are used for the same project. Inspect unexpected warnings before acting; do not use `--remove-orphans` indiscriminately.

Review logs for sensitive information before sharing them.

## Persistent database storage

PostgreSQL stores its data in the named Docker volume:

```text
ascendingmonk-postgres_postgres_data
```

The volume exists independently of the application container and PostgreSQL container.

```mermaid
flowchart TD
    Start[Start development environment]
    Existing{Existing PostgreSQL volume?}
    New[Initialize empty database]
    Reuse[Reuse existing database]
    Running[Running environment]
    Stop[Stop or remove containers]
    Retained[(Database volume retained)]
    Start --> Existing
    Existing -->|No| New
    Existing -->|Yes| Reuse
    New --> Running
    Reuse --> Running
    Running --> Stop
    Stop --> Retained
    Retained --> Start
```

### Destructive operations

Do not use the following operations against a development environment containing valuable data:

- `docker compose down -v`

- Manual removal of the PostgreSQL data volume

- Database deletion or truncation

- Unreviewed destructive schema migrations

A persistent volume is not a backup.

Changing the PostgreSQL initialization variables in `.env.postgres` does not automatically change the credentials or database name inside an already initialized volume.

## Schema evolution

New schema changes should be implemented as versioned Goose migrations in `migrations/`.

Before applying migrations to a database containing valuable data:

1. Review the migration and its compatibility with the application.

2. Establish an appropriate backup and recovery procedure.

3. Verify the migration in the separate automated testing environment.

4. Stop the development application if required to avoid incompatible database access.

5. Apply pending migrations using Goose.

6. Verify migration status and application functionality.

Apply pending migrations:

```bash
make migrate-validate
make migrate-up
make migrate-status
```

Do not use `goose down` as a routine development operation against valuable data. A down migration can remove schema objects and their contents.

## Automated testing

Automated tests use the separate `ascendingmonk-test` Compose project. The development database must never be used as the target of these scripts.

Create its configuration:

```bash
cp -n .env.test.example .env.test
```

Configure distinct test passwords for `TEST_POSTGRES_ADMIN_PASSWORD` and `TEST_POSTGRES_PASSWORD` in `.env.test`. Use separate passwords from development, for example generated with `openssl rand -hex 24`.

The `.env.test` file is authoritative for the test database credentials.
Every provisioning run reconciles both the PostgreSQL administrator
password and the test role password with the validated configuration.

This allows test credentials to be regenerated without deleting the
existing PostgreSQL test volume.

Automatic password reconciliation is specific to the disposable test
environment. Development and production database credentials are not
automatically rotated by this script.

The test environment uses synthetic data only. Its provisioning scripts establish the required databases and apply the same Goose migrations as development.

### Configuration loader tests

The shared configuration loader tests run automatically before database
provisioning when using `make test`.

They can also be run independently of Docker and PostgreSQL:

```bash
bash scripts/tests/postgres-env-test.sh
```

The tests use temporary files and synthetic configuration values.
They verify supported configuration formats, validation, environment
precedence and rejection of shell expressions without executing them.

A failed configuration loader test prevents the subsequent database
provisioning and Go test execution.

### Go tests

```bash
make test
```

This provisions the test infrastructure and executes the complete Go test suite, including database and importer integration tests.

### Playwright prerequisites (first time or after dependency changes)

Install the locked Node.js dependencies and browser engines:

```bash
cd config/playwright
npm ci
npx playwright install
cd ../..
```

On Linux, browser system dependencies may also be needed (`npx playwright install --with-deps` from `config/playwright`).

The tests need access to the dependencies from the repository root. If no root `node_modules` file or directory exists, create a link to the installed dependencies.

On Windows with Git Bash:

```bash
MSYS_NO_PATHCONV=1 cmd.exe /c 'mklink /J node_modules config\playwright\node_modules'
```

On Linux or macOS:

```bash
ln -s config/playwright/node_modules node_modules
```

Do not overwrite an existing directory or link without inspecting it. Verify the installation from the repository root:

```bash
npx --no-install playwright --version
```

### Run the E2E tests

**1. Prepare the environment**

```bash
make e2e-setup
```

This resets the dedicated E2E database, inserts synthetic search data and builds and recreates the E2E application. It does not reset the development database.

**2. Configure synthetic test credentials and check readiness**

```bash
export BASE_URL='http://127.0.0.1:8082'
export TEST_USERNAME='ci-smoke-user'
export TEST_EMAIL='ci-smoke-user@example.invalid'
export TEST_PASSWORD='aA!4bH_j'

curl --silent --show-error --fail \
  --output /dev/null \
  --write-out 'HTTP status: %{http_code}\n' \
  "$BASE_URL/"
```

Proceed when the application responds with HTTP 200. If it is still starting, repeat the readiness check. These credentials are synthetic fixtures from the existing CI workflow, not real user credentials.

**3. Register the synthetic user**

```bash
curl --silent --show-error --fail-with-body \
  --request POST "$BASE_URL/api/register" \
  --data-urlencode "username=$TEST_USERNAME" \
  --data-urlencode "email=$TEST_EMAIL" \
  --data-urlencode "password=$TEST_PASSWORD"
```

Confirm successful registration before continuing. Registration is required again after each E2E setup because the dedicated E2E database is reset.

**4. Execute the browser tests**

```bash
make e2e-test
```

The target runs the existing CI Playwright configuration with one worker and the list reporter. The current suite contains six tests: login and search in Chromium, Firefox and WebKit.

Run the target in the same shell session as the exported variables. Tests can be repeated without setup if the environment and fixtures remain suitable. After application changes, repeat the setup and registration steps.

**5. Stop the testing environment**

```bash
make test-stop
```

This stops the test application and PostgreSQL while retaining the test volume. Use it after Go tests as well when the test infrastructure is no longer needed.

```mermaid
sequenceDiagram
    actor Developer
    participant Setup as E2E provisioning script
    participant DB as Test PostgreSQL
    participant App as E2E application
    participant PW as Playwright
    Developer->>Setup: make e2e-setup
    Setup->>DB: Provision, migrate and reset E2E data
    Setup->>App: Build and recreate application
    Developer->>App: Check HTTP readiness
    App-->>Developer: HTTP 200
    Developer->>App: Register synthetic user
    App->>DB: Store user
    Developer->>PW: make e2e-test
    PW->>App: Login and search in three browser engines
    App->>DB: Execute application queries
    PW-->>Developer: Test results
    Developer->>App: make test-stop (via Compose)
    Developer->>DB: Stop test PostgreSQL (via Compose)
```

GitHub Actions retains its existing orchestration of provisioning, readiness checks, registration, Playwright execution and cleanup. The local Makefile does not replace that workflow.

## Historical data and privacy

A developer may maintain a local development database containing historical data.

Such a database should be treated as sensitive because it may contain personal information and password hashes.

The SQLite importer is intended for controlled data migration, not routine application startup.

## Refreshing local development data

After production has migrated to PostgreSQL, authorized developers should be able to refresh their local development database using a recent production backup.

The intended approach is to reuse the existing Azure Storage backup infrastructure with PostgreSQL-native backup and restoration tools.

The backup, restoration and local refresh procedures will be documented separately once they have been implemented and verified. Local refresh should use an authorized backup rather than a direct connection to production. Do not overwrite valuable local data with an unverified restore.
