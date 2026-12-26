#!/usr/bin/env bash
# Prepares a disposable PostgreSQL container for pg/tests/server_test.rul.
#
# The container must run the official image with POSTGRES_PASSWORD=pgpass and
# POSTGRES_DB=pgtest, published on 127.0.0.1:16432. It creates test roles and
# adds `trust`, `md5` and `password` rules for three of them.
#
# Usage:  bash pg/tests/setup_server.sh CONTAINER
set -euo pipefail

name="${1:?usage: setup_server.sh CONTAINER}"
for _ in $(seq 60); do
  docker exec "$name" pg_isready -q -h 127.0.0.1 -U postgres -d pgtest && break
  sleep 1
done

docker exec -i "$name" psql -q -v ON_ERROR_STOP=1 -h 127.0.0.1 -U postgres -d pgtest <<'SQL'
SET password_encryption = 'md5';
CREATE ROLE md5user LOGIN PASSWORD 'md5pass';
SET password_encryption = 'scram-sha-256';
CREATE ROLE trustuser LOGIN;
CREATE ROLE clearuser LOGIN PASSWORD 'clearpass';
CREATE ROLE longuser LOGIN PASSWORD 'p@ss word-with-a-very-long-tail-that-goes-beyond-sixty-four-bytes-of-hmac-block-0123456789';
GRANT CREATE ON SCHEMA public TO PUBLIC;
SQL

docker exec "$name" sh -c '
  f="$PGDATA/pg_hba.conf"
  { printf "host all trustuser all trust\nhost all md5user all md5\nhost all clearuser all password\n"; cat "$f"; } >/tmp/hba
  cat /tmp/hba >"$f"'

# Enable TLS with a disposable self-signed CA + server certificate for DNS:localhost
# so pg/tests/tls_test.rul can test verified SSLRequest and direct TLS handshakes.
if command -v openssl >/dev/null 2>&1; then
  tls_tmp="$(mktemp -d)"
  trap 'rm -rf "$tls_tmp"' EXIT
  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$tls_tmp/ca.key" -out /tmp/pg_test_ca.pem \
    -days 2 -subj "/CN=pg-test-ca" 2>/dev/null
  openssl req -newkey rsa:2048 -nodes \
    -keyout "$tls_tmp/server.key" -out "$tls_tmp/server.csr" \
    -subj "/CN=localhost" 2>/dev/null
  printf "subjectAltName=DNS:localhost\nextendedKeyUsage=serverAuth\n" >"$tls_tmp/ext.cnf"
  openssl x509 -req -in "$tls_tmp/server.csr" \
    -CA /tmp/pg_test_ca.pem -CAkey "$tls_tmp/ca.key" -CAcreateserial \
    -out "$tls_tmp/server.crt" -days 2 -extfile "$tls_tmp/ext.cnf" 2>/dev/null
  chmod 644 /tmp/pg_test_ca.pem
  pgdata="$(docker exec "$name" sh -c 'printf "%s" "$PGDATA"')"
  docker cp "$tls_tmp/server.crt" "$name:$pgdata/server.crt"
  docker cp "$tls_tmp/server.key" "$name:$pgdata/server.key"
  docker exec "$name" sh -c '
    chown postgres:postgres "$PGDATA/server.crt" "$PGDATA/server.key"
    chmod 600 "$PGDATA/server.key"
    chmod 644 "$PGDATA/server.crt"
    grep -q "^ssl = on" "$PGDATA/postgresql.conf" \
      || printf "\nssl = on\nssl_cert_file = '\''server.crt'\''\nssl_key_file = '\''server.key'\''\n" >>"$PGDATA/postgresql.conf"
  '
fi

docker exec "$name" psql -q -h 127.0.0.1 -U postgres -d pgtest -c 'SELECT pg_reload_conf()' >/dev/null
