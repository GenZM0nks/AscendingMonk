# Running published GHCR images locally

This guide describes how to run published PostgreSQL-compatible AscendingMonk
container images without building the application locally.

The environment uses a separate Docker Compose project, network and database
volume. It does not replace the local development or automated test environments.

For local development using locally built images, see
[Running PostgreSQL locally](run-local-postgresql.md).

## Prerequisites

- Bash 4.0 or later (Git Bash on Windows).
- OpenSSL.
- A local checkout of the repository.
- The full Git commit SHA of a successfully published PostgreSQL-compatible release.
- Authorized GitHub credentials because the packages are private.

Check the Bash version with `bash --version`. On macOS, the default system
Bash is too old. Install a newer Bash and ensure it is available on `PATH`.

Run the commands from the repository root.

The repository checkout should correspond to the selected release so that the
Compose configuration, provisioning script and SQL migrations are compatible
with the published images.

## 1. Published container images

The delivery workflow publishes the following images to GitHub Container
Registry (GHCR).

| Image | Purpose |
| --- | --- |
| `ghcr.io/genzm0nks/ascendingmonk-postgres` | Go application |
| `ghcr.io/genzm0nks/ascendingmonk-postgres-nginx` | Reverse proxy and interaction logging |
| `ghcr.io/genzm0nks/ascendingmonk-postgres-playwright` | Browser-based smoke tests |
| `ghcr.io/genzm0nks/ascendingmonk-postgres-importer` | SQLite-to-PostgreSQL data migration |

Each image is published with two tags:

- `latest`
- `sha-<FULL_COMMIT_SHA>`

Use the full commit SHA to select a specific release rather than relying on
`latest`.

PostgreSQL and Goose use version-pinned upstream images defined in
`compose.postgres.yaml`.

The basic local workflow uses the application image and optionally the importer
image. Nginx and Playwright are not required to run the application locally.

## 2. Authenticate with GHCR

