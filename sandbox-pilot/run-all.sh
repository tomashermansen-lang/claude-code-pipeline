#!/usr/bin/env bash
set -eu

{
  bash sandbox-pilot/greeting.sh
  bash sandbox-pilot/timestamp.sh
  bash sandbox-pilot/fortune.sh
  bash sandbox-pilot/wave.sh
} > sandbox-pilot/output.log
