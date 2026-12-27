# frozen_string_literal: true

require 'spec_helper'
require 'tempfile'
require_relative '../../../libraries/valkey_probe'
require_relative '../../../libraries/valkey_security'

describe 'valkey_server security' do
  step_into :valkey_server
  platform 'ubuntu', '24.04'

  context 'with named identities' do
    recipe do
      valkey_server 'default' do
        acl_users 'app' => { password: 'secret-password', categories: ['read'], keys: ['app:*'], channels: ['feed:*'], commands: ['ping'] }
      end
    end

    it 'disables anonymous access and stores only the password hash without backups' do
      config = chef_run.find_resource(:file, '/etc/valkey/valkey.conf')
      expect(config.sensitive).to be true
      expect(config.backup).to eq(false).or eq(0)
      expect(config.content).to include("user default reset off\nuser app reset resetchannels on ##{Digest::SHA256.hexdigest('secret-password')} ~app:* &feed:* +@read +ping\n")
      expect(config.content).not_to include('secret-password')
    end
  end

  context 'with conflicting credentials' do
    recipe do
      valkey_server 'default' do
        requirepass 'password'
        acl_users 'app' => { password: 'secret' }
      end
    end
    it { expect { chef_run }.to raise_error(/Choose requirepass or acl_users/) }
  end

  context 'with externally managed ACLs' do
    recipe { valkey_server('default') { extra_config 'aclfile' => '/etc/valkey/users.acl' } }
    it { is_expected.to create_file('/etc/valkey/valkey.conf').with_content(%r{^aclfile /etc/valkey/users.acl$}) }
  end

  context 'with both external and managed ACLs' do
    recipe do
      valkey_server 'default' do
        extra_config 'ACLFILE' => '/etc/valkey/users.acl'
        acl_users 'app' => { password: 'secret' }
      end
    end
    it { expect { chef_run }.to raise_error(/Use aclfile without/) }
  end

  context 'with both an external ACL and requirepass' do
    recipe do
      valkey_server 'default' do
        extra_config aclfile: '/etc/valkey/users.acl'
        requirepass 'password'
      end
    end
    it { expect { chef_run }.to raise_error(/Use aclfile without/) }
  end

  context 'with an external ACL on a public plaintext listener' do
    recipe do
      valkey_server 'default' do
        extra_config 'aclfile' => '/etc/valkey/users.acl'
        bind '0.0.0.0'
      end
    end
    it { expect { chef_run }.to raise_error(/allow_unsafe_exposure/) }
  end

  context 'with a public bind' do
    recipe { valkey_server('default') { bind ['127.0.0.1', '-::'] } }
    it { expect { chef_run }.to raise_error(/allow_unsafe_exposure/) }
  end

  context 'with explicit exposure' do
    recipe do
      valkey_server 'default' do
        bind '0.0.0.0'
        allow_unsafe_exposure true
      end
    end
    it { is_expected.to create_file('/etc/valkey/valkey.conf').with_content(/^bind 0.0.0.0$/) }
  end

  context 'with simultaneous plaintext and TLS' do
    recipe { valkey_server('default') { tls port: 6383 } }
    it { expect { chef_run }.to raise_error(/TLS requires port 0/) }
  end

  context 'with a missing monitor identity' do
    recipe do
      valkey_server 'default' do
        acl_users 'app' => { password: 'secret' }
        check_readiness true
      end
    end
    it { expect { chef_run }.to raise_error(/readiness_user/) }
  end
end

describe ValkeyCookbook::Security do
  it 'rejects rule injection' do
    expect { described_class.acl('app' => { password: 'pass', keys: ['x +@all'] }) }.to raise_error(/Invalid ACL keys/)
  end

  it 'detects rotation in place and refuses world-readable private keys' do
    Tempfile.create('tls') do |file|
      tls = { port: 6383, cert: file.path, key: file.path, ca: file.path }
      described_class.validate_tls!(tls)
      original = described_class.tls_fingerprint(tls)
      file.write('rotated')
      file.flush
      expect(described_class.tls_fingerprint(tls)).not_to eq(original)
      file.chmod(0o644)
      expect { described_class.validate_tls!(tls) }.to raise_error(/0640/)
    end
  end
end

describe ValkeyCookbook::Probe do
  subject(:probe) { Object.new.extend(described_class) }

  it 'sends the password through the environment and verifies the peer with the supplied CA' do
    tls = { port: 6383, cert: 'server', key: 'private', ca: 'ca', client_cert: 'monitor', client_key: 'monitor-key' }
    expect(probe).to receive(:shell_out).with('cli', '-h', 'localhost', '-p', '6383', '--tls', '--cacert', 'ca',
                                              '--cert', 'monitor', '--key', 'monitor-key', '--user', 'health', 'PING',
                                              environment: { 'REDISCLI_AUTH' => 'secret' }, timeout: 5)
                                        .and_return(double(exitstatus: 0, stdout: "PONG\n", stderr: ''))
    expect(probe.valkey_ready?('cli', 'localhost', 0, 'secret', username: 'health', tls: tls)).to be true
  end
end
