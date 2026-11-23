set shell := ["bash", "-euc", "-o", "pipefail"]
set quiet

script_python := "uv run --directory scripts --locked python"
script_tools := "uv run --directory scripts --locked"
app := justfile_directory() + "/build/Roche.app"
installed := env_var("HOME") + "/Applications/Roche.app"

# --- ANSI Colors ---

blue := '\033[1;34m'
green := '\033[1;32m'
nc := '\033[0m'

# Show available commands
default:
    just --list

# Install the locked Python tools used by the scripts and hooks
sync:
    uv sync --project scripts --locked

# Debug build of every target
build:
    swift build

# Build the release app and wrap it in build/Roche.app (signed with the local identity, or ad hoc)
bundle:
    printf "\n{{ blue }}=== Bundling Roche.app ==={{ nc }}\n"
    swift build -c release --product Roche
    {{ script_python }} bundle.py --executable "$(swift build -c release --show-bin-path)/Roche" --out "{{ app }}"

# Create the local signing identity once, so macOS keeps Roche's permissions across builds
signing:
    scripts/setup_signing.sh

# Bundle and open the development copy from build/
run: bundle
    pkill -x Roche || true
    while pgrep -x Roche > /dev/null; do sleep 0.2; done
    open "{{ app }}"

# Install to ~/Applications and open it (quits a running copy first)
install: bundle
    pkill -x Roche || true
    while pgrep -x Roche > /dev/null; do sleep 0.2; done
    mkdir -p "$(dirname "{{ installed }}")"
    rm -rf "{{ installed }}"
    cp -R "{{ app }}" "{{ installed }}"
    open "{{ installed }}"
    printf "{{ green }}✔ Installed {{ installed }}{{ nc }}\n"

# Quit and remove the installed app (keeps the database in Application Support)
uninstall:
    pkill -x Roche || true
    rm -rf "{{ installed }}"

# Run rochectl with arguments, for example: just ctl sample --json
ctl *args:
    swift run rochectl {{ args }}

# Cause real swap thrashing for a few minutes, then let go (see engineering/manual-checks.md). Save your work first.
thrash *args:
    {{ script_python }} memory_hog.py {{ args }}

# Record a thrashing episode as a fixture: 2 calm minutes, `just thrash`, then calm until 15 minutes are up
record-thrashing out="Tests/RocheCoreTests/Fixtures/thrashing-real.jsonl":
    #!/usr/bin/env bash
    set -euo pipefail
    swift build --product rochectl
    "$(swift build --show-bin-path)/rochectl" record --duration 15m --out "{{ out }}" &
    recorder=$!
    trap 'kill $recorder 2>/dev/null || true' EXIT
    sleep 120
    {{ script_python }} memory_hog.py || echo "The hog stopped early; the recording continues."
    wait $recorder
    trap - EXIT
    printf "\n{{ green }}✔ Recorded {{ out }}{{ nc }}\n"

# Stream the app's log
logs:
    log stream --level debug --predicate 'subsystem == "me.jacksonferguson.roche"'

# Format Swift and Python code
format:
    swift format format --in-place --recursive --parallel Package.swift Sources Tests
    {{ script_tools }} ruff format .

# Check formatting without editing files
fmt-check:
    swift format lint --strict --recursive --parallel Package.swift Sources Tests
    {{ script_tools }} ruff format --check .

# Run linters and type checks
lint:
    {{ script_tools }} ruff check .
    {{ script_tools }} mypy

# Run Swift and Python tests
test:
    printf "\n{{ blue }}=== Running Tests ==={{ nc }}\n"
    scripts/swift-test.sh
    {{ script_tools }} pytest -q

# Run the local CI suite on demand
ci: sync fmt-check lint test bundle
    printf "\n{{ green }}✔ Local CI pipeline completed successfully.{{ nc }}\n"

alias fmt := format
alias check := ci

# Regenerate the synthetic detector fixtures
fixtures:
    {{ script_python }} make_fixtures.py
