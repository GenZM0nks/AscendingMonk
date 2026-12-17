#!/usr/bin/env bash

# Load a restricted PostgreSQL environment file as data.
# Supported profiles: postgres and test.
load_postgres_env() {
    if (( BASH_VERSINFO[0] < 4 )); then
        echo "Error: PostgreSQL configuration requires Bash 4.0 or later. Current version: $BASH_VERSION." >&2
        return 1
    fi

    local env_file="$1"
    local profile="$2"
    local line key value name
    local line_number=0
    local -a required_keys
    local -A values=()

    case "$profile" in
        postgres)
            required_keys=(
                POSTGRES_DB
                POSTGRES_USER
                POSTGRES_PASSWORD
                MIGRATION_DB_USER
                MIGRATION_DB_PASSWORD
                APP_DB_USER
                APP_DB_PASSWORD
            )
            ;;
        test)
            required_keys=(
                TEST_POSTGRES_ADMIN_PASSWORD
                TEST_POSTGRES_PASSWORD
            )
            ;;
        *)
            echo "Error: Unsupported configuration profile." >&2
            return 1
            ;;
    esac

    if [[ ! -f "$env_file" || ! -r "$env_file" ]]; then
        echo "Error: Configuration file is missing or unreadable: $env_file" >&2
        return 1
    fi

    while IFS= read -r line || [[ -n "$line" ]]; do
        line_number=$((line_number + 1))

        # Support both LF and CRLF line endings.
        line="${line%$'\r'}"

        # Ignore empty lines and separate comment lines.
        if [[ "$line" =~ ^[[:blank:]]*$ ||
              "$line" =~ ^[[:blank:]]*# ]]; then
            continue
        fi

        if [[ ! "$line" =~ ^([A-Z][A-Z0-9_]*)=(.*)$ ]]; then
            echo "Error: Invalid configuration syntax at line $line_number." >&2
            return 1
        fi

        key="${BASH_REMATCH[1]}"
        value="${BASH_REMATCH[2]}"

        if [[ ${values[$key]+present} ]]; then
            echo "Error: Duplicate configuration key at line $line_number." >&2
            return 1
        fi

        case "$profile:$key" in
            postgres:POSTGRES_PASSWORD|\
            postgres:MIGRATION_DB_PASSWORD|\
            postgres:APP_DB_PASSWORD|\
            postgres:IMPORTER_DB_PASSWORD|\
            test:TEST_POSTGRES_ADMIN_PASSWORD|\
            test:TEST_POSTGRES_PASSWORD)
                if [[ ! "$value" =~ ^[a-zA-Z0-9]+$ ]]; then
                    echo "Error: Password must be alphanumeric at line $line_number." >&2
                    return 1
                fi
                ;;

            postgres:POSTGRES_DB|\
            postgres:POSTGRES_USER|\
            postgres:MIGRATION_DB_USER|\
            postgres:APP_DB_USER|\
            postgres:IMPORTER_DB_USER)
                if [[ ! "$value" =~ ^[a-zA-Z0-9_]+$ ]]; then
                    echo "Error: Invalid database or role name at line $line_number." >&2
                    return 1
                fi
                ;;

            postgres:IMAGE_SHA)
                if [[ ! "$value" =~ ^[a-fA-F0-9]{40}$ ]]; then
                    echo "Error: Invalid image SHA at line $line_number." >&2
                    return 1
                fi
                ;;

            postgres:SQLITE_SOURCE_PATH)
                if [[ ! "$value" =~ ^[a-zA-Z0-9_./:\ -]+$ ||
                      "$value" == " "* ||
                      "$value" == *" " ]]; then
                    echo "Error: Unsupported SQLite path at line $line_number." >&2
                    return 1
                fi
                ;;

            *)
                echo "Error: Unknown configuration key at line $line_number." >&2
                return 1
                ;;
        esac

        values["$key"]="$value"
    done < "$env_file"

    # Validate the complete configuration before exporting.
    for name in "${required_keys[@]}"; do
        if [[ ! ${values[$name]+present} ]]; then
            echo "Error: Required configuration key is missing: $name" >&2
            return 1
        fi
    done

    # The validated file takes precedence over inherited values.
    for name in "${!values[@]}"; do
        export "$name=${values[$name]}"
    done
}

# Return only the validated database and migration role.
postgres_target() (
    load_postgres_env "$1" postgres || exit 1
    printf '%s %s\n' "$POSTGRES_DB" "$MIGRATION_DB_USER"
)
