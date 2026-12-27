# valkey_install

Installs or removes Valkey packages.

## Actions

- `:install`: Installs Valkey packages (default)
- `:remove`: Removes Valkey packages

## Properties

- `package_name` (`String`, default: `nil`): Override the main package name
- `version` (`String`, default: `nil`): Optional package version
- `install_compat_package` (`Boolean`, default: `false`): Install Redis-compatible symlink package
- `compat_package_name` (`String`, default: `nil`): Override compat package name
- `install_doc_package` (`Boolean`, default: `false`): Install Valkey documentation package
- `doc_package_name` (`String`, default: `nil`): Override documentation package name

## Repository and version management

Set `repository_url` to an HTTPS repository. On APT, provide the absolute path to a previously installed
keyring in `repository_key`. Set `repository_distribution` or use the node codename. The default
`repository_components` is `['main']`. On RPM systems, supply an HTTPS or file URI through
`repository_key` for the key used to verify signed packages and repository metadata. The repository identifier defaults to `valkey` and can be set with `repository_name`.

APT checks the package cache daily. Set `cache_frequency` in seconds to adjust the interval.
Use `:upgrade` to request the latest enabled package versions. A main package `version` takes precedence.
Use `:hold` and `:unhold` to lock and unlock the main package with the platform provider.
On RPM hosts, install the distribution's versionlock plugin before requesting a lock.

## Examples

```ruby
valkey_install 'default'
```

```ruby
valkey_install 'with compat package' do
  install_compat_package true
end
```
