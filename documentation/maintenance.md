# Valkey maintenance and recovery

These resources stop **one local service**, including for backup. Drain writes, keep clients fenced and reserve a maintenance window. Run a separate, temporary maintenance recipe on the selected node. Leave ordinary service convergence and other package automation paused during the operation. Take an independent off-host backup before starting.

All actions default to `:nothing`. Use a new operation name for each intentional run and set `confirm_service` to the exact unit name without `.service`. Reusing a completed name verifies its recovery copy and skips the action. Never generate names from the current time on every Chef run.

## Supported targets

Use cookbook-managed systemd servers, packaged binaries, standard instance names and default config and data paths. The default instance uses `valkey`. Instance `queue` uses `valkey-queue`. Storage must use `dump.rdb` and, if enabled, `appendonlydir/appendonly.aof.manifest` with its complete base and incremental files. Use a dedicated data directory that can be renamed within its parent for restores. Custom paths, Cluster, arbitrary includes and modules need a separate procedure.

* `instance` defaults to `'default'`. Choose `role :standalone` (default) or `role :replica`. HA primaries, replicas with downstream replicas and disconnected or synchronising replicas are rejected. Restore only to an isolated standalone server.
* `connection` accepts `port` on loopback (default 6379), or `socket`, plus optional `user`, `password` and a `tls` hash with `ca`, `cert` and `key` client paths. Supply credentials at convergence from a secret store. The local CLI needs PING, INFO, CONFIG GET and SAVE. Passwords pass through the process environment.
* `max_lag_seconds` limits time since upstream I/O (default 15 seconds). The replica must also have applied all bytes it has read. Compare its offset with the primary independently before promotion because the replica cannot see bytes still in transit. `min_free_bytes` adds a disk reserve (default 64 MiB) to estimates from memory use, AOF and source sizes. Check space on package and temporary filesystems separately.

## Back up and rehearse recovery

```ruby
valkey_backup 'queue-2026-12-27' do
  instance 'queue'
  confirm_service 'valkey-queue'
  role :replica
  connection port: 6381
  action :create
end
```

The operation checks endpoint PID, role, link, persistence health, paths, disk space, package and live Valkey version. It runs a blocking SAVE, stops the unit and validates an offline copy with the packaged checkers. Every operation records its **pre-change** dataset, configuration and package version under `/var/backups/valkey/<name>`. The private `state.json` contains checksums, stage, service and version evidence. The `snapshot` includes private static configuration and, for HA replicas, separate runtime configuration. Archive external ACLs, includes, units and TLS material independently.

Copy the complete operation directory to trusted encrypted storage. Preserve ownership and modes when staging it under the same backup root on a recovery host. Protect the manifest independently because checksums only detect changes relative to that manifest. Retain the source until a recovery rehearsal passes.

```ruby
valkey_restore 'queue-rehearsal-2026-12-27' do
  instance 'rehearsal'
  confirm_service 'valkey-rehearsal'
  connection port: 6391
  backup_id 'queue-2026-12-27'
  action :restore
end
```

Start a healthy, isolated target first. Its AOF setting must match the source, and its Valkey version must be at least the source version. The restore checks the source before taking the target offline. It stages verified data beside the target, retains the previous directory under the recorded staging name plus `.previous`, then starts the unit. Configuration, credentials and elected roles remain with the target. Compare counts in each database, queue order, sessions, TTLs and application reads before any operator cutover. Arrange separate retention and secure disposal of old copies and abandoned staging directories.

## Replica-first package upgrade

1. Confirm compatibility, package availability from trusted repositories, quorum, healthy replication and enough remaining replicas to accept writes. Rehearse recovery and upgrade on a disposable copy. Remove conflicting package pins from normal convergence.
2. Use a dedicated node per package upgrade. The guard checks running Valkey and Sentinel processes and local systemd units. Inventory other supervisors yourself. Mask the distribution service (`valkey-server` on Ubuntu or `valkey` on AlmaLinux) when distinct from the target. Do this before provisioning the named instance.
3. Select one replica and verify its live role, primary address and offsets. Apply the exact target version. A higher upstream version is required. Major changes require deliberate `allow_major true` after compatibility testing.

