#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if [ ! -d "DansTVRemote.app" ]; then
    ./build_app.sh
fi
open DansTVRemote.app
