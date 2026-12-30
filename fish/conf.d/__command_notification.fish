function __command_notification --on-event fish_postexec
    test "$CMD_DURATION" -ge 10000; or return
    string match -rq '^(bash|less|man|more|ssh|vim|nvim|f|amp|claude|opencode)( |$)' -- $argv[1]; and return
    type -q afplay; or return
    afplay /System/Library/Sounds/Glass.aiff &
end
