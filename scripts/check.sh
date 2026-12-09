#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

assets=dot_config/workspaces/profiles/proxy
for script in "$assets"/*.sh dot_config/workspaces/shared/{post-create,network-ready}.sh; do
    bash -n "$script"
done
sh -n dot_local/bin/executable_devpod-ssh-agent
bash scripts/verify-recipients.sh

for test in test_agent_selector test_post_create test_network_preamble test_guard_discovery \
    test_guard_hosts test_guard_coexistence test_exit_monitor test_residential_profile; do
    python3 "tests/egress/$test.py"
done

scripts/notes.sh lint
