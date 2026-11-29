#!/bin/bash
echo "starting indexer"
date
# exec: the daemon gets the stop signal of the container, and when it ends the container ends
exec algorand-indexer daemon
