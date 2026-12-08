#!/usr/bin/env bash
set -euo pipefail

log() { printf '[synopra] %s\n' "$1"; }

# Install Playwright browser (headless Chromium for E2E testing and self-QA)
log "Installing Playwright Chromium"
mise exec -- npx playwright install chromium
