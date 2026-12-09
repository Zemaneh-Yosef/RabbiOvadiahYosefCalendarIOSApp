#!/usr/bin/env bash
# ROYZmanimKit reads the time, and waits, only through an injected clock (DataEnvironment.now/sleep, or a `now:`
# parameter defaulting to DataEnvironment.systemClock), so tests can replay recorded responses at a fixed instant. This
# fails on any other read of the device clock in the kit. A line that must read it anyway carries a "clock-read-ok" comment.
set -euo pipefail
cd "$(dirname "$0")/../.."
pattern='(^|[^A-Za-z_.])Date\(\)|Date\.now\b|Date\(timeIntervalSinceNow|\.timeIntervalSinceNow|CFAbsoluteTimeGetCurrent|systemUptime|ContinuousClock|SuspendingClock|Thread\.sleep|usleep\(|clock_gettime|mach_absolute_time'
if hits=$(grep -rnE "$pattern" Packages/ROYZmanimKit/Sources | grep -v 'clock-read-ok'); then
  echo "Direct clock reads in ROYZmanimKit; take the time from DataEnvironment (or an injected now:) instead:" >&2
  echo "$hits" >&2
  exit 1
fi
echo "No direct clock reads in ROYZmanimKit."
