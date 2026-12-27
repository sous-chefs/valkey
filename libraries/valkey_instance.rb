# frozen_string_literal: true

require 'shellwords'

module ValkeyCookbook
  module Instance
    HA_HEADER = "# Valkey HA settings\n"

    def resolved_service_name
      new_resource.service_name
    end

    def config_path
      ::File.join(new_resource.config_dir, "#{resolved_service_name}.conf")
    end

    def base_directives
      [
        ['bind', ValkeyCookbook::Config.bind_addresses(new_resource.bind)],
        ['port', new_resource.port],
        ['protected-mode', new_resource.protected_mode ? 'yes' : 'no'],
        ['supervised', new_resource.supervised],
        ['dir', new_resource.data_dir],
        ['pidfile', "#{new_resource.run_dir}/#{resolved_service_name}.pid"],
        ['logfile', "#{new_resource.log_dir}/#{resolved_service_name}.log"],
      ]
    end

    def prepare_path
      "#{config_path}.prepare"
    end

    def runtime_path
      ::File.join(new_resource.data_dir, 'runtime.conf')
    end

    def ha_settings?(path)
      ::File.file?(path) && ::File.read(path, HA_HEADER.bytesize) == HA_HEADER
    end

    def managed_service?
      sentinel? || new_resource.manage_service
    end

    def service_action(operation)
      validate_identity!
      return unless managed_service?

      systemd_unit "#{resolved_service_name}.service" do
        action operation
      end
      check_ready unless operation == :stop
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
      validate_security!
      raise ArgumentError, 'Invalid Valkey port' unless (0..65_535).cover?(new_resource.port)

      if !sentinel? && new_resource.instance_name != 'default' && ::File.file?(config_path)
        uses_legacy_dir = ::File.foreach(config_path).any? do |line|
          next false unless line.match?(/\A\s*dir\s/i)

          directory = Shellwords.split(line)[1]
          directory && ::File.expand_path(directory) == '/var/lib/valkey'
        end
        if uses_legacy_dir && new_resource.data_dir != '/var/lib/valkey'
          raise ArgumentError, 'Existing named instance uses /var/lib/valkey. Select its current data_dir explicitly or migrate it before converging.'
        end
      end

      instance = [new_resource.resource_name, new_resource.instance_name, resolved_service_name, config_path]
      directories = %i(config_dir data_dir log_dir run_dir).to_h do |property|
        [property, canonical_directory(new_resource.public_send(property))]
      end
      if ha?
        raise ArgumentError, 'HA requires the managed systemd unit' unless managed_service?
        if directories[:config_dir] == directories[:data_dir]
          raise ArgumentError, 'Use separate HA data and configuration directories'
        end
        if ::File.symlink?(runtime_path) || (::File.exist?(runtime_path) && !ha_settings?(runtime_path))
          raise ArgumentError, 'Invalid HA runtime file'
        end
      end
      if ha_settings?(config_path) || ha_settings?(runtime_path)
        raise ArgumentError, 'Migrate HA state explicitly before disabling replication' unless ha?
        raise ArgumentError, 'Recover missing HA runtime file before converging' unless ::File.file?(runtime_path)
      elsif ha? && (::File.file?(config_path) || (::File.directory?(new_resource.data_dir) && !::Dir.empty?(new_resource.data_dir)))
        raise ArgumentError, 'Migrate the existing Valkey instance explicitly before enabling HA'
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
      identities = [[:unit, resolved_service_name], [:data, directories[:data_dir]], [:config, ::File.join(directories[:config_dir], ::File.basename(config_path))]]
      identities << [:config, ::File.join(directories[:data_dir], 'runtime.conf')] if ha?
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
          LimitNOFILE: [10_000, (sentinel? ? 0 : new_resource.maxclients.to_i) + 32].max,
        },
        Install: {
          WantedBy: 'multi-user.target',
        },
      }
      if ha?
        unit[:Service][:UMask] = '0077'
        unit[:Service][:ExecStartPre] = "/bin/sh #{prepare_path} #{config_path} #{runtime_path}"
        unit[:Service][:ExecStart] = "#{new_resource.binary_path} #{runtime_path}#{sentinel? ? ' --sentinel' : ''}"
      end
      if new_resource.run_dir == "/run/#{resolved_service_name}"
        unit[:Service][:RuntimeDirectory] = new_resource.run_dir.delete_prefix('/run/')
        unit[:Service][:RuntimeDirectoryMode] = '0750'
        unit[:Service][:RuntimeDirectoryPreserve] = 'yes'
      end
      unit
    end

    def private_config?
      ha? || new_resource.requirepass || !new_resource.acl_users.empty? || !new_resource.extra_config.empty?
    end

    def create_instance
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

      if ha?
        rendered_config = HA_HEADER + rendered_config
        prepare = cookbook_file prepare_path do
          cookbook 'valkey'
          source 'prepare-ha.sh'
          owner 'root'
          group new_resource.group
          mode '0640'
        end
        seed = file runtime_path do
          content rendered_config
          owner new_resource.user
          group new_resource.group
          mode '0600'
          sensitive true
          backup false
          action :create_if_missing
        end
      end

      config = file config_path do
        content rendered_config
        owner new_resource.user
        group new_resource.group
        mode(private_config? ? '0600' : '0640')
        sensitive true
        backup false
      end

      return unless managed_service?

      unit = systemd_unit "#{resolved_service_name}.service" do
        content unit_content
        action :create
      end
      unit_changed = unit.updated_by_last_action?
      systemd_unit "#{resolved_service_name}.service" do
        action :enable
      end
      if config.updated_by_last_action? || unit_changed || (ha? && (prepare.updated_by_last_action? || seed.updated_by_last_action?))
        systemd_unit "#{resolved_service_name}.service" do
          action :restart
        end
        check_ready
      end
    end

    def delete_instance
      validate_identity!

      systemd_unit "#{resolved_service_name}.service" do
        action [:stop, :disable, :delete]
      end if managed_service?

      file prepare_path do
        action :delete
        backup false
      end if ha_settings?(config_path)

      file config_path do
        sensitive true
        backup false
        action :delete
      end
    end
  end
end
