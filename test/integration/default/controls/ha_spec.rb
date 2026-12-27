# frozen_string_literal: true

control 'valkey-failover' do
  title 'Three Sentinels promote a replica, fence writes until rejoin and retain their election'
  %w(ha-6384 ha-6385 sentinel-26379 sentinel-26380 sentinel-26381).each do |instance|
    describe file("/var/lib/valkey-#{instance}/runtime.conf") do
      its('mode') { should cmp '0600' }
    end
    describe systemd_service("valkey-#{instance}") do
      it { should be_enabled }
      it { should be_running }
    end
  end
  describe command('/usr/local/bin/test-valkey-ha') do
    its('exit_status') { should eq 0 }
    its('stdout') { should match(/Primary 638[45] survived restart and 638[45] rejoined/) }
  end
end
