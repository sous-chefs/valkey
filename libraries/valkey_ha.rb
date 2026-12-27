# frozen_string_literal: true

require 'ipaddr'

module ValkeyCookbook
  module HA
    module_function

    def number(name, value, range = 1..2_147_483_647)
      raise ArgumentError, "Invalid #{name}" unless value.is_a?(Integer) && range.cover?(value)

      value
    end

    def address(value, resolve = true)
      unless value.is_a?(String) && value.match?(/\A[\w:][\w.:-]*\z/)
        raise ArgumentError, 'Invalid replication or Sentinel address'
      end
      IPAddr.new(value) unless resolve
      value
    rescue IPAddr::InvalidAddressError
      raise ArgumentError, 'Set resolve_hostnames true for Sentinel DNS names'
    end

    def credential(value)
      raise ArgumentError, 'Expected a non-empty credential' unless value.is_a?(String) && !value.empty?

      Config.quote(value)
    end

    def replication(settings)
      unknown = settings.keys - %i(replicaof user password priority announce_ip announce_port backlog_size backlog_ttl
                                   min_replicas_to_write min_replicas_max_lag)
      raise ArgumentError, 'Unknown replication setting' unless unknown.empty?

      options = []
      if settings.key?(:replicaof)
        pair = settings[:replicaof]
        raise ArgumentError, 'Use [host, port] for replicaof' unless pair.is_a?(Array) && pair.length == 2

        options << ['replicaof', "#{address(pair.first)} #{number('replicaof port', pair.last, 1..65_535)}"]
      end
      if settings.key?(:user)
        raise ArgumentError, 'Supply a replication password with user' unless settings.key?(:password)

        options << ['masteruser', credential(settings[:user])]
      end
      options << ['masterauth', credential(settings[:password])] if settings.key?(:password)
      options << ['replica-announce-ip', address(settings[:announce_ip])] if settings.key?(:announce_ip)
      options << ['replica-announce-port', number(:announce_port, settings[:announce_port], 1..65_535)] if settings.key?(:announce_port)
      if settings.key?(:backlog_size)
        size = settings[:backlog_size]
        raise ArgumentError, 'Invalid backlog_size' unless size.is_a?(String) && size.match?(/\A[1-9]\d*(?:[kmg]b?)?\z/i)

        options << ['repl-backlog-size', size]
      end
      { priority: 'replica-priority', backlog_ttl: 'repl-backlog-ttl',
        min_replicas_to_write: 'min-replicas-to-write', min_replicas_max_lag: 'min-replicas-max-lag' }.each do |key, directive|
        options << [directive, number(key, settings[key], 0..2_147_483_647)] if settings.key?(key)
      end
      options
    end

    def sentinel(resource)
      if resource.announce_hostnames && !resource.resolve_hostnames
        raise ArgumentError, 'Set resolve_hostnames before announce_hostnames'
      end
      options = [
        "resolve-hostnames #{resource.resolve_hostnames ? 'yes' : 'no'}",
        "announce-hostnames #{resource.announce_hostnames ? 'yes' : 'no'}",
      ]
      options << "announce-ip #{address(resource.announce_ip, resource.resolve_hostnames)}" if resource.announce_ip
      options << "announce-port #{number(:announce_port, resource.announce_port, 1..65_535)}" if resource.announce_port
      raise ArgumentError, 'Supply one or more monitored groups' if !resource.monitors || resource.monitors.empty?

      resource.monitors.sort_by { |name, _| name.to_s }.each do |name, group|
        unless name.is_a?(String) && name.match?(/\A[\w.-]+\z/) && group.is_a?(Hash) &&
               (group.keys - %i(host port quorum down_after_milliseconds failover_timeout parallel_syncs auth_user auth_pass)).empty?
          raise ArgumentError, 'Invalid Sentinel group name or settings'
        end
        host = address(group[:host], resource.resolve_hostnames)
        options << "monitor #{name} #{host} #{number(:port, group[:port], 1..65_535)} #{number(:quorum, group[:quorum])}"
        %i(down_after_milliseconds failover_timeout parallel_syncs).each do |key|
          options << "#{key.to_s.tr('_', '-')} #{name} #{number(key, group[key])}" if group.key?(key)
        end
        if group.key?(:auth_user)
          raise ArgumentError, 'Supply auth_pass with auth_user' unless group.key?(:auth_pass)

          options << "auth-user #{name} #{credential(group[:auth_user])}"
        end
        options << "auth-pass #{name} #{credential(group[:auth_pass])}" if group.key?(:auth_pass)
      end
      options.map { |option| "sentinel #{option}\n" }.join
    end
  end
end
