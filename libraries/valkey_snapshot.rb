# frozen_string_literal: true

module ValkeyCookbook
  class Maintenance
    private

    def private_directory!(path)
      stat = File.lstat(path)
      unless File.realpath(path) == path && stat.directory? && stat.uid.zero? && (stat.mode & 0o077).zero?
        raise "Expected a private root-owned directory at #{path}"
      end
    end

    def regular!(path)
      stat = File.lstat(path)
      raise "Unsafe backup file #{path}" unless stat.file? && stat.nlink == 1 && File.realpath(path) == path
    end

    def dataset(directory, aof)
      paths = ['dump.rdb']
      if aof
        folder = "#{directory}/appendonlydir"
        raise 'Unexpected AOF directory' unless File.realpath(folder) == folder

        manifest = "#{folder}/appendonly.aof.manifest"
        regular!(manifest)
        parts = File.readlines(manifest).map do |line|
          match = line.match(/\Afile (appendonly\.aof\.\d+\.(?:base|incr)\.(?:rdb|aof)) seq \d+ type [bih]\s*\z/)
          raise 'Invalid multi-part AOF manifest' unless match

          match[1]
        end
        expected = parts + ['appendonly.aof.manifest']
        raise 'Missing or untracked AOF parts' unless parts.any? && Dir.children(folder).sort == expected.sort

        paths.concat(expected.map { |name| "appendonlydir/#{name}" })
      end
      paths.to_h do |name|
        path = "#{directory}/#{name}"
        regular!(path)
        [name, path]
      end
    end

    def checksums(directory, state)
      files = dataset(directory, state.fetch('aof'))
      files['config'] = "#{directory}/config"
      files['runtime'] = "#{directory}/runtime" if state.fetch('role') == 'slave'
      files.transform_values do |path|
        regular!(path)
        Digest::SHA256.file(path).hexdigest
      end
    end

    def verify_files!(directory, state)
      private_directory!(directory)
      raise 'Backup integrity failure' unless checksums(directory, state) == state.fetch('files')
    end

    def validate_format!(directory, aof)
      command('valkey-check-rdb', "#{directory}/dump.rdb")
      command('valkey-check-aof', "#{directory}/appendonlydir/appendonly.aof.manifest") if aof
    end

    def copy_files(files, target)
      Dir.mkdir("#{target}/appendonlydir", 0o700) if @state.fetch('aof')
      files.each do |name, path|
        regular!(path)
        File.open("#{target}/#{name}", 'wx', 0o600) do |out|
          IO.copy_stream(path, out)
          out.fsync
        end
      end
    end

    def capture!
      command('systemctl', 'stop', @service) if active?
      raise 'Server is still running' if active?

      directory = "#{@directory}/snapshot"
      unless File.exist?(directory)
        files = dataset(@data, @state.fetch('aof'))
        files['config'] = @config
        files['runtime'] = "#{@data}/runtime.conf" if @resource.role == :replica
        space!(ROOT, files.values.sum { |path| File.size(path) })
        staging = Dir.mktmpdir('snapshot-', @directory)
        copy_files(files, staging)
        validate_format!(staging, @state['aof'])
        @state['files'] = checksums(staging, @state)
        checkpoint('prepared')
        File.rename(staging, directory)
      end
      verify_files!(directory, @state)
      checkpoint('captured')
    end

    def restore_source
      if @request['redis']
        path = @request.fetch('redis')
        regular!(path)
        raise 'Disable AOF before importing an RDB' if @state.fetch('aof')
        raise 'Redis RDB checksum mismatch' unless Digest::SHA256.file(path).hexdigest == @request['sha256']

        inspection = command('valkey-check-rdb', path)
        unless File.binread(path, 9) == 'REDIS0011' && inspection.include?("AUX FIELD redis-ver = '#{@request.fetch('version')}'")
          raise 'Expected a matching Redis OSS 7.2 RDB'
        end
        return { 'dump.rdb' => path }
      end

      source = "#{ROOT}/#{@request.fetch('backup')}"
      private_directory!(source)
      metadata = JSON.parse(File.read("#{source}/state.json"))
      raise 'Incomplete recovery bundle' unless %w(captured starting complete).include?(metadata.fetch('phase'))
      raise 'Restore requires matching persistence modes' unless metadata.fetch('aof') == @state.fetch('aof')
      raise 'Cannot restore a newer Valkey snapshot' if Gem::Version.new(metadata.fetch('version')) > Gem::Version.new(@state.fetch('version'))

      directory = "#{source}/snapshot"
      verify_files!(directory, metadata)
      validate_format!(directory, metadata['aof'])
      dataset(directory, metadata['aof'])
    end

    def check_restore_target!
      allowed = ['dump.rdb']
      allowed << 'appendonlydir' if @state.fetch('aof')
      raise 'Refuse to replace an unexpected data directory' unless (Dir.children(@data) - allowed).empty?
    end

    def verify_staging!(staging)
      files = dataset(staging, @state.fetch('aof'))
      checksums = files.transform_values { |path| Digest::SHA256.file(path).hexdigest }
      raise 'Staged dataset differs from backup' unless checksums == @state.fetch('source_files')
    end

    def stage_restore!
      check_restore_target!
      owner = File.stat(@data)
      files = restore_source
      space!(@data, files.values.sum { |path| File.size(path) })
      staging = Dir.mktmpdir(".#{@service}-", File.dirname(@data))
      copy_files(files, staging)
      verify_staging!(staging)
      validate_format!(staging, @state['aof'])
      @state['ownership'] = [owner.uid, owner.gid, owner.mode & 0o777]
      @state['staging'] = staging
      @state['inode'] = File.stat(staging).ino
      checkpoint('captured')
    end

    def restore!
      stage_restore! unless @state['staging']
      staging = @state.fetch('staging')
      previous = "#{staging}.previous"
      if File.exist?(staging)
        raise 'Unexpected restore staging directory' unless File.lstat(staging).ino == @state.fetch('inode')
        raise 'Never restore while Valkey is active' if active?

        verify_staging!(staging)
        unless File.exist?(previous)
          check_restore_target!
          dataset(@data, @state['aof']).each do |name, path|
            raise 'Data changed after the recovery copy' unless Digest::SHA256.file(path).hexdigest == @state.fetch('files').fetch(name)
          end
          File.rename(@data, previous)
        end
        raise 'Data directory changed during restore' if File.exist?(@data)

        File.rename(staging, @data)
      end
      verify_restored_data! do
        uid, gid, mode = @state.fetch('ownership')
        FileUtils.chown_R(uid, gid, @data)
        File.chmod(mode, @data)
      end
    end

    def verify_restored_data!
      raise 'Unrecognised restored data directory' unless File.lstat(@data).ino == @state.fetch('inode')
      return if active?

      check_restore_target!
      verify_staging!(@data)
      yield if block_given?
    end

    def verify_config!
      regular!(@config)
      raise 'Config changed after preflight' unless Digest::SHA256.file(@config).hexdigest == @state.fetch('files').fetch('config')
    end

    def apply!
      verify_files!("#{@directory}/snapshot", @state)
      verify_config!

      if @operation == :upgrade
        raise 'Server restarted before the upgrade' if active? && package != @request['target']

        upgrade!
        File.chmod(@state.fetch('config_mode'), '/etc/valkey')
      elsif @operation == :restore
        raise 'Installed package changed before restore' unless package == @state.fetch('package')

        restore!
      end
      checkpoint('starting')
    end
  end
end
