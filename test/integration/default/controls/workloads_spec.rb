# frozen_string_literal: true

control 'valkey-workload-stores' do
  title 'Only disposable cache data is eligible for eviction'
  [6400, 6401, 6402, 6403].each do |listener|
    cache = listener == 6403
    password = cache ? 'test-cache' : 'test-persistent'
    cli = "REDISCLI_AUTH=#{password} valkey-cli --raw -p #{listener}"
    describe command("#{cli} CONFIG GET maxmemory-policy") do
      its('stdout') { should eq "maxmemory-policy\n#{cache ? 'allkeys-lru' : 'noeviction'}\n" }
    end
    describe command("#{cli} CONFIG GET appendonly") do
      its('stdout') { should eq "appendonly\n#{cache ? 'no' : 'yes'}\n" }
    end
    next unless cache

    describe command("#{cli} CONFIG GET save") do
      its('stdout') { should eq "save\n\n" }
    end
  end

  describe command(<<~SH) do
    set -eu
    export REDISCLI_AUTH=test-persistent
    key=$(cat /proc/sys/kernel/random/uuid)
    for port in 6400 6401; do
      test "$(valkey-cli -p "$port" LPUSH "queue:$key" first second)" = 2
      if test "$port" = 6401; then systemctl restart valkey-workload-queues; fi
      test "$(valkey-cli -p "$port" BRPOP "queue:$key" 1 | tail -1)" = first
      test "$(valkey-cli -p "$port" BRPOP "queue:$key" 1 | tail -1)" = second
    done
    test "$(valkey-cli -p 6402 SET "session:$key" user EX 1)" = OK
    test "$(valkey-cli -p 6402 GET "session:$key")" = user
    test "$(valkey-cli -p 6400 EXISTS "session:$key")" = 0
    test "$(REDISCLI_AUTH=test-cache valkey-cli -p 6403 SET "cache:$key" hit EX 1)" = OK
    sleep 2
    test "$(valkey-cli -p 6402 EXISTS "session:$key")" = 0
    test "$(REDISCLI_AUTH=test-cache valkey-cli -p 6403 EXISTS "cache:$key")" = 0
  SH
    its('exit_status') { should eq 0 }
  end

  if os.debian?
    describe command('/usr/local/bin/test-valkey-client') do
      its('exit_status') { should eq 0 }
      its('stderr') { should eq '' }
    end
  end
end

control 'valkey-client-endpoints' do
  title 'Clients reach TLS, Unix socket and externally supervised instances'
  describe command('REDISCLI_AUTH=test-tls valkey-cli --tls --cacert /etc/valkey/kitchen.crt -p 6404 PING') do
    its('stdout') { should eq "PONG\n" }
  end
  describe command('REDISCLI_AUTH=test-socket valkey-cli -s /run/redis-compat/redis.socket PING') do
    its('stdout') { should eq "PONG\n" }
  end
  describe file('/etc/systemd/system/valkey-external.service') do
    it { should_not exist }
  end
  describe command(<<~SH) do
    set -eu
    trap 'systemctl stop kitchen-supervisor' EXIT
    systemd-run --unit=kitchen-supervisor --uid=valkey --gid=valkey \
      /usr/bin/valkey-server /etc/valkey/valkey-external.conf
    for attempt in 1 2 3 4 5; do
      if test "$(REDISCLI_AUTH=test-external valkey-cli -p 6405 PING)" = PONG; then exit 0; fi
      sleep 1
    done
    exit 1
  SH
    its('exit_status') { should eq 0 }
  end
end

control 'valkey-metrics-exporter' do
  title 'An INFO-only monitor can export memory and eviction counters over mTLS'
  describe command('REDISCLI_AUTH=test-monitor /usr/local/bin/valkey-metrics --user monitor -p 6383 --tls --cacert /etc/valkey/kitchen.crt --cert /etc/valkey/kitchen.crt --key /etc/valkey/kitchen.key') do
    its('exit_status') { should eq 0 }
    its('stdout') { should match(/^valkey_used_memory_bytes [1-9]\d*$/) }
    its('stdout') { should match(/^valkey_evicted_keys_total \d+$/) }
  end
end
