# frozen_string_literal: true

provides :valkey_server
unified_mode true

property :instance_name, String, name_property: true
property :user, String, default: 'valkey'
property :group, String, default: 'valkey'
property :system_user, [true, false], default: true
property :service_name, String, default: lazy { instance_name == 'default' ? 'valkey' : "valkey-#{instance_name}" }
property :config_dir, String, default: '/etc/valkey'
property :data_dir, String, default: lazy { instance_name == 'default' ? '/var/lib/valkey' : "/var/lib/#{service_name}" }
property :log_dir, String, default: lazy { instance_name == 'default' ? '/var/log/valkey' : "/var/log/#{service_name}" }
property :run_dir, String, default: lazy { instance_name == 'default' ? '/run/valkey' : "/run/#{service_name}" }
property :binary_path, String, default: '/usr/bin/valkey-server'
property :cli_path, String, default: '/usr/bin/valkey-cli'
property :manage_service, [true, false], default: true
property :restart_policy, String, equal_to: %w(no on-failure always), default: 'on-failure'
property :check_readiness, [true, false], default: false
property :readiness_host, String, default: '127.0.0.1'
property :bind, [String, Array], default: '127.0.0.1'
property :port, Integer, default: 6379
property :protected_mode, [true, false], default: true
property :supervised, String, default: lazy { manage_service ? 'systemd' : 'no' }
property :appendonly, [true, false], default: false
property :requirepass, [String, NilClass], sensitive: true
property :tls, Hash
property :acl_users, Hash, default: {}, sensitive: true
property :readiness_user, String
property :allow_unsafe_exposure, [true, false], default: false
property :maxmemory, [String, NilClass]
property :save, Array
property :appendfsync, String, equal_to: %w(always everysec no)
property :auto_aof_rewrite_percentage, Integer, callbacks: { 'must be non-negative' => ->(v) { v >= 0 } }
property :auto_aof_rewrite_min_size, String, regex: /\A\d+(?:[kmg]b?)?\z/i
property :maxmemory_policy, String, equal_to: %w(noeviction allkeys-lru volatile-lru allkeys-lfu volatile-lfu allkeys-random volatile-random volatile-ttl)
property :maxmemory_samples, Integer, callbacks: { 'must be positive' => ->(v) { v > 0 } }
property :maxclients, Integer, callbacks: { 'must be positive' => ->(v) { v > 0 } }
property :timeout, Integer, callbacks: { 'must be non-negative' => ->(v) { v >= 0 } }
property :tcp_keepalive, Integer, callbacks: { 'must be non-negative' => ->(v) { v >= 0 } }
property :io_threads, Integer, callbacks: { 'must be between 1 and 128' => ->(v) { (1..128).cover?(v) } }
property :lazyfree_lazy_eviction, [true, false]
property :lazyfree_lazy_expire, [true, false]
property :lazyfree_lazy_server_del, [true, false]
property :activedefrag, [true, false]
property :slowlog_log_slower_than, Integer
property :slowlog_max_len, Integer, callbacks: { 'must be non-negative' => ->(v) { v >= 0 } }
property :latency_monitor_threshold, Integer, callbacks: { 'must be non-negative' => ->(v) { v >= 0 } }
property :notify_keyspace_events, String
property :unixsocket, String
property :unixsocketperm, String, regex: /\A[0-7]{3}\z/
property :includes, Array
property :replication, Hash, sensitive: true
property :extra_config, Hash, default: {}, sensitive: true

default_action :create

