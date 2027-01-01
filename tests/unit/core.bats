#!/usr/bin/env bats

load test_helper

setup() {
  # teardown removes SCRATCH_DIR, so only a directory made by make_scratch_dir in this test may be in it
  SCRATCH_DIR=""
  create_user
  create_test_key "$TEST_KEY_NAME"
}

teardown() {
  local moved_home
  for moved_home in "$SPACE_HOME" "$QUOTE_HOME" "$BACKSLASH_HOME"; do
    if [[ -d "$moved_home" ]]; then
      usermod -m -d "/home/${TEST_USER}" "$TEST_USER"
    fi
  done
  if [[ "$(getent passwd "$TEST_USER" | cut -d: -f6)" != "/home/${TEST_USER}" ]]; then
    usermod -d "/home/${TEST_USER}" "$TEST_USER"
  fi
  if [[ -L "/home/${TEST_USER}" ]]; then
    rm -f "/home/${TEST_USER}"
    mv "$REAL_HOME" "/home/${TEST_USER}"
  fi
  delete_user
  delete_test_keys
  rm -rf "$TARGET_DIR" "${TARGET_DIR}.orig" "$TTY_PROBE" "$LINKED_FILE" "$LINKED_DIR"
  if [[ -n "$SCRATCH_DIR" ]]; then
    rm -rf "$SCRATCH_DIR"
  fi
}

TARGET_DIR=/tmp/sshcommand-target
TTY_PROBE=/tmp/sshcommand-tty-probe.sh
REAL_HOME=/tmp/sshcommand-real-home
SPACE_HOME="/tmp/sshcommand home"
QUOTE_HOME="/tmp/sshcommand'home"
BACKSLASH_HOME='/tmp/sshcommand\thome'
LINKED_FILE=/tmp/sshcommand-linked
LINKED_DIR=/tmp/sshcommand-linked-dir
DEFAULT_ALLOWED_KEYS=no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding

setup_target() {
  rm -rf "$TARGET_DIR" "${TARGET_DIR}.orig"
  mkdir -p "$TARGET_DIR"
  chmod 0700 "$TARGET_DIR"
  cat >"$TARGET_DIR/authorized_keys" <<'EOF'
command="FINGERPRINT=SHA256:targetfingerprint NAME=\"target-gone\" `cat /dev/null` $SSH_ORIGINAL_COMMAND",no-pty ssh-ed25519 AAAAtargetdummy target
target second line
EOF
  echo "target config" >"$TARGET_DIR/config"
  chmod 0600 "$TARGET_DIR/authorized_keys" "$TARGET_DIR/config"
  cp -a "$TARGET_DIR" "${TARGET_DIR}.orig"
}

assert_target_unchanged() {
  local file
  for file in authorized_keys config; do
    cmp "${TARGET_DIR}.orig/$file" "$TARGET_DIR/$file" || flunk "$TARGET_DIR/$file content changed"
    assert_equal "0 600" "$(stat -c '%u %a' "$TARGET_DIR/$file")"
  done
}

link_authorized_keys_to_target() {
  rm -f "/home/${TEST_USER}/.ssh/authorized_keys"
  ln -s "$TARGET_DIR/authorized_keys" "/home/${TEST_USER}/.ssh/authorized_keys"
}

link_ssh_dir_to_target() {
  rm -rf "/home/${TEST_USER}/.ssh"
  ln -s "$TARGET_DIR" "/home/${TEST_USER}/.ssh"
}

authorized_keys_error() {
  echo "Unable to update /home/${TEST_USER}/.ssh/authorized_keys as ${TEST_USER} (see the error above); if it is a permission error, make sure the home directory of ${TEST_USER} (the directory it points at, if it is a symlink), its .ssh directory and .ssh/authorized_keys are owned and writable by ${TEST_USER}"
}

user_home() {
  getent passwd "$TEST_USER" | cut -d: -f6
}

# runs the forced command of the key named $1 the way sshd does, with the shell $2 and SSH_ORIGINAL_COMMAND="echo escaped"; $3 is an optional run status check such as -127
login_with_key() {
  local name="$1" shell="$2" status_check="$3" home line cmd
  home="$(user_home)"
  line="$(grep -F "NAME=\\\"$name\\\" " "$home/.ssh/authorized_keys")"
  cmd="${line#command=\"}"
  cmd="${cmd%\",*}"
  cmd="${cmd//\\\"/\"}"
  # shellcheck disable=SC2016
  run ${status_check:+"$status_check"} bash -c 'cd "$1" && exec runuser -u "$2" -- env -i PATH=/usr/bin:/bin HOME="$1" SSH_ORIGINAL_COMMAND="echo escaped" "$3" -c "$4"' _ "$home" "$TEST_USER" "$shell" "$cmd"
  echo "login $name with $shell: status $status, output: $output"
}

fingerprint_of() {
  ssh-keygen -lf "$1" | awk '{print $2}'
}

# prints an authorized_keys line in the format written by older versions of acl-add
old_template_line() {
  # shellcheck disable=SC2016
  printf 'command="FINGERPRINT=%s NAME=\\"%s\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",%s %s\n' "$(fingerprint_of "$2")" "$1" "$TEST_USER" "$DEFAULT_ALLOWED_KEYS" "$(cat "$2")"
}

# runs fn-user-home for user $1 with getent stubbed to print $2, or to fail when $2 is empty; $3 is an optional command run first
user_home_with_entry() {
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && '"${3:-true}"' && entry="$2" && getent() { [ -n "$entry" ] || return 2; printf "%s\n" "$entry"; } && fn-user-home "$1"' _ "$1" "$2"
  echo "fn-user-home $1 with [$2]: status $status, output: $output"
}

check_authorized_keys_entry() {
  # shellcheck disable=SC2034
  local KEYFILE_NAME="$1"
  local ENTRY_ID="$2"

  run bash -c "sed -n 's/.*\(NAME=\\\\\"${ENTRY_ID}\\\\\"\).*/\1/p' /home/${TEST_USER}/.ssh/authorized_keys"
  echo "entry: $(grep "$ENTRY_ID" "/home/${TEST_USER}/.ssh/authorized_keys")"
  echo "output: $output"
  echo "status: $status"
  assert_output "NAME=\\\"$ENTRY_ID\\\""
}

check_custom_allowed_keys() {
  local ALLOWED_KEYS="$1"

  run bash -c "grep ${ALLOWED_KEYS} /home/${TEST_USER}/.ssh/authorized_keys"
  echo "entry: $(cat "/home/${TEST_USER}/.ssh/authorized_keys")"
  echo "output: $output"
  echo "status: $status"
  assert_success
}

@test "(core) sshcommand create" {
  delete_user

  run bash -c "sshcommand create $TEST_USER ls > /dev/null"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "test -f ~${TEST_USER}/.ssh/authorized_keys"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "grep -F ls ~${TEST_USER}/.sshcommand"
  echo "output: $output"
  echo "status: $status"
  assert_success
}

