# frozen_string_literal: true

# Local Kitchen credentials only.
# Use shared-state alone for a single store. Add cache before splitting queues and sessions.
{ 'shared-state' => 6400, 'queues' => 6401, 'sessions' => 6402 }.each do |store, listener|
  valkey_server "workload-#{store}" do
    port listener
    requirepass 'test-persistent'
    maxmemory '64mb'
    maxmemory_policy 'noeviction'
    appendonly true
    appendfsync 'everysec'
    check_readiness true
    action [:create, :start]
  end
end

valkey_server 'workload-cache' do
  port 6403
  requirepass 'test-cache'
  maxmemory '64mb'
  maxmemory_policy 'allkeys-lru'
  save []
  appendonly false
  check_readiness true
  action [:create, :start]
end

# Server-authenticated TLS. The HA fixture exercises mutual TLS on both hops.
valkey_server 'workload-tls' do
  port 0
  tls port: 6404, cert: '/etc/valkey/kitchen.crt', key: '/etc/valkey/kitchen.key',
      ca: '/etc/valkey/kitchen.crt', auth_clients: false
  requirepass 'test-tls'
  maxmemory_policy 'noeviction'
  check_readiness true
  action [:create, :start]
end

# Use separate paths so this example never takes over a packaged Redis service.
valkey_server 'socket' do
  service_name 'redis-compat'
  config_dir '/etc/redis-compat'
  data_dir '/var/lib/redis-compat'
  log_dir '/var/log/redis-compat'
  run_dir '/run/redis-compat'
  port 0
  unixsocket '/run/redis-compat/redis.socket'
  unixsocketperm '770'
  maxmemory_policy 'noeviction'
  requirepass 'test-socket'
  check_readiness true
  action [:create, :start]
end

valkey_server 'external' do
  port 6405
  requirepass 'test-external'
  maxmemory_policy 'noeviction'
  manage_service false
end

cookbook_file '/usr/local/bin/valkey-metrics' do
  source 'valkey-metrics.sh'
  mode '0755'
end

if platform_family?('debian')
  package 'python3-redis'
  cookbook_file '/usr/local/bin/test-valkey-client' do
    source 'test-valkey-client.py'
    mode '0700'
  end
end
