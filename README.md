# AscendingMonk
A repository to migrate and further develop the legacy project WhoKnowsLegacy, and to mantain the website.

## Running the application locally

AscendingMonk uses PostgreSQL for application data and Goose for versioned schema migrations.

The local development environment runs using Docker Compose and provides persistent database storage. The Makefile provides commands for database setup, application operation, schema migrations and automated testing.

Run `make` from the repository root to see the available commands.

- [Local PostgreSQL development guide](docs/How_to/run-local-postgresql.md)

The guide covers initial configuration, database provisioning, schema migrations, application startup and automated testing.

The development application is available at [http://localhost:8081](http://localhost:8081).

Automated tests use a separate PostgreSQL environment with synthetic data.

## Contributions
If you're not a member of this organization, please note that we may not accept any of your submissions. This is a project for a class at an educational institution. We implore you to not waste your valuable time in coming up with Pull Requests or reaching out for collaboration.

You're welcome to join our discussions. If you are another group taking the same course, feel free to run the program, comment on our work.