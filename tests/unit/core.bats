#!/usr/bin/env bats

load test_helper

setup() {
  create_user
  create_test_key "$TEST_KEY_NAME"
}

teardown() {
  if [[ "$(getent passwd "$TEST_USER" | cut -d: -f6)" != "/home/${TEST_USER}" ]]; then
    usermod -d "/home/${TEST_USER}" "$TEST_USER"
  fi
  if [[ -L "/home/${TEST_USER}" ]]; then
    rm -f "/home/${TEST_USER}"
    mv "$REAL_HOME" "/home/${TEST_USER}"
  fi
  delete_user
  delete_test_keys
  rm -rf "$TARGET_DIR" "${TARGET_DIR}.orig" "$TTY_PROBE"
}

TARGET_DIR=/tmp/sshcommand-target
TTY_PROBE=/tmp/sshcommand-tty-probe.sh
REAL_HOME=/tmp/sshcommand-real-home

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
  assert_failure
  assert_line "Unable to write /home/${TEST_USER}/.sshcommand as ${TEST_USER} (see the error above); if it is a permission error, make sure /home/${TEST_USER}/.sshcommand is owned and writable by ${TEST_USER}"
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
