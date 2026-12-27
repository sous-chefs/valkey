# valkey_sentinel

Run a Sentinel process with the installed Valkey server binary. Deploy at least three independent
Sentinels in separate failure domains, all monitoring the same groups. Give clients the Sentinel
addresses and a stable group name for discovery. On an existing deployment, bootstrap new
Sentinels with the **current** primary address.

```ruby
valkey_sentinel 'primary' do
  bind '10.0.0.21'
  readiness_host '10.0.0.21'
  port 0
  tls port: 26379, cert: '/etc/valkey/sentinel.crt', key: '/etc/valkey/sentinel.key',
      ca: '/etc/valkey/ca.crt', replication: true
  requirepass secrets.fetch('sentinel')
  resolve_hostnames true
  announce_hostnames true
  announce_ip 'sentinel1.example.org'
  announce_port 26379
  monitors 'queue' => { host: 'queue.example.org', port: 6379, quorum: 2,
                        down_after_milliseconds: 5000, failover_timeout: 60_000,
                        parallel_syncs: 1, auth_pass: secrets.fetch('queue') },
           'cache' => { host: 'cache.example.org', port: 6380, quorum: 2,
                        auth_user: 'monitor', auth_pass: secrets.fetch('cache-monitor') }
  check_readiness true
  action [:create, :start]
end
```

## Actions and settings

`:create` is the default and enables the systemd unit. Add `:start` to ensure an unchanged
instance is running. Other actions are `:restart`, `:reload` (reload or restart), `:stop` and
`:delete`. Deletion retains runtime state, data and logs, including stored credentials.

The default service name is `valkey-sentinel-<instance_name>`. The default port is 26379 on
127.0.0.1. The path, account, restart policy, bind, protection, TLS, unsafe exposure and readiness
properties follow [valkey_server](valkey_server.md). Give every instance its own port and data
directory. The server binary runs with `--sentinel`. Set `port 0` and `tls` with `replication: true`
for encrypted traffic to monitored servers, peers and clients. Set the same `requirepass` on
each Sentinel for peer and client authentication. Store passwords in a secret provider.

`monitors` requires one or more string group names, each with symbol options.

| Option | Meaning |
| --- | --- |
| `host`, `port` | Required initial primary endpoint. Sentinel discovers the replicas and other Sentinels. |
| `quorum` | Positive count required to agree that the primary is unavailable. Authorising failover also requires a majority of Sentinels. |
| `down_after_milliseconds` | Time in milliseconds without an acceptable reply before a Sentinel considers the node down. |
| `failover_timeout` | Failover timeout in milliseconds. Allow enough time for promotion and replica reconfiguration. |
| `parallel_syncs` | Maximum replicas switched to the new primary at once. |
| `auth_pass`, `auth_user` | Password and optional ACL name for this group's servers. Grant monitoring, Pub/Sub, role change and configuration rewrite permissions per the [Sentinel guide](https://valkey.io/topics/sentinel/). |

`resolve_hostnames` enables DNS names. Enable it before setting `announce_hostnames` to report
names to clients and peers. Both default to false. Ensure reliable DNS and compatible clients.
Override `announce_ip` and `announce_port` when peers must use a different reachable address.
Check each group's quorum with `SENTINEL CKQUORUM queue`. A readiness PING only checks the listener.

## State ownership

Chef manages `<config_dir>/<service_name>.conf`. On first creation it seeds a private, writable
`<data_dir>/runtime.conf` for each Sentinel and each [replicated server](valkey_server.md#replication).
Only the runtime file is passed to Valkey. Both files contain credentials when configured and use
mode 0600. Protect backups of both. A missing runtime file alongside existing HA settings stops
convergence. Recover the correct file for that node before restarting.

Chef only seeds an instance without an existing configuration or any files in its data directory.
For an existing deployment, first back up and stop the instance, verify its current role and stage
a private, service-owned `runtime.conf` containing its current configuration. Put the exact comment
`# Valkey HA settings` on the first line. Confirm the current upstream for replicas and the absence
of an upstream for primaries before converging. Joining a new upstream can replace the local dataset.
Reserve `runtime.conf` for HA state. Use literal filenames without backslash escapes for
`dbfilename`, `appendfilename` and `appenddirname`.

At startup, systemd runs a shell and awk helper as the service user while the process is stopped.
It applies current Chef settings atomically, retaining the live replica role or promotion, Sentinel
identity, election epochs, elected addresses and known peers of retained groups. Changing a seed
address cannot move an existing primary. Keep group names stable and remove groups deliberately.
Do not share runtime files across nodes. Ensure Sentinel can persist role changes with
`CONFIG REWRITE`. Migrate existing instances and their roles explicitly before enabling or
disabling HA. Roll out changes one node at a time and check quorum and replication between nodes.
