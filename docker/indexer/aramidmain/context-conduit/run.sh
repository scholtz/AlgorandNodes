#!/bin/bash

cp -f genesis/aramidmain/genesis.json data/genesis.json
cp -f consensus.json data/consensus.json

# exec: conduit gets the stop signal of the container, and when it ends the container ends
exec conduit
