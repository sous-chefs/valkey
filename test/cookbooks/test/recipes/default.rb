# frozen_string_literal: true

valkey_install 'default'

valkey_server 'default' do
  bind '127.0.0.1'
  port 6379
  check_readiness true
  action [:create, :start]
end

valkey_server 'cache' do
  port 6380
  requirepass 'test-only'
  check_readiness true
  action [:create, :start]
end

# Exercise retirement once and retain a marker beside the instance's data.
valkey_server 'retired' do
  port 6381
  action [:create, :start, :restart, :stop]
  not_if { ::File.exist?('/var/lib/valkey-retired/retained') }
end

file '/var/lib/valkey-retired/retained' do
  content "retain on delete\n"
  action :create_if_missing
end

valkey_server 'remove-retired' do
  instance_name 'retired'
  action :delete
  only_if { ::File.exist?('/etc/valkey/valkey-retired.conf') }
end

# Start with the packaged binary, then change only the unit's ExecStart.
valkey_server 'binary-before' do
  instance_name 'binary'
  save [[60, 5], [300, 1]]
  port 6382
  action [:create, :start]
  not_if { ::File.exist?('/var/lib/valkey-binary/wrapper.pid') }
end

file '/usr/local/bin/test-valkey-server' do
  mode '0755'
  content <<~SH
    #!/bin/sh
    echo "$$" > /var/lib/valkey-binary/wrapper.pid
    exec /usr/bin/valkey-server "$@"
  SH
end

valkey_server 'binary-after' do
  instance_name 'binary'
  save [[60, 5], [300, 1]]
  binary_path '/usr/local/bin/test-valkey-server'
  port 6382
  action [:create, :start]
end

file '/etc/valkey/tuning-first.conf' do
  content "timeout 20\n"
end

file '/etc/valkey/tuning-second.conf' do
  content "timeout 30\n"
end

valkey_server 'tuned' do
  port 0
  bind ['127.0.0.1', '-::1']
  unixsocket '/run/valkey-tuned/valkey.sock'
  unixsocketperm '770'
  check_readiness true
  save []
  appendonly true
  appendfsync 'always'
  auto_aof_rewrite_percentage 75
  auto_aof_rewrite_min_size '8mb'
  maxmemory '64mb'
  maxmemory_policy 'allkeys-lru'
  maxmemory_samples 7
  maxclients 12000
  tcp_keepalive 120
  io_threads 2
  lazyfree_lazy_eviction true
  lazyfree_lazy_expire true
  lazyfree_lazy_server_del false
  activedefrag false
  slowlog_log_slower_than 1000
  slowlog_max_len 64
  latency_monitor_threshold 5
  notify_keyspace_events 'Ex'
  includes ['/etc/valkey/tuning-first.conf', '/etc/valkey/tuning-second.conf']
  action [:create, :start]
end

execute 'generate disposable Kitchen TLS material' do
  cwd '/etc/valkey'
  command <<~SH
    set -eu
    umask 077
    openssl req -x509 -newkey rsa:2048 -nodes -days 30 -subj /CN=localhost \
      -addext 'subjectAltName=IP:127.0.0.1' -keyout kitchen.key -out kitchen.crt
    chown valkey:valkey kitchen.key kitchen.crt
  SH
  creates '/etc/valkey/kitchen.crt'
end

valkey_server 'secure' do
  port 0
  tls port: 6383, cert: '/etc/valkey/kitchen.crt', key: '/etc/valkey/kitchen.key',
      ca: '/etc/valkey/kitchen.crt', replication: true
  acl_users 'app' => { password: 'test-app', keys: ['app:*'], channels: ['events:*'], categories: ['read'], commands: %w(set publish) },
            'replica' => { password: 'test-replica', commands: %w(ping replconf psync) },
            'monitor' => { password: 'test-monitor', commands: %w(ping info) }
  readiness_user 'monitor'
  check_readiness true
  action [:create, :start]
end

valkey_server 'local' do
  port 0
  unixsocket '/run/valkey-local/local.sock'
  requirepass 'test-local'
  check_readiness true
  action [:create, :start]
end
