# frozen_string_literal: true

provides :valkey_install
unified_mode true

property :package_name, [String, NilClass]
property :version, [String, NilClass]
property :install_compat_package, [true, false], default: false
property :compat_package_name, [String, NilClass]
property :install_doc_package, [true, false], default: false
property :doc_package_name, [String, NilClass]

property :repository_url, String, regex: %r{\Ahttps://[^\s]+\z}
property :repository_key, String
property :repository_name, String, default: 'valkey', regex: /\A[a-zA-Z0-9_-]+\z/
property :repository_distribution, String
property :repository_components, Array, default: ['main']
property :cache_frequency, Integer, default: 86_400, callbacks: { 'must be positive' => :positive?.to_proc }

default_action :install

action_class do
  def resolved_package_name
    return new_resource.package_name if new_resource.package_name
    return 'valkey-server' if platform?('debian') && node['platform_version'].to_i >= 13

    'valkey'
  end

  def resolved_compat_package_name
    return new_resource.compat_package_name if new_resource.compat_package_name

    platform_family?('debian') ? 'valkey-redis-compat' : 'valkey-compat-redis'
  end

  def resolved_doc_package_name
    new_resource.doc_package_name || 'valkey-doc'
  end

  def configure_repository
    return unless new_resource.repository_url
    raise ArgumentError, 'repository_key is required for a custom repository' if new_resource.repository_key.to_s.empty?

    if platform_family?('debian')
      unless new_resource.repository_key.match?(%r{\A/[a-zA-Z0-9_./-]+\z})
        raise ArgumentError, 'APT repository_key must be an installed absolute keyring path'
      end
      apt_repository new_resource.repository_name do
        uri new_resource.repository_url
        distribution new_resource.repository_distribution if new_resource.repository_distribution
        components new_resource.repository_components
        options ["signed-by=#{new_resource.repository_key}"]
      end
    elsif platform_family?('rhel', 'fedora')
      unless new_resource.repository_key.match?(%r{\A(?:https://|file:///)[^\s]+\z})
        raise ArgumentError, 'RPM repository_key must be an HTTPS or file URI'
      end
      yum_repository new_resource.repository_name do
        baseurl new_resource.repository_url
        gpgkey new_resource.repository_key
        gpgcheck true
        repo_gpgcheck true
      end
    else
      raise ArgumentError, 'custom repositories require an APT or RPM platform'
    end
  end

  def manage_packages(operation)
    configure_repository
    if platform_family?('debian')
      apt_update 'valkey-package-cache' do
        frequency new_resource.cache_frequency
        action :periodic
      end
    end

    package resolved_package_name do
      version new_resource.version if new_resource.version
      action new_resource.version ? :install : operation
    end

    if new_resource.install_compat_package
      package(resolved_compat_package_name) { action operation }
    end
    if new_resource.install_doc_package
      package(resolved_doc_package_name) { action operation }
    end
  end
end

action :install do
  manage_packages(:install)
end

action :upgrade do
  manage_packages(:upgrade)
end

action :hold do
  package(resolved_package_name) { action :lock }
end

action :unhold do
  package(resolved_package_name) { action :unlock }
end

action :remove do
  package resolved_doc_package_name do
    action :remove
    only_if { new_resource.install_doc_package }
  end

  package resolved_compat_package_name do
    action :remove
    only_if { new_resource.install_compat_package }
  end

  package resolved_package_name do
    action :remove
  end
end
