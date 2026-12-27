# frozen_string_literal: true

require 'base64'

# Redis OSS 7.2.17 SAVE after RPUSH queue:default job123 and SET session:1 user123.
file '/root/kitchen-redis.rdb' do
  mode '0600'
  content Base64.decode64(<<~RDB)
    UkVESVMwMDEx+glyZWRpcy12ZXIGNy4yLjE3+gpyZWRpcy1iaXRzwED6BWN0aW1lwhZfMGv6CHVz
    ZWQtbWVtwpBuDwD6CGFvZi1iYXNlwAD+APsCAAAJc2Vzc2lvbjoxB3VzZXIxMjMSDXF1ZXVlOmRl
    ZmF1bHQBAg8PAAAAAQCGam9iMTIzB///8UCIi7Dfb+U=
  RDB
end

valkey_server 'import' do
  port 6387
  check_readiness true
  action [:create, :start]
end

valkey_restore 'kitchen-import' do
  instance 'import'
  confirm_service 'valkey-import'
  connection port: 6387
  redis_rdb '/root/kitchen-redis.rdb'
  redis_version '7.2.17'
  redis_sha256 '7b33f797fcf133361f1b25bd90ee8c9c8757ea5016b8509d909238ae602305ed'
  action :restore
end

valkey_server 'archive' do
  port 6388
  appendonly true
  requirepass 'test-archive'
  check_readiness true
  action [:create, :start]
end

execute 'seed archive once' do
  command 'valkey-cli -p 6388 RPUSH queue:default job123'
  environment 'REDISCLI_AUTH' => 'test-archive'
  sensitive true
  creates '/var/backups/valkey/kitchen-save/state.json'
  not_if 'test "$(REDISCLI_AUTH=test-archive valkey-cli -p 6388 LLEN queue:default)" = 1'
end

valkey_backup 'kitchen-save' do
  instance 'archive'
  confirm_service 'valkey-archive'
  connection port: 6388, password: 'test-archive'
  action :create
end

execute 'exercise recovery after a lost queue' do
  command 'valkey-cli -p 6388 DEL queue:default'
  environment 'REDISCLI_AUTH' => 'test-archive'
  sensitive true
  creates '/var/backups/valkey/kitchen-recover/state.json'
end

valkey_restore 'kitchen-recover' do
  instance 'archive'
  confirm_service 'valkey-archive'
  connection port: 6388, password: 'test-archive'
  backup_id 'kitchen-save'
  action :restore
end

valkey_server 'standby' do
  port 6389
  replication replicaof: ['127.0.0.1', 6387], priority: 0
  check_readiness true
  action [:create, :start]
end

valkey_backup 'kitchen-replica' do
  instance 'standby'
  confirm_service 'valkey-standby'
  connection port: 6389
  role :replica
  action :create
end

valkey_server 'rehearsal' do
  port 6391
  check_readiness true
  action [:create, :start]
end

valkey_restore 'kitchen-rehearsal' do
  instance 'rehearsal'
  confirm_service 'valkey-rehearsal'
  connection port: 6391
  backup_id 'kitchen-replica'
  action :restore
end
