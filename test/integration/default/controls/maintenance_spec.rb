# frozen_string_literal: true

control 'valkey-maintenance' do
  title 'Recover a lost queue from multi-part AOF and migrate Redis OSS data'
  %w(kitchen-save kitchen-recover kitchen-import).each do |id|
    directory = "/var/backups/valkey/#{id}"
    describe file(directory) do
      its('mode') { should cmp '0700' }
      its('owner') { should eq 'root' }
    end
    describe file("#{directory}/state.json") do
      its('mode') { should cmp '0600' }
      its('content') { should include '"phase": "complete"' }
      its('content') { should_not include 'test-archive' }
    end
    describe file("#{directory}/snapshot/config") do
      its('mode') { should cmp '0600' }
    end
  end
  describe command('valkey-check-aof /var/backups/valkey/kitchen-save/snapshot/appendonlydir/appendonly.aof.manifest') do
    its('exit_status') { should eq 0 }
  end
  describe command('REDISCLI_AUTH=test-archive valkey-cli -p 6388 LRANGE queue:default 0 -1') do
    its('stdout') { should eq "job123\n" }
  end
  describe command('valkey-cli -p 6387 LRANGE queue:default 0 -1') do
    its('stdout') { should eq "job123\n" }
  end
  describe command('valkey-cli -p 6387 GET session:1') do
    its('stdout') { should eq "user123\n" }
  end
end

control 'valkey-replica-backup' do
  title 'Replica backup retains the upstream as private recovery evidence'
  describe file('/var/backups/valkey/kitchen-replica/snapshot/runtime') do
    its('mode') { should cmp '0600' }
    its('content') { should include 'replicaof 127.0.0.1 6387' }
  end
  describe command('valkey-cli -p 6389 INFO replication') do
    its('stdout') { should include 'role:slave', 'master_link_status:up', 'master_port:6387' }
  end
  describe command('valkey-cli -p 6389 GET session:1') do
    its('stdout') { should eq "user123\n" }
  end
end

control 'valkey-isolated-recovery' do
  title 'A standalone recovery uses the replica dataset without joining its topology'
  describe file('/var/lib/valkey-rehearsal/runtime.conf') do
    it { should_not exist }
  end
  describe command('valkey-cli -p 6391 INFO replication') do
    its('stdout') { should include 'role:master', 'connected_slaves:0' }
  end
  describe command('valkey-cli -p 6391 LRANGE queue:default 0 -1') do
    its('stdout') { should eq "job123\n" }
  end
end
