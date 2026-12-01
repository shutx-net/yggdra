#!/bin/sh
# A fake analyzer that copies its standard input to its standard output. The core
# gives an analyzer /dev/null as standard input, so it ends at once with nothing
# written. Exits with status 0.
cat
