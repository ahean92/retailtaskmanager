#!/usr/bin/env bash
# Выполняется только по явной команде seed.ps1, не при старте PostgreSQL.
set -euo pipefail
dump=$1
[[ "$dump" =~ ^/tmp/sd-[0-9a-f]{32}\.dump$ ]] || exit 2
trap 'rm -f -- "$dump"' EXIT

pg_restore --list "$dump" >/dev/null
tables=$(psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" -At -v ON_ERROR_STOP=1 \
    -c "SELECT count(*) FROM pg_catalog.pg_class WHERE relnamespace NOT IN
        (SELECT oid FROM pg_namespace WHERE nspname LIKE 'pg_%' OR nspname='information_schema')")
if [[ "$tables" != 0 ]]; then
    echo "Restore refused: the Service Desk database is not empty." >&2
    exit 1
fi

pg_restore --single-transaction --exit-on-error --no-owner --no-privileges \
    -U "$POSTGRES_USER" -d "$POSTGRES_DB" "$dump"
psql -X -U "$POSTGRES_USER" -d "$POSTGRES_DB" -v ON_ERROR_STOP=1 -c 'ANALYZE;'
