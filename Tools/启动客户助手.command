#!/bin/zsh
cd "${0:A:h}" || exit 1
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
/usr/bin/python3 -B customer_support.py --init || exit 1
if ! /usr/bin/python3 -B customer_support.py; then
    open -a TextEdit config.json
    echo "请填写配置并保存，再次双击启动。"
    read -r "?按回车关闭"
fi
