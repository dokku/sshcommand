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

The fingerprint check of `acl-add` refuses a key when a line stores its fingerprint at the start of a `command="FINGERPRINT=...` option (with the `command` keyword in any case, as `sshd` reads it), either in the options field of the line or at the very start of the line, and also when the key itself is in the key field of a line whose options hold such an option, so a key stored by an older version under an MD5 fingerprint cannot be added a second time under a new name while `ssh-keygen` prints SHA256 fingerprints. The stored fingerprint is compared with the one `ssh-keygen` prints for the key, in that algorithm only, with the prefix and the MD5 hex digits in any case and an MD5 value with or without the `MD5:` prefix. The fingerprint or the key anywhere else in a line, such as in the comment of a key or in a key added by hand without options, is ignored, so a key comment cannot block another key from being added. A line that `sshd` skips as a comment, whose first byte after spaces and tabs is `#`, is ignored too. When `ssh-keygen` prints a fingerprint that is neither SHA256 nor MD5, the check fails without adding the key. The key is compared as text, so the same key sent in another encoding, such as an RSA key with extra leading zero bytes or a certificate for the key, is not found by its key and can be added beside a line that stores it under an MD5 fingerprint; `acl-remove-by-fingerprint` still removes both.

`sshcommand acl-remove-by-fingerprint <USER> <FINGERPRINT>` takes the fingerprint in one of the forms `ssh-keygen -l` and `sshcommand list` print: `SHA256:` followed by 43 base64 characters, or 16 colon-separated hex pairs with or without the `MD5:` prefix (older versions stored MD5 fingerprints without it). The case of the prefix and of the hex digits is ignored; the base64 characters must be exactly as printed, without `=` padding. It removes two kinds of lines:

1. every line that stores `<FINGERPRINT>` followed by a space at the start of a `command="FINGERPRINT=...` option, the fingerprint stored when the key was added, either in the options field of the line or at the very start of the line, as the fingerprint check of `acl-add` reads it, or at the start of an `environment="FINGERPRINT=...` option in the options field, with the option keyword, the prefix and the MD5 hex digits in any case and, for an MD5 value, with or without the `MD5:` prefix; this includes hand-edited lines and lines whose key cannot be read;
2. every line whose options hold a `command="FINGERPRINT=...` option and whose key, as `ssh-keygen` computes it now from the key type and key of a line of that form, has that fingerprint, whatever fingerprint the line stores; so a key stored under an MD5 fingerprint is removed by its SHA256 fingerprint and the reverse, and every line of a key that was added again is removed. A key the installed `ssh-keygen` cannot read, such as a damaged key or a DSA key with OpenSSH 10, is only removed by the fingerprint stored in its line. When `ssh-keygen` refuses to compute MD5 fingerprints, as on some FIPS systems, removal by an MD5 value prints a warning and only removes lines of the first kind; any other `ssh-keygen` failure stops the removal.

The fingerprint anywhere else in a line, such as in the comment of a key, in the quoted value of another option or in a key added by hand without options, is ignored, so a key comment cannot make the command remove the line of another key or report success for a key that is not authorized. Lines that `sshd` skips as comments, whose first byte after spaces and tabs is `#`, are never removed. Lines without a `command="FINGERPRINT=...` option, such as keys added by hand without options, are only removed when they store the fingerprint in the first way, in an `environment` option; `list` does not show such lines, and the fingerprint check of `acl-add` does not see them. The command reads `~/.ssh/authorized_keys` as the user and runs `ssh-keygen` once for each line with such an option, which takes about a second for 500 keys. It fails with an error and changes nothing when the value is in another form, when no line matches (`No key with fingerprint ... is authorized for ...`), or when the file cannot be read or `ssh-keygen` fails. It also fails, without changing anything, while a line with such an option holds a key with a vertical tab, form feed or carriage return inside it, which OpenSSH may read as a valid key: such a line stops removal by fingerprint of every key of that user, not only its own, until it is fixed by hand; removal by name is not affected. It also fails when a line of the key is still there after the removal, for example because another process added it again meanwhile; run it again in that case. A line that stores a fingerprint in none of these forms, for example one edited by hand, is only removed by fingerprint through the second kind; otherwise remove it by name or edit the file.

