## Dotfiles

My personal dotfiles to install and configure software I use.

## Installation

On a new Mac:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/install.sh)"
```

On a current Mac:

```bash
./scripts/setup.sh
```

The configs are linked with [mise](https://mise.jdx.dev/dotfiles.html) from the list in `mise.toml`.
This replaces the files that are there.

On another computer, Mac or Linux, for only the shell, Neovim and the Mac shortcuts:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/guest.sh)"
```

It needs no admin rights and leaves the git config of that computer alone.
On a Mac it replaces the WezTerm and Hammerspoon configs.
Start the shell with `~/.glyphack/bin/fish`, run the command again to update,
and undo everything with `~/.glyphack/bin/guest remove`.

## Secrets

I store secrets in apple key chain.

```
security add-generic-password -a "myaccount" -s "myservice" -w "mysecret"
```