@test "(core) sshcommand acl-add" {
  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  create_test_key new_key
  run bash -c "cat ${TEST_KEY_DIR}/new_key.pub | sshcommand acl-add $TEST_USER user2"
  echo "output: $output"
  echo "status: $status"
  assert_success

  check_authorized_keys_entry "$TEST_KEY_NAME" user1
  check_authorized_keys_entry new_key user2
}

@test "(core) sshcommand acl-add (as argument)" {
  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success

  create_test_key new_key
  run bash -c "sshcommand acl-add $TEST_USER user2 ${TEST_KEY_DIR}/new_key.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success

  check_authorized_keys_entry "$TEST_KEY_NAME" user1
  check_authorized_keys_entry new_key user2
}

@test "(core) sshcommand acl-add (custom allowed keys)" {
  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | SSHCOMMAND_ALLOWED_KEYS=keys-user1 sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  create_test_key new_key
  run bash -c "cat ${TEST_KEY_DIR}/new_key.pub | sshcommand acl-add $TEST_USER user2"
  echo "output: $output"
  echo "status: $status"
  assert_success

  check_authorized_keys_entry "$TEST_KEY_NAME" user1
  check_authorized_keys_entry new_key user2
  check_custom_allowed_keys keys-user1
  check_custom_allowed_keys no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding
}

@test "(core) sshcommand acl-add (bad key failure)" {
  run bash -c "echo test_key | sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_failure
}

@test "(core) sshcommand acl-add (with identifier space)" {
  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | sshcommand acl-add $TEST_USER 'broken user'"
  echo "output: $output"
  echo "status: $status"
  assert_success

  check_authorized_keys_entry "$TEST_KEY_NAME" 'broken user'
}

@test "(core) sshcommand acl-add (with authorized_keys with options)" {
  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: "$output
  echo "status: "$status
  assert_success

  run bash -c "sshcommand acl-add $TEST_USER user2 /home/${TEST_USER}/.ssh/authorized_keys"
  echo "output: "$output
  echo "status: "$status
  assert_failure
}

@test "(core) sshcommand acl-add (multiple keys)" {
  create_test_key second_key
  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub ${TEST_KEY_DIR}/second_key.pub | sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_failure
}

@test "(core) sshcommand acl-add (duplicate key)" {
  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  check_authorized_keys_entry "$TEST_KEY_NAME" user1

  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | sshcommand acl-add $TEST_USER user2"
  echo "output: $output"
  echo "status: $status"
  assert_failure

  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | SSHCOMMAND_CHECK_DUPLICATE_NAME=false sshcommand acl-add $TEST_USER user2"
  echo "output: $output"
  echo "status: $status"
  assert_failure

  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | SSHCOMMAND_CHECK_DUPLICATE_NAME=false SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false sshcommand acl-add $TEST_USER user2"
  echo "output: $output"
  echo "status: $status"
  assert_success
}

