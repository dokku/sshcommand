# sshcommand

Simplifies running a single command over SSH, and manages authorized keys (ACL) and users in order to do so.

It basically simplifies running:

```shell
ssh user@server 'ls -l <your-args>'
```

into:

```shell
ssh ls@server <your-args>
```

## Commands

```shell
sshcommand create                    <USER> <COMMAND>                # Creates a local system user and installs sshcommand skeleton
sshcommand acl-add                   <USER> <NAME> <KEY_FILE>        # Adds named SSH key to user from STDIN or argument
sshcommand acl-remove                <USER> <NAME>                   # Removes SSH key by name
sshcommand acl-remove-by-fingerprint <USER> <FINGERPRINT>            # Removes SSH key by fingerprint
sshcommand list                      <USER> [<NAME>] [<OUTPUT_TYPE>] # Lists SSH keys by user, an optional name and a optional output format (JSON)
sshcommand help                      <COMMAND>                       # Shows help information
sshcommand version                                                   # Shows version
```

## Example

On a server, create a new command user:

```shell
sshcommand create cmd /path/to/command
```

On your computer, add authorized keys with your key:

```shell
cat ~/.ssh/id_rsa.pub | ssh root@server sshcommand acl-add cmd progrium
```

If the public key is already on the server, you may also specify it as an argument:

```shell
ssh root@server sshcommand acl-add cmd progrium ~/.ssh/id_rsa.pub
```

By default, key names and fingerprints must be unique. Both of these checks can be disabled by setting the following environment variables to `false`:

```shell
export SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT="false"
export SSHCOMMAND_CHECK_DUPLICATE_NAME="false"
```

Key names are compared character for character by `acl-remove`, the duplicate name check of `acl-add` and the name filter of the text output of `list`, so a name such as `deploy*` or `user[1]` only ever means the key stored under that exact name. `acl-remove` removes every line that starts with `command="FINGERPRINT=<FINGERPRINT> NAME=\"<NAME>\"` followed by a space, the form `acl-add` writes, and every line that starts with ``command="FINGERPRINT=<FINGERPRINT> NAME=<NAME> `cat <HOME>/.sshcommand` $SSH_ORIGINAL_COMMAND",no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding`` followed by a space, the form with an unquoted name that sshcommand wrote before 0.2.0. It removes nothing when no key is stored under that name. The duplicate name check of `acl-add` sees both forms. A name that starts with `\"` is only matched in the quoted form. A line edited by hand so that other options come before `command=`, an unquoted line whose options were changed, and lines written by sshcommand before mid-2013, whose forced command does not start with `` `cat ``, are not removed, or seen as a duplicate, by name; remove them with `sshcommand acl-remove-by-fingerprint <USER> <FINGERPRINT>`. A name that contains a backslash and a quote followed by a space, such as `deploy\" blue`, is also matched by the shorter name before it: `acl-remove <USER> deploy` removes that key too, and `acl-add` refuses the name `deploy` while it exists. In the same way, an unquoted name that itself contains the whole rest of such a line after the name is also matched by the shorter name before it. Use `acl-remove-by-fingerprint` to remove only one of them; it removes every line with that fingerprint, which can be more than one when `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT` was `false`. The JSON output of `list` does not escape names, so a name with a backslash or a quote can be shown or filtered wrongly there (#322).

When run as root, sshcommand changes `~/.ssh/authorized_keys` and `~/.sshcommand` as the managed user, through `runuser` (or `su` where `runuser` is not installed), in a new session without root's terminal, without root's open files and with a umask of `022`. `~/.ssh/authorized_keys` must be owned and writable by that user, and the user needs write and search permission on its home directory (the directory it points at, if it is a symlink) so that `create` can replace `~/.sshcommand`. Symlinks in the home are never followed with root's permissions: adding a key through a link to a file the user cannot write fails with an error, and removing a key may replace such a link with a regular file.

`sshcommand create` refuses a blank `<COMMAND>`. It replaces `~/.sshcommand` by writing a new file next to it and renaming it over the old one, so a login never reads a half-written file; the user therefore needs write and search permission on its home directory. An existing `~/.sshcommand` keeps its mode, and a new one gets `0644`. When `~/.sshcommand` is a symlink to a file, `create` replaces the link with a regular file: the linked file is not changed and is no longer kept in sync. When it is a directory, or a symlink to one, `create` fails with an error.

