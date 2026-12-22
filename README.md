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

The configs are linked with [mise](https://mise.jdx.dev/dotfiles.html) from the lists in `mise.toml` and `mise.personal.toml`.
This replaces the files that are there.

On another computer, Mac or Linux, for only the shell, Neovim and the Mac shortcuts:

```bash
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/setup.sh)" -- --guest
```

It needs no admin rights and links only what is in `mise.toml`, so not the git config.
It replaces the configs that are there, without a backup.
Run it again to update. Edits you made stay.
To remove the links, run `mise dot unapply` in `~/Programming/dotfiles`.

## Secrets

I store secrets in apple key chain.

```
security add-generic-password -a "myaccount" -s "myservice" -w "mysecret"
```
