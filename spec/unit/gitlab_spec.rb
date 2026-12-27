# frozen_string_literal: true

require 'spec_helper'

describe 'test::gitlab' do
  platform 'ubuntu', '24.04'

  recipe do
    include_recipe 'test::gitlab'
  end

  it 'persists shared data, Sidekiq jobs and sessions without eviction' do
    %w(shared-state queues sessions).each_with_index do |store, index|
      expect(chef_run).to create_valkey_server("gitlab-#{store}").with(
        port: 6400 + index, maxmemory_policy: 'noeviction', appendonly: true, check_readiness: true
      )
    end
  end

  it 'isolates cache eviction and disables cache snapshots' do
    expect(chef_run).to create_valkey_server('gitlab-cache').with(
      port: 6403, maxmemory_policy: 'allkeys-lru', appendonly: false, save: []
    )
  end

  it 'leaves the external process to its supervisor' do
    expect(chef_run).to create_valkey_server('external').with(manage_service: false)
    expect(chef_run).not_to start_valkey_server('external')
  end
end
