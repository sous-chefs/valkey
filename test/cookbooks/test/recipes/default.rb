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
  binary_path '/usr/local/bin/test-valkey-server'
  port 6382
  action [:create, :start]
end