@test "(core) sshcommand acl-remove" {
  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "grep -F \"$(<"${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")\" ~${TEST_USER}/.ssh/authorized_keys | grep user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "sshcommand acl-remove $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "grep -F \"$(<"${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")\" ~${TEST_USER}/.ssh/authorized_keys | grep user1"
  echo "output: $output"
  echo "status: $status"
  assert_failure
}

@test "(core) sshcommand list" {
  run bash -c "cat ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub | SSHCOMMAND_ALLOWED_KEYS=keys-user1 sshcommand acl-add $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  assert_equal \
    "$(ssh-keygen -l -f "/home/${TEST_USER}/.ssh/authorized_keys" | awk '{print $2}') NAME=\"user1\" SSHCOMMAND_ALLOWED_KEYS=\"keys-user1\"" \
    "$(sshcommand list "$TEST_USER")"

  assert_equal \
    "$(jq -cn --arg fingerprint "$(fingerprint_of "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")" --arg key "$(cat "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")" '[{ "fingerprint": $fingerprint, "name": "user1", "SSHCOMMAND_ALLOWED_KEYS": "keys-user1", "public-key": $key }]')" \
    "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"

  run bash -c "sshcommand acl-remove $TEST_USER user1 && sshcommand list"
  echo "output: $output"
  echo "status: $status"
  assert_failure

  cp tests/unit/fixtures/authorized_keys/input_variants "/home/${TEST_USER}/.ssh/authorized_keys"
  run bash -c "sshcommand list $TEST_USER '' json"
  echo "output: $output"
  echo "status: $status"
  assert_equal \
    "$(head -n1 tests/unit/fixtures/authorized_keys/sshcommand_list_expected_json_output)" \
    "$(sshcommand list "$TEST_USER" "" json)"
}

@test "(core) sshcommand list (authorized_keys format variants)" {
  cp tests/unit/fixtures/authorized_keys/input_variants "/home/${TEST_USER}/.ssh/authorized_keys"
  run bash -c "sshcommand list $TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_equal \
    "$(cat tests/unit/fixtures/authorized_keys/sshcommand_list_expected_output)" \
    "$(sshcommand list "$TEST_USER")"
  rm "/home/${TEST_USER}/.ssh/authorized_keys"
}

@test "(core) sshcommand list (json output)" {
  cp tests/unit/fixtures/authorized_keys/input_variants "/home/${TEST_USER}/.ssh/authorized_keys"
  run bash -c "sshcommand list $TEST_USER md5 json"
  echo "output: $output"
  echo "status: $status"

  assert_equal \
    "$(cat tests/unit/fixtures/authorized_keys/sshcommand_list_expected_json_output_md5_filtered)" \
    "$(sshcommand list "$TEST_USER" "md5" json)"
  rm "/home/${TEST_USER}/.ssh/authorized_keys"
}

@test "(core) sshcommand help" {
  run bash -c "sshcommand help | wc -l"
  echo "output: $output"
  echo "status: $status"
  [[ "$output" -ge 7 ]]
}

@test "(core) sshcommand acl-add (authorized_keys symlink)" {
  setup_target
  link_authorized_keys_to_target

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_target_unchanged
}

@test "(core) sshcommand acl-add (.ssh symlink)" {
  setup_target
  link_ssh_dir_to_target

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_target_unchanged
}

@test "(core) sshcommand acl-remove (authorized_keys symlink)" {
  setup_target
  link_authorized_keys_to_target

  run bash -c "sshcommand acl-remove $TEST_USER target-gone"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_target_unchanged
  [[ -L "/home/${TEST_USER}/.ssh/authorized_keys" ]] || flunk "authorized_keys symlink was replaced"
}

@test "(core) sshcommand acl-remove (.ssh symlink)" {
  setup_target
  link_ssh_dir_to_target

  run bash -c "sshcommand acl-remove $TEST_USER target-gone"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_target_unchanged
}

@test "(core) sshcommand acl-remove-by-fingerprint (authorized_keys symlink)" {
  setup_target
  link_authorized_keys_to_target

  run bash -c "sshcommand acl-remove-by-fingerprint $TEST_USER SHA256:targetfingerprint"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_target_unchanged
  [[ -L "/home/${TEST_USER}/.ssh/authorized_keys" ]] || flunk "authorized_keys symlink was replaced"
}

@test "(core) sshcommand acl-remove-by-fingerprint (.ssh symlink)" {
  setup_target
  link_ssh_dir_to_target

  run bash -c "sshcommand acl-remove-by-fingerprint $TEST_USER SHA256:targetfingerprint"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_target_unchanged
}

@test "(core) sshcommand create (.sshcommand symlink)" {
  setup_target
  rm -f "/home/${TEST_USER}/.sshcommand"
  ln -s "$TARGET_DIR/config" "/home/${TEST_USER}/.sshcommand"

  run bash -c "sshcommand create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_success
  [[ -f "/home/${TEST_USER}/.sshcommand" ]] && [[ ! -L "/home/${TEST_USER}/.sshcommand" ]] || flunk ".sshcommand is not a regular file"
  assert_equal "/usr/bin/dokku" "$(cat "/home/${TEST_USER}/.sshcommand")"
  assert_equal "$TEST_USER 644" "$(stat -c '%U %a' "/home/${TEST_USER}/.sshcommand")"
  assert_target_unchanged
}

@test "(core) sshcommand create (.ssh symlink)" {
  setup_target
  link_ssh_dir_to_target

  run bash -c "sshcommand create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_target_unchanged
}

@test "(core) sshcommand acl-add (new authorized_keys is owned by the user)" {
  rm -f "/home/${TEST_USER}/.ssh/authorized_keys"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$TEST_USER" "$(stat -c '%U' "/home/${TEST_USER}/.ssh/authorized_keys")"
  check_authorized_keys_entry "$TEST_KEY_NAME" user1
}

@test "(core) sshcommand create (repairs a root-owned authorized_keys)" {
  chown root "/home/${TEST_USER}/.ssh/authorized_keys"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$TEST_USER" "$(stat -c '%U' "/home/${TEST_USER}/.ssh/authorized_keys")"
}

@test "(core) fn-run-as-user (runs as the user with umask 022 from /)" {
  run bash -c "umask 077 && cd /root && source /usr/local/bin/sshcommand && fn-run-as-user $TEST_USER sh -c 'id -un; umask; pwd'"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' "$TEST_USER" 0022 /)"
}

@test "(core) fn-run-as-user (fails for an unknown user)" {
  run bash -c "source /usr/local/bin/sshcommand && fn-run-as-user sshcommand_missing_user id -un"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "Unable to find the uid of sshcommand_missing_user"
}

@test "(core) fn-run-as-user (falls back to su without runuser)" {
  run bash -c "source /usr/local/bin/sshcommand && fn-find-runuser() { return 1; } && fn-run-as-user-su() { echo \"su:\$*\"; } && fn-run-as-user $TEST_USER id -un"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_output "su:$TEST_USER id -un"
}

@test "(core) fn-run-as-user-su (runs as the user with umask 022 from /)" {
  setup_target

  run bash -c "umask 077 && cd /root && source /usr/local/bin/sshcommand && fn-run-as-user-su $TEST_USER sh -c 'id -un; umask; pwd'"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_output "$(printf '%s\n%s\n%s' "$TEST_USER" 0022 /)"

  run bash -c "source /usr/local/bin/sshcommand && fn-run-as-user-su $TEST_USER printf '%s|' 'a b' c"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_output "a b|c|"

  run bash -c "source /usr/local/bin/sshcommand && fn-run-as-user-su $TEST_USER tee -a $TARGET_DIR/authorized_keys <<<x"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_target_unchanged
}

@test "(core) fn-run-as-user (runs without the caller's terminal)" {
  cat >"$TTY_PROBE" <<'EOF'
source /usr/local/bin/sshcommand
probe='echo "tty_nr=$(cut -d" " -f7 /proc/self/stat)"; for fd in 0 1 2; do if [ -t "$fd" ]; then echo "fd$fd is a tty"; fi; done'
echo "caller_tty_nr=$(cut -d" " -f7 /proc/self/stat)"
fn-run-as-user "$1" sh -c "$probe"
fn-run-as-user-su "$1" sh -c "$probe"
EOF

  run bash -c "script -qec 'bash $TTY_PROBE $TEST_USER' /dev/null | tr -d '\r'"
  echo "output: $output"
  echo "status: $status"
  assert_success
  [[ "${lines[0]}" == caller_tty_nr=* ]] || flunk "missing caller line"
  [[ "${lines[0]}" != "caller_tty_nr=0" ]] || flunk "the probe did not run with a terminal"
  assert_equal "tty_nr=0" "${lines[1]}"
  assert_equal "tty_nr=0" "${lines[2]}"
  assert_equal 3 "${#lines[@]}"
}

@test "(core) sshcommand create (symlinked home directory owned by the user)" {
  setup_target
  mv "/home/${TEST_USER}" "$REAL_HOME"
  ln -s "$REAL_HOME" "/home/${TEST_USER}"
  ln -s "$TARGET_DIR/config" "$REAL_HOME/linked-config"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$TEST_USER $TEST_USER $TEST_USER $TEST_USER" "$(stat -c '%U' "$REAL_HOME" "$REAL_HOME/.ssh" "$REAL_HOME/.ssh/authorized_keys" "$REAL_HOME/.sshcommand" | xargs)"
  assert_target_unchanged

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success
  check_authorized_keys_entry "$TEST_KEY_NAME" user1

  run bash -c "sshcommand acl-remove $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "" "$(cat "$REAL_HOME/.ssh/authorized_keys")"
  assert_target_unchanged
}

@test "(core) sshcommand create (symlinked home directory owned by root)" {
  mv "/home/${TEST_USER}" "$REAL_HOME"
  ln -s "$REAL_HOME" "/home/${TEST_USER}"
  chown -R root "$REAL_HOME"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_equal "0 0 0 0" "$(stat -c '%u' "$REAL_HOME" "$REAL_HOME/.ssh" "$REAL_HOME/.ssh/authorized_keys" "$REAL_HOME/.sshcommand" | xargs)"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_equal "" "$(cat "$REAL_HOME/.ssh/authorized_keys")"
  assert_equal "0 0 0 0" "$(stat -c '%u' "$REAL_HOME" "$REAL_HOME/.ssh" "$REAL_HOME/.ssh/authorized_keys" "$REAL_HOME/.sshcommand" | xargs)"
}

@test "(core) sshcommand create (home with a trailing slash does not follow a symlink)" {
  setup_target
  mv "/home/${TEST_USER}" "$REAL_HOME"
  ln -s "$TARGET_DIR" "/home/${TEST_USER}"
  usermod -d "/home/${TEST_USER}/" "$TEST_USER"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_equal "0 700" "$(stat -c '%u %a' "$TARGET_DIR")"
  assert_target_unchanged
}

@test "(core) fn-run-as-user (closes file descriptors opened by the caller)" {
  setup_target

  run bash -c "source /usr/local/bin/sshcommand && exec 9<$TARGET_DIR/config && fn-run-as-user $TEST_USER sh -c 'cat <&9'"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  [[ "$output" != *"target config"* ]] || flunk "the command read a file descriptor opened by root"

  run bash -c "source /usr/local/bin/sshcommand && exec 9<$TARGET_DIR/config && fn-run-as-user-su $TEST_USER sh -c 'cat <&9'"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  [[ "$output" != *"target config"* ]] || flunk "the command read a file descriptor opened by root"

  run bash -c "source /usr/local/bin/sshcommand && exec 9<$TARGET_DIR/config && fn-run-as-user $TEST_USER sh -c 'echo ok'"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_output "ok"
}

@test "(core) sshcommand acl-add (writable authorized_keys the user does not own)" {
  chown "root:${TEST_USER}" "/home/${TEST_USER}/.ssh/authorized_keys"
  chmod 0660 "/home/${TEST_USER}/.ssh/authorized_keys"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_equal "" "$(cat "/home/${TEST_USER}/.ssh/authorized_keys")"
}

@test "(core) sshcommand acl-add (runs the stored command with its arguments)" {
  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success

  local shell
  for shell in bash sh; do
    printf '%s\n' 'printf %s| fixed' >"/home/${TEST_USER}/.sshcommand"
    login_with_key user1 "$shell"
    assert_success "fixed|echo|escaped|"

    printf 'printf %%s|\nfixed\n  second\n\n' >"/home/${TEST_USER}/.sshcommand"
    login_with_key user1 "$shell"
    assert_success "fixed|second|echo|escaped|"

    printf 'printf %%s| fixed\r\n' >"/home/${TEST_USER}/.sshcommand"
    login_with_key user1 "$shell"
    assert_success $'fixed\r|echo|escaped|'
  done
}

@test "(core) sshcommand acl-add (fails closed when .sshcommand has no command)" {
  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success

  local shell state
  for shell in bash sh; do
    for state in missing empty blank unreadable directory; do
      rm -rf "/home/${TEST_USER}/.sshcommand"
      case "$state" in
        empty) : >"/home/${TEST_USER}/.sshcommand" ;;
        blank) printf '  \n\t\n\n' >"/home/${TEST_USER}/.sshcommand" ;;
        unreadable)
          echo 'printf %s|' >"/home/${TEST_USER}/.sshcommand"
          chmod 000 "/home/${TEST_USER}/.sshcommand"
          ;;
        directory) mkdir "/home/${TEST_USER}/.sshcommand" ;;
      esac
      echo "state: $state"
      login_with_key user1 "$shell"
      assert_exit_status 1
      assert_output ""
    done
  done

  rm -rf "/home/${TEST_USER}/.sshcommand"
  printf '\0\0\n' >"/home/${TEST_USER}/.sshcommand"
  login_with_key user1 sh
  assert_exit_status 1
  assert_output ""
  login_with_key user1 bash
  assert_exit_status 1
  assert_output "bash: line 1: warning: command substitution: ignored null byte in input"
}

