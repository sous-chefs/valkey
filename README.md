# Valkey Cookbook

Provides custom resources for installing Valkey and managing systemd Valkey server instances.

## Supported Platforms

* AlmaLinux 9
* Debian 13
* Rocky Linux 9
* Ubuntu 24.04

See the [GitLab deployment catalogue](documentation/gitlab.md) for runnable Kitchen examples
and matching Linux package settings for shared, split and Sentinel deployments.

On fresh Debian hosts, plan for the [distribution service](documentation/valkey_install.md)
before using port 6379.

## Resources

* `valkey_install`
* `valkey_server`
* [`valkey_sentinel`](documentation/valkey_sentinel.md)
* [`valkey_backup`, `valkey_restore` and `valkey_upgrade`](documentation/maintenance.md)

## Basic Usage

```ruby
valkey_install 'default'

valkey_server 'default' do
  bind '127.0.0.1'
  port 6379
  action [:create, :start]
end
```

## Testing

```bash
cookstyle
chef exec rspec --format documentation
KITCHEN_LOCAL_YAML=kitchen.dokken.yml kitchen test default-ubuntu-2404 --destroy=always
```

Additional public API details live in `documentation/*.md`.
