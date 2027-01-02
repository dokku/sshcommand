# Upgrading

Upgrading sshcommand does not change the keys, passwords or files that earlier versions wrote. Work through the sections that apply to your server.

## Migrate old forced commands

> Keys added by earlier versions keep their old forced command, which runs the SSH command itself as the program when `~/.sshcommand` is missing, unreadable or blank. Migrate them.

Old forced commands also let the login shell replace `*`, `?` and `[` patterns with the names of files in the user's home directory. `acl-migrate` gives those lines the forced command `acl-add` writes. Back up the file first, into `/root`, which only root should be able to open. Reading it as the user means root never follows the user's link, and the copy holds exactly what the user can read:

```shell
env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin setsid -w runuser -u cmd -- cat ~cmd/.ssh/authorized_keys >/root/cmd-authorized_keys.bak
```

On systems without `runuser`, use `su`, without `setsid` because busybox `setsid` has no `-w` to wait for the command:

```shell
env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin su -s /bin/sh cmd -c 'cat ~/.ssh/authorized_keys' >/root/cmd-authorized_keys.bak
```

`env -i` keeps root's environment away from the user's processes, and `setsid` keeps them off your terminal. Then migrate:

```shell
sshcommand acl-migrate cmd
```

- Only lines that start with `command="FINGERPRINT=` and hold a forced command in a form an earlier version wrote are changed.
- The fingerprint, name, other options, key and comment stay as they are. An MD5 fingerprint stays MD5, and an unquoted name becomes quoted.
- A line whose stored home directory is another absolute path of only letters, digits and `._/@:+,-`, as after moving a home, keeps that path and gets a warning. Add the key again to use the current home.
- Running it again changes nothing. A missing `authorized_keys` is not created.
- A changed file keeps its mode. A symlink at `authorized_keys` is replaced by a regular file.

## Lines acl-migrate leaves

`acl-migrate` does not guess at lines it does not recognise. It prints a warning for each kind, with up to 100 line numbers and a count of the rest. Those keys keep their old behavior until you handle them:

- Old forms whose home directory is neither the current one nor a path as described above.
- Lines with a name `acl-add` refuses.
- Lines from before 0.2.0 whose unquoted name holds a byte other than letters, digits and `._@:%+,/-`.
- Any other line starting with `command="FINGERPRINT=`, such as one edited by hand or written before mid-2013.
- Lines with a `command="FINGERPRINT=...` option after other options or spaces, or with `command` in another case.
- Lines that store a fingerprint in an `environment` option beside another `command=` option.
- Lines without any `command=` option, whose keys are not restricted to `~/.sshcommand`.
- Lines already in the current form that name another home directory.

Comments, blank lines and other lines with another `command=` option are not reported. To see a reported line, here line 3:

```shell
sed -n 3p ~cmd/.ssh/authorized_keys
```

## Re-add a key by hand

To handle a line `acl-migrate` leaves, remove its key and add it again.

1. Back up the whole file, reading it as the user:

   ```shell
   env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin setsid -w runuser -u cmd -- cat ~cmd/.ssh/authorized_keys >/root/cmd-authorized_keys.bak
   ```

   On systems without `runuser`, use `su`, without `setsid` because busybox `setsid` has no `-w` to wait for the command:

   ```shell
   env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin su -s /bin/sh cmd -c 'cat ~/.ssh/authorized_keys' >/root/cmd-authorized_keys.bak
   ```

2. Find every line the removal will match, not only the one you mean: `acl-remove` deletes every line with that name, and `acl-remove-by-fingerprint` every line of that key. Keep a copy of each complete line, and note its options (the text between `$SSH_ORIGINAL_COMMAND",` and the key type). Check the name now: a name that `acl-add` refuses can only be added back as a new name.

