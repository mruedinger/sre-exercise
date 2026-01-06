#!/usr/bin/env bash
set -euo pipefail

APP_DIR="hello-rails"
FORCE=0

if [ "${1:-}" = "--force" ]; then
  FORCE=1
fi

if ! command -v docker >/dev/null 2>&1; then
  echo "docker is required but not found"
  exit 1
fi

if [ -d "${APP_DIR}" ]; then
  if [ "${FORCE}" -eq 1 ]; then
    echo "Removing existing ${APP_DIR}..."
    rm -rf "${APP_DIR}"
  else
    echo "${APP_DIR} already exists; re-run with --force to re-provision"
    exit 1
  fi
fi

echo "Generating Rails app in ${APP_DIR}..."

docker run --rm \
  -v "${PWD}":/work \
  -w /work \
  ruby:3.3 \
  bash -lc "gem install rails -N && gem exec rails new ${APP_DIR} -d postgresql --skip-test --skip-system-test --skip-jbuilder --skip-hotwire --skip-action-mailbox --skip-action-text --skip-action-cable --skip-active-storage --skip-javascript --skip-css"

mkdir -p "${APP_DIR}/app/controllers" "${APP_DIR}/app/views/hello"

cat <<'RUBY' > "${APP_DIR}/app/controllers/hello_controller.rb"
class HelloController < ApplicationController
  def index
    @db_status = check_db
    @redis_status = check_redis
  end

  private

  def check_db
    ActiveRecord::Base.connection.execute("SELECT 1")
    "ok"
  rescue StandardError => e
    "error: #{e.class}"
  end

  def check_redis
    REDIS.ping == "PONG" ? "ok" : "unexpected"
  rescue StandardError => e
    "error: #{e.class}"
  end
end
RUBY

cat <<'ERB' > "${APP_DIR}/app/views/hello/index.html.erb"
<h1>Hello World</h1>
<p>Rails is running.</p>
<p>PostgreSQL: <%= @db_status %></p>
<p>Redis: <%= @redis_status %></p>
ERB

cat <<'RUBY' > "${APP_DIR}/config/initializers/redis.rb"
require "redis"

REDIS = Redis.new(url: ENV.fetch("REDIS_URL", "redis://localhost:6379/0"))
RUBY

cat <<'YAML' > "${APP_DIR}/config/database.yml"
default: &default
  adapter: postgresql
  encoding: unicode
  host: <%= ENV.fetch("POSTGRES_HOST", "localhost") %>
  username: <%= ENV.fetch("POSTGRES_USER", "postgres") %>
  password: <%= ENV.fetch("POSTGRES_PASSWORD", "postgres") %>
  pool: <%= ENV.fetch("RAILS_MAX_THREADS", 5) %>

development:
  <<: *default
  database: <%= ENV.fetch("POSTGRES_DB", "hello_rails_development") %>

test:
  <<: *default
  database: <%= ENV.fetch("POSTGRES_TEST_DB", "hello_rails_test") %>

production:
  <<: *default
  database: <%= ENV.fetch("POSTGRES_DB", "hello_rails_production") %>
YAML

cat <<'DOCKERFILE' > "${APP_DIR}/Dockerfile"
FROM ruby:3.3-slim

RUN apt-get update -qq \
  && apt-get install -y --no-install-recommends build-essential libpq-dev libyaml-dev \
  && rm -rf /var/lib/apt/lists/*

WORKDIR /app
COPY Gemfile Gemfile.lock ./
RUN bundle install
COPY . .

EXPOSE 3000
CMD ["bash", "-lc", "bundle exec rails s -b 0.0.0.0 -p 3000"]
DOCKERFILE

if ! grep -q "gem \"redis\"" "${APP_DIR}/Gemfile"; then
  echo "gem \"redis\"" >> "${APP_DIR}/Gemfile"
fi

if ! grep -q "gem \"prometheus-client\"" "${APP_DIR}/Gemfile"; then
  echo "gem \"prometheus-client\"" >> "${APP_DIR}/Gemfile"
fi

if ! grep -q "Prometheus::Middleware::Collector" "${APP_DIR}/config/application.rb"; then
  perl -0pi -e 's/(class Application < Rails::Application\n)/$1    require "prometheus\/middleware\/collector"\n    require "prometheus\/middleware\/exporter"\n\n    config.middleware.use Prometheus::Middleware::Collector\n    config.middleware.use Prometheus::Middleware::Exporter, path: "\/metrics"\n\n/' "${APP_DIR}/config/application.rb"
fi

if ! grep -q "root \"hello#index\"" "${APP_DIR}/config/routes.rb"; then
  perl -0pi -e 's/(Rails\.application\.routes\.draw do\n)/$1  root "hello#index"\n/' "${APP_DIR}/config/routes.rb"
fi

if ! grep -q 'config.hosts << "app"' "${APP_DIR}/config/environments/development.rb"; then
  perl -0pi -e 's/(config\.action_controller\.raise_on_missing_callback_actions = true\n)/$1\n  # Allow Prometheus to scrape via the Docker service name.\n  config.hosts << "app"\n  config.hosts << "app:3000"\n/' "${APP_DIR}/config/environments/development.rb"
fi

echo "Provisioning complete."
