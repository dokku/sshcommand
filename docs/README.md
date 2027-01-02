# Documentation

Complete documentation for sshcommand, a script that creates users and manages their authorized keys so that an SSH login runs a single command.

These docs assume you are comfortable with Linux administration and SSH, but new to restricting keys with forced commands in authorized_keys.

## Getting started

- [Getting started](getting-started.md) - why sshcommand, installation, and your first login

## Reference

- [Command reference](command-reference.md) - all commands, arguments and environment variables

## Guides

- [Managing keys](keys.md) - adding, removing and listing authorized keys
- [How logins work](how-logins-work.md) - the forced command and how arguments reach your program
- [Running as root](running-as-root.md) - the managed user, time limits, locking and home directory rules
- [Upgrading](upgrading.md) - migrating old keys and repairing what earlier versions left
