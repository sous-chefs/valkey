# frozen_string_literal: true

require 'spec_helper'
require 'tmpdir'

describe 'Valkey maintenance actions' do
  step_into :valkey_backup, :valkey_upgrade, :valkey_restore
  platform 'ubuntu', '24.04'

  context 'without an explicit action' do
    recipe { valkey_backup 'idle' }
    it { is_expected.not_to run_ruby_block('backup idle') }
  end

  context 'with the wrong service confirmation' do
    recipe do
      valkey_backup 'save' do
        instance 'db'
        confirm_service 'valkey'
        action :create
      end
    end
    it { expect { chef_run }.to raise_error(/confirm_service/) }
  end

  context 'with an ambiguous restore' do
    recipe do
      valkey_restore 'recovery' do
        confirm_service 'valkey'
        backup_id 'save'
        redis_rdb '/safe/redis.rdb'
        action :restore
      end
    end
    it { expect { chef_run }.to raise_error(/one restore source/) }
  end

  context 'with Redis CE data' do
    recipe do
      valkey_restore 'recovery' do
        confirm_service 'valkey'
        redis_rdb '/safe/redis.rdb'
        redis_version '7.4.0'
        redis_sha256 'a' * 64
        action :restore
      end
    end
    it { expect { chef_run }.to raise_error(/Redis OSS 7.2/) }
  end

  context 'with a non-exact package version' do
    recipe do
      valkey_upgrade 'rolling' do
        confirm_service 'valkey'
        package_version 'latest'
        action :upgrade
      end
    end
    it { expect { chef_run }.to raise_error(/exact package/) }
  end
end

