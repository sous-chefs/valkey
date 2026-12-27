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
- `bind` (`String`, default: `127.0.0.1`): Bind address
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
  extra_config lazyfree_lazy_eviction: 'yes'
  action [:create, :start]
end
```
