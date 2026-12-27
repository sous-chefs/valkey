# frozen_string_literal: true

require 'shellwords'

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
property :extra_config, Hash, default: {}, sensitive: true

default_action :create

action_class do
  include ValkeyCookbook::Probe

  def resolved_service_name
    new_resource.service_name
  end

  def config_path
    ::File.join(new_resource.config_dir, "#{resolved_service_name}.conf")
  end

  def config_content
    directives = [
      ['bind', ValkeyCookbook::Config.bind_addresses(new_resource.bind)],
      ['port', new_resource.port],
      ['protected-mode', new_resource.protected_mode ? 'yes' : 'no'],
      ['supervised', new_resource.supervised],
      ['dir', new_resource.data_dir],
      ['pidfile', "#{new_resource.run_dir}/#{resolved_service_name}.pid"],
      ['logfile', "#{new_resource.log_dir}/#{resolved_service_name}.log"],
      ['appendonly', new_resource.appendonly ? 'yes' : 'no'],
    ]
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
    tls = new_resource.tls
    directives.concat(ValkeyCookbook::Security.tls_directives(tls)) if tls
    rendered = ValkeyCookbook::Config.render(directives + new_resource.extra_config.sort_by { |key, _| key.to_s })
    rendered << "# TLS material #{ValkeyCookbook::Security.tls_fingerprint(tls)}\n" if tls
    rendered << ValkeyCookbook::Security.acl(new_resource.acl_users)
  end

  def validate_identity!
    [resolved_service_name, new_resource.instance_name, new_resource.user, new_resource.group].each do |name|
      raise ArgumentError, 'Invalid Valkey service, instance or account name' unless name.match?(/\A[a-zA-Z0-9_][a-zA-Z0-9_.-]*\z/)
    end
    %i(config_dir data_dir log_dir run_dir binary_path cli_path).each do |property|
      path = new_resource.public_send(property)
      unless path.match?(%r{\A/(?:[a-zA-Z0-9_.-]+/)*[a-zA-Z0-9_.-]+\z}) && (path.split('/') & %w(. ..)).empty?
        raise ArgumentError, "Invalid Valkey #{property}"
      end
    end
  end

  def validate_instance!
    validate_identity!
    ValkeyCookbook::Security.validate!(new_resource)
    raise ArgumentError, 'Invalid Valkey port' unless (0..65_535).cover?(new_resource.port)

    if new_resource.instance_name != 'default' && ::File.file?(config_path)
      uses_legacy_dir = ::File.foreach(config_path).any? do |line|
        next false unless line.match?(/\A\s*dir\s/i)

        directory = Shellwords.split(line)[1]
        directory && ::File.expand_path(directory) == '/var/lib/valkey'
      end
      if uses_legacy_dir && new_resource.data_dir != '/var/lib/valkey'
        raise ArgumentError, 'Existing named instance uses /var/lib/valkey. Select its current data_dir explicitly or migrate it before converging.'
      end
    end

    instance = [new_resource.instance_name, resolved_service_name, config_path]
    directories = %i(config_dir data_dir log_dir run_dir).to_h do |property|
      [property, canonical_directory(new_resource.public_send(property))]
    end
    peers = node.run_state[:valkey_instance_directories] ||= {}
    directories.each do |property, path|
      if property != :run_dir && overlap?(path, directories[:run_dir])
        raise ArgumentError, "Valkey #{property} overlaps run_dir"
      end
      peers.each do |identity, paths|
        next if identity == instance

        if overlap?(path, paths[:run_dir]) || (property == :run_dir && paths.values.any? { |directory| overlap?(path, directory) })
          raise ArgumentError, 'Valkey instance runtime directories overlap managed paths'
        end
      end
    end
    peers[instance] = directories

    claims = node.run_state[:valkey_instance_claims] ||= {}
    identities = [[:unit, resolved_service_name], [:data, directories[:data_dir]], [:config, config_path]]
    identities << [:port, new_resource.port] if new_resource.port.positive?
    identities << [:port, new_resource.tls[:port]] if new_resource.tls
    identities.each do |claim|
      owner = claims[claim]
      raise ArgumentError, "Valkey instances share #{claim.join(' ')}" if owner && owner != instance

      claims[claim] = instance
    end
  end

  # Resolve existing ancestors too when the instance directory has yet to be created.
  def canonical_directory(path)
    return ::File.realpath(path) if ::File.exist?(path)
    raise ArgumentError, "Valkey directory contains a dangling symlink: #{path}" if ::File.symlink?(path)

    ::File.join(canonical_directory(::File.dirname(path)), ::File.basename(path))
  end

  def overlap?(left, right)
    left == right || left.start_with?("#{right}/") || right.start_with?("#{left}/")
  end

  def instance_ready?
    username = new_resource.readiness_user
    password = username ? new_resource.acl_users.fetch(username).fetch(:password) : new_resource.requirepass
    valkey_ready?(new_resource.cli_path, new_resource.readiness_host, new_resource.port, password,
                  new_resource.unixsocket, username: username, tls: new_resource.tls)
  end

  def check_ready
    return unless new_resource.check_readiness

    ruby_block "wait for #{resolved_service_name} readiness" do
      block do
        unless instance_ready?
          raise "Valkey #{resolved_service_name} did not become ready"
        end
      end
      not_if { instance_ready? }
      retries 10
      retry_delay 1
    end
  end

  def unit_content
    unit = {
      Unit: {
        Description: "Valkey instance #{resolved_service_name}",
        After: 'network-online.target',
        Wants: 'network-online.target',
      },
      Service: {
        Type: new_resource.supervised == 'systemd' ? 'notify' : 'simple',
        User: new_resource.user,
        Group: new_resource.group,
        ExecStart: "#{new_resource.binary_path} #{config_path}",
        KillSignal: 'SIGTERM',
        Restart: new_resource.restart_policy,
        LimitNOFILE: [10_000, new_resource.maxclients.to_i + 32].max,
      },
      Install: {
        WantedBy: 'multi-user.target',
      },
    }
    if new_resource.run_dir == "/run/#{resolved_service_name}"
      unit[:Service][:RuntimeDirectory] = new_resource.run_dir.delete_prefix('/run/')
      unit[:Service][:RuntimeDirectoryMode] = '0750'
      unit[:Service][:RuntimeDirectoryPreserve] = 'yes'
    end
    unit
  end
