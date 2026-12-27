# frozen_string_literal: true

start_version = node['valkey_test']['from']
target_version = node['valkey_test']['to']

apt_update 'upgrade-fixture' do
  action :periodic
end

# Keep the package's unit inactive throughout the test.
link '/etc/systemd/system/valkey-server.service' do
  to '/dev/null'
end

execute 'install older server and matching tools once' do
  command ['apt-get', '-y', 'install', "valkey-server=#{start_version}", "valkey-tools=#{start_version}"]
  creates '/usr/bin/valkey-server'
end

valkey_server 'upgrade' do
  port 6390
  appendonly true
  check_readiness true
  action [:create, :start]
end

execute 'seed upgrade queue' do
  command 'valkey-cli -p 6390 RPUSH queue:default upgrade-job'
  creates '/var/backups/valkey/kitchen-upgrade/state.json'
  not_if 'test "$(valkey-cli -p 6390 LLEN queue:default)" = 1'
end

valkey_upgrade 'kitchen-upgrade' do
  instance 'upgrade'
  confirm_service 'valkey-upgrade'
  connection port: 6390
  package_version target_version
  action :upgrade
end
