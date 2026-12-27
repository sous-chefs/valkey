# frozen_string_literal: true

module ValkeyCookbook
  module Probe
    def valkey_ready?(binary, host, port, password, socket = nil)
      endpoint = socket ? ['-s', socket] : ['-h', host, '-p', port.to_s]
      result = shell_out(binary, *endpoint, 'PING',
                         environment: password ? { 'REDISCLI_AUTH' => password } : {},
                         timeout: 5)
      result.exitstatus.zero? && result.stdout.strip == 'PONG'
    rescue Mixlib::ShellOut::CommandTimeout
      false
    end
  end
end
