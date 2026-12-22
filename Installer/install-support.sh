#!/bin/bash
# Install the optional service independently of the WeChat bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="$HOME/Library/Application Support/WCRSupport"
umask 077
mkdir -p "$dest"
install -m 600 Tools/customer_support.py "$dest/customer_support.py"
install -m 700 Tools/启动客户助手.command "$dest/启动客户助手.command"
/usr/bin/python3 -B "$dest/customer_support.py" --init
