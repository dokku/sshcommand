# sshcommand

Simplifies running a single command over SSH, and manages authorized keys (ACL) and users in order to do so. It turns `ssh user@server 'ls -l <your-args>'` into `ssh ls@server <your-args>`.

## Installation

Download the latest release:

```shell
sudo wget -O /usr/local/bin/sshcommand https://github.com/dokku/sshcommand/releases/latest/download/sshcommand
sudo chmod +x /usr/local/bin/sshcommand
```

Or via packagecloud, on Debian and Ubuntu:

```shell
curl -s https://packagecloud.io/install/repositories/dokku/dokku/script.deb.sh | sudo bash
sudo apt-get install -y sshcommand
```

See the [Getting started](docs/getting-started.md#installation) guide for all distribution channels.

Once installed, run it as `sshcommand`.

## Usage

On the server, create a user that runs one command:

```shell
sudo sshcommand create cmd /path/to/command
```

From your computer, authorize your public key for that user:

```shell
cat ~/.ssh/id_ed25519.pub | ssh root@server sshcommand acl-add cmd progrium
```

Run the command over SSH, with any arguments appended to it:

```shell
ssh cmd@server subcommand
```

On the server, authorize a key file with your own key options, which replace the default ones:

```shell
sudo SSHCOMMAND_ALLOWED_KEYS="no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding,no-pty" sshcommand acl-add cmd deploy /path/to/deploy.pub
```

List the keys of the user:

```shell
sudo sshcommand list cmd
```

Remove a key by name:

```shell
sudo sshcommand acl-remove cmd progrium
```

See the [command reference](docs/command-reference.md) for all flags and options.

## Documentation

- [Getting started](docs/getting-started.md) - why sshcommand, installation, and your first login
- [Command reference](docs/command-reference.md) - all commands, arguments and environment variables
- [Managing keys](docs/keys.md) - adding, removing and listing authorized keys
- [How logins work](docs/how-logins-work.md) - the forced command and how arguments reach your program
- [Running as root](docs/running-as-root.md) - the managed user, time limits, locking and home directory rules
- [Upgrading](docs/upgrading.md) - migrating old keys and repairing what earlier versions left

## License

[MIT](LICENSE)
