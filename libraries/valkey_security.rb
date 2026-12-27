# frozen_string_literal: true

require 'digest'
require 'ipaddr'

module ValkeyCookbook
  module Security
    module_function

    def loopback?(bind)
      addresses = Config.bind_addresses(bind).split
      !addresses.empty? && addresses.all? do |address|
        ip = address.delete_prefix('-')
        !ip.include?('/') && IPAddr.new(ip).loopback?
      rescue IPAddr::InvalidAddressError
        false
      end
    end

    def validate!(resource)
      validate_listener!(resource, !resource.acl_users.empty?)
      if resource.requirepass
        raise ArgumentError, 'Choose requirepass or acl_users' unless resource.acl_users.empty?
      end
      external_acl = resource.extra_config.keys.any? { |key| key.to_s.casecmp?('aclfile') }
      if external_acl && (resource.requirepass || !resource.acl_users.empty?)
        raise ArgumentError, 'Use aclfile without requirepass or acl_users'
      end
      if resource.extra_config.keys.any? { |key| key.to_s.match?(/\A(?:user|requirepass|tls-(?:port|protocols|auth-clients|replication|(?:client-)?(?:key|cert)-file|ca-cert-file))\z/i) }
        raise ArgumentError, 'Use typed TLS and authentication settings'
      end
      if resource.check_readiness && (resource.readiness_user || !resource.acl_users.empty?) && !resource.acl_users.key?(resource.readiness_user)
        raise ArgumentError, 'Select a readiness_user from acl_users'
      end
    end

    def validate_listener!(resource, named_users = false)
      tls = resource.tls
      if tls
        raise ArgumentError, 'TLS requires port 0 to disable plaintext' unless resource.port.zero?
        validate_tls!(tls)
      end
      if resource.requirepass
        raise ArgumentError, 'Empty requirepass' if resource.requirepass.empty?
      end
      return if resource.allow_unsafe_exposure || loopback?(resource.bind)
      return if resource.port.zero? && !tls
      return if tls && (tls.fetch(:auth_clients, true) || resource.requirepass || named_users)

      raise ArgumentError, 'Non-loopback listeners require authenticated TLS or allow_unsafe_exposure'
    end

    def validate_tls!(tls)
      unless (tls.keys - %i(port cert key ca auth_clients replication client_cert client_key)).empty? &&
             (1..65_535).include?(tls[:port]) && tls[:port].is_a?(Integer) &&
             [true, false].include?(tls.fetch(:auth_clients, true)) && [true, false].include?(tls.fetch(:replication, false))
        raise ArgumentError, 'Invalid TLS options or listener port'
      end
      paths = %i(cert key ca)
      paths += %i(client_cert client_key) if tls.key?(:client_cert) || tls.key?(:client_key)
      paths.each do |field|
        path = tls[field]
        unless path.is_a?(String) && path.start_with?('/') && ::File.file?(path)
          raise ArgumentError, "Provide an absolute TLS #{field} file"
        end
        if %i(key client_key).include?(field) && (::File.stat(path).mode & 0o137) != 0
          raise ArgumentError, 'TLS keys must be mode 0640 or stricter'
        end
      end
    end

    def tls_directives(tls)
      directives = [
        ['tls-port', tls[:port]],
        ['tls-protocols', Config.quote('TLSv1.2 TLSv1.3')],
        ['tls-auth-clients', tls.fetch(:auth_clients, true) ? 'yes' : 'no'],
        ['tls-replication', tls[:replication] ? 'yes' : 'no'],
      ]
      { cert: 'cert', key: 'key', ca: 'ca-cert', client_cert: 'client-cert', client_key: 'client-key' }.each do |field, name|
        directives << ["tls-#{name}-file", Config.quote(tls[field])] if tls[field]
      end
      directives
    end

    def tls_fingerprint(tls)
      hashes = %i(cert key ca client_cert client_key).map { |field| Digest::SHA256.file(tls[field]).hexdigest if tls[field] }
      Digest::SHA256.hexdigest(hashes.join(':'))
    end

    def acl(users)
      return '' if users.empty?

      lines = ["user default reset off\n"]
      users.sort_by { |name, _| name.to_s }.each do |name, rules|
        unless name.is_a?(String) && name.match?(/\A[\w.-]+\z/) && name != 'default' &&
               rules.is_a?(Hash) && (rules.keys - %i(password keys channels commands categories)).empty?
          raise ArgumentError, 'Invalid ACL username or settings'
        end
        secret = rules[:password]
        unless secret.is_a?(String) && !secret.empty? && !secret.include?("\0")
          raise ArgumentError, 'Supply an ACL password'
        end
        tokens = ['user', name, 'reset', 'resetchannels', 'on', "##{Digest::SHA256.hexdigest(secret)}"]
        { keys: '~', channels: '&', categories: '+@', commands: '+' }.each do |field, prefix|
          entries = rules.fetch(field, [])
          pattern = %i(keys channels).include?(field) ? /\A[^[:space:][:cntrl:]"'\\]+\z/ : /\A[\w-]+(?:\|[\w-]+)?\z/
          unless entries.is_a?(Array) && entries.all? { |item| item.is_a?(String) && item.match?(pattern) }
            raise ArgumentError, "Invalid ACL #{field}"
          end
          entries.each { |item| tokens << "#{prefix}#{item}" }
        end
        lines << "#{tokens.join(' ')}\n"
      end
      lines.join
    end
  end
end
