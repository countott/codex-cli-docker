#!/bin/bash
set -euo pipefail
docker run --rm --read-only --tmpfs /tmp --tmpfs /home/codex:uid=99,gid=100 --cap-drop ALL --security-opt no-new-privileges "$1" codex --version
