# Running as root

sshcommand is usually run as root to manage another user. It is careful about what that user can make root do, which leads to the limits and refusals on this page.

## Commands run as the managed user

When run as root, sshcommand changes `authorized_keys` and `.sshcommand` as the managed user, and `list` reads `authorized_keys` as that user, through `runuser`, or `su` where `runuser` is not installed. Doing it as root would follow any symlink the user planted with root's permissions.

```shell
sudo sshcommand list cmd
```

- The commands run with only `PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin` and `LC_ALL=C`, plus what `runuser`, `su` and PAM add. The programs they use, such as `ssh-keygen`, `sed`, `grep` and coreutils, must be in one of those directories.
- A caller that is not root, or a managed user with uid `0`, runs them directly with the caller's environment.
- `authorized_keys` must be owned and writable by the user, and the user needs write and search permission on its home directory (the directory it points at, if it is a symlink).
- Adding a key through a link to a file the user cannot write fails. Removing a key may replace such a link with a regular file.
- Where `keyctl` is installed and cannot join a new session keyring, for example because the key quota is used up, the command does not run. Run `keyctl session - true` as root to see why. Where the keyring system calls are blocked (`Operation not permitted` or `Function not implemented`, as in Docker by default), the command runs without a keyring.

## Time limit

Each command run as the managed user must finish within `SSHCOMMAND_AS_USER_TIMEOUT` seconds, so that a named pipe or an unresponsive mount put in place of a file cannot make root wait forever. The default is `600`, and the value is a whole number from `1` to `999999`.

Raise it on a slow host with a large `authorized_keys`:

```shell
sudo SSHCOMMAND_AS_USER_TIMEOUT=1200 sshcommand acl-remove-by-fingerprint cmd SHA256:jQR2XkPhhOXrkLqpjBJ2h8t9pKnW9vS7m0VfQ3a1bCE
```

- The limit applies to each of those commands, not to the whole sshcommand run, so a user that delays every step can hold one run for several times the limit.
- When the limit passes, sshcommand stops the command, prints an error and fails. Where `su` from util-linux is used, the user's processes of a stopped command may keep running.
- `/proc` must be mounted with `/dev/fd` linking to `/proc/self/fd`, otherwise every command run as another user fails with an error that says so.

## The lock

When run as root, `acl-add`, `acl-remove`, `acl-remove-by-fingerprint` and `acl-migrate` take a lock for the managed user, so two of them never change its `authorized_keys` at the same time. `list` and `create` take no lock.

To see the lock files:

```shell
sudo ls -l /run/sshcommand
```

- The lock is `/run/sshcommand/<UID>.lock`.
- A command waits at most `SSHCOMMAND_AS_USER_TIMEOUT` seconds for it, then fails with an error naming the file, without changing anything.
- `flock`, from util-linux or busybox, is required.
- `/run` must be writable by root. `/run/sshcommand` must be a directory owned by root, not a symlink, with no permission for group or others. The lock file must be owned by root with no permission for group or others. Otherwise the commands fail.
- A caller that is not root takes no lock.
- The lock does not cover changes made by hand or by the user itself, which can be lost when made while one of these commands runs.

## File size limits

The duplicate checks of `acl-add`, `acl-remove-by-fingerprint`, `acl-migrate` and `list` read at most 16 MiB (16777216 bytes) and fail for a larger file. The checks of `acl-add` and `acl-remove-by-fingerprint` also fail for a symlink to a device such as `/dev/zero`, which `list` reports as empty. `acl-remove` removes keys by name from a file of any size, which is one way to shrink it:

```shell
sudo sshcommand acl-remove cmd old-key
```

## Home directory rules for create

`create` gives the home directory to the user, so it refuses homes where that would be unsafe. Every command also needs the user's passwd entry to name an absolute home directory. Repeated slashes, trailing slashes and `.` components are ignored.

Check the home directory of a user with:

```shell
getent passwd cmd
```

To move a user to a dedicated home:

```shell
sudo usermod -d /home/cmd cmd
```

- `create` and `acl-add` refuse a `..` component. `list`, `acl-remove` and `acl-remove-by-fingerprint` still accept it, so keys can be revoked.
- `create` refuses `/`.
- `create` refuses a home unless every directory on the path to it, following symlinks, is owned by root and not writable by group or others.
- `create` refuses a home that is not a directory, is owned by another existing user, is `/var/empty`, `/run/sshd` or `/usr/share/empty.sshd`, or is not the user's and is writable by group or others.
- `create` refuses a root-owned home in which an entry directly inside belongs to root or to another existing user. A root-owned `lost+found` directory is allowed.
- Only the home directory itself changes owner. Nothing inside it does.
- When the home directory is a symlink, `create` does not follow it: the directory it points at must already be owned by the user, and the user needs write and search permission on it.

`create` also refuses a `~/.ssh` that is not a directory the user owns and can write and search, and an `authorized_keys` that is not a regular file the user owns. Symlinks are followed as the user. The error prints a command that renames the path, such as:

```shell
mv -n -T -- /home/cmd/.ssh /home/cmd/.ssh.old.20270101120000
```

The command only renames, so it is safe to run as root. If the new name exists, `mv -n` leaves both alone, so pick another. Then run `create` again, inspect the old one, and add the keys you still trust with `sshcommand acl-add`.

`create` replaces `.sshcommand` with a new file, so a login never reads half of one:

- An existing file keeps its mode, and a new one gets `0644`.
- A symlink to a file is replaced by a regular file, and the linked file is no longer changed.
- A directory, or a symlink to one, makes `create` fail.

## See also

- [Command reference](command-reference.md#environment-variables) - all environment variables
- [Reusing a home after a purge](upgrading.md#reusing-a-home-after-a-purge) - when the old owner of a home no longer exists
