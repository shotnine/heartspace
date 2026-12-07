#!/usr/bin/env bash
# Downloads the llama.cpp iOS framework (release b13041) into Vendor/.
set -euo pipefail
cd "$(dirname "$0")"
mkdir -p Vendor && cd Vendor
curl -sL -o llama.zip https://github.com/ggml-org/llama.cpp/releases/download/b13041/llama-b13041-xcframework.zip
unzip -qo llama.zip && rm llama.zip
