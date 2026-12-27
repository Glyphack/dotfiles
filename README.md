## Dotfiles

My personal dotfiles to install and configure software I use.

## Installation

On a new Mac:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/install.sh)"
```

This gets mise and the dotfiles too. From then on, run the rest in `~/Programming/dotfiles`.

To bring a Mac up to date with the dotfiles:

```bash
mise run setup
```

Install [koreader](https://koreader.rocks/) plugins

```bash
mise run koreader
```

After that, "Update the plugin" in the menu of each plugin gets the newest version over Wi-Fi. GitHub makes it on every push to master that changes `kobo/`.

To do everything for a new Mac again:

```bash
mise run install
```

The configs are linked with [mise](https://mise.jdx.dev/dotfiles.html).

On another computer, Mac or Linux, for only the shell, Neovim and the Mac shortcuts:

## Secrets

I store secrets in apple key chain.

```
security add-generic-password -a "myaccount" -s "myservice" -w "mysecret"
```
