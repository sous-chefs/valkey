# frozen_string_literal: true

property :instance, String, default: 'default'
property :confirm_service, String
property :connection, Hash, sensitive: true, default: {}
property :role, Symbol, equal_to: [:standalone, :replica], default: :standalone
property :max_lag_seconds, Integer, default: 15
property :min_free_bytes, Integer, default: 64 * 1024 * 1024
