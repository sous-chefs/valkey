# frozen_string_literal: true

provides :valkey_upgrade
unified_mode true
use 'partial/_maintenance'

property :package_version, String
property :allow_major, [true, false], default: false

action :upgrade do
  operation = ValkeyCookbook::Maintenance.new(new_resource, :upgrade, platform_family?('debian'))
  ruby_block "upgrade #{new_resource.name}" do
    block { operation.run }
    not_if { operation.complete? }
  end
end

default_action :nothing