Every command looks up the user's home directory in its passwd entry, and fails with an error when the user does not exist, the entry cannot be read or the home directory is not an absolute path. `acl-add` also refuses a user whose home directory path contains a quote, backslash, backtick or newline. `sshcommand create` resets ownership of the user's home directory without following symlinks, so re-running it repairs files in it that are owned by root. When the home directory is itself a symlink, `create` does not follow it: the directory it points at, its `.ssh` directory and `.ssh/authorized_keys` must already be owned by the user, and the user needs write and search permission on the directory it points at, or the commands fail with an error.

Now anywhere with the private key you can easily run:

```shell
ssh cmd@server
```

Anything you pass as the command string will be appended to the command. You can use this
to pass arguments or if your command takes subcommands, expose those subcommands easily.

```shell
/path/to/command subcommand
```

Can be run remotely with:

```shell
ssh cmd@server subcommand
```

Each key added with `acl-add` gets a forced command that reads `~/.sshcommand` once and runs its words followed by the words of the SSH command. When the file cannot be read, or holds only spaces, tabs and newlines, the login runs the shell builtin `false` instead: it exits with status `1` and nothing from the SSH command is run. The forced command uses the home directory the user had when the key was added. After moving a home directory, a key fails closed in the same way if the old `~/.sshcommand` is gone, unreadable or blank, but keeps running a readable `~/.sshcommand` at the old path until the key is added again.

Keys added by older versions of sshcommand keep their old forced command, which runs the SSH command itself as the program when `~/.sshcommand` is missing, unreadable or blank. To give such a key the new forced command, add it again:

1. Back up the whole `~/.ssh/authorized_keys` file of the user, for example `cp -p ~cmd/.ssh/authorized_keys ~cmd/.ssh/authorized_keys.bak`.
2. Find every line the removal will match, not only the one you mean: `acl-remove` deletes every line with that name and `acl-remove-by-fingerprint` every line with that fingerprint, and duplicates exist when `SSHCOMMAND_CHECK_DUPLICATE_NAME` or `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT` was `false`. For each matching line, keep a copy of the complete original line. Take the options from that line (the text between `$SSH_ORIGINAL_COMMAND",` and the key type), not from `sshcommand list`, whose output can cut options that contain spaces or quotes short.
3. Remove the key with `sshcommand acl-remove cmd <NAME>`. A key whose line shows `NAME=` without quotes is also removed by name when its forced command starts with `` `cat `` and the rest of that command and its options are exactly as sshcommand wrote them. Otherwise (for example for the other command forms sshcommand wrote before mid-2013), or when its name starts with `\"` or is empty, remove it with `sshcommand acl-remove-by-fingerprint cmd <FINGERPRINT>`, using the fingerprint exactly as it appears in its line (older keys may hold an MD5 fingerprint).
4. Add back each removed line from its saved copy: write its public key (the key type, key and comment at the end of the line) to a file and run `SSHCOMMAND_ALLOWED_KEYS='<options from the saved line>' sshcommand acl-add cmd <NAME> <KEY_FILE>`. When another line with the same name or key is still in the file, including lines re-added before it, set `SSHCOMMAND_CHECK_DUPLICATE_NAME=false` or `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false` for that `acl-add`, even for the first one.
5. Compare each new line with its saved original: the name, the options and the public key must be the same, and only the forced command, which now contains `set -f; if c=$(cat`, and possibly the fingerprint format (`acl-add` stores what `ssh-keygen` prints today, usually SHA256, where the old line may hold MD5) differ. If anything is wrong, restore the backup.

When adding an authorized key, you can also specify custom options for `AUTHORIZED_KEYS`
by specifying the `SSHCOMMAND_ALLOWED_KEYS` environment variable. This should be a list
of comma-separated options. The default keys are as follows:

```shell
no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding
```

This can be useful for cases where the ssh server does not allow certain options or you
wish to further constrain a user's environment. Please see `man sshd` for more information.

Existing keys can be listed via the `list` subcommand:

```shell
# in text format
sshcommand list cmd

# filter by a particular name
sshcommand list cmd progrium

# in json format
sshcommand list cmd "" json

# with name filtering
sshcommand list cmd progrium json

# ignore validation errors (though they will be printed to stderr)
export SSHCOMMAND_IGNORE_LIST_WARNINGS=true
sshcommand list cmd
```
