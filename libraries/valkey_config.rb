# frozen_string_literal: true

module ValkeyCookbook
  module Config
    def self.render(directives)
      seen = {}
      directives.map do |key, value|
        name = key.to_s.downcase
        raise ArgumentError, "Invalid Valkey directive #{name.inspect}" unless name.match?(/\A[a-z][a-z0-9_-]*\z/)
        raise ArgumentError, "Duplicate Valkey directive #{name}" if seen[name]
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
