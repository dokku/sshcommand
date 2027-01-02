# Command reference

Run sshcommand on the server as `sshcommand <command> [arguments]`. The commands that create users or change another user's keys are normally run as root.

## create

Creates a local system user if it does not exist, sets up `~/.ssh/authorized_keys`, and writes the command that logins run to `~/.sshcommand`.

```shell
sshcommand create cmd /path/to/command
```

| Argument | Description |
| --- | --- |
| `<USER>` | The user to create or update. |
| `<COMMAND>` | The command that logins run. A blank value is refused. Quote it when it holds spaces. |

- Running `create` again for an existing user replaces the command.
- On Alpine Linux, a new user gets the password `*`, which no password matches, so SSH key logins work while password logins, `su` and `login` refuse the account. Running `create` again changes an empty password to `*` and prints a warning. Other password values are left alone.
- Some home directories are refused. See [Home directory rules for create](running-as-root.md#home-directory-rules-for-create).

## acl-add

Authorizes one public key for the user under a name, and prints the fingerprint of the key.

```shell
sshcommand acl-add cmd progrium /path/to/progrium.pub
```

| Argument | Description |
| --- | --- |
| `<USER>` | An existing user. |
| `<NAME>` | A name for the key. See [Key names](keys.md#key-names). |
| `<KEY_FILE>` | Optional. A file holding one public key without options. The key is read from stdin when this is omitted. |

`SSHCOMMAND_ALLOWED_KEYS` sets the key options, and the two duplicate-check variables control which duplicates are refused. See [Managing keys](keys.md#adding-a-key).

## acl-remove

Removes the keys stored under a name.

```shell
sshcommand acl-remove cmd progrium
```

| Argument | Description |
| --- | --- |
| `<USER>` | An existing user. |
| `<NAME>` | The exact key name. Nothing is removed when no key has it. |

See [Removing by name](keys.md#removing-by-name) for which lines match.

## acl-remove-by-fingerprint

Removes the lines sshcommand can tie to a key by its fingerprint. A line added by hand without options stays.

```shell
sshcommand acl-remove-by-fingerprint cmd SHA256:jQR2XkPhhOXrkLqpjBJ2h8t9pKnW9vS7m0VfQ3a1bCE
```

| Argument | Description |
| --- | --- |
| `<USER>` | An existing user. |
| `<FINGERPRINT>` | `SHA256:` followed by 43 base64 characters, or 16 colon-separated hex pairs with or without the `MD5:` prefix, as `ssh-keygen -l` and `sshcommand list` print them. |

It fails and changes nothing when no line matches. See [Removing by fingerprint](keys.md#removing-by-fingerprint).

## acl-migrate

Rewrites the forced commands of keys added by earlier versions to the one `acl-add` writes. Back up `authorized_keys` first.

```shell
sshcommand acl-migrate cmd
```

| Argument | Description |
| --- | --- |
| `<USER>` | An existing user. |

- It prints `Migrated <N> lines of <FILE> to the forced command acl-add writes` and exits with status `0`, whatever it warned about.
- It fails for a user or home directory that `acl-add` refuses, for an `authorized_keys` that is not a readable regular file, is larger than 16 MiB or holds a NUL byte, and when the migrated file would be larger than 16 MiB.
- After an error the file is either unchanged or completely migrated. Run the command again to see which.

See [Upgrading](upgrading.md#migrate-old-forced-commands).

## list

Prints the authorized keys of the user.

```shell
sshcommand list cmd
sshcommand list cmd progrium
sshcommand list cmd "" json
sshcommand list cmd progrium json
```

| Argument | Description |
| --- | --- |
| `<USER>` | An existing user. |
| `<NAME>` | Optional. Only show keys with this exact name. Pass `""` to show all keys when you give an output type. |
| `<OUTPUT_TYPE>` | Optional. `json` for JSON output, text otherwise. |

See [Listing keys](keys.md#listing-keys).

## help

Prints the list of commands. With a command name, it prints that command's description, arguments and source.

```shell
sshcommand help acl-add
```

`-h` and `--help` are aliases. Running `sshcommand` without a command prints the list and exits with status `1`.

## version

Prints the version. `-v` and `--version` are aliases.

```shell
sshcommand version
```

## Environment variables

Set these in the environment of the sshcommand process, or assign them in `/etc/defaults/sshcommand`, which sshcommand sources when it exists. A value assigned in that file replaces the one from the environment. `SSHCOMMAND_TRACE` is read before the file, so set it in the environment.

```shell
SSHCOMMAND_CHECK_DUPLICATE_NAME=false sshcommand acl-add cmd progrium /path/to/other.pub
```

| Variable | Description |
| --- | --- |
| `SSHCOMMAND_ALLOWED_KEYS` | Key options that `acl-add` writes. The default, also for an empty value, is `no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding`. A custom value replaces the default. See [Key options](keys.md#key-options). |
| `SSHCOMMAND_AS_USER_TIMEOUT` | Seconds that each command run as the managed user may take, and that a command waits for the lock. `600` by default, also for an empty value. A whole number from `1` to `999999`. Any other value makes every sshcommand command fail. See [Time limit](running-as-root.md#time-limit). |
| `SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT` | Whether `acl-add` refuses a key that is already authorized. `true` by default, also for an empty value; any value other than `true` (in any case) turns the check off. |
| `SSHCOMMAND_CHECK_DUPLICATE_NAME` | Whether `acl-add` refuses a name that is already used. `true` by default, also for an empty value; any value other than `true` (in any case) turns the check off. |
| `SSHCOMMAND_IGNORE_LIST_WARNINGS` | Whether `list` carries on past invalid lines and a missing or empty file. `false` by default, also for an empty value; any value other than `false` (in any case) turns it on. |
| `SSHCOMMAND_TRACE` | Any non-empty value turns on shell tracing (`set -x`). |
| `SSHCOMMAND_VERBOSE_OUTPUT` | Any non-empty value prints extra messages. The only one is `User '<USER>' already exists`, from `create`. |

## See also

- [Managing keys](keys.md) - what the key commands accept, remove and print
- [Running as root](running-as-root.md) - limits that apply to every command run as root
