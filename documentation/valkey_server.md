# valkey_server

Creates a systemd-managed Valkey server instance.

## Actions

- `:create`: Creates config, directories, and systemd unit (default)
- `:start`: Starts the service
- `:stop`: Stops the service
- `:restart`: Restarts the service
- `:reload`: Reloads or restarts the service
- `:delete`: Stops and removes the managed unit and deletes only the instance configuration file

## Properties

- `instance_name` (`String`, name property): Instance name
- `user` (`String`, default: `valkey`): Service user
- `group` (`String`, default: `valkey`): Service group
- `system_user` (`Boolean`, default: `true`): Create a system user/group
- `config_dir` (`String`, default: `/etc/valkey`): Configuration directory
- `data_dir` (`String`, default: `/var/lib/valkey`): Data directory
- `log_dir` (`String`, default: `/var/log/valkey`): Log directory
- `run_dir` (`String`, default: `/run/valkey`): Runtime directory
- `binary_path` (`String`, default: `/usr/bin/valkey-server`): Server binary path
- `cli_path` (`String`, default: `/usr/bin/valkey-cli`): CLI binary path
- `service_name` (`String`, default: `nil`): Override systemd service name
- `bind` (`String` or `Array`, default: `127.0.0.1`): Bind address or space-separated addresses. Also accepts an ordered array of addresses
- `port` (`Integer`, default: `6379`): Listen port
- `protected_mode` (`Boolean`, default: `true`): Enable protected mode
- `supervised` (`String`, default: `systemd`): Valkey supervised mode
- `appendonly` (`Boolean`, default: `false`): Enable appendonly persistence
- `requirepass` (`String`, default: `nil`): Password, marked sensitive
- `maxmemory` (`String`, default: `nil`): Optional maxmemory value
- `extra_config` (`Hash`, default: `{}`): Additional config directives

## Instance lifecycle

A named instance uses its service name for the directories under `/var/lib`, `/var/log` and `/run`.
The default instance retains the paths listed above. Assign each instance a distinct port and data directory.
If an existing named instance config points to the former shared `/var/lib/valkey`, Chef stops before switching
directories. Set `data_dir` explicitly to retain its existing location, or migrate its data separately.
Keep runtime directories separate from each other and from managed config, data and log directories.
Systemd creates the service-specific `/run/<service_name>` directory on startup and preserves it on shutdown.
Chef creates custom runtime paths at converge time. Arrange for volatile custom paths to exist at boot.
Deletion preserves data, logs, shared configuration directories and accounts.

Set `manage_service false` to render files for an external supervisor. Service actions then leave process
management to that supervisor. For systemd, `restart_policy` accepts `no`, `on-failure` (default), or `always`.
Systemd sends SIGTERM to shut down without credentials. Set `check_readiness true` to wait for an authenticated
PING after starts, restarts or reloads. Set `readiness_host` when the instance uses a different loopback address.

## Server tuning

Omit optional tuning properties to use Valkey defaults or values from your configuration files.

| Properties | Behaviour |
| --- | --- |
| `save` | Array of positive integer pairs such as `[[900, 1], [60, 1000]]`. Each pair gives seconds and changes. An empty array disables scheduled RDB snapshots. |
| `appendfsync`, `auto_aof_rewrite_percentage`, `auto_aof_rewrite_min_size` | Set the AOF flush policy (`always`, `everysec`, `no`), rewrite growth percentage and minimum size such as `64mb`. |
| `maxmemory_policy`, `maxmemory_samples` | Set the eviction policy and number of samples. |
| `maxclients`, `timeout`, `tcp_keepalive` | Limit clients and configure idle timeout and TCP keepalive in seconds. The managed systemd unit allows at least 32 file descriptors beyond the configured client limit. |
| `io_threads` | Configure 1 to 128 I/O threads. |
| `lazyfree_lazy_eviction`, `lazyfree_lazy_expire`, `lazyfree_lazy_server_del`, `activedefrag` | Boolean controls for background freeing and active defragmentation. Active defragmentation requires a compatible Valkey build. |
| `slowlog_log_slower_than`, `slowlog_max_len`, `latency_monitor_threshold` | Set the slow query threshold in microseconds, retained entries and latency monitoring threshold in milliseconds. |
| `notify_keyspace_events` | Set notification classes. An empty string disables notifications. |
| `unixsocket`, `unixsocketperm` | Place a socket directly in the instance runtime directory and set a three-digit octal mode such as `770`. Readiness uses this socket when present. Set `port 0` for socket-only access. |
| `includes` | Include absolute paths in array order after typed directives and before sorted extra directives. Later entries can override earlier settings. Manage the files and notify the service when their contents change. |

Enabling AOF for an instance with existing RDB data requires a live persistence migration before restarting
with the new settings. The cookbook configures startup persistence and does not migrate existing data.

## Examples

```ruby
valkey_server 'default' do
  action [:create, :start]
end
```

```ruby
valkey_server 'cache' do
  port 6380
  maxmemory '512mb'
  lazyfree_lazy_eviction true
  action [:create, :start]
end
```