`acl-add` refuses a key name that contains an ASCII control byte (0x00-0x1F or 0x7F, such as a newline, carriage return or tab), a double quote (`"`), a backslash (`\`), a dollar sign (`$`) or a backtick, and fails with `Invalid key name` without changing anything. Such a name can start a new line in `~/.ssh/authorized_keys`, end the `command="..."` option early, or be run by the login shell at every login with that key; a newline followed by a public key adds a separate key line with no forced command and no restrictions. Every other character is accepted, including spaces, other punctuation and non-ASCII bytes. Keys stored by older versions under such names are still shown by `list` where it can read their line, and are removed by name or by fingerprint as before, but those lines keep their effect at login until they are removed. After upgrading, check `sshcommand list <USER>` and `~/.ssh/authorized_keys` itself for names holding these characters and for key lines without a `command=` option. Remove every affected original line before adding any of those keys again: adding a restricted copy of a key does not revoke a line of the same key without options, since `acl-add` accepts the key beside such a line, and `acl-remove-by-fingerprint` does not find such a line by its key, so lines without a `command=` option usually have to be removed by editing the file. Then add the keys you still trust again under a name `acl-add` accepts.

Key names are compared character for character by `acl-remove`, the duplicate name check of `acl-add` and the name filter of the text output of `list`, so a name such as `deploy*` or `user[1]` only ever means the key stored under that exact name. `acl-remove` removes every line that starts with `command="FINGERPRINT=<FINGERPRINT> NAME=\"<NAME>\"` followed by a space, the form `acl-add` writes, and every line that starts with ``command="FINGERPRINT=<FINGERPRINT> NAME=<NAME> `cat <HOME>/.sshcommand` $SSH_ORIGINAL_COMMAND",no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding`` followed by a space, the form with an unquoted name that sshcommand wrote before 0.2.0. It removes nothing when no key is stored under that name. The duplicate name check of `acl-add` sees both forms. A name that starts with `\"` is only matched in the quoted form. A line edited by hand so that other options come before `command=`, an unquoted line whose options were changed, and lines written by sshcommand before mid-2013, whose forced command does not start with `` `cat ``, are not removed, or seen as a duplicate, by name; remove them with `sshcommand acl-remove-by-fingerprint <USER> <FINGERPRINT>`. A name stored by an older version that contains a backslash and a quote followed by a space, such as `deploy\" blue`, is also matched by the shorter name before it: `acl-remove <USER> deploy` removes that key too, and `acl-add` refuses the name `deploy` while it exists. In the same way, an unquoted name that itself contains the whole rest of such a line after the name is also matched by the shorter name before it. Use `acl-remove-by-fingerprint` to remove only one of them; it removes every line of that key, which can be more than one when `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT` was `false` or the key was stored by an older version under an MD5 fingerprint.

When run as root, sshcommand changes `~/.ssh/authorized_keys` and `~/.sshcommand` as the managed user, and `list` reads `~/.ssh/authorized_keys` as that user, through `runuser` (or `su` where `runuser` is not installed), in a new session without root's terminal, without root's open files, from `/` and with a umask of `022`. When root switches to a managed user whose uid is not 0, those commands start with only `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin` and `LC_ALL=C` in their environment, plus what `runuser` or `su` and PAM add, such as `HOME`, `USER` and `LOGNAME`, so the user cannot read root's environment variables, such as tokens exported in root's shell, from `/proc` while they run. The programs they run (`ssh-keygen`, `sed`, `grep` and coreutils) must be in one of those directories, and their error messages are in English, unless the system's `su`, `runuser` or PAM configuration sets `PATH` or `LC_ALL` itself. A caller that is not root, or a managed user with uid 0, runs them directly, with the caller's environment. `~/.ssh/authorized_keys` must be owned and writable by that user, and the user needs write and search permission on its home directory (the directory it points at, if it is a symlink) so that `create` can replace `~/.sshcommand`. Symlinks in the home are never followed with root's permissions: adding a key through a link to a file the user cannot write fails with an error, and removing a key may replace such a link with a regular file.

`sshcommand create` refuses a blank `<COMMAND>`. It replaces `~/.sshcommand` by writing a new file next to it and renaming it over the old one, so a login never reads a half-written file; the user therefore needs write and search permission on its home directory. An existing `~/.sshcommand` keeps its mode, and a new one gets `0644`. When `~/.sshcommand` is a symlink to a file, `create` replaces the link with a regular file: the linked file is not changed and is no longer kept in sync. When it is a directory, or a symlink to one, `create` fails with an error.

On Alpine Linux, `sshcommand create` sets the password of a new user to `*`, which no password matches, with `chpasswd -e`, so SSH key logins work while password logins, `su` and `login` refuse the account. Older versions ran `passwd -u` instead, which left the password field empty: from a terminal listed in `/etc/securetty`, such as the console or a serial console, anyone could log in as that user, or `su` to it, without a password. When the user already exists, every `create` on Alpine changes an empty password field to `*` and prints a warning, so running `create` again repairs users made by older versions; it leaves every other password field alone, including `!`. If `chpasswd -e` fails for a new user, `create` fails and the account stays locked with `!`, so `sshd` without PAM refuses its keys. With the `shadow` package installed, older versions failed in the same way, because its `passwd -u` refuses to leave an empty password. Running `create` again does not change a `!` left by such a failed `create`, so only for that case, run `echo 'cmd:*' | chpasswd -e` as root (the `-e` is required: without it, `chpasswd` sets the literal password `*`), then run `sshcommand create cmd <COMMAND>` again to write `~/.ssh/authorized_keys` and `~/.sshcommand`. To check a user, run `grep '^cmd:' /etc/shadow | cut -d: -f2` as root.

Every command looks up the user's home directory in its passwd entry, and fails with an error when the user does not exist, the entry cannot be read or the home directory is not an absolute path. The home directory is used with its `.` components and its repeated and trailing slashes removed, so `/home/cmd/.` and `/home/cmd/` mean `/home/cmd`. `create` and `acl-add` refuse a home directory with a `..` component, such as `/home/cmd/..`; set the home directory to the path it resolves to with `usermod -d`. `list`, `acl-remove` and `acl-remove-by-fingerprint` still accept it, so keys can be listed and revoked. `acl-add` also refuses a user whose home directory path contains a quote, backslash, backtick or newline. `sshcommand create` makes the user the owner of its home directory itself, without following a symlink, and never changes the owner of anything inside it: files there that root or another user owns keep their owner, and `create` creates and changes `.ssh`, `.ssh/authorized_keys` and `.sshcommand` as the user. When the home directory is itself a symlink, `create` does not follow it: the directory it points at must already be owned by the user, and the user needs write and search permission on it, or the commands fail with an error.

`create` refuses a `~/.ssh` that is not a directory owned, writable and searchable by the user, and a `~/.ssh/authorized_keys` that is not a regular file owned by the user; a symlink is followed, as the user, so a symlink to a directory or file the user owns is accepted. Its error names the path and prints a command that only renames it, such as `mv -n -T -- /home/cmd/.ssh /home/cmd/.ssh.old.20270101120000`, with every path quoted for the shell and the time the error was shown in the new name; if that name exists, `mv -n` leaves both alone, so pick another. A rename never changes an owner, and a symlink is renamed itself, so the command is safe to run as root even if the user swaps the path meanwhile. Run it as root, run `create` again, which makes a new one as the user, then inspect the old file and add the keys you still trust again with `sshcommand acl-add`. Older versions changed the owner of everything in the home directory to the user instead, so running `create` again repaired files root had left there; that also gave the user any file it had hard-linked into its home, such as a root-owned file it could write.

This matters when a home directory is kept after its user was deleted and the user is created again with another uid: a `dokku` purge, for example, removes the `dokku` user, `authorized_keys` and `.sshcommand`, but keeps `/home/dokku` while it holds app data or other files, and keeps `.ssh` while it holds anything else. Everything kept there still belongs to the old uid, so `create`, and with it a reinstall of `dokku`, fails when `.ssh` was kept, and otherwise succeeds but leaves the rest of the home to the old uid. The old user may have left hard links or symlinks to files outside the home there, and the new user can rename and link files in the home as soon as it owns it. These steps assume the home is a real directory; when it is a symlink, run them on the directory it points at, as `readlink -f '/home/cmd'` prints it. So as root, first take the home back so the user cannot change it meanwhile, with `chown -h root '/home/cmd' && chmod go-w '/home/cmd'`. Then either move `.ssh` aside with `mv -n -T -- '/home/cmd/.ssh' '/home/cmd/.ssh.old'` (pick another name if that one exists), or check the tree, for example with `find '/home/cmd' ! -type d -links +1` for hard links and `find '/home/cmd' -type l` for symlinks, and change its owner with `chown -hR cmd '/home/cmd'` only once nothing in it links elsewhere. A directory inside the tree that the user can already write, such as one that belongs to the new uid, needs the same care, since the user can change what is in it while root works. Then run `create` again, which gives the home directory back to the user; `create` does not change a directory a symlinked home points at, so in that case give that directory back yourself, with `chown -h cmd` on the path `readlink -f` printed, before running `create`.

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

Each key added with `acl-add` gets a forced command that reads `~/.sshcommand` once and runs its words followed by the words of the SSH command. With the default settings of the login shell (its default `IFS` and, for zsh, its default options), the login shell splits both at spaces, tabs and newlines, with pathname expansion turned off: `*`, `?` and `[` are passed as written instead of being replaced by the names of files in the user's home directory, and quotes, backslashes, `~` and `$` are passed literally, as before, so `git-receive-pack 'app'` reaches the program as `git-receive-pack` and `'app'`, quotes included. With zsh as the login shell, the SSH command is passed as a single word by default, as before, and its `*`, `?` and `[` are not expanded even with the zsh option `GLOB_SUBST` set; with `GLOB_SUBST` set in the user's own zsh startup files, zsh still expands a leading `~` or `=` of the SSH command, as before. The forced command sets `FINGERPRINT` and `NAME` in the login shell and exports them, so the program gets them as before; with bash, if `SHELLOPTS` is already exported, for example by the user's own startup files, the program also inherits the `noglob` option. `NAME` and `FINGERPRINT` must be writable in the login shell: if a startup file of the user makes either of them readonly, bash now exits with an error before starting the program, so the login fails. When the file cannot be read, or holds only spaces, tabs and newlines, the login runs the shell builtin `false` instead: it exits with status `1` and nothing from the SSH command is run. The forced command uses the home directory the user had when the key was added. After moving a home directory, a key fails closed in the same way if the old `~/.sshcommand` is gone, unreadable or blank, but keeps running a readable `~/.sshcommand` at the old path until the key is added again.

Keys added by older versions of sshcommand keep their old forced command, which runs the SSH command itself as the program when `~/.sshcommand` is missing, unreadable or blank, and lets the login shell replace `*`, `?` and `[` patterns in the SSH command and in `~/.sshcommand` with the names of matching files in the user's home directory. To give such a key the new forced command, add it again:

1. Back up the whole `~/.ssh/authorized_keys` file of the user, for example `cp -p ~cmd/.ssh/authorized_keys ~cmd/.ssh/authorized_keys.bak`.
2. Find every line the removal will match, not only the one you mean: `acl-remove` deletes every line with that name and `acl-remove-by-fingerprint` every line of that key, whichever fingerprint format the line stores, and duplicates exist when `SSHCOMMAND_CHECK_DUPLICATE_NAME` or `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT` was `false`. For each matching line, keep a copy of the complete original line. Take the options from that line (the text between `$SSH_ORIGINAL_COMMAND",` and the key type). Check the name before removing anything: `acl-add` refuses a name that contains an ASCII control byte, `"`, `\`, `$` or a backtick, so such a key can only be added back under a new name.
3. Remove the key with `sshcommand acl-remove cmd <NAME>`. A key whose line shows `NAME=` without quotes is also removed by name when its forced command starts with `` `cat `` and the rest of that command and its options are exactly as sshcommand wrote them. Otherwise (for example for the other command forms sshcommand wrote before mid-2013), or when its name starts with `\"` or is empty, remove it with `sshcommand acl-remove-by-fingerprint cmd <FINGERPRINT>`, using the fingerprint shown in its line or by `sshcommand list` (older keys may hold an MD5 fingerprint) or the one `ssh-keygen -lf` prints for the key, in one of the forms described above. A line that neither kind of match described above reaches has to be removed by editing the file.
4. Add back each removed line from its saved copy: write its public key (the key type, key and comment at the end of the line) to a file and run `SSHCOMMAND_ALLOWED_KEYS='<options from the saved line>' sshcommand acl-add cmd <NAME> <KEY_FILE>`. When another line with the same name or key is still in the file, including lines re-added before it, set `SSHCOMMAND_CHECK_DUPLICATE_NAME=false` or `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false` for that `acl-add`, even for the first one. `acl-add` refuses options that hold a control byte, such as a tab inside double quotes, or a second `command` option, as described below; change them first.
5. Compare each new line with its saved original: the name (or the new name chosen in step 2), the options and the public key must be the same, and only the forced command, which now contains `set -o noglob; export FINGERPRINT NAME;` followed by `set -f; if c=$(cat`, and possibly the fingerprint format (`acl-add` stores what `ssh-keygen` prints today, usually SHA256, where the old line may hold MD5) differ. If anything is wrong, restore the backup.

When adding an authorized key, you can also specify custom options for `AUTHORIZED_KEYS`
by specifying the `SSHCOMMAND_ALLOWED_KEYS` environment variable. This should be a list
of comma-separated options. The default keys are as follows:

```shell
no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding
```

This can be useful for cases where the ssh server does not allow certain options or you
wish to further constrain a user's environment. Please see `man sshd` for more information.

An empty `SSHCOMMAND_ALLOWED_KEYS` means the default options. A custom value replaces the default options instead of adding to them, so keep any of them you still want, and `sshd` lets later options override earlier ones, as in `restrict,pty`. `acl-add` writes the value after its own `command` option, and refuses a value, with an error starting with `Invalid SSHCOMMAND_ALLOWED_KEYS` and without changing anything, when it contains an ASCII control byte (0x00-0x1F or 0x7F, such as a newline, carriage return or tab, also inside double quotes), a space outside double quotes, a double quote that is never closed (a `\"` neither opens nor closes one) or a backslash at its end, or a `command` option in any case. Such a value could add a key line with no forced command, end the options early so that another key is authorized instead, or make `sshd` refuse the key. Leading, trailing and repeated commas are accepted, as `sshd` accepts them. `acl-add` checks only the form of the value and the `command` option: option names are not checked, and `sshd` refuses a key whose line holds an option it does not know, while options such as `cert-authority`, `user-rc` or `environment` are the operator's responsibility.

Older versions wrote `SSHCOMMAND_ALLOWED_KEYS` unchecked. If it was ever set from input you do not trust, the user's `~/.ssh/authorized_keys` cannot be trusted by looking at its lines: such a value could add a well-formed line with its own `command=` option and a `FINGERPRINT=` that matches its key, which looks like a line sshcommand wrote. Rebuild the file from public key files you trust instead: as root, move the file aside under a name that is not in use yet, for example `mv -n ~cmd/.ssh/authorized_keys ~cmd/.ssh/authorized_keys.untrusted-1` (`sshd` does not read it under that name), check that the move succeeded and `~cmd/.ssh/authorized_keys` is gone, so an earlier copy is never overwritten and no untrusted line is left behind, then add each key again with `sshcommand acl-add cmd <NAME> <KEY_FILE>`, with the options you choose in `SSHCOMMAND_ALLOWED_KEYS`. The first `acl-add` creates a new `~/.ssh/authorized_keys` owned by the user. Delete the moved file once nothing in it is needed.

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

`list` shows only lines that start exactly with `command="FINGERPRINT=`, which is also how every line `acl-add` writes starts. That prefix is needed for a line to be listed, but it does not mean that every line `acl-remove` removes by name is listed. Each field comes from that `command` option and the options after it, read the way `sshd` reads them, and never from the key or its comment. The options are shown whole, with their quotes, quoted commas and spaces. A quoted name ends at the last `\"` that is followed by a space and the backtick starting the forced command. An unquoted name, as sshcommand wrote it before 0.2.0, is only shown when the line is in the form `acl-remove` matches by name (described above), and it ends where that form ends it. So the name shown can be given to `acl-remove`, except for an empty name, shown as `NAME=""`, whose key can only be removed by fingerprint. A name shown for a key may still remove other keys too, as described above for names containing `\"` followed by a space.

`list` reads `~/.ssh/authorized_keys` once, as the user, and validates and lists that one copy, each line up to its first NUL byte, so it only shows what the user itself can read. When the user sees no file there, including a dangling symlink or a symlink into a directory the user cannot search, `list` warns `authorized_keys not found` as before; anything of size 0, such as an empty file or a symlink to `/dev/null`, gives `authorized_keys is empty` as before. When the file exists for the user but is not a regular file the user can read, such as a symlink to a non-empty file owned by root with mode `0600`, `list` fails with an error, also when `SSHCOMMAND_IGNORE_LIST_WARNINGS` is `true`. The largest file `list` accepts is 16 MiB (16777216 bytes), room for about 16,000 RSA 4096-bit keys as `acl-add` writes them, and fails with an error for a larger file.

When validation fails because `ssh-keygen` cannot read a line, including a last line without a final newline, `list` fails as before, unless `SSHCOMMAND_IGNORE_LIST_WARNINGS` is `true`. After that check, a line that starts with `command="FINGERPRINT=` but that `list` cannot read is skipped, and a warning naming its line number is printed to stderr. Such lines include a hand-edited forced command, an unquoted name whose options or forced command were changed, a line with no key after the options (a carriage return alone, as at the end of a line with Windows line endings, is not a key). Like `sshd`, `list` reads each line only up to its first NUL byte: a NUL byte in the key comment only shortens the comment shown, and a NUL byte inside the `command` option or the options makes the line one `list` cannot read. Remove its key with `acl-remove-by-fingerprint` or edit the line by hand.

The JSON output escapes every value. The text output prints the fingerprint, name and options exactly as stored, without escaping, so a name or options containing `"` cannot be told apart from the surrounding quotes there; use the JSON output to read such values exactly. JSON cannot hold bytes that are not valid UTF-8, so in a name with such bytes each invalid UTF-8 sequence is replaced by U+FFFD in the JSON output (how many replacement characters appear is not promised), and a `jq` filter on that output cannot match it (different names can look the same there). `sshcommand list <USER> <NAME>` and `sshcommand list <USER> <NAME> json` compare the stored bytes, so remove such a key by name using its raw bytes, or by fingerprint.
