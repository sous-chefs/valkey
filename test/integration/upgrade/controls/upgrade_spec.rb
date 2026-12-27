# frozen_string_literal: true

control 'valkey-upgrade' do
  title 'The live server was upgraded and its queue survived'
  state = json('/var/backups/valkey/kitchen-upgrade/state.json')
  target = state.params.fetch('request').fetch('target')
  describe state do
    its(['phase']) { should eq 'complete' }
    its(['package']) { should_not eq target }
  end
  describe package('valkey-server') do
    its('version') { should eq target }
  end
  describe command('valkey-cli -p 6390 INFO server') do
    its('stdout') { should include "valkey_version:#{target.split('+').first}" }
  end
  describe command('valkey-cli -p 6390 LRANGE queue:default 0 -1') do
    its('stdout') { should eq "upgrade-job\n" }
  end
end
