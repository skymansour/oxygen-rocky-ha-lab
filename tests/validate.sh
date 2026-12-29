#!/usr/bin/env bash
set -Eeuo pipefail
cd -- "$(dirname -- "$0")/.."
find automation -type f -name '*.sh' -exec bash -n {} \;
python3 -m compileall -q automation tests
python3 -m unittest discover -s tests -v