@test "(core) sshcommand acl-add (a carriage return in .sshcommand is a program word)" {
  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success

  bats_require_minimum_version 1.5.0
  printf '\r\n' >"/home/${TEST_USER}/.sshcommand"
  login_with_key user1 bash -127
  assert_exit_status 127
  [[ "$output" != *escaped* ]] || flunk "SSH_ORIGINAL_COMMAND ran"
  login_with_key user1 sh -127
  assert_exit_status 127
  [[ "$output" != *escaped* ]] || flunk "SSH_ORIGINAL_COMMAND ran"
}

@test "(core) sshcommand acl-add (home directory with a space)" {
  usermod -m -d "$SPACE_HOME" "$TEST_USER"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success

  printf '%s\n' 'printf %s| fixed' >"$SPACE_HOME/.sshcommand"
  login_with_key user1 bash
  assert_success "fixed|echo|escaped|"
  login_with_key user1 sh
  assert_success "fixed|echo|escaped|"
}

@test "(core) sshcommand acl-add (refuses a home with a quote)" {
  usermod -m -d "$QUOTE_HOME" "$TEST_USER"
  cp "$QUOTE_HOME/.ssh/authorized_keys" "$TEST_KEY_DIR/orig-keys"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "Unable to add a key: the home directory $QUOTE_HOME contains a quote, backslash, backtick or newline"
  cmp "$TEST_KEY_DIR/orig-keys" "$QUOTE_HOME/.ssh/authorized_keys" || flunk "authorized_keys changed"
  rm -f "$TEST_KEY_DIR/orig-keys"
}

@test "(core) sshcommand acl-add (refuses a home with a backslash)" {
  usermod -m -d "$BACKSLASH_HOME" "$TEST_USER"
  cp "$BACKSLASH_HOME/.ssh/authorized_keys" "$TEST_KEY_DIR/orig-keys"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "Unable to add a key: the home directory $BACKSLASH_HOME contains a quote, backslash, backtick or newline"
  cmp "$TEST_KEY_DIR/orig-keys" "$BACKSLASH_HOME/.ssh/authorized_keys" || flunk "authorized_keys changed"
  [[ ! -e $'/tmp/sshcommand\thome' ]] || flunk "a mangled home path was created"
  rm -f "$TEST_KEY_DIR/orig-keys"
}

@test "(core) sshcommand acl-remove (old and new forced commands)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key old_key
  create_test_key new_key
  create_test_key plain_key
  create_test_key keep_key

  old_template_line old-user "${TEST_KEY_DIR}/old_key.pub" >"$authorized_keys"
  run bash -c "sshcommand acl-add $TEST_USER new-user ${TEST_KEY_DIR}/new_key.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success
  cat "${TEST_KEY_DIR}/plain_key.pub" >>"$authorized_keys"
  old_template_line keep-user "${TEST_KEY_DIR}/keep_key.pub" >>"$authorized_keys"

  run bash -c "sshcommand list $TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_output "$(printf '%s NAME="%s" SSHCOMMAND_ALLOWED_KEYS="%s"\n' \
    "$(fingerprint_of "${TEST_KEY_DIR}/old_key.pub")" old-user "$DEFAULT_ALLOWED_KEYS" \
    "$(fingerprint_of "${TEST_KEY_DIR}/new_key.pub")" new-user "$DEFAULT_ALLOWED_KEYS" \
    "$(fingerprint_of "${TEST_KEY_DIR}/keep_key.pub")" keep-user "$DEFAULT_ALLOWED_KEYS")"

  assert_equal \
    "$(jq -cn --arg fingerprint "$(fingerprint_of "${TEST_KEY_DIR}/new_key.pub")" --arg options "$DEFAULT_ALLOWED_KEYS" --arg key "$(cat "${TEST_KEY_DIR}/new_key.pub")" '[{ "fingerprint": $fingerprint, "name": "new-user", "SSHCOMMAND_ALLOWED_KEYS": $options, "public-key": $key }]')" \
    "$(sshcommand list "$TEST_USER" new-user json)"

  run bash -c "sshcommand acl-remove $TEST_USER new-user"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "sshcommand acl-remove-by-fingerprint $TEST_USER $(fingerprint_of "${TEST_KEY_DIR}/old_key.pub")"
  echo "output: $output"
  echo "status: $status"
  assert_success

  {
    cat "${TEST_KEY_DIR}/plain_key.pub"
    old_template_line keep-user "${TEST_KEY_DIR}/keep_key.pub"
  } >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys does not hold exactly the unrelated keys"
}

