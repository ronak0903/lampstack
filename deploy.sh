#!/bin/bash
# ----------------------------------------------------------------------------
# deploy.sh — runs ON the EC2 server. Pulls latest code from Bitbucket
# (source of truth) and rebuilds the Laravel app in place.
#
# Location on server: /var/www/laravel-app/deploy.sh
# Triggered by: Bitbucket Pipelines over SSH (see bitbucket-pipelines.yml)
# ----------------------------------------------------------------------------

set -euo pipefail

APP_DIR="/var/www/laravel-app"
LOG_FILE="$APP_DIR/storage/logs/deploy.log"
BRANCH="main"

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" | tee -a "$LOG_FILE"
}

log "===== Starting deployment ====="
cd "$APP_DIR"

# Put the app into maintenance mode so requests don't hit a half-updated app
php artisan down --render="errors::503" --retry=30 || true
log "App set to maintenance mode"

# Make sure local state can't block the pull (Bitbucket is source of truth)
git fetch origin "$BRANCH"
git reset --hard "origin/$BRANCH"
log "Code updated to latest commit on $BRANCH: $(git rev-parse --short HEAD)"

# Install PHP dependencies
composer install --no-interaction --prefer-dist --optimize-autoloader --no-dev
log "Composer dependencies installed"

# Install/build front-end assets if package.json exists
if [ -f "package.json" ]; then
    npm ci --silent
    npm run build --silent
    log "Front-end assets built"
fi

# Run database migrations
php artisan migrate --force
log "Migrations run"

# Rebuild caches
php artisan config:cache
php artisan route:cache
php artisan view:cache
php artisan event:cache
log "Caches rebuilt"

# Fix permissions (in case new files were added)
sudo chown -R www-data:www-data "$APP_DIR"
sudo chmod -R 775 "$APP_DIR/storage" "$APP_DIR/bootstrap/cache"
log "Permissions fixed"

# Restart PHP-FPM so opcache / workers pick up new code
# (skip this line if you're using mod_php instead of php-fpm)
if systemctl list-units --full -all | grep -q "php8.*-fpm.service"; then
    sudo systemctl reload php8.3-fpm 2>/dev/null || sudo systemctl reload php-fpm
    log "PHP-FPM reloaded"
fi

# Restart queue workers if you use them with supervisor
if command -v supervisorctl &> /dev/null; then
    sudo supervisorctl restart laravel-worker:* 2>/dev/null || true
    log "Queue workers restarted"
fi

# Bring the app back up
php artisan up
log "App brought back online"

log "===== Deployment finished successfully ====="
