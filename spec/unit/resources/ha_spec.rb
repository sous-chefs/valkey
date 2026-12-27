# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

describe 'Valkey high availability' do
  step_into :valkey_server, :valkey_sentinel
  platform 'ubuntu', '24.04'

  context 'with a replica' do
    recipe do
      valkey_server 'copy' do
        replication replicaof: ['db.example.org', 6379], priority: 0, backlog_size: '64mb', backlog_ttl: 0,
                    announce_ip: 'copy.example.org', announce_port: 6510, user: 'sync', password: 'pass word',
                    min_replicas_to_write: 1, min_replicas_max_lag: 10
      end
    end
    it 'creates a private seed once and gives Valkey a separate writable config' do
      config = chef_run.find_resource(:file, '/etc/valkey/valkey-copy.conf')
      expect(config.content.lines.map(&:chomp)).to include('replicaof db.example.org 6379', 'replica-priority 0',
        'masteruser "sync"', 'masterauth "pass word"', 'replica-announce-ip copy.example.org', 'replica-announce-port 6510',
        'repl-backlog-size 64mb', 'repl-backlog-ttl 0', 'min-replicas-to-write 1', 'min-replicas-max-lag 10')
      path = '/var/lib/valkey-copy/runtime.conf'
      expect(chef_run).to create_file_if_missing(path).with(mode: '0600', sensitive: true)
      service = chef_run.find_resource(:systemd_unit, 'valkey-copy.service', :create).content.fetch(:Service)
      expect(service[:ExecStart]).to eq("/usr/bin/valkey-server #{path}")
      expect(service[:ExecStartPre]).to include(config.path, path)
    end
  end

  context 'with a primary' do
    recipe { valkey_server('main') { replication({}) } }
    it { is_expected.to create_file_if_missing('/var/lib/valkey-main/runtime.conf') }
  end

  context 'with two monitored groups' do
    recipe do
      valkey_sentinel 'one' do
        resolve_hostnames true
        announce_hostnames true
        announce_ip 'one.example.org'
        announce_port 26380
        requirepass 'peers'
        monitors 'queue' => { host: 'db.example.org', port: 6379, quorum: 2, down_after_milliseconds: 5000,
                              failover_timeout: 60_000, parallel_syncs: 2, auth_user: 'monitor', auth_pass: 'monitor pass' },
                 'cache' => { host: '::1', port: 6380, quorum: 3 }
      end
    end
    it 'configures discovery, per-group policy and credentials' do
      config = chef_run.find_resource(:file, '/etc/valkey/valkey-sentinel-one.conf')
      expect(config.sensitive).to be true
      expect(config.mode).to eq('0600')
      expect(config.content.lines.map(&:chomp)).to include('sentinel monitor cache ::1 6380 3',
        'sentinel monitor queue db.example.org 6379 2', 'sentinel down-after-milliseconds queue 5000',
        'sentinel failover-timeout queue 60000', 'sentinel parallel-syncs queue 2', 'sentinel auth-user queue "monitor"',
        'sentinel auth-pass queue "monitor pass"', 'sentinel resolve-hostnames yes', 'sentinel announce-hostnames yes',
        'sentinel announce-ip one.example.org', 'sentinel announce-port 26380', 'requirepass "peers"')
      service = chef_run.find_resource(:systemd_unit, 'valkey-sentinel-one.service', :create).content.fetch(:Service)
      expect(service[:ExecStart]).to eq('/usr/bin/valkey-server /var/lib/valkey-sentinel-one/runtime.conf --sentinel')
    end
  end

  context 'when retiring a Sentinel' do
    recipe { valkey_sentinel('one') { action :delete } }
    it { is_expected.to delete_systemd_unit('valkey-sentinel-one.service') }
    it { is_expected.not_to delete_file('/var/lib/valkey-sentinel-one/runtime.conf') }
  end

  context 'with a server claiming the Sentinel port' do
    recipe do
      valkey_server('default') { port 26379 }
      valkey_sentinel('one') { monitors 'db' => { host: '127.0.0.1', port: 6379, quorum: 2 } }
    end
    it { expect { chef_run }.to raise_error(/instances share port/) }
  end

  context 'with a second source of role configuration' do
    recipe do
      valkey_server 'default' do
        replication({})
        extra_config 'SLAVEOF' => 'old-primary 1234'
      end
    end
    it { expect { chef_run }.to raise_error(/replication/) }
  end

  context 'when adding HA to an existing standalone instance' do
    recipe { valkey_server('db') { replication replicaof: ['db.example.org', 6379] } }

    before do
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with('/etc/valkey/valkey-db.conf').and_return(true)
      allow(File).to receive(:foreach).and_call_original
      allow(File).to receive(:foreach).with('/etc/valkey/valkey-db.conf').and_return(["dir /var/lib/valkey-db\n"])
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with('/etc/valkey/valkey-db.conf', anything).and_return("port 6379\n")
    end

    it 'requires migration before creating any files or services' do
      expect(Chef::Resource::File).not_to receive(:new)
      expect(Chef::Resource::SystemdUnit).not_to receive(:new)
      expect { chef_run }.to raise_error(/Migrate the existing Valkey instance/)
    end
  end

  context 'when the data directory is populated but the config is absent' do
    recipe { valkey_server('db') { replication replicaof: ['db.example.org', 6379] } }
    before do
      allow(File).to receive(:directory?).and_call_original
      allow(File).to receive(:directory?).with('/var/lib/valkey-db').and_return(true)
      allow(Dir).to receive(:empty?).and_call_original
      allow(Dir).to receive(:empty?).with('/var/lib/valkey-db').and_return(false)
    end
    it { expect { chef_run }.to raise_error(/Migrate the existing Valkey instance/) }
  end

  ['runtime.conf', 'runtime".conf"', '"runtime.conf"', "'runtime.conf'", '"runtime\x2econf"'].each do |filename|
    context "when dbfilename is #{filename}" do
      recipe do
        valkey_server 'db' do
          replication({})
          extra_config 'DBFILENAME' => filename
        end
      end
      it { expect { chef_run }.to raise_error(/runtime.conf/) }
    end
  end

  context 'with a distinct RDB filename' do
    recipe do
      valkey_server 'db' do
        replication({})
        extra_config dbfilename: '"queue.rdb"'
      end
    end
    it { is_expected.to create_file('/etc/valkey/valkey-db.conf').with_content(/^dbfilename "queue.rdb"$/) }
  end

  context 'with missing HA state after bootstrap' do
    recipe { valkey_server('db') { replication replicaof: ['db.example.org', 6379] } }

    before do
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with('/etc/valkey/valkey-db.conf').and_return(true)
      allow(File).to receive(:foreach).and_call_original
      allow(File).to receive(:foreach).with('/etc/valkey/valkey-db.conf').and_return([])
      allow(File).to receive(:read).and_call_original
      allow(File).to receive(:read).with('/etc/valkey/valkey-db.conf', anything).and_return("# Valkey HA settings\n")
    end

    it { expect { chef_run }.to raise_error(/Recover missing HA runtime file/) }
  end

  context 'when using DNS without enabling resolution' do
    recipe { valkey_sentinel('one') { monitors 'db' => { host: 'db.example.org', port: 6379, quorum: 2 } } }
    it { expect { chef_run }.to raise_error(/resolve_hostnames/) }
  end

  context 'with a multiline replication address' do
    recipe { valkey_server('db') { replication replicaof: ["db.example.org\nport 1", 6379] } }
    it { expect { chef_run }.to raise_error(/Invalid replication or Sentinel address/) }
  end

  context 'with invalid monitors' do
    recipe { valkey_sentinel('one') { monitors 'db' => { host: '127.0.0.1', port: 6379, quorum: 0 } } }
    it { expect { chef_run }.to raise_error(/quorum/) }
  end

  context 'with an unsafe listener' do
    recipe do
      valkey_sentinel 'one' do
        bind '0.0.0.0'
        monitors 'db' => { host: '127.0.0.1', port: 6379, quorum: 2 }
      end
    end
    it { expect { chef_run }.to raise_error(/allow_unsafe_exposure/) }
  end