action_class do
  include ValkeyCookbook::Probe
  include ValkeyCookbook::Instance

  def sentinel?
    false
  end

  def ha?
    !new_resource.replication.nil?
  end

  def validate_security!
    ValkeyCookbook::Security.validate!(new_resource)
    return unless ha?

    if new_resource.tls && !new_resource.tls[:replication]
      raise ArgumentError, 'HA TLS requires replication: true'
    end
    if new_resource.includes || new_resource.extra_config.keys.any? { |key| key.to_s.match?(/\A(?:replicaof|slaveof|include)\z/i) }
      raise ArgumentError, 'Use replication without includes or extra role settings'
    end
    new_resource.extra_config.each do |key, value|
      next unless %w(dbfilename appendfilename appenddirname).include?(key.to_s.downcase)

      # Escaped arguments can encode the same name with hexadecimal bytes.
      filename = value.to_s.strip
      if filename.include?('\\') || filename.delete(%q("')).casecmp?('runtime.conf')
        raise ArgumentError, 'Use literal persistence filenames distinct from the reserved HA runtime.conf'
      end
    end
  end

  def config_content
    directives = base_directives
    directives << ['appendonly', new_resource.appendonly ? 'yes' : 'no']
    directives << ['requirepass', ValkeyCookbook::Config.quote(new_resource.requirepass)] if new_resource.requirepass
    directives << ['maxmemory', new_resource.maxmemory] if new_resource.maxmemory
    %i(appendfsync auto_aof_rewrite_percentage auto_aof_rewrite_min_size maxmemory_policy maxmemory_samples
       maxclients timeout tcp_keepalive io_threads lazyfree_lazy_eviction lazyfree_lazy_expire lazyfree_lazy_server_del
       activedefrag slowlog_log_slower_than slowlog_max_len latency_monitor_threshold unixsocketperm).each do |property|
      value = new_resource.public_send(property)
      next if value.nil?

      value = 'yes' if value == true
      value = 'no' if value == false
      directives << [property.to_s.tr('_', '-'), value]
    end
    directives << ['save', ValkeyCookbook::Config.snapshot_schedule(new_resource.save)] if new_resource.save
    if new_resource.notify_keyspace_events
      directives << ['notify-keyspace-events', ValkeyCookbook::Config.quote(new_resource.notify_keyspace_events)]
    end
    if new_resource.unixsocket
      socket_name = ::File.basename(new_resource.unixsocket)
      unless new_resource.unixsocket == ::File.join(new_resource.run_dir, socket_name) && socket_name.match?(/\A[a-zA-Z0-9_-][a-zA-Z0-9_.-]*\z/)
        raise ArgumentError, 'Place the Unix socket directly inside the instance run_dir'
      end
      if socket_name == "#{resolved_service_name}.pid"
        raise ArgumentError, 'Unix socket and PID file must have different paths'
      end
      directives << ['unixsocket', ValkeyCookbook::Config.quote(new_resource.unixsocket)]
    elsif new_resource.unixsocketperm
      raise ArgumentError, 'unixsocketperm requires unixsocket'
    end
    if new_resource.includes
      paths = new_resource.includes
      raise ArgumentError, 'Duplicate Valkey include path' unless paths.uniq == paths
      unless paths.all? { |path| path.is_a?(String) && path.start_with?('/') }
        raise ArgumentError, 'Valkey include requires absolute paths'
      end
      directives << ['include', paths]
    end
    directives.concat(ValkeyCookbook::HA.replication(new_resource.replication)) if ha?
    tls = new_resource.tls
    directives.concat(ValkeyCookbook::Security.tls_directives(tls)) if tls
    rendered = ValkeyCookbook::Config.render(directives + new_resource.extra_config.sort_by { |key, _| key.to_s })
    rendered << "# TLS material #{ValkeyCookbook::Security.tls_fingerprint(tls)}\n" if tls
    rendered << ValkeyCookbook::Security.acl(new_resource.acl_users)
  end

  def instance_ready?
    username = new_resource.readiness_user
    password = username ? new_resource.acl_users.fetch(username).fetch(:password) : new_resource.requirepass
    valkey_ready?(new_resource.cli_path, new_resource.readiness_host, new_resource.port, password,
                  new_resource.unixsocket, username: username, tls: new_resource.tls)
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
