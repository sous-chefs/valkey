# frozen_string_literal: true

require 'spec_helper'

describe 'valkey_install' do
  step_into :valkey_install

  context 'on Debian 13' do
    platform 'debian', '13'

    recipe do
      valkey_install 'default'
      valkey_install 'custom' do
        package_name 'custom-server'
        action :hold
      end
    end

    it { is_expected.to install_package('valkey-server') }
    it { is_expected.to lock_package('custom-server') }
  end

  context 'on ubuntu' do
    platform 'ubuntu', '24.04'

    recipe do
      valkey_install 'default' do
        install_compat_package true
      end
    end

    it { is_expected.to periodic_apt_update('valkey-package-cache') }
    it { is_expected.to install_package('valkey') }
    it { is_expected.to install_package('valkey-redis-compat') }
  end

  context 'on almalinux' do
    platform 'almalinux', '9'

    recipe do
      valkey_install 'default' do
        install_compat_package true
        install_doc_package true
      end
    end

    it { is_expected.to install_package('valkey') }
    it { is_expected.to install_package('valkey-compat-redis') }
    it { is_expected.to install_package('valkey-doc') }
  end

  context 'with a signed APT repository and a version pin' do
    platform 'ubuntu', '24.04'
    recipe do
      valkey_install 'pinned' do
        repository_url 'https://repo.example/apt'
        repository_key '/etc/apt/keyrings/example.gpg'
        repository_distribution 'noble'
        package_name 'example-valkey'
        version '8.0.0-1'
        action :upgrade
      end
    end
    it { is_expected.to add_apt_repository('valkey').with(options: ['signed-by=/etc/apt/keyrings/example.gpg']) }
    it { is_expected.to install_package('example-valkey').with(version: '8.0.0-1') }
  end

  context 'with a signed RPM repository' do
    platform 'almalinux', '9'
    recipe do
      valkey_install 'custom' do
        repository_url 'https://repo.example/rpm'
        repository_key 'file:///etc/pki/rpm-gpg/example'
        action :upgrade
      end
    end
    it { is_expected.to create_yum_repository('valkey').with(gpgcheck: true, repo_gpgcheck: true) }
    it { is_expected.to upgrade_package('valkey') }
  end

  context 'when holding and unholding the package' do
    platform 'ubuntu', '24.04'
    recipe do
      valkey_install('pin') { action [:hold, :unhold] }
    end
    it { is_expected.to lock_package('valkey') }
    it { is_expected.to unlock_package('valkey') }
  end
end
