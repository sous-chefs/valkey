# frozen_string_literal: true

# Local Kitchen credentials only. See documentation/gitlab.md for client settings.
# Use shared-state alone for a single store. Add cache before splitting queues and sessions.
{ 'shared-state' => 6400, 'queues' => 6401, 'sessions' => 6402 }.each do |store, listener|
  valkey_server "gitlab-#{store}" do
    port listener
    requirepass 'test-gitlab'
    maxmemory '64mb'
    maxmemory_policy 'noeviction'
    appendonly true
    appendfsync 'everysec'
    check_readiness true
    action [:create, :start]
  end
end

valkey_server 'gitlab-cache' do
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
valkey_server 'gitlab-tls' do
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
  service_name 'redis-gitlab'
  config_dir '/etc/redis-gitlab'
  data_dir '/var/lib/redis-gitlab'
  log_dir '/var/log/redis-gitlab'
  run_dir '/run/redis-gitlab'
  port 0
  unixsocket '/run/redis-gitlab/redis.socket'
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
  cookbook_file '/usr/local/bin/test-gitlab-client' do
    source 'test-gitlab-client.py'
    mode '0700'
  end
end
