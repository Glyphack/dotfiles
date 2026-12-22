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
bash -c "$(curl -fsSL https://raw.githubusercontent.com/Glyphack/dotfiles/master/scripts/guest.sh)"
```

It needs no admin rights and links only what is in `mise.toml`, so not the git config.
Run it again to update. Edits you made stay.

Configs that it replaces are first saved in the repo, only on that computer.
In `~/Programming/dotfiles`:

```bash
git log --stat replaced                          # what was replaced, and when
git show replaced:.config/fish/config.fish       # one file
mise dot unapply && git archive replaced | tar -x -C ~   # remove my links, put the saved files back
```

## Secrets

I store secrets in apple key chain.

```
security add-generic-password -a "myaccount" -s "myservice" -w "mysecret"
```
