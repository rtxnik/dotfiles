#!/usr/bin/env bash
set -euo pipefail

log() { printf '[synopra] %s\n' "$1"; }

# Install Playwright browser (headless Chromium for E2E testing and self-QA)
if command -v npx &>/dev/null; then
    log "Installing Playwright Chromium"
    npx playwright install chromium 2>/dev/null || log "Playwright install skipped (will retry on first use)"
fi
