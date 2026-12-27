# frozen_string_literal: true

module ValkeyCookbook
  module Probe
    def valkey_ready?(binary, host, port, password, socket = nil, username: nil, tls: nil)
      port = tls[:port] if tls
      endpoint = socket ? ['-s', socket] : ['-h', host, '-p', port.to_s]
      if tls && !socket
        endpoint.push('--tls', '--cacert', tls[:ca])
        if tls.fetch(:auth_clients, true)
          endpoint.push('--cert', tls.fetch(:client_cert, tls[:cert]), '--key', tls.fetch(:client_key, tls[:key]))
        end
      end
      endpoint.push('--user', username) if username
      result = shell_out(binary, *endpoint, 'PING',
                         environment: password ? { 'REDISCLI_AUTH' => password } : {},
                         timeout: 5)
      result.exitstatus.zero? && result.stdout.strip == 'PONG' && result.stderr.to_s.strip.empty?
    rescue Mixlib::ShellOut::CommandTimeout
      false
    end
  end
end