```ruby
valkey_upgrade 'queue-replica-2026-12-27' do
  instance 'queue'
  confirm_service 'valkey-queue'
  connection port: 6381
  role :replica
  package_version '7.2.14+dfsg1-0ubuntu0.1'
  action :upgrade
end
```

1. Confirm the new package, live `valkey_version`, persisted data, replication link and offsets, Sentinel health and client probes. Upgrade the remaining replicas one at a time.
2. Fence writers and confirm replication has caught up. The **operator** initiates a planned failover, confirms the elected primary and redirects clients. Check the former primary has rejoined as a healthy replica before upgrading it. No resource promotes a server or switches clients.

## Interrupted operations

Keep clients fenced. Inspect the unit journal, files and `state.json`. The checkpoints are `prepared` before stopping the service, `captured` after verifying the recovery copy, `starting` after applying the requested change and `complete` after live checks. If a step fails, the service can remain stopped. Resolve the cause and reapply the same maintenance action alone with the original name and parameters. Avoid starting a service midway through replacement. If files, roles or installed versions changed unexpectedly, stop and reconcile them manually.

A retry rechecks the package before restoring data and verifies the configuration and expected package before starting the unit. Restore also checks the data directory inode at the `starting` checkpoint. While the service is stopped, it verifies the restored files against the original source checksums. A running server may already have rewritten those files. Ubuntu requires both valkey-server and valkey-tools fully installed at the same version. Repair any interrupted package transaction before retrying.

A failed upgrade never triggers a package downgrade. A recovery bundle becomes usable at the `captured` checkpoint, even if the upgrade later fails. To recover, provision an isolated replacement with a compatible package and restore from the pre-change operation ID. Have the operator validate and switch traffic. Keep records of old and new versions, offsets, snapshot checksums and application probes.

## Migrate Redis OSS 7.2

For an offline migration, disconnect writers, capture key counts, issue SAVE on the source, stop Redis and transfer the fresh RDB privately. Verify its SHA-256 against a trusted source record. Use an isolated target with AOF disabled for the initial load.

```ruby
valkey_restore 'redis-import-2026-12-27' do
  instance 'import'
  confirm_service 'valkey-import'
  connection port: 6387
  redis_rdb '/root/redis-export.rdb'
  redis_version '7.2.17'
  redis_sha256 node.run_state.fetch(:trusted_rdb_sha256)
  action :restore
end
```

The importer requires an exact Redis OSS 7.2.x version matching the RDB inspection and a trusted checksum. Redis CE 7.4 and later cannot be restored directly. Validate the data before switching traffic. If AOF is required, enable it online, wait for the initial rewrite to succeed, then persist the setting with Chef and test restart.

For a replica migration, provision a fresh Valkey server using [replication](valkey_sentinel.md) with `replicaof` pointing to the Redis OSS 7.2 primary and priority zero. Configure matching TLS and replication credentials. Check the link, completed initial sync and replicated data. Fence writes, wait for matching offsets, then fence the old primary. Only the operator issues `REPLICAOF NO ONE`, persists that role with `CONFIG REWRITE`, confirms the runtime file and switches clients. Keep the old server isolated. After writes resume, rolling back traffic requires reconciliation.

See the upstream [migration guide](https://valkey.io/topics/migration/) and [persistence guide](https://valkey.io/topics/persistence/).

## Isolated upgrade test

The default suite tests recovery on both platforms. For the separate single-service Ubuntu fixture choose two exact package versions available in the archive, then run on a fresh Dokken instance.

```sh
export KITCHEN_YAML=kitchen.upgrade.yml KITCHEN_LOCAL_YAML=kitchen.dokken.yml
export VALKEY_UPGRADE_FROM=7.2.12+dfsg1-0ubuntu0.1
export VALKEY_UPGRADE_TO=7.2.14+dfsg1-0ubuntu0.1
kitchen converge upgrade-ubuntu-2404
kitchen verify upgrade-ubuntu-2404
```