@test "(core) sshcommand create (replaces .sshcommand by rename)" {
  local inode
  inode="$(stat -c '%i' "/home/${TEST_USER}/.sshcommand")"

  run bash -c "sshcommand create $TEST_USER 'printf %s|'"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "printf %s|" "$(cat "/home/${TEST_USER}/.sshcommand")"
  assert_equal "$TEST_USER" "$(stat -c '%U' "/home/${TEST_USER}/.sshcommand")"
  [[ "$(stat -c '%i' "/home/${TEST_USER}/.sshcommand")" != "$inode" ]] || flunk ".sshcommand was rewritten in place"
  assert_equal "" "$(find "/home/${TEST_USER}" -maxdepth 1 -name '.sshcommand.*')"
}

@test "(core) sshcommand create (keeps the mode of an existing .sshcommand)" {
  chmod 0600 "/home/${TEST_USER}/.sshcommand"

  run bash -c "sshcommand create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "600 /usr/bin/dokku" "$(stat -c '%a' "/home/${TEST_USER}/.sshcommand") $(cat "/home/${TEST_USER}/.sshcommand")"

  rm -f "/home/${TEST_USER}/.sshcommand"
  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "644 ls" "$(stat -c '%a' "/home/${TEST_USER}/.sshcommand") $(cat "/home/${TEST_USER}/.sshcommand")"
}

@test "(core) sshcommand create (failed replacement keeps .sshcommand)" {
  chmod 0555 "/home/${TEST_USER}"

  run bash -c "sshcommand create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "Unable to write /home/${TEST_USER}/.sshcommand as ${TEST_USER} (see the error above); if it is a permission error, make sure ${TEST_USER} has write and search permission on /home/${TEST_USER} (the directory it points at, if it is a symlink), since .sshcommand is replaced by a new file"
  assert_equal "ls" "$(cat "/home/${TEST_USER}/.sshcommand")"
  assert_equal "" "$(find "/home/${TEST_USER}" -maxdepth 1 -name '.sshcommand.*')"
}

@test "(core) sshcommand create (.sshcommand symlink to a writable file)" {
  echo old >"$LINKED_FILE"
  chown "$TEST_USER" "$LINKED_FILE"
  rm -f "/home/${TEST_USER}/.sshcommand"
  ln -s "$LINKED_FILE" "/home/${TEST_USER}/.sshcommand"

  run bash -c "sshcommand create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_success
  [[ -f "/home/${TEST_USER}/.sshcommand" ]] && [[ ! -L "/home/${TEST_USER}/.sshcommand" ]] || flunk ".sshcommand is not a regular file"
  assert_equal "/usr/bin/dokku" "$(cat "/home/${TEST_USER}/.sshcommand")"
  assert_equal "old" "$(cat "$LINKED_FILE")"
}

@test "(core) sshcommand create (.sshcommand is a directory)" {
  local write_error="Unable to write /home/${TEST_USER}/.sshcommand as ${TEST_USER} (see the error above); if it is a permission error, make sure ${TEST_USER} has write and search permission on /home/${TEST_USER} (the directory it points at, if it is a symlink), since .sshcommand is replaced by a new file"
  mkdir "$LINKED_DIR"
  chown "$TEST_USER" "$LINKED_DIR"
  rm -f "/home/${TEST_USER}/.sshcommand"
  ln -s "$LINKED_DIR" "/home/${TEST_USER}/.sshcommand"

  run bash -c "sshcommand create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "/home/${TEST_USER}/.sshcommand is a directory"
  assert_line "$write_error"
  [[ -L "/home/${TEST_USER}/.sshcommand" ]] || flunk "the symlink was replaced"
  assert_equal "" "$(ls -A "$LINKED_DIR")"

  rm -f "/home/${TEST_USER}/.sshcommand"
  mkdir "/home/${TEST_USER}/.sshcommand"
  chown "$TEST_USER" "/home/${TEST_USER}/.sshcommand"
  run bash -c "sshcommand create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "/home/${TEST_USER}/.sshcommand is a directory"
  assert_line "$write_error"
  assert_equal "" "$(ls -A "/home/${TEST_USER}/.sshcommand")"
}

@test "(core) sshcommand create (rejects a blank command)" {
  run bash -c "sshcommand create $TEST_USER '   '"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  [[ "${lines[0]}" == "Usage: sshcommand create"* ]] || flunk "missing usage message"

  run bash -c "sshcommand create $TEST_USER \$'\\t\\n'"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  [[ "${lines[0]}" == "Usage: sshcommand create"* ]] || flunk "missing usage message"
  assert_equal "ls" "$(cat "/home/${TEST_USER}/.sshcommand")"
}

@test "(core) sshcommand create (writes a command that looks like an echo option)" {
  run bash -c "sshcommand create $TEST_USER -n"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "-n" "$(cat "/home/${TEST_USER}/.sshcommand")"
}

