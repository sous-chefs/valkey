# frozen_string_literal: true

provides :valkey_restore
unified_mode true
use 'partial/_maintenance'

property :backup_id, String
property :redis_rdb, String
property :redis_version, String
property :redis_sha256, String

action :restore do
  operation = ValkeyCookbook::Maintenance.new(new_resource, :restore, platform_family?('debian'))
  ruby_block "restore #{new_resource.name}" do
    block { operation.run }
    not_if { operation.complete? }
  end
end

default_action :nothing
