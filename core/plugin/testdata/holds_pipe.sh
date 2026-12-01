#!/bin/sh
# A fake analyzer that exits with status 0 at once but leaves a process behind that
# holds its standard output and standard error open for 2 seconds. A reader that
# waits for the end of the output waits for that process, not for the analyzer.
sleep 2 &
exit 0
