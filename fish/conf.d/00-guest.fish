# scripts/guest-env.sh points the XDG folders at ~/.glyphack so that fish reads
# and writes there. Fish has its paths by now, so give every program started
# from this shell the folders of this computer back.
if set -q DOTFILES_GUEST
    for name in XDG_CONFIG_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_CACHE_HOME
        set -l host HOST_$name
        if set -q $host
            set -gx $name $$host
        else
            set -e $name
        end
    end

    # clay.fish activates mise. This picks ours when the computer has its own.
    function mise
        $DOTFILES_GUEST/bin/mise $argv
    end
end
