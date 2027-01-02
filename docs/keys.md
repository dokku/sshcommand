# Managing keys

Each authorized key is one line of the managed user's `~/.ssh/authorized_keys`, stored with a name and a fingerprint so that you can find and remove it again.

## Adding a key

Use `acl-add` to let the holder of a private key log in. Editing the file by hand is the obvious alternative, but a line without a `command=` option is not restricted to your command at all.

Pipe the public key in, or pass a file that is already on the server:

```shell
cat ~/.ssh/id_ed25519.pub | ssh root@server sshcommand acl-add cmd progrium
```

```shell
sshcommand acl-add cmd progrium /path/to/progrium.pub
```

- Add one key per call. A key that already carries options is rejected.
- The fingerprint of the key is printed on success.
- The user's home directory must not have a `..` component, and its path must not hold a quote, backslash, backtick or newline.

## Key names

The name identifies a key in `list` and `acl-remove`. Some characters are refused because they could break out of the `authorized_keys` line or be run by the login shell at every login.

```shell
sshcommand acl-add cmd "alice laptop" /path/to/alice.pub
```

- A name must not contain an ASCII control byte (0x00-0x1F or 0x7F, such as a newline, carriage return or tab), a double quote (`"`), a backslash (`\`), a dollar sign (`$`) or a backtick. `acl-add` fails with `Invalid key name` and changes nothing.
- Every other character is accepted, including spaces, other punctuation and non-ASCII bytes.
- A key already stored under a refused name still takes effect at login. See [Keys with names acl-add refuses](upgrading.md#keys-with-names-acl-add-refuses).

## Key options

`SSHCOMMAND_ALLOWED_KEYS` sets the comma-separated options written for a key, for when your SSH server does not allow an option or you want to restrict a key further. See `man sshd` for the options. The default is:

```text
no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding
```

A custom value replaces the default instead of adding to it, so keep any of the defaults you still want:

```shell
SSHCOMMAND_ALLOWED_KEYS="no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding,no-pty" sshcommand acl-add cmd deploy /path/to/deploy.pub
```

- `sshd` lets later options override earlier ones, as in `restrict,pty`.
- An empty value means the default options. Leading, trailing and repeated commas are accepted.
- `acl-add` fails with an error starting `Invalid SSHCOMMAND_ALLOWED_KEYS`, and changes nothing, for a value with an ASCII control byte (also inside double quotes), a space outside double quotes, a double quote that is never closed (`\"` neither opens nor closes one), a backslash at its end, or a `command` option in any case. Such a value could authorize a key without your forced command.
- Option names are not checked. `sshd` refuses a key whose line holds an option it does not know, and options such as `cert-authority`, `user-rc` or `environment` are your responsibility.

## Duplicate checks

By default, `acl-add` refuses a name that is already used and a key that is already authorized, so that one name means one key and removing a key removes all of its access. Turn a check off only when you want that duplicate.

```shell
SSHCOMMAND_CHECK_DUPLICATE_NAME=false sshcommand acl-add cmd progrium /path/to/second.pub
```

```shell
SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false sshcommand acl-add cmd progrium-ci /path/to/progrium.pub
```

- Both variables are `true` by default, also for an empty value. Any value other than `true` (in any case) turns the check off.
- The key check refuses a key that a `command="FINGERPRINT=...` line already holds, and a fingerprint stored at the start of a `command="FINGERPRINT=...` or `environment="FINGERPRINT=...` option. A key stored under an MD5 fingerprint is found too.
- Key comments, keys added by hand without options, and lines starting with `#` are ignored, so a key comment cannot block another key.
- The key is compared as text. The same key in another encoding, such as a certificate or an RSA key with extra leading zero bytes, is not found by its key and can be added beside a line that stores it under an MD5 fingerprint. `acl-remove-by-fingerprint` removes both.
- The check fails without adding the key when `ssh-keygen` prints a fingerprint that is neither SHA256 nor MD5.

## Removing by name

Use `acl-remove` when you know the name a key was added under.

```shell
sshcommand acl-remove cmd progrium
```

Names are compared character for character, so `deploy*` or `user[1]` only means the key stored under that exact name. Every line stored under the name is removed, and nothing is removed when there is none.

- Lines with an unquoted `NAME=`, as versions before 0.2.0 wrote them, match only when the line is still exactly as written. Lines written before mid-2013 are not matched. Remove both with `acl-remove-by-fingerprint`.
- A stored name such as `deploy\" blue` is also matched by the shorter name before it: `acl-remove cmd deploy` removes that key too, and `acl-add` refuses the name `deploy` while it exists. Use `acl-remove-by-fingerprint` to remove only one of them.

## Removing by fingerprint

Use `acl-remove-by-fingerprint` to revoke a key whatever it is named, or when a name does not match its line.

```shell
sshcommand acl-remove-by-fingerprint cmd SHA256:jQR2XkPhhOXrkLqpjBJ2h8t9pKnW9vS7m0VfQ3a1bCE
```

Take the fingerprint from `sshcommand list` or `ssh-keygen -l`. The case of the prefix and of the hex digits is ignored. The base64 characters must be exactly as printed, without `=` padding.

It removes:

1. Every line that stores the fingerprint at the start of a `command="FINGERPRINT=...` or `environment="FINGERPRINT=...` option, including hand-edited lines and lines whose key cannot be read.
2. Every line with a `command="FINGERPRINT=...` option whose key has that fingerprint, whatever fingerprint the line stores. A key stored under MD5 is removed by its SHA256 fingerprint and the reverse.

Limits to know:

- Lines starting with `#` are never removed. A fingerprint in a key comment or in another option's value is ignored.
- A line without a `command="FINGERPRINT=...` option, such as a key added by hand without options, is only removed when it stores the fingerprint in an `environment` option. Edit the file to remove it.
- A key that `ssh-keygen` cannot read, such as a damaged key or a DSA key with OpenSSH 10, is only removed by the fingerprint stored in its line.
- Where `ssh-keygen` refuses to compute MD5 fingerprints, as on some FIPS systems, removal by an MD5 value prints a warning and only removes lines of the first kind.
- A `command="FINGERPRINT=...` line whose key holds a vertical tab, form feed or carriage return blocks removal by fingerprint for every key of that user, until you fix the line by hand. Removal by name is not affected.

The command fails and changes nothing when the value is in another form, when no line matches (`No key with fingerprint ... is authorized for ...`), or when the file cannot be read or `ssh-keygen` fails. It also fails when a line of the key is still there afterwards, for example because another process added it meanwhile. Run it again in that case.

## Listing keys

Use `list` to see who can log in, to check a name, or to look up a fingerprint.

```shell
sshcommand list cmd
```

```shell
sshcommand list cmd progrium
```

### Text and JSON output

The text output has one line per key:

```text
<FINGERPRINT> NAME="<NAME>" SSHCOMMAND_ALLOWED_KEYS="<OPTIONS>"
```

Values are printed as stored, without escaping, so a name or options containing `"` cannot be told apart from the surrounding quotes. Use JSON to read values exactly:

```shell
sshcommand list cmd "" json
```

The name argument must be `""` to get all keys, because `sshcommand list cmd json` filters by the name `json`.

```shell
sshcommand list cmd progrium json
```

- Each entry has the fields `fingerprint`, `name`, `SSHCOMMAND_ALLOWED_KEYS` and `public-key`.
- When no key has the given name, text output exits with status `1` and JSON output prints `[]`.
- JSON cannot hold bytes that are not valid UTF-8, so they are replaced by U+FFFD in a name, and a `jq` filter cannot match it. Pass the raw bytes as `<NAME>` to `list`, or remove the key by fingerprint.

### What list shows

`list` shows the lines whose options hold a `command="FINGERPRINT=...` option. It does not show everything that can log in, so read `authorized_keys` itself when you audit access.

```shell
cat ~cmd/.ssh/authorized_keys
```

- A line that stores a fingerprint only in an `environment` option gets a warning and is not shown.
- Options are shown whole, with their quotes, quoted commas and spaces.
- The name shown can be given to `acl-remove`, except an empty name, shown as `NAME=""`, whose key can only be removed by fingerprint.
- A line that `acl-remove` matches by name is not always listed.

### Errors and warnings

`list` fails on a missing or empty file and on a line that `ssh-keygen` cannot read. It skips a `FINGERPRINT=` line it cannot parse, with a warning on stderr, and still exits with status `0`, so the output can be partial. Set `SSHCOMMAND_IGNORE_LIST_WARNINGS` to carry on past a missing or empty file and unreadable lines:

```shell
SSHCOMMAND_IGNORE_LIST_WARNINGS=true sshcommand list cmd
```

| Case | Result | With warnings ignored |
| --- | --- | --- |
| No file that the user can see | `authorized_keys not found`, status `1` | Warning, status `0` |
| Empty file, or a link to `/dev/null` | `authorized_keys is empty`, status `1` | Warning, status `0`, `[]` for JSON |
| A line that `ssh-keygen` cannot read | Warning with the line number, status `1` | Warning, the rest is listed |
| Not a regular file the user can read | Error | Error |
| Larger than 16 MiB (16777216 bytes) | Error | Error |

A `command="FINGERPRINT=...` line that passes the check but that `list` cannot read is skipped with a warning naming its line number. This covers a hand-edited forced command, a changed unquoted-name line, a line with no key after the options, and a NUL byte inside the options. Like `sshd`, `list` reads each line only up to its first NUL byte. Remove such a key with `acl-remove-by-fingerprint`, or edit the line by hand.

The 16 MiB limit is room for about 16,000 RSA 4096-bit keys.

## See also

- [Command reference](command-reference.md) - arguments and environment variables
- [How logins work](how-logins-work.md) - what the forced command on each line does
- [Upgrading](upgrading.md) - keys added by earlier versions
