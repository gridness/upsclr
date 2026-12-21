set shell := ["bash", "-euo", "pipefail", "-c"]

app_bundle := "dist/Upsclr.app"
installed_app := "/Applications/Upsclr.app"

default:
    @just --list

# Download open-license weights, convert to Core ML FP16, and precompile .mlmodelc bundles
models:
    uv run --python 3.12 scripts/convert_models.py
    swift build --product compile-model
    @BIN_DIR="$(swift build --show-bin-path)"; \
    mkdir -p Resources/Models; \
    for pkg in build/mlpackages/*.mlpackage; do \
        name="$(basename "$pkg" .mlpackage)"; \
        "$BIN_DIR/compile-model" "$pkg" "Resources/Models/${name}.mlmodelc"; \
    done

# Build debug Swift targets
build:
    swift build

# Build release Swift targets
release:
    swift build -c release

# Run unit and integration tests
test:
    swift test

# Benchmark all presets and scales on local Apple Silicon hardware
benchmark: bundle
    bash scripts/benchmark_m4.sh

# Generate macOS app icon
icon:
    swift scripts/generate_icon.swift Resources/AppIcon.icns

# Assemble dist/Upsclr.app with embedded CLI, Sparkle, models, completions, and agent skill
bundle:
    bash scripts/bundle_app.sh

# Package dist/Upsclr_<version>_arm64.dmg and SHA256 checksum
dmg: bundle
    bash scripts/package_dmg.sh

# Build and launch local dist/Upsclr.app
run *args: bundle
    open -a "{{app_bundle}}" {{args}}

# Run the built-in CLI directly from dist/Upsclr.app
cli *args:
    ./{{app_bundle}}/Contents/MacOS/upsclr {{args}}

# Install Upsclr.app into /Applications
install-app: bundle
    rm -rf "{{installed_app}}"
    cp -R "{{app_bundle}}" "{{installed_app}}"
    @echo "Installed {{installed_app}}"

# Link the embedded upsclr CLI into ~/.local/bin/upsclr
install-cli:
    if [[ -x "{{installed_app}}/Contents/MacOS/upsclr" ]]; then \
        "{{installed_app}}/Contents/MacOS/upsclr" install-cli --force; \
    else \
        "./{{app_bundle}}/Contents/MacOS/upsclr" install-cli --force; \
    fi

# Install shell autocompletions (zsh/bash/fish auto-detected)
install-completions shell="auto":
    if [[ -x "{{installed_app}}/Contents/MacOS/upsclr" ]]; then \
        "{{installed_app}}/Contents/MacOS/upsclr" completions install --shell "{{shell}}"; \
    else \
        "./{{app_bundle}}/Contents/MacOS/upsclr" completions install --shell "{{shell}}"; \
    fi

# Install the agent skill into ~/.agents/skills/upsclr/SKILL.md
install-skill target="agents":
    if [[ -x "{{installed_app}}/Contents/MacOS/upsclr" ]]; then \
        "{{installed_app}}/Contents/MacOS/upsclr" skill install --target "{{target}}" --force; \
    else \
        "./{{app_bundle}}/Contents/MacOS/upsclr" skill install --target "{{target}}" --force; \
    fi

# Install native Finder Quick Actions into ~/Library/Services
install-quick-actions:
    if [[ -x "{{installed_app}}/Contents/MacOS/upsclr" ]]; then \
        "{{installed_app}}/Contents/MacOS/upsclr" quick-actions install; \
    else \
        "./{{app_bundle}}/Contents/MacOS/upsclr" quick-actions install; \
    fi

# Full local install: app + CLI link + shell completions + Finder Quick Actions + agent skill
install: install-app install-cli install-completions install-quick-actions install-skill

# Clean build artifacts (keeps cached weights and compiled models)
clean:
    rm -rf .build dist

# Clean everything including downloaded weights and compiled Core ML models
clean-all: clean
    rm -rf build Resources/Models/*.mlmodelc