## TLS and access control

Use authenticated TLS for non-loopback listeners. Plain TCP on a non-loopback address or remote
TLS without authentication requires an explicit `allow_unsafe_exposure true`. Protected mode stays on
by default. Only use trusted includes as they can override listener and access settings.

Provision readable PEM files before convergence. Restrict private keys to mode 0600, or 0640 with
a trusted service group. The `tls` hash uses symbol keys. Set `port 0` on the resource to disable
plaintext and supply the secure port inside `tls`. TLS permits 1.2 and 1.3. Mutual TLS is the default.
Use `auth_clients: false` for server-only TLS with password authentication. Set `replication: true`
for outgoing TLS replication. The optional pair `client_cert` and `client_key` overrides the server
identity for outgoing connections and mutual TLS readiness. Rotate files together before the next
converge. A fingerprint change triggers a service restart even when paths stay the same. External
supervisors must restart their own services. Instance deletion leaves certificates in place.

Supply unique, randomly generated passwords from a secret provider. Use either `requirepass` or
`acl_users`. With named users the default user is disabled. Each account starts without permissions.
Give commands and categories without prefixes, and supply key and channel glob patterns separately.
The monitor below checks readiness and can read server information. Grant further commands separately
if using Sentinel for failover.

```ruby
valkey_server 'secure' do
  port 0
  tls port: 6383, cert: '/etc/valkey/server.crt', key: '/etc/valkey/server.key',
      ca: '/etc/valkey/ca.crt', replication: true
  acl_users 'app' => { password: secrets.fetch('app'), keys: ['app:*'], channels: ['events:*'],
                       categories: ['read'], commands: %w(set publish) },
            'replica' => { password: secrets.fetch('replica'), commands: %w(ping replconf psync) },
            'monitor' => { password: secrets.fetch('monitor'), commands: %w(ping info) }
  readiness_user 'monitor'
  check_readiness true
  action [:create, :start]
end
```

Readiness prefers a configured Unix socket, then TLS, then TCP. The CLI receives passwords via
`REDISCLI_AUTH`. Configuration containing ACL password hashes, a plaintext `requirepass` or extra
directives uses mode 0600. Chef suppresses configuration diffs and disables file backups.
Use typed properties for managed TLS and authentication directives in place of `extra_config`.
For externally managed ACLs, set `extra_config 'aclfile' => '/etc/valkey/users.acl'` and omit both
`requirepass` and `acl_users`. Chef leaves that file untouched and cannot infer authentication
requirements from it. The same non-loopback exposure checks apply.
See the [Valkey ACL guide](https://valkey.io/topics/acl/) for command categories and patterns.

## Replication

Set `replication` on **every** server in a Sentinel group, including the initial primary. Use
`replication({})` for a primary with default settings. Use symbol keys for replication options.
For TLS set `replication: true` in the separate `tls` hash on all servers and Sentinels.

```ruby
valkey_server 'queue-copy' do
  bind '10.0.0.12'
  readiness_host '10.0.0.12'
  port 0
  tls port: 6379, cert: '/etc/valkey/server.crt', key: '/etc/valkey/server.key',
      ca: '/etc/valkey/ca.crt', replication: true
  requirepass secrets.fetch('queue')
  replication replicaof: ['10.0.0.11', 6379], password: secrets.fetch('queue'),
              priority: 50, backlog_size: '128mb', backlog_ttl: 3600,
              min_replicas_to_write: 1, min_replicas_max_lag: 5,
              announce_ip: '10.0.0.12', announce_port: 6379
  check_readiness true
  action [:create, :start]
end
```

| Option | Behaviour |
| --- | --- |
| `replicaof` | Initial upstream host or IP and port. Omit on the initial primary. This setting only seeds a new instance. |
| `password`, `user` | Upstream password and optional ACL account. Configure on all nodes so a demoted primary can authenticate. Grant the replica account `ping`, `replconf` and `psync`. |
| `priority` | Lower positive numbers take precedence in Sentinel promotion. Zero prevents promotion. |
| `announce_ip`, `announce_port` | Address and port peers should use to reach this replica, including after address translation. |
| `backlog_size`, `backlog_ttl` | Replication history size and seconds to keep the backlog after the last replica leaves. Zero seconds keeps it indefinitely. Size for peak write rate and expected outage length. |
| `min_replicas_to_write`, `min_replicas_max_lag` | Minimum count of healthy replicas and maximum acknowledgement lag in seconds. Set both to positive numbers to reject writes when the count falls short. |

[Partial synchronisation](https://valkey.io/topics/replication/) needs a matching replication history
and enough backlog. A full sync can still occur. RDB supports partial sync on graceful replica restart.
A write guard reduces the window of lost writes but cannot guarantee durability. With a minimum of
one healthy replica and only two servers, writes pause during failover until the other node rejoins.

Use managed systemd units with separate data and configuration directories. Omit `includes` and
raw role directives in HA mode. Read [Sentinel state ownership](valkey_sentinel.md#state-ownership)
before changing a live deployment.
