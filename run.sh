#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
if [ ! -d "AppleTVRemote.app" ]; then
    ./build_app.sh
fi
open AppleTVRemote.app