If the packages are private, create a GitHub Personal Access Token (classic)
with `read:packages` at [GitHub token settings](https://github.com/settings/tokens).

The GitHub account must also have permission to access the packages.

Replace `YOUR_GITHUB_USERNAME` with your GitHub username and enter the token
when prompted.

```bash
read -rsp "GitHub PAT: " GHCR_TOKEN
echo

printf '%s' "$GHCR_TOKEN" | docker login ghcr.io \
    -u YOUR_GITHUB_USERNAME \
    --password-stdin

unset GHCR_TOKEN
```

Docker should display `Login Succeeded`.

Do not commit access tokens or include them in environment files.

## 3. Configure the local environment

Create a dedicated environment file using the PostgreSQL example configuration.

```bash
cp -n .env.postgres.example .env.ghcr
```

Generate three separate database passwords by running the following command
three times.

```bash
openssl rand -hex 24
```

Edit `.env.ghcr` and provide the selected commit SHA and database configuration.

```dotenv
IMAGE_SHA=REPLACE_WITH_FULL_COMMIT_SHA

POSTGRES_DB=ascendingmonk_rehearsal
POSTGRES_USER=postgres
POSTGRES_PASSWORD=REPLACE_WITH_ADMIN_PASSWORD

MIGRATION_DB_USER=ascendingmonk_migrator
MIGRATION_DB_PASSWORD=REPLACE_WITH_MIGRATION_PASSWORD

APP_DB_USER=ascendingmonk_app
APP_DB_PASSWORD=REPLACE_WITH_APPLICATION_PASSWORD
```

Use a different password for each database role.

The provisioning script uses the shared PostgreSQL configuration loader.
The supported environment file format is intentionally restricted:

- Use `KEY=VALUE` assignments without quotes or surrounding whitespace.
- Use separate lines for comments.
- All database passwords must contain only letters and digits.
- Database and role names must contain only letters, digits and underscores.
- `IMAGE_SHA` must contain the full 40-character hexadecimal commit SHA.
- Unknown keys, duplicate keys and shell expressions are rejected.

The optional `SQLITE_SOURCE_PATH` value supports letters, digits,
underscores, hyphens, periods, forward slashes, colons and internal spaces.
Use forward slashes rather than Windows backslashes.

The loader validates the complete configuration before exporting its
values. Configuration files are not executed as shell scripts.

Values present in the file override inherited environment variables
when the provisioning script loads the configuration. Direct Docker
Compose commands retain Compose's native environment-variable precedence.

Avoid exporting conflicting configuration variables in the terminal.

The `.env.ghcr` file is excluded from Git. Keep it private and do not reuse
production credentials.

## 4. Configure Docker Compose

The local GHCR environment combines two Compose files.

| File | Responsibility |
| --- | --- |
| `compose.postgres.yaml` | PostgreSQL, Goose, importer configuration and persistent storage |
| `compose.ghcr.yaml` | Published application and importer images |

Define a Bash function to avoid repeating the Compose arguments.

```bash
ghcr_compose() {
    docker compose \
        --project-name ascendingmonk-ghcr \
        --env-file .env.ghcr \
        -f compose.postgres.yaml \
        -f compose.ghcr.yaml \
        "$@"
}
```

The function is available in the current Bash session. Define it again when
opening a new terminal.

Verify the active Docker context before continuing.

```bash
docker context show
```

Make sure that the selected context targets your local Docker environment.

Validate the combined configuration.

```bash
ghcr_compose --profile migration --profile import config --quiet
```

The environment uses the following resources.

| Resource | Name or address |
| --- | --- |
| Compose project | `ascendingmonk-ghcr` |
| Network | `ascendingmonk-ghcr_default` |
| Database volume | `ascendingmonk-ghcr_postgres_data` |
| Application URL | `http://127.0.0.1:18081` |

PostgreSQL is accessible to containers on the Compose network but does not
publish its database port to the host.

## 5. Pull the required images

Pull the application, PostgreSQL and Goose images.

```bash
ghcr_compose --profile migration pull ascendingmonk postgres goose
```

If data migration is required, also pull the importer image.

```bash
ghcr_compose --profile import pull importer
```

If pulling fails, verify that the selected SHA has been published and that
your GitHub account has permission to access the packages.

## 6. Start and provision PostgreSQL

Start PostgreSQL and wait for its health check to succeed.

```bash
ghcr_compose up -d --wait postgres
```

Provision the database roles using the shared provisioning script.

```bash
bash scripts/provision-postgres.sh .env.ghcr ascendingmonk-ghcr
```

The script configures separate database roles for schema migration and
application access.

The explicit environment file and Compose project ensure that provisioning
targets the GHCR environment rather than the development environment.

## 7. Apply schema migrations

Validate the SQL migrations.

```bash
ghcr_compose run --rm goose validate
```

Apply pending migrations.

```bash
ghcr_compose run --rm goose up
```

Verify the migration status.

```bash
ghcr_compose run --rm goose status
```

Goose records applied migrations in the database so that previously applied
migrations are not executed again.

## 8. Optional: Import existing SQLite data

Skip this section if you want to start with an empty database.

The importer is intended for a PostgreSQL database with an initialized schema
but without existing application records.

Use a consistent SQLite backup or a synthetic test database as the source.
Do not use a database file that is actively being modified.

Add the following variable to `.env.ghcr` and replace the example path with
the actual source file path.

```dotenv
SQLITE_SOURCE_PATH=../local_monk_db/example.sqlite
```

Verify that the source file exists before running the importer.

The SQLite source is mounted read-only inside the importer container.

Ensure that the application is not running during the import.

```bash
ghcr_compose stop ascendingmonk
```

Run the published importer image.

```bash
ghcr_compose run --rm --no-deps --pull never importer
```

The importer transfers users and pages, preserves user IDs and adjusts the
PostgreSQL user ID sequence. Existing SQLite sessions are not imported.

Verify the importer output before starting the application.

Historical database backups may contain personal data and password hashes.
Keep these files outside the public repository and restrict access to
authorized team members.

## 9. Start the application

Start the application using the published image.

```bash
ghcr_compose up -d --no-build ascendingmonk
```

Open [http://127.0.0.1:18081](http://127.0.0.1:18081) in your browser.

Verify that the application starts and that registration, login and search
work as expected.

Search results depend on whether the database contains imported or synthetic
page records.

This local configuration uses HTTP without Nginx or TLS. It is not intended
for production deployment.

## 10. Inspect the running environment

View container status.

```bash
ghcr_compose ps
```

View application and database logs.

```bash
ghcr_compose logs -f ascendingmonk postgres
```

Press Ctrl+C to stop following the logs without stopping the containers.

## 11. Stop or remove the environment

Stop the containers while retaining them and their database volume.

```bash
ghcr_compose stop
```

Start the existing environment again.

```bash
ghcr_compose up -d --no-build postgres ascendingmonk
```

Alternatively, remove the containers and network while retaining the
database volume.

```bash
ghcr_compose down
```

The database remains available when the environment is started again.

### Remove the database volume

Only use the following command when the local GHCR database is no longer
needed.

```bash
ghcr_compose down --volumes
```

This permanently removes the database volume belonging to the GHCR Compose
project.

Do not use this command against the development or production environment.

## Notes

- The PostgreSQL-compatible package names are separate from the existing
  SQLite-compatible packages.
- The GHCR environment is isolated from local development and automated tests.
- Database passwords are not changed automatically when an existing database
  volume is reused.
- Published images do not contain the SQLite source database.
- Production deployment and production database migration require separate
  procedures.
