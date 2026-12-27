source "https://gem.coop"

ruby file: ".ruby-version"

gem "libambx", github: "eirvandelden/libamBX"
gem "mqtt-ccutrer"

# ffi 1.17.4 precompiled gems require Ruby < 4.1, so compile from source.
# Remove once ffi ships precompiled gems for Ruby 4.1.
gem "ffi", force_ruby_platform: true

group :development, :test do
  gem "bundler-audit", require: false
  gem "minitest", require: false
  gem "rake", require: false
  gem "rubocop", require: false
  gem "rubocop-rails-omakase", require: false
end
