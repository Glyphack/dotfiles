# Tests of the KOReader plugin

The plugin itself is in `../../kobo/readlater.koplugin`.

- `luajit tests/run.lua [name]`: the tests, without KOReader. With a name, only the files that have it in theirs.
- `bench/setup.sh`: once, before the bench. Puts KOReader for Linux in `bench/koreader` (`KOREADER_TARBALL=<file>` when you have it already) and makes a certificate for `localhost`. Needs `npm install` in `../api` too.
- `bench/run.sh bench/scenarios/<name>.lua`: one scenario in the real KOReader, off screen, against the server of the API running on this computer. `--help` lists the options.
- `for s in bench/scenarios/*.lua; do case $s in */lib_*|*/next_to_*) ;; *) bench/run.sh $s ;; esac; done`: all of them, one by one.
- `next_to_readwise.lua` needs the kobo-readwise plugin: `--also <path to koboreadwise.koplugin>`.

Results, logs and screenshots are in `bench/work/runs`. Nothing there or in `bench/koreader` is committed.
