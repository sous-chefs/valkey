# frozen_string_literal: true

module ValkeyCookbook
  module Config
    def self.bind_addresses(addresses)
      return addresses unless addresses.is_a?(Array)

      unless !addresses.empty? && addresses.all? { |entry| entry.is_a?(String) && entry.match?(/\A[^[:space:][:cntrl:]]+\z/) }
        raise ArgumentError, 'Supply a non-empty list of individual bind addresses'
      end
      addresses.join(' ')
    end

    def self.snapshot_schedule(schedule)
      return '""' if schedule.empty?

      schedule.map do |pair|
        unless pair.is_a?(Array) && pair.size == 2 && pair.all? { |v| v.is_a?(Integer) && v.positive? }
          raise ArgumentError, 'Each save rule requires positive integer seconds and changes'
        end
        pair.join(' ')
      end.join(' ')
    end

    def self.render(directives)
      seen = {}
      directives.map do |key, value|
        name = key.to_s.downcase
        raise ArgumentError, "Invalid Valkey directive #{name.inspect}" unless name.match?(/\A[a-z][a-z0-9_-]*\z/)
        raise ArgumentError, "Duplicate Valkey directive #{name}" if seen[name]
        if name == 'include' && value.is_a?(Array)
          seen[name] = true
          next value.map { |path| "include #{quote(path)}\n" }.join
        end
        raise ArgumentError, "Control character in #{name}" if value.to_s.match?(/[[:cntrl:]]/)

        seen[name] = true
        "#{name} #{value}\n"
      end.join
    end

    def self.quote(value)
      raise ArgumentError, 'Control character in config argument' if value.match?(/[[:cntrl:]]/)

      '"' + value.gsub(/["\\]/) { |character| "\\#{character}" } + '"'
    end
  end
end
