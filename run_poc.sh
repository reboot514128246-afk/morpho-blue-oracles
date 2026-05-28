#!/bin/bash
# Install foundry if not present
if [ ! -f "$HOME/.foundry/bin/forge" ]; then
    curl -sL https://raw.githubusercontent.com/foundry-rs/foundry/master/foundryup/install | bash
    $HOME/.foundry/bin/foundryup
fi

export PATH="$PATH:$HOME/.foundry/bin"

forge test --match-path test/RoundingPoc.t.sol -vv
