#!/usr/bin/env bash
# SPDX-License-Identifier: LicenseRef-Akroa
# Download the CPU models the speech service needs into ./models.
# All come from the sherpa-onnx GitHub releases. No login, no terms to accept.
# The first run records checksums in models/SHA256SUMS; later runs verify against it.
#   fetch_models.sh [folder]      default: the models folder beside this script
set -euo pipefail
cd "${1:-$(dirname "$0")/../models}"
R=https://github.com/k2-fsa/sherpa-onnx/releases/download

# A download lands under its real name only when it is whole, and a broken
# one continues where it stopped on the next run.
get() { [ -s "$2" ] || { curl -fsSL --retry 5 --retry-all-errors -C - -o "$2.part" "$1" && mv "$2.part" "$2"; }; }

get "$R/asr-models/silero_vad_v5.onnx" silero_vad_v5.onnx
get "$R/speaker-recongition-models/3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx" 3dspeaker_speech_eres2net_sv_en_voxceleb_16k.onnx
get "$R/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2" sherpa-onnx-pyannote-segmentation-3-0.tar.bz2
get "$R/audio-tagging-models/sherpa-onnx-zipformer-small-audio-tagging-2024-04-15.tar.bz2" sherpa-onnx-zipformer-small-audio-tagging-2024-04-15.tar.bz2
# The better speaker splitter. Used only by a sherpa-onnx build that has it (see the Dockerfile).
get "$R/speaker-segmentation-models/sherpa-onnx-nemotron-3-diarization-fp32-2026-12-21.tar.bz2" sherpa-onnx-nemotron-3-diarization-fp32-2026-12-21.tar.bz2

# macOS has shasum and no sha256sum. Both read and write the same list.
sum256() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$@"; else shasum -a 256 "$@"; fi; }
if [ -f SHA256SUMS ]; then sum256 -c SHA256SUMS; else sum256 *.onnx *.tar.bz2 > SHA256SUMS; fi

# Extract data files only: plain files, no links, nothing outside this folder.
for a in *.tar.bz2; do
  d="${a%.tar.bz2}"
  [ -d "$d" ] || tar --no-same-owner --no-same-permissions -xjf "$a"
done
find . -type l -delete
# The archives ship helper scripts. They are never run, so remove them.
find . -mindepth 2 \( -name "*.py" -o -name "*.sh" \) -delete
chmod -R a+rX .
ls
