# frozen_string_literal: true

control 'valkey-binaries-01' do
  impact 1.0
  title 'Valkey binaries are installed'

  describe command('/usr/bin/valkey-server --version') do
    its('exit_status') { should eq 0 }
  end

  describe command('/usr/bin/valkey-cli --version') do
    its('exit_status') { should eq 0 }
  end
end

control 'valkey-config-01' do
  impact 1.0
  title 'Valkey config is managed'

  describe file('/etc/valkey/valkey.conf') do
    it { should exist }
    its('mode') { should cmp '0640' }
    its('content') { should match(/^port 6379$/) }
  end
end

control 'valkey-service-01' do
  impact 1.0
  title 'Valkey service is enabled and running'

  describe systemd_service('valkey') do
    it { should be_installed }
    it { should be_enabled }
    it { should be_running }
  end
end

control 'valkey-command-01' do
  impact 1.0
  title 'Valkey responds to ping'

  describe command('/usr/bin/valkey-cli -p 6379 ping') do
    its('exit_status') { should eq 0 }
    its('stdout') { should match(/PONG/) }
  end
end

control 'valkey-named-instance' do
  title 'A named password-protected instance has its own data and lifecycle'

  describe systemd_service('valkey-cache') do
    it { should be_enabled }
    it { should be_running }
  end

  describe command('env REDISCLI_AUTH=test-only /usr/bin/valkey-cli -p 6380 CONFIG GET dir') do
    its('stdout') { should match(%r{^/var/lib/valkey-cache$}) }
  end

  describe command('/usr/bin/valkey-cli -p 6379 CONFIG GET dir') do
    its('stdout') { should match(%r{^/var/lib/valkey$}) }
  end
end

control 'valkey-instance-retirement' do
  title 'Retirement removes its configuration and unit and retains instance data'
  describe file('/var/lib/valkey-retired/retained') do
    its('content') { should eq "retain on delete\n" }
  end

  describe file('/etc/valkey/valkey-retired.conf') do
    it { should_not exist }
  end

  describe file('/etc/systemd/system/valkey-retired.service') do
    it { should_not exist }
  end
end

control 'valkey-unit-only-restart' do
  title 'Changing only ExecStart replaces the running server process'
  describe command('test -s /var/lib/valkey-binary/wrapper.pid && test "$(cat /var/lib/valkey-binary/wrapper.pid)" = "$(systemctl show -p MainPID --value valkey-binary)"') do
    its('exit_status') { should eq 0 }
  end
end

control 'valkey-tuning' do
  title 'The socket-only server applies its tuning and ordered overrides'
  cli = 'valkey-cli -s /run/valkey-tuned/valkey.sock'
  {
    'port' => '0', 'appendonly' => 'yes', 'appendfsync' => 'always', 'save' => '',
    'auto-aof-rewrite-percentage' => '75', 'auto-aof-rewrite-min-size' => '8388608',
    'maxmemory-policy' => 'allkeys-lru', 'maxmemory-samples' => '7', 'maxclients' => '12000',
    'timeout' => '30', 'tcp-keepalive' => '120', 'io-threads' => '2', 'lazyfree-lazy-eviction' => 'yes',
    'lazyfree-lazy-expire' => 'yes', 'lazyfree-lazy-server-del' => 'no', 'activedefrag' => 'no',
    'slowlog-log-slower-than' => '1000', 'slowlog-max-len' => '64', 'latency-monitor-threshold' => '5',
    'notify-keyspace-events' => 'xE', 'bind' => '127.0.0.1 -::1'
  }.each do |key, value|
    describe command("#{cli} --raw CONFIG GET #{key}") do
      its('stdout') { should eq "#{key}\n#{value}\n" }
    end
  end
  describe file('/run/valkey-tuned/valkey.sock') do
    its('mode') { should cmp '0770' }
  end
end

control 'valkey-persistence-recovery' do
  title 'Fresh values survive a restart of the RDB and AOF instances'
  { 'binary' => '-p 6382', 'tuned' => '-s /run/valkey-tuned/valkey.sock' }.each do |instance, endpoint|
    describe command(<<~SH) do
      set -eu
      value=$(cat /proc/sys/kernel/random/uuid)
      test "$(valkey-cli #{endpoint} SET kitchen-recovery "$value")" = OK
      systemctl restart valkey-#{instance}
      test "$(valkey-cli #{endpoint} GET kitchen-recovery)" = "$value"
    SH
      its('exit_status') { should eq 0 }
    end
  end
  describe command('valkey-cli -p 6382 --raw CONFIG GET save') do
    its('stdout') { should eq "save\n60 5 300 1\n" }
  end
end
