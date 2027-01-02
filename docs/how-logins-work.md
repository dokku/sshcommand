# How logins work

Every key added with `acl-add` has a forced command, which is what makes a login run your command. Read this when arguments reach your program differently than you expect, or a login fails.

## The forced command

A forced command is the `command=` option of a line in `authorized_keys`: `sshd` runs it instead of what the client asked for, and puts the client's request in `SSH_ORIGINAL_COMMAND`. Without it, a key can run anything the user can.

The forced command reads `~/.sshcommand` once and runs its words, followed by the words of the SSH command. With this setup:

```shell
sshcommand create cmd /path/to/command
```

this login runs `/path/to/command subcommand`:

```shell
ssh cmd@server subcommand
```

The program also gets the `FINGERPRINT` and `NAME` of the key that logged in, as environment variables.

## How arguments are split

The user's login shell splits the words of `~/.sshcommand` and of the SSH command. It is not a full second shell parse, so quoting inside the SSH command does not group words.

```shell
ssh cmd@server git-receive-pack "'app'"
```

With bash as the login shell, the program receives `git-receive-pack` and `'app'`, quotes included.

With the default settings of the login shell (its default `IFS` and, for zsh, its default options):

- Words are split at spaces, tabs and newlines.
- Pathname expansion is off, so `*`, `?` and `[` are passed as written.
- Quotes, backslashes, `~` and `$` are passed literally.
- With zsh as the login shell, the SSH command is passed as a single word. Its `*`, `?` and `[` are not expanded even with `GLOB_SUBST` set, but with `GLOB_SUBST` set in the user's zsh startup files, a leading `~` or `=` of the SSH command is still expanded.

Two things in the user's own startup files change this:

- With bash, if `SHELLOPTS` is already exported, the program also inherits the `noglob` option.
- If a startup file makes `NAME` or `FINGERPRINT` readonly, bash exits with an error before starting the program, so the login fails.

## Failing closed

When `~/.sshcommand` cannot be read, or holds only spaces, tabs and newlines, the login runs the shell builtin `false`. It exits with status `1` and nothing from the SSH command runs. This way, what the client sent never becomes the program.

To check a user whose logins fail this way:

```shell
cat ~cmd/.sshcommand
```

Keys added by earlier versions can fail open instead. [Migrate them](upgrading.md#migrate-old-forced-commands).

## After moving a home directory

The forced command uses the home directory the user had when the key was added. After moving a home directory, a key fails closed if the old `~/.sshcommand` is gone, unreadable or blank, but keeps running a readable `.sshcommand` at the old path until the key is added again.

To move a key to the new home, remove it and add it again with the options its line has now, as described in [Re-add a key by hand](upgrading.md#re-add-a-key-by-hand). Adding it without them gives it the default options and drops its restrictions.

`acl-migrate` does not move a line that already has the current forced command. It leaves it as it is and reports it.

## See also

- [Managing keys](keys.md) - adding keys with their own options
- [Upgrading](upgrading.md) - old forced commands and how to replace them