@test "(core) fn-user-home (passwd entries)" {
  run bash -c "source /usr/local/bin/sshcommand && fn-user-home $TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_success "/home/${TEST_USER}"

  user_home_with_entry "$TEST_USER" ""
  assert_failure "\"$TEST_USER\" is not a user on this system"

  user_home_with_entry "$TEST_USER" "$(printf '%s:x:1000:1000::/home/a:/bin/sh\n%s:x:1000:1000::/home/b:/bin/sh' "$TEST_USER" "$TEST_USER")"
  assert_failure "\"$TEST_USER\" is not a user on this system"

  user_home_with_entry "$TEST_USER" "$TEST_USER:x:1000:1000::/home/a"
  assert_failure "Unable to read the passwd entry of \"$TEST_USER\""

  user_home_with_entry "$TEST_USER" "$TEST_USER:x:1000:1000::/home/a:/bin/sh:extra"
  assert_failure "Unable to read the passwd entry of \"$TEST_USER\""

  user_home_with_entry 0 "root:x:0:0:root:/root:/bin/bash"
  assert_failure "\"0\" is not a user on this system"

  user_home_with_entry "$TEST_USER" "SSHCOMMAND_USER:x:1000:1000::/home/a:/bin/sh"
  assert_failure "\"$TEST_USER\" is not a user on this system"

  user_home_with_entry "$TEST_USER" "$TEST_USER:x:1000:1000:::/bin/sh"
  assert_failure "The home directory of \"$TEST_USER\" in passwd is not an absolute path: "

  user_home_with_entry "$TEST_USER" "$TEST_USER:x:1000:1000::home/a:/bin/sh"
  assert_failure "The home directory of \"$TEST_USER\" in passwd is not an absolute path: home/a"

  user_home_with_entry "$TEST_USER" "$TEST_USER:x:1000:1000::/tmp/a\\tb:/bin/sh"
  assert_success '/tmp/a\tb'

  user_home_with_entry "$TEST_USER" "$TEST_USER:x:1000:1000::/tmp/a\\tb:/bin/sh" "shopt -s xpg_echo"
  assert_success '/tmp/a\tb'
}

@test "(core) sshcommand acl-add (unknown user)" {
  run bash -c "sshcommand acl-add sshcommand_missing_user user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "\"sshcommand_missing_user\" is not a user on this system"
}

@test "(core) sshcommand create (failed rename keeps .sshcommand)" {
  local inode
  inode="$(stat -c '%i' "/home/${TEST_USER}/.sshcommand")"
  mkdir -p "$LINKED_DIR"
  printf '#!/bin/sh\nexit 1\n' >"$LINKED_DIR/mv"
  chmod 0755 "$LINKED_DIR/mv"

  # fn-run-as-user runs the commands with an mv that always fails, so the temporary file exists when the rename fails
  run bash -c "source /usr/local/bin/sshcommand && fn-run-as-user() { shift; PATH=\"$LINKED_DIR:\$PATH\" \"\$@\"; } && sshcommand-create $TEST_USER /usr/bin/dokku"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "Unable to write /home/${TEST_USER}/.sshcommand as ${TEST_USER} (see the error above); if it is a permission error, make sure ${TEST_USER} has write and search permission on /home/${TEST_USER} (the directory it points at, if it is a symlink), since .sshcommand is replaced by a new file"
  assert_equal "ls" "$(cat "/home/${TEST_USER}/.sshcommand")"
  assert_equal "$inode" "$(stat -c '%i' "/home/${TEST_USER}/.sshcommand")"
  assert_equal "" "$(find "/home/${TEST_USER}" -maxdepth 1 -name '.sshcommand.*')"
}

@test "(core) sshcommand acl-add (fails closed for a blank .sshcommand with zsh as the login shell)" {
  if ! command -v zsh >/dev/null; then
    skip "zsh is not installed"
  fi
  usermod -s "$(command -v zsh)" "$TEST_USER"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success

  printf '  \n\t\n\n' >"/home/${TEST_USER}/.sshcommand"
  login_with_key user1 "$(getent passwd "$TEST_USER" | cut -d: -f7)"
  assert_exit_status 1
  assert_output ""
}

# creates an empty directory owned by the test user in SCRATCH_DIR, removed by teardown
make_scratch_dir() {
  SCRATCH_DIR="$(mktemp -d /tmp/sshcommand-scratch.XXXXXX)"
  chown "$TEST_USER" "$SCRATCH_DIR"
}

# creates the test key $2 and adds it under the name $1 with acl-add
add_named_key() {
  create_test_key "$2"
  run sshcommand acl-add "$TEST_USER" "$1" "${TEST_KEY_DIR}/$2.pub"
  echo "acl-add $1: status $status, output: $output"
  assert_success
}

# prints the authorized_keys line that holds the public key of the test key $1
authorized_keys_line() {
  grep -F "$(cat "${TEST_KEY_DIR}/$1.pub")" "/home/${TEST_USER}/.ssh/authorized_keys"
}

@test "(core) sshcommand acl-remove (names with regex characters are literal)" {
  add_named_key 'user[1]' key_user_bracket
  add_named_key user1 key_user1
  add_named_key 'deploy*' key_deploy_star
  add_named_key deplo key_deplo
  add_named_key a.b key_a_dot_b
  add_named_key axb key_axb
  {
    authorized_keys_line key_user1
    authorized_keys_line key_deplo
    authorized_keys_line key_axb
  } >"$TEST_KEY_DIR/expected_keys"

  local name
  for name in 'user[1]' 'deploy*' a.b; do
    run sshcommand acl-remove "$TEST_USER" "$name"
    echo "acl-remove $name: status $status, output: $output"
    assert_success ""
  done
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys does not hold exactly user1, deplo and axb"
}

@test "(core) sshcommand acl-remove (stored names with sed characters)" {
  local names=('.*' 'user[' 'a/b' 'a\b' '^x$' '&' $'bad\xffbyte') name index=0
  for name in "${names[@]}"; do
    add_named_key "$name" "key_$index"
    index=$((index + 1))
  done
  add_named_key keep key_keep
  authorized_keys_line key_keep >"$TEST_KEY_DIR/expected_keys"

  for name in "${names[@]}"; do
    run sshcommand acl-remove "$TEST_USER" "$name"
    echo "acl-remove $name: status $status, output: $output"
    assert_success ""
  done
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys does not hold exactly the keep key"
}

@test "(core) sshcommand acl-remove (absent names and sed commands remove nothing)" {
  add_named_key alice key_alice
  add_named_key bob key_bob
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"
  make_scratch_dir

  local name
  for name in '.*' 'user[' "trailing\\" $'alice\nbob' "x/d;e touch $SCRATCH_DIR/ran;#" "x/d;w $SCRATCH_DIR/written"; do
    run sshcommand acl-remove "$TEST_USER" "$name"
    echo "acl-remove $name: status $status, output: $output"
    assert_success ""
    cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "acl-remove $name changed authorized_keys"
    # sed e would create $SCRATCH_DIR/ran, and sed w a file whose name starts with $SCRATCH_DIR/written
    [[ -z "$(find "$SCRATCH_DIR" -mindepth 1)" ]] || flunk "acl-remove $name ran a command or wrote a file"
  done
}