3. Remove the key:

   ```shell
   sshcommand acl-remove cmd progrium
   ```

   Use `acl-remove-by-fingerprint` when the name is empty or starts with `\"`, or when [removal by name](keys.md#removing-by-name) does not match the line. Take the fingerprint from the line, from `sshcommand list` or from `ssh-keygen -lf`. A line that neither command reaches has to be removed by editing the file.

4. Write the public key of each removed line (key type, key and comment) to a file, and add it with the options from the saved line:

   ```shell
   SSHCOMMAND_ALLOWED_KEYS='no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding,no-pty' sshcommand acl-add cmd progrium /path/to/progrium.pub
   ```

   If another line with the same name or key is in the file, including one added in an earlier step, set `SSHCOMMAND_CHECK_DUPLICATE_NAME=false` or `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false` for that `acl-add`, even for the first one. If the options hold a control byte or a second `command` option, change them first.

5. Compare each new line with its saved original. The name (or the new name), options and public key must match. Only the forced command, which now contains `set -o noglob; export FINGERPRINT NAME;` followed by `set -f; if c=$(cat`, and possibly the fingerprint format (usually SHA256 where the old line may hold MD5) differ. If anything is wrong, restore the backup. This writes as the user, so a link at that path cannot redirect a write by root:

   ```shell
   env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin setsid -w runuser -u cmd -- tee ~cmd/.ssh/authorized_keys </root/cmd-authorized_keys.bak >/dev/null
   ```

   On systems without `runuser`, use `su`, without `setsid` because busybox `setsid` has no `-w` to wait for the command:

   ```shell
   env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin su -s /bin/sh cmd -c 'cat > ~/.ssh/authorized_keys' </root/cmd-authorized_keys.bak
   ```

## Keys with names acl-add refuses

Keys stored under a name with a control byte, `"`, `\`, `$` or a backtick keep their effect at login until you remove them. Such a name can add an unrestricted key line or run a command at every login.

Find them with `acl-migrate`, which also reports key lines without a `command=` option, or check the file yourself:

```shell
cat ~cmd/.ssh/authorized_keys
```

Remove every affected original line before you add any of those keys again. A restricted copy of a key does not revoke a line of the same key without options: `acl-add` accepts the key beside such a line, and `acl-remove-by-fingerprint` does not find it by its key. You usually have to remove lines without a `command=` option by editing the file. Then add the keys you still trust under a name `acl-add` accepts.

## Rebuild a file written with untrusted options

If `SSHCOMMAND_ALLOWED_KEYS` was ever set from input you do not trust while an earlier version wrote it unchecked, you cannot trust `authorized_keys` by looking at its lines. Such a value could add a line that looks like one sshcommand wrote.

Rebuild the file from public key files you trust. As root, move it to a name that is not in use, so an earlier copy is never overwritten:

```shell
mv -n ~cmd/.ssh/authorized_keys ~cmd/.ssh/authorized_keys.untrusted-1
```

Check that the move succeeded and that `authorized_keys` is gone:

```shell
ls -l ~cmd/.ssh
```

Then add each key again, with options you choose:

```shell
sshcommand acl-add cmd progrium /path/to/progrium.pub
```

The first `acl-add` creates a new `authorized_keys` owned by the user. `sshd` does not read the moved file, so delete it once you need nothing in it.

## Alpine: empty or locked passwords

On Alpine Linux, a user created by an earlier version can have an empty password field. Anyone at a terminal listed in `/etc/securetty`, such as a serial console, can then log in or `su` to it without a password. Check as root:

```shell
grep '^cmd:' /etc/shadow | cut -d: -f2
```

`create` replaces `~/.sshcommand`, so pass it the command the user runs now. Print it first:

```shell
cat ~cmd/.sshcommand
```

If the output of the password check is empty, run `create` again, with the whole command that `cat ~cmd/.sshcommand` prints inside the quotes in place of `/path/to/command`. It sets the password to `*` and prints a warning:

```shell
sshcommand create cmd '/path/to/command'
```

If `create` reported that it could not set the password, the output is `!` and `sshd` without PAM refuses the keys. Running `create` again does not change it. Only for that case, run as root:

```shell
echo 'cmd:*' | chpasswd -e
sshcommand create cmd '/path/to/command'
```

The `-e` is required: without it, `chpasswd` sets the literal password `*`.

## Reusing a home after a purge

A home directory kept after its user was deleted still belongs to the old uid. A `dokku` purge, for example, removes the `dokku` user, `authorized_keys` and `.sshcommand`, but keeps `/home/dokku` while it holds other files, and keeps `.ssh` while it holds anything else. `create` for the recreated user then fails when `.ssh` was kept, and otherwise succeeds but leaves the rest of the home to the old uid.

The old user may have left hard links or symlinks to files outside the home, and the new user can rename and link files in the home as soon as it owns it. So as root, first take the home back:

```shell
chown -h root '/home/cmd' && chmod go-w '/home/cmd'
```

These steps assume the home is a real directory. When it is a symlink, run them on the directory it points at, as `readlink -f '/home/cmd'` prints it.

Then either move `.ssh` aside (pick another name if that one exists):

```shell
mv -n -T -- '/home/cmd/.ssh' '/home/cmd/.ssh.old'
```

Or check the tree for hard links and symlinks, and change its owner only once nothing in it links elsewhere:

```shell
find '/home/cmd' ! -type d -links +1
find '/home/cmd' -type l
```

```shell
chown -hR cmd '/home/cmd'
```

A directory inside the tree that the user can already write needs the same care, since the user can change what is in it while root works.

Then run `create` again:

```shell
sshcommand create cmd /path/to/command
```

- `create` gives the home directory back to the user.
- While the home is owned by root, `create` refuses it if an entry directly inside belongs to root or to another existing user. Check each of those entries for hard links and symlinks (`ls -ld` shows the link count and the type) before you give it to the user with `chown -h`, or move it out.
- `create` does not change the directory a symlinked home points at. Give it back yourself before running `create`, with `chown -h cmd` on the path `readlink -f` printed.

## See also

- [Managing keys](keys.md) - which lines each removal command matches
- [Running as root](running-as-root.md#home-directory-rules-for-create) - the homes `create` refuses