describe 'Valkey maintenance preflight and recovery' do
  let(:resource) do
    double('maintenance', instance: 'archive', name: 'jan1', confirm_service: 'valkey-archive', role: :standalone,
                          min_free_bytes: 10, max_lag_seconds: 5, package_version: '8.1.12-1.el9_9', allow_major: false)
  end
  let(:job) { ValkeyCookbook::Maintenance.new(resource, :upgrade, false) }

  before do
    require_relative '../../../libraries/valkey_maintenance' unless defined?(ValkeyCookbook::Maintenance)
    require_relative '../../../libraries/valkey_snapshot' unless ValkeyCookbook::Maintenance.private_method_defined?(:dataset)
  end

  it 'gates a major upgrade, allows an explicit transition and still rejects a downgrade' do
    expect { job.send(:validate_upgrade!, '7.2.14+dfsg1-0ubuntu0.1') }.to raise_error(/allow_major/)
    allow(resource).to receive(:allow_major).and_return(true)
    expect { job.send(:validate_upgrade!, '7.2.14+dfsg1-0ubuntu0.1') }.not_to raise_error
    expect { job.send(:validate_upgrade!, '8.2.0-1') }.to raise_error(/downgrade/)
    expect { job.send(:validate_upgrade!, '8.1.12-2') }.to raise_error(/downgrade/)
  end

  it 'refuses to touch a shared package when a Sentinel is running' do
    allow(Dir).to receive(:glob).with('/proc/[0-9]*/comm').and_return(['/proc/14/comm'])
    allow(Dir).to receive(:glob).with('/etc/systemd/system/*.service').and_return([])
    allow(File).to receive(:read).with('/proc/14/comm').and_return("valkey-sentinel\n")
    expect { job.send(:single_server!, '10') }.to raise_error(/dedicated/)
  end

  it 'uses the live Valkey version, ignoring the compatibility field' do
    allow(job).to receive(:healthy!).and_return('valkey_version' => '8.1.12', 'redis_version' => '7.2.4')
    allow(job).to receive(:package).and_return('7.2.4-1')
    expect { job.send(:prepare!) }.to raise_error(/running version differ/)
  end

  it 'accounts for a free space reserve' do
    allow(job).to receive(:command).with('df', '-Pk', '/data').and_return('disk 100 99 1 99% /data')
    expect { job.send(:space!, '/data', 1015) }.to raise_error(/Insufficient/)
  end

  it 'rejects a checksum mismatch and symlinked persistence files' do
    Dir.mktmpdir do |directory|
      directory = File.realpath(directory)
      allow(job).to receive(:private_directory!).with(directory)
      File.write("#{directory}/config", 'settings')
      File.write("#{directory}/dump.rdb", 'snapshot')
      state = { 'role' => 'master', 'aof' => false }
      state['files'] = job.send(:checksums, directory, state)
      File.write("#{directory}/dump.rdb", 'changed')
      expect { job.send(:verify_files!, directory, state) }.to raise_error(/integrity/)
      File.unlink("#{directory}/dump.rdb")
      File.symlink("#{directory}/config", "#{directory}/dump.rdb")
      expect { job.send(:verify_files!, directory, state) }.to raise_error(/Unsafe/)
    end
  end

  it 'rejects an incomplete multi-part AOF and directory traversal in the manifest' do
    Dir.mktmpdir do |directory|
      directory = File.realpath(directory)
      Dir.mkdir("#{directory}/appendonlydir")
      manifest = "#{directory}/appendonlydir/appendonly.aof.manifest"
      File.write(manifest, "file appendonly.aof.1.base.rdb seq 1 type b\n")
      expect { job.send(:dataset, directory, true) }.to raise_error(/Missing/)
      File.write(manifest, "file ../secret seq 1 type b\n")
      expect { job.send(:dataset, directory, true) }.to raise_error(/Invalid/)
    end
  end

  it 'allows a verified recovery copy from a failed upgrade while refusing incomplete backups' do
    Dir.mktmpdir do |directory|
      directory = File.realpath(directory)
      stub_const('ValkeyCookbook::Maintenance::ROOT', directory)
      source = "#{directory}/upgrade"
      snapshot = "#{source}/snapshot"
      FileUtils.mkdir_p(snapshot)
      allow(job).to receive(:private_directory!)
      allow(job).to receive(:validate_format!).with(snapshot, false)
      File.write("#{snapshot}/config", 'settings')
      File.write("#{snapshot}/dump.rdb", 'data')
      job.instance_variable_set(:@request, 'backup' => 'upgrade')
      state = { 'role' => 'master', 'version' => '7.2.14', 'aof' => false }
      job.instance_variable_set(:@state, state)
      state['files'] = job.send(:checksums, snapshot, state)
      File.write("#{source}/state.json", JSON.generate(state.merge('phase' => 'prepared')))
      expect { job.send(:restore_source) }.to raise_error(/Incomplete/)
      File.write("#{source}/state.json", JSON.generate(state.merge('phase' => 'captured')))
      expect(job.send(:restore_source)).to eq('dump.rdb' => "#{snapshot}/dump.rdb")
    end
  end

  context 'on a resumed restore' do
    let(:job) { ValkeyCookbook::Maintenance.new(resource, :restore, false) }

    around do |example|
      Dir.mktmpdir do |directory|
        @root = File.realpath(directory)
        example.run
      end
    end

    before do
      stub_const('ValkeyCookbook::Maintenance::ROOT', @root)
      allow(resource).to receive_messages(backup_id: 'backup', redis_rdb: nil, redis_version: nil, redis_sha256: nil)
      Dir.mkdir("#{@root}/jan1")
      @config = "#{@root}/config"
      File.write(@config, 'original')
      job.instance_variable_set(:@config, @config)
      @state = { 'request' => job.instance_variable_get(:@request), 'package' => '8.1.12-1.el9_9',
                 'files' => { 'config' => Digest::SHA256.file(@config).hexdigest } }
      allow(job).to receive(:private_directory!)
      allow(job).to receive(:verify_files!)
      expect(job).not_to receive(:restore!)
      expect(job).not_to receive(:command).with('systemctl', 'start', 'valkey-archive')
    end

    %w(captured starting).each do |phase|
      it "refuses a changed package in #{phase}" do
        File.write("#{@root}/jan1/state.json", JSON.generate(@state.merge('phase' => phase)))
        allow(job).to receive(:package).and_return('8.1.11-1.el9_9')
        expect { job.run }.to raise_error(/package changed/)
      end

      it "refuses a changed configuration in #{phase}" do
        File.write("#{@root}/jan1/state.json", JSON.generate(@state.merge('phase' => phase)))
        File.write(@config, 'changed')
        allow(job).to receive(:package).and_return('8.1.12-1.el9_9')
        expect { job.run }.to raise_error(/Config changed/)
      end
    end

    context 'after the starting checkpoint' do
      before do
        @target = "#{@root}/data"
        Dir.mkdir(@target)
        job.instance_variable_set(:@data, @target)
        @state.merge!('phase' => 'starting', 'inode' => File.stat(@target).ino, 'aof' => false,
                      'source_files' => { 'dump.rdb' => Digest::SHA256.hexdigest('restored') })
        File.write("#{@root}/jan1/state.json", JSON.generate(@state))
        allow(job).to receive(:package).and_return(@state['package'])
        allow(job).to receive(:active?).and_return(false)
      end

      it 'refuses a missing dump instead of starting an empty instance' do
        expect { job.run }.to raise_error(Errno::ENOENT, /dump\.rdb/)
      end

      it 'refuses a changed dump while stopped' do
        File.write("#{@target}/dump.rdb", 'changed')
        expect { job.run }.to raise_error(/dataset differs/)
      end

      it 'refuses a replaced data directory even when the service is already active' do
        File.rename(@target, "#{@target}.old")
        Dir.mkdir(@target)
        File.write("#{@target}/dump.rdb", 'restored')
        allow(job).to receive(:active?).and_return(true)
        expect { job.run }.to raise_error(/Unrecognised restored data directory/)
      end
    end
  end

  context 'on an interrupted Ubuntu upgrade' do
    let(:job) { ValkeyCookbook::Maintenance.new(resource, :upgrade, true) }
    let(:target) { '7.2.14+dfsg1-0ubuntu0.1' }

    before do
      allow(resource).to receive(:package_version).and_return(target)
    end

    %w(unpacked half-configured).each do |status|
      it "rejects a server marked #{status} even with the new version" do
        allow(job).to receive(:command).with('dpkg-query', any_args).and_return("install ok #{status}|#{target}\ninstall ok installed|#{target}")
        expect { job.send(:upgrade!) }.to raise_error(/fully installed/)
      end
    end

    it 'requires matching tools' do
      allow(job).to receive(:command).with('dpkg-query', any_args).and_return("install ok installed|#{target}\ninstall ok installed|7.2.12+dfsg1-0ubuntu0.1")
      expect { job.send(:upgrade!) }.to raise_error(/fully installed/)
    end

    it 'accepts a fully configured pair without repeating the transaction' do
      expect(job).to receive(:command).with('dpkg-query', '-W', anything, 'valkey-server', 'valkey-tools')
                                      .and_return("install ok installed|#{target}\ninstall ok installed|#{target}")
      expect { job.send(:upgrade!) }.not_to raise_error
    end
  end

  it 'resumes a failed post-upgrade health check without repeating the transaction' do
    Dir.mktmpdir do |directory|
      stub_const('ValkeyCookbook::Maintenance::ROOT', directory)
      allow(job).to receive(:private_directory!)
      allow(job).to receive(:verify_files!)
      allow(job).to receive(:prepare!) { job.send(:checkpoint, 'prepared') }
      allow(job).to receive(:capture!) { job.send(:checkpoint, 'captured') }
      allow(job).to receive(:apply!).once { job.send(:checkpoint, 'starting') }
      allow(job).to receive(:command).with('systemctl', 'start', 'valkey-archive').twice
      allow(job).to receive(:verify_config!)
      allow(job).to receive(:package).and_return('8.1.12-1.el9_9')
      allow(job).to receive(:wait_for_health).and_raise('offline')
      expect { job.run }.to raise_error(/offline/)
      allow(job).to receive(:wait_for_health).and_return('valkey_version' => '8.1.12')
      job.run
      expect(job.complete?).to be true
      job.run
      allow(resource).to receive(:package_version).and_return('8.2.1-1')
      changed = ValkeyCookbook::Maintenance.new(resource, :upgrade, false)
      allow(changed).to receive(:private_directory!)
      expect { changed.complete? }.to raise_error(/different parameters/)
    end
  end

  it 'resumes between data directory renames and keeps the previous data' do
    Dir.mktmpdir do |directory|
      directory = File.realpath(directory)
      target = "#{directory}/target"
      staging = "#{directory}/staging"
      Dir.mkdir(staging)
      Dir.mkdir("#{staging}.previous")
      File.write("#{staging}.previous/dump.rdb", 'previous')
      File.write("#{staging}/dump.rdb", 'current')
      state = { 'staging' => staging, 'inode' => File.stat(staging).ino, 'aof' => false,
                'ownership' => [Process.uid, Process.gid, 0o750], 'source_files' => { 'dump.rdb' => Digest::SHA256.hexdigest('current') } }
      job.instance_variable_set(:@data, target)
      job.instance_variable_set(:@state, state)
      allow(job).to receive(:active?).and_return(false)
      2.times { job.send(:restore!) }
      expect(File.read("#{target}/dump.rdb")).to eq('current')
      expect(File.read("#{staging}.previous/dump.rdb")).to eq('previous')
    end
  end

  context 'with an elected replica' do
    let(:info) do
      { server_name: 'valkey', process_id: '88', cluster_enabled: 0, role: 'slave', config_file: '/var/lib/valkey-archive/runtime.conf',
        slave_read_repl_offset: 1000, slave_repl_offset: 1000,
        master_last_io_seconds_ago: 2, master_link_status: 'up', master_sync_in_progress: 0, connected_slaves: 0 }
    end

    before do
      allow(resource).to receive(:role).and_return(:replica)
      allow(job).to receive(:cli).with('PING').and_return('PONG')
      allow(job).to receive(:cli).with('INFO') { info.map { |key, value| "#{key}:#{value}" }.join("\r\n") }
      allow(job).to receive(:command).with('systemctl', 'show', 'valkey-archive', '-p', 'MainPID', '--value').and_return('88')
    end

    it 'refuses stale replication' do
      info[:master_last_io_seconds_ago] = 6
      expect { job.send(:healthy!) }.to raise_error(/replication lag/)
    end

    it 'rejects recent I/O when received bytes are still waiting to be applied' do
      info[:master_last_io_seconds_ago] = 0
      info[:slave_read_repl_offset] = 4_000_000
      expect { job.send(:healthy!) }.to raise_error(/replication lag/)
    end

    it 'rejects a promoted primary' do
      info[:role] = 'master'
      expect { job.send(:healthy!) }.to raise_error(/active replica/)
    end

    it 'rejects busy or unhealthy persistence' do
      info[:loading] = 1
      expect { job.send(:healthy!) }.to raise_error(/Persistence/)
    end
  end
end
