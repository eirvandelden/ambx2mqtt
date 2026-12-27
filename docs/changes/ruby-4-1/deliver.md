# Delivery account: ruby-4-1

## Delivered

- Ruby 4.0.10 to 4.1.0: `.ruby-version`, RuboCop `TargetRubyVersion: 4.1`, lockfile on Ruby 4.1.0 and Bundler 4.1.4.
- `ffi` 1.17.4 compiles from source (`gem "ffi", force_ruby_platform: true`), because its precompiled gems require Ruby below 4.1. The `arm64-darwin-23` platform left the lockfile. No gem version changed. Etienne's coordinator approved this.
- No Dockerfile or workflow edit was needed: CI follows `.ruby-version`.

## Evidence

- Tests: 138 runs, 0 failures, with `RUBYOPT=-W:deprecated` (no deprecation warnings).
- RuboCop: no offenses. Bundler Audit: no vulnerabilities.
- `bundle exec` boots on 4.1.0 and loads `libambx`.

## Review

Three rounds by an Opus reviewer. Round 1 found the lockfile did not boot; fixed with the Gemfile line. Round 2: one dismissed finding (stale ffi gems in the shared 4.1.0 gem home on this machine, not the repository) and one nit, fixed. Round 3 clean.

## Limitations

- The shared Ruby 4.1.0 gem home holds precompiled ffi gems, so a plain `bundle exec` can fail to build libusb on this machine. Checks ran with a clean `BUNDLE_PATH`.
- The daemon needs hardware and a broker, so it did not run.
