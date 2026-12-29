#!/bin/sh
# Keep reference gems under benchmarks/vendor and out of the application.
set -eu

if ! ruby -e 'exit RUBY_VERSION.to_f >= 3.4' 2>/dev/null && [ -x /opt/homebrew/opt/ruby/bin/ruby ]; then
  PATH="/opt/homebrew/opt/ruby/bin:$PATH"
fi
ruby -e 'abort "Use Ruby 3.4 or later with Bundler" if Gem::Version.new(RUBY_VERSION) < Gem::Version.new("3.4")'

BENCH_DIR="$(cd "$(dirname "$HERE")" && pwd -P)"
root="$BENCH_DIR/vendor"
export GEM_HOME="$root/gems"
export GEM_PATH="$GEM_HOME:$(ruby -rrbconfig -e 'print File.join(RbConfig::CONFIG["libdir"], "ruby", "gems", RbConfig::CONFIG["ruby_version"])')"
export PATH="$GEM_HOME/bin:$PATH"
export BUNDLE_GEMFILE="$BENCH_DIR/Gemfile" BUNDLE_USER_HOME="$root/bundler" BUNDLE_APP_CONFIG="$root/config"
export BUNDLE_FROZEN=true BUNDLE_DISABLE_VERSION_CHECK=true
unset BUNDLE_PATH
mkdir -p "$GEM_HOME"
bundle check >/dev/null 2>&1 || bundle install --prefer-local >&2
