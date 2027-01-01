#!/usr/bin/env bash
# Fails when the nightly database backup is missing or too small.
set -euo pipefail

# The server uploads at 03:15 UTC. Until 05:00 the newest dump is yesterday's.
day=$(python3 -c '
import datetime as d, os
now = os.environ.get("BACKUP_CHECK_NOW", "").replace("Z", "+00:00")
now = d.datetime.fromisoformat(now) if now else d.datetime.now(d.timezone.utc)
print((now - d.timedelta(hours=5)).date())')
min_bytes=100000  # a full dump is over 350 KB; an empty database is far below this

# Reads the size only: dumps hold user data and must stay in Europe.
if ! size=$(gcloud storage objects describe \
  "gs://tsvet01-pulse-backups-eu/postgres/pulse-${day}.sql.gz" --format='value(size)' 2>/dev/null); then
  echo "::error::Database backup for ${day} is missing or cannot be read; see infra/README.md" >&2
  exit 1
fi
if [[ ! "$size" =~ ^[0-9]+$ ]] || (( size < min_bytes )); then
  echo "::error::Database backup for ${day} is too small to be complete; see infra/README.md" >&2
  exit 1
fi
echo "Database backup for ${day} is in place (${size} bytes)"