@test "(core) sshcommand acl-remove (only the acl-add position matches)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_comment
  create_test_key key_options
  create_test_key key_other
  add_named_key target key_target
  add_named_key target2 key_target2
  cp "$authorized_keys" "$TEST_KEY_DIR/added_keys"

  # the lines that hold the name elsewhere are written after the acl-add calls, so only acl-remove sees them
  # shellcheck disable=SC2016
  {
    printf '%s NAME=\\"target\\" \n' "$(cat "${TEST_KEY_DIR}/key_comment.pub")"
    printf 'no-pty,command="FINGERPRINT=%s NAME=\\"target\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" %s\n' "$(fingerprint_of "${TEST_KEY_DIR}/key_options.pub")" "$(cat "${TEST_KEY_DIR}/key_options.pub")"
    cat "$TEST_KEY_DIR/added_keys"
  } >"$authorized_keys"
  {
    printf '%s\r\n' "$(old_template_line other "${TEST_KEY_DIR}/key_other.pub")"
    printf '# a last line without a final newline'
  } >>"$authorized_keys"
  grep -vF "$(authorized_keys_line key_target)" "$authorized_keys" >"$TEST_KEY_DIR/expected_keys" || true
  truncate -s -1 "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-remove "$TEST_USER" target
  echo "output: $output"
  echo "status: $status"
  assert_success ""
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys does not hold exactly the lines other than the target key"
}

@test "(core) sshcommand acl-add (duplicate check ignores regex matches)" {
  add_named_key user1 key_user1
  add_named_key 'user[1]' key_user_bracket
  [[ -n "$(authorized_keys_line key_user_bracket)" ]] || flunk "the user[1] key was not added"
}

@test "(core) sshcommand acl-add (duplicate check finds a literal duplicate)" {
  add_named_key 'user[1]' key_first
  create_test_key key_second

  run sshcommand acl-add "$TEST_USER" 'user[1]' "${TEST_KEY_DIR}/key_second.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "Duplicate ssh key name"
  assert_equal 1 "$(wc -l <"/home/${TEST_USER}/.ssh/authorized_keys")"
}

@test "(core) sshcommand acl-add (duplicate check error stops acl-add)" {
  mkdir -p "$LINKED_DIR"
  printf '#!/bin/sh\necho "grep: simulated error" >&2\nexit 2\n' >"$LINKED_DIR/grep"
  chmod 0755 "$LINKED_DIR/grep"

  # fn-run-as-user runs the commands with a grep that always fails with status 2
  run bash -c "source /usr/local/bin/sshcommand && fn-run-as-user() { shift; PATH=\"$LINKED_DIR:\$PATH\" \"\$@\"; } && sshcommand-acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "grep: simulated error"
  assert_line "$(authorized_keys_error)"
  assert_equal "" "$(cat "/home/${TEST_USER}/.ssh/authorized_keys")"
}

@test "(core) sshcommand acl-add (failed user switch in the duplicate check stops acl-add)" {
  add_named_key user1 key_first
  create_test_key key_second
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"
  make_scratch_dir

  # the first fn-run-as-user call, the duplicate check, fails with status 1 the way a failed runuser or su does; later calls run normally
  run bash -c "source /usr/local/bin/sshcommand && eval \"real-run-as-user() \$(declare -f fn-run-as-user | tail -n +2)\" && fn-run-as-user() { if [[ ! -e \"$SCRATCH_DIR/switched\" ]]; then touch \"$SCRATCH_DIR/switched\"; return 1; fi; real-run-as-user \"\$@\"; } && sshcommand-acl-add $TEST_USER user1 ${TEST_KEY_DIR}/key_second.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "$(authorized_keys_error)"
  [[ -e "$SCRATCH_DIR/switched" ]] || flunk "the failing fn-run-as-user was not called"
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-add (failed user switch in the duplicate fingerprint check stops acl-add)" {
  add_named_key user1 key_first
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"
  make_scratch_dir

  # the fixed-string fingerprint check (fn-run-as-user USER /bin/sh -c SCRIPT sh FILE fixed FINGERPRINT) fails once with status 1 the way a failed runuser or su does; other calls run normally
  run bash -c "source /usr/local/bin/sshcommand && eval \"real-run-as-user() \$(declare -f fn-run-as-user | tail -n +2)\" && fn-run-as-user() { if [[ \"\$7\" == fixed ]] && [[ \"\$8\" == \"$(fingerprint_of "${TEST_KEY_DIR}/key_first.pub")\" ]] && [[ ! -e \"$SCRATCH_DIR/failed\" ]]; then touch \"$SCRATCH_DIR/failed\"; return 1; fi; real-run-as-user \"\$@\"; } && sshcommand-acl-add $TEST_USER user2 ${TEST_KEY_DIR}/key_first.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "$(authorized_keys_error)"
  [[ -e "$SCRATCH_DIR/failed" ]] || flunk "the fingerprint check was not the call that failed"
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand list (name filter is literal)" {
  add_named_key 'user[1]' key_user_bracket
  add_named_key user1 key_user1
  add_named_key user key_user

  run sshcommand list "$TEST_USER" 'user[1]'
  echo "output: $output"
  echo "status: $status"
  assert_success "$(fingerprint_of "${TEST_KEY_DIR}/key_user_bracket.pub") NAME=\"user[1]\" SSHCOMMAND_ALLOWED_KEYS=\"$DEFAULT_ALLOWED_KEYS\""

  run sshcommand list "$TEST_USER" user
  echo "output: $output"
  echo "status: $status"
  assert_success "$(fingerprint_of "${TEST_KEY_DIR}/key_user.pub") NAME=\"user\" SSHCOMMAND_ALLOWED_KEYS=\"$DEFAULT_ALLOWED_KEYS\""

  run sshcommand list "$TEST_USER" '.*'
  echo "output: $output"
  echo "status: $status"
  assert_failure ""

  assert_equal 'user[1]' "$(sshcommand list "$TEST_USER" 'user[1]' json | jq -r '.[].name')"

  # a stored name that starts with the filtered name followed by a quote is a different key
  create_test_key key_quoted
  old_template_line 'a\" b' "${TEST_KEY_DIR}/key_quoted.pub" >>"/home/${TEST_USER}/.ssh/authorized_keys"
  run sshcommand list "$TEST_USER" "a\\"
  echo "output: $output"
  echo "status: $status"
  assert_failure ""
}

@test "(core) sshcommand list (name filter shows unquoted names)" {
  # baseline: passes before and after the literal name filter
  cp tests/unit/fixtures/authorized_keys/input_variants "/home/${TEST_USER}/.ssh/authorized_keys"
  run sshcommand list "$TEST_USER" without-quotes
  echo "output: $output"
  echo "status: $status"
  assert_success "$(grep -F 'NAME="without-quotes"' tests/unit/fixtures/authorized_keys/sshcommand_list_expected_output)"
}

# prints an authorized_keys line in the format acl-add wrote before 0.2.0, with the name unquoted; $3 replaces the default options
legacy_template_line() {
  # shellcheck disable=SC2016
  printf 'command="FINGERPRINT=%s NAME=%s `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",%s %s\n' "$(fingerprint_of "$2")" "$1" "$TEST_USER" "${3:-$DEFAULT_ALLOWED_KEYS}" "$(cat "$2")"
}

# creates the test key key_$1 and saves a legacy line for it under the name $2 in $TEST_KEY_DIR/line_$1; $3 replaces the default options
save_legacy_line() {
  create_test_key "key_$1"
  legacy_template_line "$2" "${TEST_KEY_DIR}/key_$1.pub" "$3" >"$TEST_KEY_DIR/line_$1"
}

