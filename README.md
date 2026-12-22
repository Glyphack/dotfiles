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

On another computer, Mac or Linux, for only the shell, Neovim and the Mac shortcuts:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/guest.sh)"
```

It needs no admin rights and leaves the git config of that computer alone.
Start the shell with `~/.glyphack/bin/fish`, run the command again to update,
and undo everything with `~/.glyphack/bin/guest remove`.

## Secrets

I store secrets in apple key chain.

```
security add-generic-password -a "myaccount" -s "myservice" -w "mysecret"
```
