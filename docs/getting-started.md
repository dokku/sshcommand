# Getting started

sshcommand sets up a user on a server so that logging in as that user over SSH runs one command. Reach for it when people or machines should be able to run a program on a server without getting to choose what runs.

## Why sshcommand

Without it, running a program remotely means giving someone an account and having them type the program name every time:

```shell
ssh user@server 'ls -l <your-args>'
```

That key can run anything the account can. With sshcommand, each authorized key gets a forced command in `authorized_keys`, so the login runs the configured command and appends whatever was typed after the host:

```shell
ssh ls@server <your-args>
```

sshcommand creates the user, writes the command to `~/.sshcommand`, and adds and removes the keys in `~/.ssh/authorized_keys`.

## Installation

Install sshcommand on the server. Your computer only needs an SSH client.

### GitHub release

Download the script from the latest release and make it executable:

```shell
sudo wget -O /usr/local/bin/sshcommand https://github.com/dokku/sshcommand/releases/latest/download/sshcommand
sudo chmod +x /usr/local/bin/sshcommand
```

A download installs no dependencies. The Debian package depends on `adduser`, `coreutils`, `jq`, `libc-bin` and `openssh-client`, and recommends `keyutils`, so install those yourself. Where `keyctl` from keyutils is installed, commands that sshcommand runs as the managed user start in a new session keyring, so that user does not hold root's keys.

### Debian and Ubuntu packages

Packages are published to packagecloud for Ubuntu jammy, noble and resolute, and for Debian bullseye, bookworm and trixie:

```shell
curl -s https://packagecloud.io/install/repositories/dokku/dokku/script.deb.sh | sudo bash
sudo apt-get install -y sshcommand
```

## First run

These steps create a user named `cmd` and log in as it. Replace `/path/to/command` with the program to run, and `server` with your server.

On the server, create the user:

```shell
sudo sshcommand create cmd /path/to/command
```

On your computer, authorize your public key. The last argument is a name for the key, which you use later to remove it:

```shell
cat ~/.ssh/id_ed25519.pub | ssh root@server sshcommand acl-add cmd progrium
```

If the public key is already on the server, pass its path instead:

```shell
ssh root@server sshcommand acl-add cmd progrium /root/progrium.pub
```

Now log in from anywhere you have the private key:

```shell
ssh cmd@server
```

Anything you pass after the host is appended to the command, which is how you pass arguments or expose subcommands. This login runs `/path/to/command subcommand` on the server:

```shell
ssh cmd@server subcommand
```

## See also

- [Command reference](command-reference.md) - every command, argument and environment variable
- [Managing keys](keys.md) - key names, options and removal
- [How logins work](how-logins-work.md) - how the words after the host reach your program
