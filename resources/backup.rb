# frozen_string_literal: true

provides :valkey_backup
unified_mode true
use 'partial/_maintenance'

action :create do
  operation = ValkeyCookbook::Maintenance.new(new_resource, :backup, platform_family?('debian'))
  ruby_block "backup #{new_resource.name}" do
    block { operation.run }
    not_if { operation.complete? }
  end
end

default_action :nothing
