# frozen_string_literal: true

provides :valkey_sentinel
unified_mode true

property :instance_name, String, name_property: true
property :user, String, default: 'valkey'
property :group, String, default: 'valkey'
property :system_user, [true, false], default: true
property :service_name, String, default: lazy { "valkey-sentinel-#{instance_name}" }
property :config_dir, String, default: '/etc/valkey'
property :data_dir, String, default: lazy { "/var/lib/#{service_name}" }
property :log_dir, String, default: lazy { "/var/log/#{service_name}" }
property :run_dir, String, default: lazy { "/run/#{service_name}" }
property :binary_path, String, default: '/usr/bin/valkey-server'
property :cli_path, String, default: '/usr/bin/valkey-cli'
property :restart_policy, String, equal_to: %w(no on-failure always), default: 'on-failure'
property :check_readiness, [true, false], default: false
property :readiness_host, String, default: '127.0.0.1'
property :bind, [String, Array], default: '127.0.0.1'
property :port, Integer, default: 26379
property :protected_mode, [true, false], default: true
property :supervised, String, default: 'systemd'
property :requirepass, [String, NilClass], sensitive: true
property :tls, Hash
property :allow_unsafe_exposure, [true, false], default: false
property :monitors, Hash, sensitive: true
property :announce_ip, String
property :announce_port, Integer
property :resolve_hostnames, [true, false], default: false
property :announce_hostnames, [true, false], default: false

default_action :create

action_class do
  include ValkeyCookbook::Probe
  include ValkeyCookbook::Instance

  def sentinel?
    true
  end

  def ha?
    true
  end

  def validate_security!
    ValkeyCookbook::Security.validate_listener!(new_resource)
    if new_resource.tls && !new_resource.tls[:replication]
      raise ArgumentError, 'Sentinel TLS requires replication: true'
    end
    raise ArgumentError, 'Sentinel requires a listener' if new_resource.port.zero? && !new_resource.tls
  end

  def config_content
    directives = base_directives
    directives << ['requirepass', ValkeyCookbook::Config.quote(new_resource.requirepass)] if new_resource.requirepass
    tls = new_resource.tls
    directives.concat(ValkeyCookbook::Security.tls_directives(tls)) if tls
    rendered = ValkeyCookbook::Config.render(directives)
    rendered << "# TLS material #{ValkeyCookbook::Security.tls_fingerprint(tls)}\n" if tls
    rendered << ValkeyCookbook::HA.sentinel(new_resource)
  end

  def instance_ready?
    valkey_ready?(new_resource.cli_path, new_resource.readiness_host, new_resource.port, new_resource.requirepass, tls: new_resource.tls)
  end
end

action :create do
  create_instance
end

action :start do
  service_action :start
end

action :stop do
  service_action :stop
end

action :restart do
  service_action :restart
end

action :reload do
  service_action :reload_or_restart
end

action :delete do
  delete_instance
end
