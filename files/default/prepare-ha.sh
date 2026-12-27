#!/bin/sh
# Run as the service account while Valkey is stopped. A missing replicaof in
# the writable file means this node is primary, even if it started as a replica.
set -eu
umask 077
settings=$1
runtime=$2
for path in "$runtime" "$settings"; do
  test -f "$path" && test ! -L "$path" || exit 1
  test "$(head -n 1 "$path")" = "# Valkey HA settings" || exit 1
done
tmp=$(mktemp "$runtime.XXXXXX")
trap 'rm -f "$tmp"' EXIT
awk '
  { directive = tolower($1); subcommand = tolower($2) }
  FILENAME == ARGV[1] {
    if (directive == "replicaof" || directive == "slaveof") role = $0
    if (directive != "sentinel") next
    if (subcommand == "monitor") { monitored = 1; leader[$3] = $4 " " $5 }
    if (subcommand == "myid" || subcommand == "current-epoch") global = global $0 ORS
    if (subcommand ~ /^(config-epoch|leader-epoch|known-replica|known-slave|known-sentinel)$/)
      state[$3] = state[$3] $0 ORS
    next
  }
  directive == "replicaof" || directive == "slaveof" { next }
  directive == "sentinel" && subcommand == "monitor" {
    sentinel = 1
    groups[$3] = 1
    if ($3 in leader) {
      print "sentinel monitor", $3, leader[$3], $6
      next
    }
  }
  { print }
  END {
    # Refuse to exchange a Sentinel state file for a data server config.
    if (monitored != sentinel) exit 1
    if (role != "") print role
    printf "%s", global
    for (group in groups) printf "%s", state[group]
  }
' "$runtime" "$settings" > "$tmp"
mv -f "$tmp" "$runtime"