end

describe 'Valkey HA startup' do
  def prepare(settings, state)
    Dir.mktmpdir do |directory|
      static = File.join(directory, 'settings.conf')
      runtime = File.join(directory, 'runtime.conf')
      File.write(static, "# Valkey HA settings\n#{settings}")
      File.write(runtime, "# Valkey HA settings\n#{state}")
      script = File.expand_path('../../../files/default/prepare-ha.sh', __dir__)
      expect(system('/bin/sh', script, static, runtime)).to be true
      expect(File.stat(runtime).mode & 0o777).to eq(0o600)
      File.read(runtime)
    end
  end

  it 'keeps a promoted primary while applying changed settings' do
    content = prepare("replicaof old 6379\nmaxclients 200\n", "maxclients 100\n")
    expect(content).to include("maxclients 200\n")
    expect(content).not_to include('replicaof')
  end

  it 'keeps a demotion even when the initial config had no upstream' do
    expect(prepare("port 6379\n", "replicaof new 6380\n")).to include("replicaof new 6380\n")
  end

  it 'keeps a migrated upstream regardless of directive case or alias' do
    %w(REPLICAOF SlaveOf).each do |directive|
      content = prepare("replicaof seed 6379\n", "#{directive} CurrentHost 6380\n")
      expect(content).to eq("# Valkey HA settings\n#{directive} CurrentHost 6380\n")
    end
  end

  it 'retains mixed-case Sentinel state without changing group or host names' do
    state = <<~CONF
      SENTINEL MyId abc
      Sentinel CURRENT-EPOCH 5
      Sentinel MONITOR MainDB CurrentHost 6380 2
      SENTINEL Config-Epoch MainDB 5
      Sentinel KNOWN-REPLICA MainDB PeerHost 6381
    CONF
    content = prepare("sentinel monitor MainDB seed 6379 3\n", state)
    expect(content).to include('sentinel monitor MainDB CurrentHost 6380 3', 'SENTINEL MyId abc',
      'Sentinel CURRENT-EPOCH 5', 'SENTINEL Config-Epoch MainDB 5', 'Sentinel KNOWN-REPLICA MainDB PeerHost 6381')
    expect(content).not_to include('seed')
  end

  it 'preserves elected addresses, identities and epochs while rotating credentials and changing group membership' do
    state = <<~CONF
      sentinel myid abc
      sentinel current-epoch 8
      sentinel monitor db elected 6379 2
      sentinel auth-pass db old
      sentinel config-epoch db 8
      sentinel leader-epoch db 7
      sentinel known-sentinel db peer 26379 def
      sentinel monitor retired stale 6380 2
      sentinel known-replica retired stale 6381
    CONF
    settings = <<~CONF
      sentinel monitor db original 6379 3
      sentinel auth-pass db rotated
      sentinel monitor new added 6382 2
    CONF
    content = prepare(settings, state)
    expect(content).to include('sentinel monitor db elected 6379 3', 'sentinel auth-pass db rotated',
      'sentinel myid abc', 'sentinel current-epoch 8', 'sentinel config-epoch db 8', 'sentinel leader-epoch db 7',
      'sentinel known-sentinel db peer 26379 def', 'sentinel monitor new added 6382 2')
    expect(content).not_to match(/retired|original|old/)
  end
end