end

action :create do
  validate_instance!
  rendered_config = config_content

  group new_resource.group do
    system new_resource.system_user
  end

  user new_resource.user do
    gid new_resource.group
    system new_resource.system_user
    shell '/usr/sbin/nologin'
    home "/var/lib/#{new_resource.user}"
    manage_home false
  end

  [new_resource.config_dir, new_resource.data_dir, new_resource.log_dir, new_resource.run_dir].each do |dir_path|
    directory dir_path do
      owner new_resource.user
      group new_resource.group
      mode '0750'
      recursive true
    end
  end

  config = file config_path do
    content rendered_config
    owner new_resource.user
    group new_resource.group
    mode(new_resource.requirepass || !new_resource.acl_users.empty? || !new_resource.extra_config.empty? ? '0600' : '0640')
    sensitive true
    backup false
  end

  next unless new_resource.manage_service

  unit = systemd_unit "#{resolved_service_name}.service" do
    content unit_content
    action :create
  end
  unit_changed = unit.updated_by_last_action?
  systemd_unit "#{resolved_service_name}.service" do
    action :enable
  end
  if config.updated_by_last_action? || unit_changed
    systemd_unit "#{resolved_service_name}.service" do
      action :restart
    end
    check_ready
  end
end

action :start do
  validate_identity!
  next unless new_resource.manage_service

  systemd_unit "#{resolved_service_name}.service" do
    action :start
  end
  check_ready
end

action :stop do
  validate_identity!
  next unless new_resource.manage_service

  systemd_unit "#{resolved_service_name}.service" do
    action :stop
  end
end

action :restart do
  validate_identity!
  next unless new_resource.manage_service

  systemd_unit "#{resolved_service_name}.service" do
    action :restart
  end
  check_ready
end

action :reload do
  validate_identity!
  next unless new_resource.manage_service

  systemd_unit "#{resolved_service_name}.service" do
    action :reload_or_restart
  end
  check_ready
end

action :delete do
  validate_identity!

  systemd_unit "#{resolved_service_name}.service" do
    action [:stop, :disable, :delete]
  end if new_resource.manage_service

  file config_path do
    sensitive true
    backup false
    action :delete
  end
end
