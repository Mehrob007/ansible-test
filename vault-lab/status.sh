#!/usr/bin/env bash
set -euo pipefail

docker exec ayon-vault vault status || true

