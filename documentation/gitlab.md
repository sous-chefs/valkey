# GitLab with external Valkey

Start with one persistent store. Give the cache a separate process when it needs eviction.
Move queues and sessions to their own stores when they need independent capacity or recovery.
[GitLab's requirements](https://docs.gitlab.com/install/requirements/#redis-or-valkey) list
Valkey 7.2 as the minimum and recommended version. Kitchen also exercises newer packaged
versions. These examples cover standalone and Sentinel deployments. Exclude Cluster and
serverless endpoints. The checks exercise Redis clients against Valkey and do not certify GitLab.

## Run the workload tests

Use disposable Dokken instances. The [default recipe](../test/cookbooks/test/recipes/default.rb)
installs Valkey, generates a temporary certificate and starts the HA group. It includes the
[workload examples](../test/cookbooks/test/recipes/workloads.rb) and
[recovery rehearsal](../test/cookbooks/test/recipes/maintenance.rb).
The lab restarts services, forces a failover and replaces test data.

```sh
chef install Policyfile.rb
export KITCHEN_LOCAL_YAML=kitchen.dokken.yml
kitchen list
kitchen converge default-ubuntu-2404
kitchen verify default-ubuntu-2404
```

Each converge runs Chef twice and requires zero updates on the second pass.
Repeat both commands to check that the elected primary survives Chef.
Other targets are `default-almalinux-9`, `default-debian-13` and `default-rockylinux-9`.
[InSpec](../test/integration/default/controls/workloads_spec.rb) checks queue order, session
expiry, eviction policy, connectivity and metrics. On Ubuntu and Debian a
[redis-py client](../test/cookbooks/test/files/default/test-valkey-client.py) also reuses
a connection pool after restart and discovers the primary over mutual TLS.

For a wrapper cookbook, copy the relevant resource blocks into your own recipe after
`valkey_install 'default'`. Start with empty, separate directories. Use the matching
[Linux package settings](https://docs.gitlab.com/omnibus/settings/redis/) below in
`/etc/gitlab/gitlab.rb` on application and Sidekiq nodes. Choose one layout and remove stale
overrides. Reconfigure with `sudo gitlab-ctl reconfigure` after migration and validation.
Kitchen does not install or reconfigure GitLab.

All addresses, passwords, certificates and memory limits below are local test fixtures.
Replace them with private endpoints, secrets from your secret manager and separately issued
certificates. Percent-encode passwords in URLs. Keep the client config private.
Loopback assumes the client and server share a host. For remote nodes use authenticated TLS,
certificates with matching subject alternative names and network access controls.

## Single store

Keep just `shared-state` in the recipe's persistent store map. It uses AOF with
`everysec` and `noeviction`. Reserve memory for fork, replication and buffers. Alert before
the limit because reaching it can reject writes.

```ruby
redis['enable'] = false
gitlab_rails['redis_host'] = '127.0.0.1'
gitlab_rails['redis_port'] = 6400
gitlab_rails['redis_password'] = 'test-persistent'
```

## Split persistent data and cache

Keep the single-store settings and add `workload-cache` on 6403. Only this disposable store uses
`allkeys-lru` with scheduled snapshots and AOF disabled. Keep all other classes on 6400.

```ruby
gitlab_rails['redis_cache_instance'] = 'redis://:test-cache@127.0.0.1:6403'
```

## Separate Sidekiq, sessions and shared state

Use the full map and add these [per-store overrides](https://docs.gitlab.com/administration/redis/replication_and_failover/#running-multiple-redis-clusters)
to the split layout. All three stores use `noeviction`. Leave the base connection in place
for other persistence classes. Drain writers and transfer existing data before changing URLs.

```ruby
gitlab_rails['redis_queues_instance'] = 'redis://:test-persistent@127.0.0.1:6401'
gitlab_rails['redis_sessions_instance'] = 'redis://:test-persistent@127.0.0.1:6402'
gitlab_rails['redis_shared_state_instance'] = 'redis://:test-persistent@127.0.0.1:6400'
```

## Server-authenticated TLS

Use the `workload-tls` block as an alternative single store. Plain TCP is disabled and
`auth_clients: false` allows password-authenticated clients without client certificates.
Install the issuing CA on every client. For this lab the CA file is `/etc/valkey/kitchen.crt`.

```ruby
redis['enable'] = false
gitlab_rails['redis_host'] = '127.0.0.1'
gitlab_rails['redis_port'] = 6404
gitlab_rails['redis_password'] = 'test-tls'
gitlab_rails['redis_ssl'] = true
gitlab_rails['redis_tls_ca_cert_file'] = '/etc/valkey/kitchen.crt'
```

## Three Sentinels and mutual TLS

Use the [HA blocks](../test/cookbooks/test/recipes/default.rb) with managed systemd units.
The monitored group `queue` starts at 6384 with a replica at 6385. Three Sentinels require
quorum two. The second group `other` on 6386 tests isolation. The
[failover test](../test/cookbooks/test/files/default/test-valkey-ha.sh) stops the current
primary and checks rejoin. With one replica and a minimum of one healthy replica, writes
pause during failover until the former primary rejoins. For production, distribute Sentinels
across independent failure domains and plan enough replicas to meet the write guard.

[GitLab documents Sentinel TLS and mutual TLS from 18.10](https://docs.gitlab.com/administration/redis/tls/).
Use these settings alone for the HA store. Use the Sentinel group name for discovery.
The test certificate doubles as the client identity in Kitchen. Provision a separate,
readable client certificate and protected key for the GitLab processes in production.

```ruby
redis['enable'] = false
redis['master_name'] = 'queue'
redis['master_password'] = 'test-data'
gitlab_rails['redis_sentinels'] = [26379, 26380, 26381].map do |port|
  { 'host' => '127.0.0.1', 'port' => port }
end
gitlab_rails['redis_sentinels_password'] = 'test-peers'
gitlab_rails['redis_ssl'] = true
gitlab_rails['redis_tls_ca_cert_file'] = '/etc/valkey/kitchen.crt'
gitlab_rails['redis_tls_client_cert_file'] = '/etc/valkey/kitchen.crt'
gitlab_rails['redis_tls_client_key_file'] = '/etc/valkey/kitchen.key'
gitlab_rails['redis_sentinels_ssl'] = true
gitlab_rails['redis_sentinels_tls_ca_cert_file'] = '/etc/valkey/kitchen.crt'
gitlab_rails['redis_sentinels_tls_client_cert_file'] = '/etc/valkey/kitchen.crt'
gitlab_rails['redis_sentinels_tls_client_key_file'] = '/etc/valkey/kitchen.key'
```

## Redis-style names and Unix sockets

The `socket` resource renders `/etc/redis-compat/redis-compat.conf` for
`redis-compat.service` with isolated data in `/var/lib/redis-compat`. TCP is off.
Allow the GitLab processes to traverse the runtime directory and connect to the
socket using a dedicated service group. Restart those processes after changing group
membership. Keep access to configuration and keys separate. For legacy CLI names,
check availability and conflicts before enabling
[`install_compat_package`](valkey_install.md).

```ruby
redis['enable'] = false
gitlab_rails['redis_socket'] = '/run/redis-compat/redis.socket'
gitlab_rails['redis_password'] = 'test-socket'
```

## External supervisor

The `external` block sets `manage_service false`. Run the following foreground command
as `valkey` under the chosen supervisor. Recreate `/run/valkey-external` at boot and
arrange readiness, restart on configuration changes and shutdown there. InSpec uses a
transient systemd service to exercise that contract. HA requires cookbook-managed units.

```sh
/usr/bin/valkey-server /etc/valkey/valkey-external.conf
```

```ruby
redis['enable'] = false
gitlab_rails['redis_host'] = '127.0.0.1'
gitlab_rails['redis_port'] = 6405
gitlab_rails['redis_password'] = 'test-external'
```

## Export memory and eviction counters

The [textfile exporter](../test/cookbooks/test/files/default/valkey-metrics.sh) uses
`INFO` and fails when the expected counters are missing. The `secure` server on 6383
demonstrates the separate monitor account with only `PING` and `INFO` permissions.
Use a dedicated collector identity and provide its password as `REDISCLI_AUTH`.
The lab command prints Prometheus text. For node_exporter, write a temporary file
in its textfile directory and rename to `.prom` only after a successful collection.
Alert on stale samples, evictions from persistent stores and low memory headroom.
Monitor replication lag, quorum and failed persistence separately.

```sh
REDISCLI_AUTH=test-monitor /usr/local/bin/valkey-metrics --user monitor -p 6383 \
  --tls --cacert /etc/valkey/kitchen.crt --cert /etc/valkey/kitchen.crt --key /etc/valkey/kitchen.key
```

## Maintenance and disaster recovery

Follow the [maintenance runbook](maintenance.md) one instance at a time. Fence writes,
drain Sidekiq and capture a protected off-host copy. Rehearse restoration before
any package change. The [maintenance recipe](../test/cookbooks/test/recipes/maintenance.rb)
backs up the AOF store on 6388, deletes a test queue and recovers it. It also restores
a replica snapshot to the isolated standalone `rehearsal` on 6391.
For that rehearsal alone, use the following connection on an isolated test client.
Keep production traffic fenced. Verify database counts, queued job IDs and order, session
values and remaining TTLs. Exclude disposable cache entries from recovery requirements.

```ruby
redis['enable'] = false
gitlab_rails['redis_host'] = '127.0.0.1'
gitlab_rails['redis_port'] = 6391
```

## Migrate a Redisio-managed store

1. Inventory each Redisio instance, version, service, database mapping, socket permissions,
   persistence files, ACLs and clients. Retain the source recipe and a verified backup.
   Give the replacement a distinct service, port and empty data directory.
2. Drain workers, stop writers and pause Redisio automation. For Redis OSS 7.2.x use the
   [offline RDB import](maintenance.md#migrate-redis-oss-72) with a trusted checksum.
   The lab loads an actual 7.2.17 RDB on port 6387. Other versions need a separately
   validated migration. Never let both servers own one data directory.
3. Use the test connection below to validate the imported queue and session.
   The lab import and rehearsal have no password and are restricted to loopback.
   Configure authentication before using a production endpoint. Enable AOF online
   if needed and verify a restart before switching GitLab.
4. Reconfigure clients together. Test sign-in, expiry and a disposable Sidekiq job,
   then resume writes. Keep the old source isolated. Before new writes, roll back by
   restoring the original client settings. After new writes, reconcile changes before
   rollback. Retire the old unit and recipe only after acceptance.

```ruby
redis['enable'] = false
gitlab_rails['redis_host'] = '127.0.0.1'
gitlab_rails['redis_port'] = 6387
```
