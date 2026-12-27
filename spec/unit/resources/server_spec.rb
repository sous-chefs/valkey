# frozen_string_literal: true

require 'spec_helper'

describe 'valkey_server' do
  step_into :valkey_server
  platform 'ubuntu', '24.04'

  context 'with default properties' do
    recipe do
      valkey_server 'default'
    end

    it { is_expected.to create_group('valkey') }
    it { is_expected.to create_user('valkey') }
    it { is_expected.to create_directory('/etc/valkey') }
    it { is_expected.to create_file('/etc/valkey/valkey.conf').with_content(/port 6379/) }
    it { is_expected.to create_systemd_unit('valkey.service') }
    it { is_expected.to enable_systemd_unit('valkey.service') }
  end

  context 'with a named instance' do
    recipe do
      valkey_server 'cache' do
        port 6380
        maxmemory '256mb'
        extra_config lazyfree_lazy_eviction: 'yes'
      end
    end

    it { is_expected.to create_file('/etc/valkey/valkey-cache.conf').with_content(/port 6380/) }
    it { is_expected.to create_file('/etc/valkey/valkey-cache.conf').with_content(/maxmemory 256mb/) }
    it { is_expected.to create_file('/etc/valkey/valkey-cache.conf').with_content(/lazyfree_lazy_eviction yes/) }
    it { is_expected.to create_systemd_unit('valkey-cache.service') }
  end

  context 'with external supervision' do
    recipe do
      valkey_server 'external' do
        manage_service false
        action [:create, :start, :restart, :reload, :stop]
      end
    end
    it { is_expected.to create_file('/etc/valkey/valkey-external.conf').with_content(/^supervised no$/) }
    it { is_expected.to create_directory('/var/lib/valkey-external') }
    it { expect(chef_run.resource_collection.select { |r| r.resource_name == :systemd_unit }).to be_empty }
  end

  context 'when deleting an instance' do
    recipe { valkey_server('cache') { action :delete } }
    it { is_expected.to delete_file('/etc/valkey/valkey-cache.conf') }
    it { is_expected.to delete_systemd_unit('valkey-cache.service') }
    it { is_expected.not_to delete_directory('/var/lib/valkey-cache') }
    it { is_expected.not_to delete_directory('/etc/valkey') }
  end

  context 'with conflicting data paths' do
    recipe do
      valkey_server 'default'
      valkey_server 'cache' do
        data_dir '/var/lib/valkey'
        port 6380
      end
    end
    it { expect { chef_run }.to raise_error(/instances share data/) }
  end

  context 'with a multiline directive' do
    recipe { valkey_server('default') { extra_config timeout: "1\nport 0" } }
    it { expect { chef_run }.to raise_error(/Control character in timeout/) }
  end

  context 'with legacy named-instance data' do
    recipe { valkey_server('cache') { port 6380 } }
    before do
      allow(File).to receive(:file?).and_call_original
      allow(File).to receive(:file?).with('/etc/valkey/valkey-cache.conf').and_return(true)
      allow(File).to receive(:foreach).and_call_original
      allow(File).to receive(:foreach).with('/etc/valkey/valkey-cache.conf').and_return(["  DIR\t\"/var/lib/valkey/\"\n"])
    end
    it { expect { chef_run }.to raise_error(%r{Existing named instance uses /var/lib/valkey}) }
  end

  context 'with a custom service and executable' do
    recipe do
      valkey_server 'default' do
        service_name 'cache-service'
        binary_path '/opt/valkey/bin/server'
        restart_policy 'always'
      end
    end
    it 'configures graceful shutdown without a CLI password and keeps the default data path' do
      settings = chef_run.find_resource(:systemd_unit, 'cache-service.service', :create).content.fetch(:Service)
      expect(settings).to include(ExecStart: '/opt/valkey/bin/server /etc/valkey/cache-service.conf', KillSignal: 'SIGTERM', Restart: 'always')
      expect(settings).not_to have_key(:ExecStop)
      expect(chef_run).to create_directory('/var/lib/valkey')
    end
  end

  context 'with data inside the runtime directory' do
    recipe { valkey_server('cache') { data_dir '/run/valkey-cache/data' } }
    it { expect { chef_run }.to raise_error(/data_dir overlaps run_dir/) }
  end

  context 'with a shared runtime directory' do
    recipe do
      valkey_server 'default'
      valkey_server 'cache' do
        port 6380
        run_dir '/run/valkey'
      end
    end
    it { expect { chef_run }.to raise_error(/runtime directories overlap/) }
  end

  context 'with an explicitly shared legacy directory managed outside systemd' do
    recipe { valkey_server('cache') { run_dir '/run/valkey' } }
    it 'keeps this legacy directory outside systemd ownership' do
      unit = chef_run.find_resource(:systemd_unit, 'valkey-cache.service', :create)
      expect(unit.content.fetch(:Service)).not_to have_key(:RuntimeDirectory)
    end
  end

  context 'when distinct services have the same instance name and port' do
    recipe do
      valkey_server('one') { instance_name 'shared' }
      valkey_server 'two' do
        instance_name 'shared'
        service_name 'second'
      end
    end
    it { expect { chef_run }.to raise_error(/instances share port/) }
  end

  context 'when distinct services have the same instance name and data directory' do
    recipe do
      valkey_server('one') { instance_name 'shared' }
      valkey_server 'two' do
        instance_name 'shared'
        service_name 'second'
        data_dir '/var/lib/valkey-shared'
        port 6380
      end
    end
    it { expect { chef_run }.to raise_error(/instances share data/) }
  end

  context 'with a runtime symlink pointing at the data directory' do
    recipe do
      valkey_server 'cache' do
        data_dir '/var/lib/example/data'
        run_dir '/run/example-link'
      end
    end
    before do
      allow(File).to receive(:exist?).and_call_original
      allow(File).to receive(:exist?).with('/run/example-link').and_return(true)
      allow(File).to receive(:realpath).and_call_original
      allow(File).to receive(:realpath).with('/run/example-link').and_return(File.join(File.realpath('/var'), 'lib/example'))
    end
    it { expect { chef_run }.to raise_error(/data_dir overlaps run_dir/) }
  end

  context 'with snapshots and ordered includes' do
    recipe do
      valkey_server 'default' do
        save [[900, 1], [30, 10]]
        includes ['/etc/valkey/z.conf', '/etc/valkey/a.conf']
        lazyfree_lazy_eviction false
        extra_config 'zset-max-listpack-entries' => 256, 'hz' => 20
      end
    end
    it 'preserves schedule and include order and sorts extra directives' do
      content = chef_run.find_resource(:file, '/etc/valkey/valkey.conf').content
      expect(content).to include("save 900 1 30 10\n", "lazyfree-lazy-eviction no\n")
      expect(content).to include("include \"/etc/valkey/z.conf\"\ninclude \"/etc/valkey/a.conf\"\nhz 20\nzset-max-listpack-entries 256\n")
    end
  end

  context 'with conflicting typed and extra settings' do
    recipe do
      valkey_server 'default' do
        maxclients 1500
        extra_config 'MaxClients' => 2000
      end
    end
    it { expect { chef_run }.to raise_error(/Duplicate Valkey directive maxclients/) }
  end

  context 'with invalid snapshot intervals' do
    recipe { valkey_server('default') { save [[-1, 3]] } }
    it { expect { chef_run }.to raise_error(/positive integer seconds and changes/) }
  end

  context 'with a multiline include path' do
    recipe { valkey_server('default') { includes ["/etc/valkey/a\nport 0"] } }
    it { expect { chef_run }.to raise_error(/Control character/) }
  end

  context 'with a Unix socket at the PID path' do
    recipe { valkey_server('default') { unixsocket '/run/valkey/valkey.pid' } }
    it { expect { chef_run }.to raise_error(/Unix socket and PID file/) }
  end

  context 'with repeated separators before the Unix socket name' do
    recipe { valkey_server('default') { unixsocket '/run/valkey//valkey.pid' } }
    it { expect { chef_run }.to raise_error(/directly inside the instance run_dir/) }
  end
end
