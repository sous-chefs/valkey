#!/bin/sh
set -eu

cli() {
  valkey-cli --tls --cacert /etc/valkey/kitchen.crt --cert /etc/valkey/kitchen.crt \
    --key /etc/valkey/kitchen.key --raw -p "$@"
}
data() { REDISCLI_AUTH=test-data cli "$@"; }
sen() { REDISCLI_AUTH=test-peers cli "$@"; }
primary() { sen "$1" SENTINEL GET-MASTER-ADDR-BY-NAME "$2" | tail -1; }
wait_for() {
  attempts=0
  until "$@"; do
    attempts=$((attempts+1))
    if [ "$attempts" -gt 60 ]; then
      echo "Timed out waiting for $*" >&2
      exit 1
    fi
    sleep 1
  done
}
agreed() {
  for port in 26379 26380 26381; do
    test "$(primary "$port" queue)" = "$1" || return 1
    test "$(primary "$port" other)" = 6386 || return 1
    sen "$port" SENTINEL CKQUORUM queue | grep -q '^OK 3 ' || return 1
  done
}
replicating() {
  test "$(data "$1" ROLE | sed -n '3p')" = "$2" &&
    test "$(data "$1" ROLE | sed -n '4p')" = connected
}
write_value() { test "$(data "$1" SET ha-test "$2")" = OK; }
read_value() { test "$(data "$1" GET ha-test)" = "$2"; }
partial_count() { data "$1" INFO stats | awk -F: '/^sync_partial_ok:/ { print $2+0 }'; }

marker=/var/lib/valkey-sentinel-26379/kitchen-primary
old=$(primary 26379 queue)
case "$old" in
  6384) new=6385 ;;
  6385) new=6384 ;;
  *) exit 1 ;;
esac
# On subsequent runs the previous promotion must have survived Chef.
if test -f "$marker"; then test "$(cat "$marker")" = "$old"; fi
wait_for agreed "$old"
wait_for replicating "$new" "$old"
value=$(cat /proc/sys/kernel/random/uuid)
wait_for write_value "$old" "$value"
wait_for read_value "$new" "$value"

echo "Stopping primary $old"
trap 'systemctl start "valkey-ha-$old"' EXIT
systemctl stop "valkey-ha-$old"
wait_for agreed "$new"
read_value "$new" "$value"
data "$new" SET ha-test unreplicated | grep -q '^NOREPLICAS'
echo "$new" > "$marker"
systemctl start "valkey-ha-$old"
trap - EXIT
wait_for replicating "$old" "$new"
wait_for write_value "$new" "after-$value"
wait_for read_value "$old" "after-$value"

# Test startup from the rewritten role on both sides and Sentinel identity.
before=$(partial_count "$new")
systemctl restart "valkey-ha-$old"
wait_for replicating "$old" "$new"
test "$(partial_count "$new")" -gt "$before"
id=$(sen 26379 SENTINEL MYID)
systemctl restart valkey-sentinel-26379
test "$(sen 26379 SENTINEL MYID)" = "$id"
systemctl restart "valkey-ha-$new"
wait_for agreed "$new"
wait_for replicating "$old" "$new"
wait_for write_value "$new" "restarted-$value"
wait_for read_value "$old" "restarted-$value"
echo "Primary $new survived restart and $old rejoined"
