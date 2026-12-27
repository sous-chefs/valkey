#!/bin/sh
# Pass connection options as arguments and supply REDISCLI_AUTH via the supervisor.
set -eu
info=$(valkey-cli --raw "$@" INFO)
printf '%s\n' "$info" | awk -F: '
  { sub(/\r$/, "", $2) }
  $1 == "used_memory" && $2 ~ /^[0-9]+$/ { memory = $2 }
  $1 == "evicted_keys" && $2 ~ /^[0-9]+$/ { evictions = $2 }
  END {
    if (memory == "" || evictions == "") exit 1
    print "valkey_used_memory_bytes", memory
    print "valkey_evicted_keys_total", evictions
  }'
