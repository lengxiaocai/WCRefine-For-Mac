on run
    set entryFile to (POSIX path of (path to home folder)) & "Library/Application Support/WCRSupport/微信会话管理.html"
    set available to false
    repeat with n from 1 to 24
        try
            do shell script "/usr/bin/curl --noproxy '*' --max-time 2 --fail --silent http://127.0.0.1:18768/ -o /dev/null"
            set available to true
            exit repeat
        on error
            delay 1
        end try
    end repeat
    if not available then
        display alert "管理台尚未启动" message "本机端口 18768 没有响应，请查看“微信消息监听”的运行状态。"
        return
    end if
    try
        do shell script "/bin/test -r " & quoted form of entryFile
    on error
        display alert "管理台入口不可读" message "本机服务已启动，但“会话簿”无法读取授权入口文件。"
        return
    end try
    try
        do shell script "/usr/bin/open -a 'Google Chrome' " & quoted form of entryFile & " || /usr/bin/open " & quoted form of entryFile
    on error
        display alert "未能打开浏览器" message "本机服务已启动，请检查默认浏览器。"
    end try
end run