# prints the lines saved in $TEST_KEY_DIR/line_<id> for each id, in order
saved_lines() {
  local id
  for id in "$@"; do
    cat "$TEST_KEY_DIR/line_$id"
  done
}

# runs acl-remove for the name $1 and checks that authorized_keys then holds exactly the saved lines of the remaining ids
remove_and_expect() {
  local name="$1"
  shift
  run sshcommand acl-remove "$TEST_USER" "$name"
  echo "acl-remove $name: status $status, output: $output"
  assert_success ""
  saved_lines "$@" >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "after acl-remove $name, authorized_keys does not hold exactly: $*"
}

@test "(core) sshcommand acl-remove (legacy unquoted names)" {
  add_named_key deploy key_modern
  add_named_key keep key_keep
  authorized_keys_line key_modern >"$TEST_KEY_DIR/line_modern"
  authorized_keys_line key_keep >"$TEST_KEY_DIR/line_keep"
  save_legacy_line legacy deploy
  save_legacy_line blue deploy-blue
  save_legacy_line space 'deploy blue'
  # shellcheck disable=SC2016
  save_legacy_line ticks 'deploy `x` y'
  # shellcheck disable=SC2016
  save_legacy_line cat 'deploy `cat /a/.sshcommand` y'
  save_legacy_line bracket 'user[1]'
  save_legacy_line user1 user1
  save_legacy_line slash a/b
  # lines of the name deploy that are not exactly as acl-add wrote them: another option first, options reordered and one removed, an option added
  save_legacy_line first deploy
  sed -i 's/^/no-pty,/' "$TEST_KEY_DIR/line_first"
  save_legacy_line reordered deploy no-user-rc,no-agent-forwarding,no-X11-forwarding
  save_legacy_line extra deploy "$DEFAULT_ALLOWED_KEYS,no-pty"
  saved_lines modern keep legacy blue space ticks cat bracket user1 slash first reordered extra >"/home/${TEST_USER}/.ssh/authorized_keys"

  remove_and_expect deploy keep blue space ticks cat bracket user1 slash first reordered extra
  remove_and_expect 'user[1]' keep blue space ticks cat user1 slash first reordered extra
  remove_and_expect a/b keep blue space ticks cat user1 first reordered extra
  remove_and_expect 'deploy blue' keep blue ticks cat user1 first reordered extra
  # shellcheck disable=SC2016
  remove_and_expect 'deploy `x` y' keep blue cat user1 first reordered extra
  # shellcheck disable=SC2016
  remove_and_expect 'deploy `cat /a/.sshcommand` y' keep blue user1 first reordered extra
}

@test "(core) sshcommand acl-remove (input_variants without-quotes line)" {
  cp tests/unit/fixtures/authorized_keys/input_variants "/home/${TEST_USER}/.ssh/authorized_keys"
  sed 3d tests/unit/fixtures/authorized_keys/input_variants >"$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-remove "$TEST_USER" without-quotes
  echo "output: $output"
  echo "status: $status"
  assert_success ""
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys does not hold exactly the other fixture lines"

  run sshcommand list "$TEST_USER" without-quotes
  echo "output: $output"
  echo "status: $status"
  assert_failure ""
}

# checks that authorized_keys holds exactly the lines of the file $1 followed by one line adding the test key $3 under the name $2
assert_appended_key() {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" prefix_lines last_line
  prefix_lines="$(wc -l <"$1")"
  assert_equal "$((prefix_lines + 1))" "$(wc -l <"$authorized_keys")"
  head -n "$prefix_lines" "$authorized_keys" | cmp "$1" - || flunk "the lines before the added key changed"
  last_line="$(tail -n 1 "$authorized_keys")"
  [[ "$last_line" == "command=\"FINGERPRINT=$(fingerprint_of "${TEST_KEY_DIR}/$3.pub") NAME=\\\"$2\\\" "* ]] || flunk "the added line does not start with the fingerprint and quoted name: $last_line"
  [[ "$last_line" == *" $(cat "${TEST_KEY_DIR}/$3.pub")" ]] || flunk "the added line does not end with the public key of $3: $last_line"
}

@test "(core) sshcommand acl-add (duplicate check sees legacy unquoted names)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_a
  create_test_key key_b
  save_legacy_line blue deploy-blue
  save_legacy_line space 'deploy blue'
  # shellcheck disable=SC2016
  save_legacy_line ticks 'deploy `x` y'
  save_legacy_line reordered deploy no-user-rc,no-agent-forwarding,no-X11-forwarding
  save_legacy_line extra deploy "$DEFAULT_ALLOWED_KEYS,no-pty"
  save_legacy_line legacy deploy

  # no legacy line of another name, or of this name with changed options, blocks the name
  saved_lines blue space ticks reordered extra >"$TEST_KEY_DIR/legacy_keys"
  cp "$TEST_KEY_DIR/legacy_keys" "$authorized_keys"
  run sshcommand acl-add "$TEST_USER" deploy "${TEST_KEY_DIR}/key_a.pub"
  echo "acl-add deploy without a legacy deploy line: status $status, output: $output"
  assert_success "$(fingerprint_of "${TEST_KEY_DIR}/key_a.pub")"
  assert_appended_key "$TEST_KEY_DIR/legacy_keys" deploy key_a

  saved_lines blue space ticks reordered extra legacy >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run sshcommand acl-add "$TEST_USER" deploy "${TEST_KEY_DIR}/key_b.pub"
  echo "acl-add deploy with a legacy deploy line: status $status, output: $output"
  assert_failure "Duplicate ssh key name"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "the refused acl-add changed authorized_keys"

  run bash -c "SSHCOMMAND_CHECK_DUPLICATE_NAME=false sshcommand acl-add $TEST_USER deploy ${TEST_KEY_DIR}/key_b.pub"
  echo "acl-add deploy without the duplicate name check: status $status, output: $output"
  assert_success "$(fingerprint_of "${TEST_KEY_DIR}/key_b.pub")"
  assert_appended_key "$TEST_KEY_DIR/expected_keys" deploy key_b
}

@test "(core) sshcommand acl-remove (a name starting with a quote does not match through the legacy form)" {
  # baseline: passes before and after the legacy form, which is never built for a name starting with \"
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_foo
  create_test_key key_other
  old_template_line foo "${TEST_KEY_DIR}/key_foo.pub" >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-remove "$TEST_USER" '\"foo\"'
  echo "output: $output"
  echo "status: $status"
  assert_success ""
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "acl-remove \\\"foo\\\" changed authorized_keys"

  run sshcommand acl-add "$TEST_USER" '\"foo\"' "${TEST_KEY_DIR}/key_other.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success "$(fingerprint_of "${TEST_KEY_DIR}/key_other.pub")"
}
