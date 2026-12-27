# frozen_string_literal: true

require 'digest'
require 'fileutils'
require 'json'
require 'tmpdir'

module ValkeyCookbook
  class Maintenance
    include Chef::Mixin::ShellOut

    ROOT = '/var/backups/valkey'
    ID = /\A[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,79}\z/.freeze
    PACKAGE = /\A(\d+\.\d+\.\d+)(?:[+-][a-zA-Z0-9.+_-]+)?\z/.freeze

    def initialize(resource, action, debian)
      @resource = resource
      @operation = action
      @debian = debian
      @service = resource.instance == 'default' ? 'valkey' : "valkey-#{resource.instance}"
      unless ID.match?(resource.name) && ID.match?(resource.instance) && resource.confirm_service == @service
        raise ArgumentError, 'Use safe operation and instance names and an exact confirm_service'
      end
      raise ArgumentError, 'Invalid maintenance limits' if resource.min_free_bytes.negative? || resource.max_lag_seconds.negative?

      @directory = "#{ROOT}/#{resource.name}"
      @data = "/var/lib/#{@service}"
      @config = "/etc/valkey/#{@service}.conf"
      @request = { 'action' => action.to_s, 'service' => @service, 'role' => resource.role.to_s }
      case action
      when :upgrade
        raise ArgumentError, 'Provide an exact package version' unless PACKAGE.match?(resource.package_version)

        @request.merge!('target' => resource.package_version, 'allow_major' => resource.allow_major)
      when :restore
        raise ArgumentError, 'Restore only to an isolated standalone' unless resource.role == :standalone

        if resource.backup_id && !resource.redis_rdb && !resource.redis_version && !resource.redis_sha256
          raise ArgumentError, 'Invalid backup ID' unless ID.match?(resource.backup_id) && resource.backup_id != resource.name

          @request['backup'] = resource.backup_id
        elsif !resource.backup_id && resource.redis_rdb
          unless /\A7\.2\.\d+\z/.match?(resource.redis_version) && /\A[a-f0-9]{64}\z/.match?(resource.redis_sha256)
            raise ArgumentError, 'Require Redis OSS 7.2.x and its trusted SHA-256'
          end
          @request.merge!('redis' => resource.redis_rdb, 'version' => resource.redis_version, 'sha256' => resource.redis_sha256)
        else
          raise ArgumentError, 'Select exactly one restore source'
        end
      end
    end

    def complete?
      return false unless File.exist?(@directory)

      private_directory!(ROOT)
      private_directory!(@directory)
      return false unless File.exist?("#{@directory}/state.json")

      @state = JSON.parse(File.read("#{@directory}/state.json"))
      raise 'Maintenance ID already used with different parameters' unless @state.fetch('request') == @request
      return false unless @state.fetch('phase') == 'complete'

      verify_files!("#{@directory}/snapshot", @state)
      true
    end

    def run
      FileUtils.mkdir_p(ROOT, mode: 0o700)
      private_directory!(ROOT)
      File.open("#{ROOT}/.lock", 'w', 0o600) do |lock|
        raise 'Another Valkey operation is running' unless lock.flock(File::LOCK_EX | File::LOCK_NB)
        next if complete?

        Dir.mkdir(@directory, 0o700) unless File.exist?(@directory)
        @state ||= { 'request' => @request }
        if @state['phase'].nil? || (@state['phase'] == 'prepared' && active?)
          raise 'Service restarted while committing the backup. Inspect recovery evidence' if File.exist?("#{@directory}/snapshot")

          prepare!
        end
        capture! if @state['phase'] == 'prepared'
        apply! if @state['phase'] == 'captured'
        raise 'Unexpected Valkey maintenance state' unless @state['phase'] == 'starting'

        verify_files!("#{@directory}/snapshot", @state)
        expected = @request['target'] || @state.fetch('package')
        verify_config!
        raise 'Installed package changed before starting Valkey' unless package == expected

        verify_restored_data! if @operation == :restore
        command('systemctl', 'start', @service)
        after = wait_for_health
        unless package == expected && after.fetch('valkey_version') == upstream(expected)
          raise 'Unexpected package or running version after maintenance'
        end
        @state['running_version'] = after.fetch('valkey_version')
        checkpoint('complete')
      end
    end

    private

    def checkpoint(phase)
      @state['phase'] = phase
      @state['updated_at'] = Time.now.utc.to_s
      File.open("#{@directory}/state.tmp", 'w', 0o600) do |file|
        file.write(JSON.pretty_generate(@state))
        file.fsync
      end
      File.rename("#{@directory}/state.tmp", "#{@directory}/state.json")
    end

    def command(*args)
      shell_out!(*args, timeout: 600).stdout.strip
    end

    def cli(*args)
      options = @resource.connection
      endpoint = options[:socket] ? ['-s', options[:socket]] : ['-h', '127.0.0.1', '-p', options.fetch(:port, 6379).to_s]
      if options[:tls]
        tls = options[:tls]
        endpoint.push('--tls', '--cacert', tls.fetch(:ca), '--cert', tls.fetch(:cert), '--key', tls.fetch(:key))
      end
      endpoint.push('--user', options[:user]) if options[:user]
      env = options[:password] ? { 'REDISCLI_AUTH' => options[:password] } : {}
      result = shell_out('/usr/bin/valkey-cli', '--raw', *endpoint, *args, environment: env, timeout: args.first == 'SAVE' ? 600 : 10)
      raise "Valkey #{args.first} failed" unless result.exitstatus.zero? && result.stderr.empty?

      result.stdout.strip
    end

    def active?
      case command('systemctl', 'show', @service, '-p', 'ActiveState', '--value')
      when 'active' then true
      when 'inactive' then false
      else raise 'Valkey unit is neither active nor cleanly stopped'
      end
    end

    def wait_for_health
      attempts = 0
      begin
        healthy!
      rescue RuntimeError, KeyError
        attempts += 1
        raise if attempts >= 30

        sleep 1
        retry
      end
    end

    def healthy!
      raise 'Valkey PING failed' unless cli('PING') == 'PONG'

      info = cli('INFO').lines.map { |line| line.strip.split(':', 2) }.select { |pair| pair.size == 2 }.to_h
      pid = command('systemctl', 'show', @service, '-p', 'MainPID', '--value')
      unless pid.to_i.positive? && info['process_id'] == pid && info['server_name'] == 'valkey' && info['cluster_enabled'] == '0'
        raise 'Endpoint does not identify the intended systemd server'
      end

      runtime = "#{@data}/runtime.conf"
      replica = @resource.role == :replica
      if replica
        raise 'Expected an active replica' unless info['role'] == 'slave'

        lag = Integer(info.fetch('master_last_io_seconds_ago'))
        received = Integer(info.fetch('slave_read_repl_offset'))
        applied = Integer(info.fetch('slave_repl_offset'))
        unless received == applied && applied >= 0 && info['master_link_status'] == 'up' && info['master_sync_in_progress'] == '0' &&
               (0..@resource.max_lag_seconds).cover?(lag) && info['config_file'] == runtime
          raise 'Unhealthy replica or excessive replication lag'
        end
      elsif info['role'] != 'master' || info['config_file'] != @config || File.exist?(runtime)
        raise 'Expected a standalone instance. Never stop an HA primary'
      end
      raise 'Drain downstream replicas before maintenance' unless info['connected_slaves'] == '0'

      idle = %w(loading async_loading rdb_bgsave_in_progress aof_rewrite_in_progress aof_rewrite_scheduled)
      statuses = %w(rdb_last_bgsave_status aof_last_bgrewrite_status aof_last_write_status)
      unless idle.all? { |key| info[key] == '0' } && statuses.all? { |key| info[key] == 'ok' }
        raise 'Persistence is busy or unhealthy'
      end
      config = cli('CONFIG', 'GET', 'dir', 'dbfilename', 'appendonly', 'appenddirname', 'appendfilename').lines.map(&:strip).each_slice(2).to_h
      aof = info.fetch('aof_enabled') == '1'
      unless config == { 'dir' => @data, 'dbfilename' => 'dump.rdb', 'appendonly' => aof ? 'yes' : 'no',
                         'appenddirname' => 'appendonlydir', 'appendfilename' => 'appendonly.aof' } && File.realpath(@data) == @data
        raise 'Maintenance requires standard persistence paths'
      end
      raise 'Persistence mode changed during maintenance' if @state.key?('aof') && @state['aof'] != aof

      @state['aof'] = aof
      info
    end

    def prepare!
      info = @resource.role == :replica ? wait_for_health : healthy!
      current = package
      raise 'Installed package and running version differ' unless upstream(current) == info.fetch('valkey_version')

      @state.merge!('package' => current, 'version' => info['valkey_version'], 'role' => info['role'])
      if @operation == :upgrade
        @state['config_mode'] = File.stat('/etc/valkey').mode & 0o7777
        validate_upgrade!(current)
        single_server!(info.fetch('process_id'))
      end
      regular!(@config)
      regular!("#{@data}/runtime.conf") if @resource.role == :replica
      if @operation == :restore
        check_restore_target!
        source = restore_source
        @state['source_files'] = source.transform_values { |path| Digest::SHA256.file(path).hexdigest }
      end
      bytes = Integer(info.fetch('used_memory')) + Integer(info.fetch('aof_current_size', 0))
      space!(ROOT, bytes * 2)
      space!(@data, bytes + (source ? source.values.sum { |path| File.size(path) } : 0))
      raise 'Cannot create a fresh RDB' unless cli('SAVE') == 'OK'

      healthy!
      dataset(@data, @state.fetch('aof'))
      checkpoint('prepared')
    end

    def space!(path, bytes)
      available = Integer(command('df', '-Pk', path).lines.last.split.fetch(3)) * 1024
      raise "Insufficient disk space on #{path}" if available < bytes + @resource.min_free_bytes
    end

    def package
      if @debian
        rows = command('dpkg-query', '-W', '-f=${Status}|${Version}\n', 'valkey-server', 'valkey-tools')
        versions = rows.lines.map do |line|
          status, version = line.chomp.split('|', 2)
          version if ['install ok installed', 'hold ok installed'].include?(status)
        end
        unless versions.size == 2 && versions.first && versions.uniq.size == 1
          raise 'Valkey server and tools must be fully installed at the same version'
        end
        versions.first
      else
        command('rpm', '-q', '--qf', '%{EVR}', 'valkey')
      end
    end

    def upstream(version)
      match = PACKAGE.match(version)
      raise 'Unrecognised package version' unless match

      match[1]
    end

    def validate_upgrade!(current)
      target = upstream(@request.fetch('target'))
      running = upstream(current)
      raise 'Refuse downgrade or non-increasing upstream version' unless Gem::Version.new(target) > Gem::Version.new(running)
      raise 'Major version change requires allow_major' if target.to_i != running.to_i && !@resource.allow_major
    end

    def single_server!(pid)
      busy = Dir.glob('/proc/[0-9]*/comm').any? do |path|
        path.split('/')[2] != pid && File.read(path).strip.match?(/\Avalkey-(?:server|sentinel)/)
      rescue Errno::ENOENT, Errno::ESRCH
        false
      end
      other = Dir.glob('/etc/systemd/system/*.service').any? do |path|
        File.basename(path) != "#{@service}.service" && File.file?(path) && File.read(path).match?(%r{/valkey-(?:server|sentinel)\b})
      end
      raise 'Use a dedicated Valkey host for a package upgrade' if busy || other

      vendor = @debian ? 'valkey-server' : 'valkey'
      return if vendor == @service || command('systemctl', 'show', vendor, '-p', 'LoadState', '--value') == 'masked'

      raise "Mask #{vendor}.service before upgrading a named instance"
    end

    def upgrade!
      target = @request.fetch('target')
      installed = package
      return if installed == target
      raise 'Installed package changed since preflight' unless installed == @state.fetch('package')

      single_server!(nil)
      validate_upgrade!(@state.fetch('package'))
      if @debian
        command('apt-get', '-y', '--no-remove', '-o', 'Dpkg::Options::=--force-confold', 'install', "valkey-server=#{target}", "valkey-tools=#{target}")
      else
        command('dnf', '-y', 'upgrade', "valkey-#{target}")
      end
      raise 'Requested Valkey package was not installed' unless package == target
    end
  end
end
