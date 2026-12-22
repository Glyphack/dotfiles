function ,f --description "Open file manager and cd to selected directory"
    set -l tmp_file (mktemp)
    $DOTFILES_DIR/bin/file-manager.sh $tmp_file
    set -l dest_dir (cat $tmp_file)
    rm -f $tmp_file
    if test -n "$dest_dir"; and test -d "$dest_dir"
        cd $dest_dir
    end
end
