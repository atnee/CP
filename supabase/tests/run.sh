#!/usr/bin/env bash
# Roda a suíte de testes do banco num Postgres local (NUNCA no Supabase real).
# Uso: PGHOST=... PGPORT=... PGUSER=postgres supabase/tests/run.sh
# Cria um banco temporário, aplica o stub do Supabase, 01_estrutura.sql,
# as migrações em ordem e depois cada arquivo *_test.sql.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
DB="cp_test_$$"
export PGOPTIONS="-c client_min_messages=warning"
PSQL=(psql -X -q -v ON_ERROR_STOP=1 --no-psqlrc)
"${PSQL[@]}" -d postgres -c "create database $DB" >/dev/null
trap '"${PSQL[@]}" -d postgres -c "drop database if exists $DB" >/dev/null' EXIT
"${PSQL[@]}" -d "$DB" -f "$DIR/00_stub_supabase_local.sql" >/dev/null
"${PSQL[@]}" -d "$DB" -f "$ROOT/01_estrutura.sql" >/dev/null 2>&1
for m in "$ROOT"/migrations/*.sql; do
  [ -e "$m" ] || continue
  "${PSQL[@]}" -d "$DB" -f "$m" >/dev/null
  "${PSQL[@]}" -d "$DB" -f "$m" >/dev/null   # rodar 2x prova que a migração é reexecutável
done
fail=0
for t in "$DIR"/*_test.sql; do
  if out=$("${PSQL[@]}" -d "$DB" -f "$t" 2>&1); then
    echo "ok   $(basename "$t")"; echo "$out" | grep -oE 'NOTICE:  .*' | sed 's/^NOTICE:  /     /' || true
  else
    echo "FALHA $(basename "$t")"; echo "$out"; fail=1
  fi
done
exit $fail
