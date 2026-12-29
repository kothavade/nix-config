#!/usr/bin/env bash
# Follow the Storyteller fork's nix-native branch. This does not rebase onto upstream.
set -euo pipefail

nix flake update storyteller
