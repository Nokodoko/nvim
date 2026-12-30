#!/bin/bash
# Run tests/test_icarus_chat_model.lua in an isolated HOME and state dir, with
# only the plugins it needs, so the real model pin and ChatGPT params file are
# never touched.
set -euo pipefail

CFG="$(cd "$(dirname "$0")/.." && pwd)"
PACKS="${ICARUS_TEST_PACKS:-/home/n0ko/.local/share/nvim/site/pack/deps/opt}"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/home" "$TMP/state"
HOME="$TMP/home" XDG_STATE_HOME="$TMP/state" ICARUS_TEST_TMP="$TMP" \
  nvim --headless -u NONE -i NONE \
    --cmd "set rtp^=$CFG" \
    --cmd "set rtp+=$PACKS/plenary.nvim,$PACKS/nui.nvim,$PACKS/telescope.nvim,$PACKS/ChatGPT.nvim" \
    -c "luafile $CFG/tests/test_icarus_chat_model.lua" \
    -c 'qa!'
