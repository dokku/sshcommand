#!/usr/bin/env bats

load test_helper

setup() {
  # teardown removes SCRATCH_DIR, so only a directory made by make_scratch_dir in this test may be in it
  SCRATCH_DIR=""
  # append_shadow_lines sets these; teardown restores only the backup this test made
  SHADOW_BACKUP_DIR=""
  SHADOW_BACKUP=""
  # a test that starts sshcommand in the background sets these; teardown ends its processes and removes the directory
  BACKGROUND_PID=""
  ROOT_CWD=""
  # prepare_shim sets these; teardown removes each shim it made way for and puts back the program it moved aside
  INSTALLED_SHIMS=()
  SHIM_BACKUP_DIR=""
  # record_zombies sets this; nothing_left_behind does not count the zombies in it
  ZOMBIES_BEFORE=""
  # a test that starts more sshcommand commands in the background, each in a session of its own, adds their pids; teardown ends their process groups
  EXTRA_PIDS=()
  # move_flock_aside sets this to the directory holding flock; teardown puts it back
  FLOCK_BACKUP_DIR=""
  # make_root_base sets this to a directory only root can change; teardown removes it
  ROOT_BASE=""
  # the test with a home of / sets this to the owner of / before create runs; teardown gives / back and removes what create made there
  SLASH_OWNER=""
  # a test that makes a privilege separation directory of sshd adds it here; teardown removes it
  MADE_DIRS=()
  create_user
  create_test_key "$TEST_KEY_NAME"
}

teardown() {
  local moved_home
  local extra_pid
  for extra_pid in "${EXTRA_PIDS[@]}"; do
    kill -KILL -- "-$extra_pid" 2>/dev/null || true
    wait "$extra_pid" 2>/dev/null || true
  done
  if [[ -n "$BACKGROUND_PID" ]]; then
    kill_background_processes
  fi
  if [[ -n "$FLOCK_BACKUP_DIR" ]]; then
    mv -T -- "$FLOCK_BACKUP_DIR/flock" /usr/bin/flock
    rm -rf "$FLOCK_BACKUP_DIR"
  fi
  # the lock directory is made again by the next command that needs it
  rm -rf /run/sshcommand
  local program
  for program in "${INSTALLED_SHIMS[@]}"; do
    rm -f "/usr/local/bin/$program"
    if [[ -e "$SHIM_BACKUP_DIR/$program" ]] || [[ -L "$SHIM_BACKUP_DIR/$program" ]]; then
      mv -T -- "$SHIM_BACKUP_DIR/$program" "/usr/local/bin/$program"
    fi
  done
  if [[ -n "$SHIM_BACKUP_DIR" ]]; then
    rm -rf "$SHIM_BACKUP_DIR"
  fi
  if [[ -n "$ROOT_CWD" ]]; then
    rm -rf "$ROOT_CWD"
  fi
  if [[ -n "$SHADOW_BACKUP" ]]; then
    cat "$SHADOW_BACKUP" >/etc/shadow
  fi
  if [[ -n "$SHADOW_BACKUP_DIR" ]]; then
    rm -rf "$SHADOW_BACKUP_DIR"
  fi
  for moved_home in "$SPACE_HOME" "$QUOTE_HOME" "$BACKSLASH_HOME" "$PUNCT_HOME"; do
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
  # userdel keeps a home the user does not own, and create no longer gives its contents to the next test's user
  if [[ -d "/home/${TEST_USER}" ]]; then
    chown -R "$TEST_USER" "/home/${TEST_USER}"
  fi
  delete_user
  delete_test_keys
  rm -rf "$TARGET_DIR" "${TARGET_DIR}.orig" "$TTY_PROBE" "$LINKED_FILE" "$LINKED_DIR" "$TMP_HOME"
  if [[ -n "$SCRATCH_DIR" ]]; then
    rm -rf "$SCRATCH_DIR"
  fi
  if [[ -n "$ROOT_BASE" ]]; then
    rm -rf "$ROOT_BASE"
  fi
  if [[ -n "$SLASH_OWNER" ]]; then
    restore_slash
  fi
  local made_dir
  for made_dir in "${MADE_DIRS[@]}"; do
    rm -rf "$made_dir"
  done
}

# ends the process group of BACKGROUND_PID and every process of the test user, which fn-run-detached starts in a session of its own, and removes a FIFO left at authorized_keys, so delete_user finds the user idle
kill_background_processes() {
  local dir uid
  kill -KILL -- "-$BACKGROUND_PID" 2>/dev/null || true
  uid="$(id -u "$TEST_USER")" || return 0
  for dir in /proc/[0-9]*; do
    if [[ "$(stat -c %u "$dir" 2>/dev/null)" == "$uid" ]]; then
      kill -KILL "${dir#/proc/}" 2>/dev/null || true
    fi
  done
  wait "$BACKGROUND_PID" 2>/dev/null || true
  if [[ -p "/home/${TEST_USER}/.ssh/authorized_keys" ]]; then
    rm -f "/home/${TEST_USER}/.ssh/authorized_keys"
  fi
}

TARGET_DIR=/tmp/sshcommand-target
TTY_PROBE=/tmp/sshcommand-tty-probe.sh
REAL_HOME=/tmp/sshcommand-real-home
SPACE_HOME="/home/sshcommand home"
QUOTE_HOME="/home/sshcommand'home"
BACKSLASH_HOME='/home/sshcommand\thome'
PUNCT_HOME='/home/sshcommand home;&(x)*$y'
LINKED_FILE=/tmp/sshcommand-linked
LINKED_DIR=/tmp/sshcommand-linked-dir
TMP_HOME=/tmp/sshcommand-tmp-home
DEFAULT_ALLOWED_KEYS=no-agent-forwarding,no-user-rc,no-X11-forwarding,no-port-forwarding

setup_target() {
  rm -rf "$TARGET_DIR" "${TARGET_DIR}.orig"
  mkdir -p "$TARGET_DIR"
  chmod 0700 "$TARGET_DIR"
  cat >"$TARGET_DIR/authorized_keys" <<'EOF'
command="FINGERPRINT=SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA NAME=\"target-gone\" `cat /dev/null` $SSH_ORIGINAL_COMMAND",no-pty ssh-ed25519 AAAAtargetdummy target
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

# prints the error create shows for the path $1 it refuses, which must be $2, with STAMP in place of the timestamp of the backup name
move_aside_error() {
  echo "Unable to use $1 for ${TEST_USER}: it must be $2 (a symlink to one is followed), and create does not change the owner of anything in the home. As root, move it aside with: mv -n -T -- $(printf '%q' "$1") $(printf '%q' "$1.old.STAMP") (if that name exists, pick another); then run create again, which makes a new one as ${TEST_USER}, inspect the old one and add the keys you still trust with: sshcommand acl-add $(printf '%q' "$TEST_USER") <NAME> <KEY_FILE>"
}

ssh_dir_error() {
  move_aside_error "${1:-/home/${TEST_USER}}/.ssh" "a directory that ${TEST_USER} owns and can write and search"
}

authorized_keys_owner_error() {
  move_aside_error "${1:-/home/${TEST_USER}}/.ssh/authorized_keys" "a regular file that ${TEST_USER} owns"
}

# asserts that a line of $output is the move-aside error $1, with the 14-digit timestamp of its backup name in place of STAMP
assert_move_aside_line() {
  local line
  for line in "${lines[@]}"; do
    [[ "$(sed -E 's/\.old\.[0-9]{14}( |$)/.old.STAMP\1/g' <<<"$line")" == "$1" ]] && return 0
  done
  flunk "expected line \`$1'"
}

# prints the move-aside command in the last line of $output
move_aside_command() {
  local command="${lines[${#lines[@]} - 1]}"
  [[ "$command" == *"move it aside with: "* ]] || flunk "no move-aside command in: $command"
  command="${command#*move it aside with: }"
  printf '%s\n' "${command%% (if that name exists*}"
}

# runs, as root, the move-aside command printed in the last line of $output
run_move_aside_command() {
  local command
  command="$(move_aside_command)" || return 1
  echo "running: $command"
  eval "$command"
}

dotdot_home_error() {
  echo "The home directory of \"${TEST_USER}\" in passwd contains a .. component: $1; set it to the directory it resolves to with usermod -d"
}

user_home() {
  getent passwd "$TEST_USER" | cut -d: -f6
}

# runs the forced command of the key named $1 the way sshd does, from the home directory with the shell $2 and SSH_ORIGINAL_COMMAND set to $4, by default "echo escaped"; $3 is an optional run status check such as -127
login_with_key() {
  local name="$1" shell="$2" status_check="$3" ssh_command="${4-echo escaped}" home line cmd
  home="$(user_home)"
  line="$(grep -F "NAME=\\\"$name\\\" " "$home/.ssh/authorized_keys")"
  cmd="${line#command=\"}"
  cmd="${cmd%\",*}"
  cmd="${cmd//\\\"/\"}"
  # shellcheck disable=SC2016
  run ${status_check:+"$status_check"} bash -c 'cd "$1" && exec runuser -u "$2" -- env -i PATH=/usr/bin:/bin HOME="$1" SSH_ORIGINAL_COMMAND="$5" "$3" -c "$4"' _ "$home" "$TEST_USER" "$shell" "$cmd" "$ssh_command"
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

  run bash -c "sshcommand acl-remove-by-fingerprint $TEST_USER SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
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

  run bash -c "sshcommand acl-remove-by-fingerprint $TEST_USER SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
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
  assert_move_aside_line "$(ssh_dir_error)"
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

@test "(core) sshcommand create (refuses a root-owned authorized_keys)" {
  chown root "/home/${TEST_USER}/.ssh/authorized_keys"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_move_aside_line "$(authorized_keys_owner_error)"
  assert_equal "0" "$(stat -c '%u' "/home/${TEST_USER}/.ssh/authorized_keys")"

  chown -h "$TEST_USER" "/home/${TEST_USER}/.ssh/authorized_keys"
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
  # usermod removes one trailing slash, so two leave one in passwd
  usermod -d "/home/${TEST_USER}//" "$TEST_USER"
  assert_equal "/home/${TEST_USER}/" "$(user_home)"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
  assert_equal "0 700" "$(stat -c '%u %a' "$TARGET_DIR")"
  assert_target_unchanged
}

@test "(core) sshcommand create (home ending in /. does not follow a symlink)" {
  local home
  setup_target
  mv "/home/${TEST_USER}" "$REAL_HOME"
  ln -s "$TARGET_DIR" "/home/${TEST_USER}"

  for home in "/home/${TEST_USER}/." "/home/${TEST_USER}/.//" "/home/${TEST_USER}//./."; do
    usermod -d "$home" "$TEST_USER"
    echo "passwd home: $(user_home)"
    [[ "$(user_home)" == */. ]] || [[ "$(user_home)" == */./ ]] || flunk "usermod stored $(user_home)"

    run bash -c "sshcommand create $TEST_USER ls"
    echo "output: $output"
    echo "status: $status"
    assert_failure
    assert_line "$(authorized_keys_error)"
    assert_equal "0 700" "$(stat -c '%u %a' "$TARGET_DIR")"
    assert_target_unchanged
  done
}

@test "(core) sshcommand create (refuses a home with a .. component)" {
  setup_target
  mkdir "$TARGET_DIR/sub"
  create_test_key other_key
  sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  sshcommand acl-add "$TEST_USER" user2 "${TEST_KEY_DIR}/other_key.pub"
  # the home resolves through .. to the home directory itself, so list and the removals reach the same file
  usermod -d "/home/${TEST_USER}/.ssh/.." "$TEST_USER"
  assert_equal "/home/${TEST_USER}/.ssh/.." "$(user_home)"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure "$(dotdot_home_error "/home/${TEST_USER}/.ssh/..")"

  run bash -c "sshcommand acl-add $TEST_USER user3 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "$(dotdot_home_error "/home/${TEST_USER}/.ssh/..")"

  run bash -c "sshcommand list $TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal 2 "${#lines[@]}"

  run bash -c "sshcommand acl-remove $TEST_USER user1"
  echo "output: $output"
  echo "status: $status"
  assert_success

  run bash -c "sshcommand acl-remove-by-fingerprint $TEST_USER $(fingerprint_of "${TEST_KEY_DIR}/other_key.pub")"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "" "$(cat "/home/${TEST_USER}/.ssh/authorized_keys")"

  usermod -d "$TARGET_DIR/sub/.." "$TEST_USER"
  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure "$(dotdot_home_error "$TARGET_DIR/sub/..")"
  assert_equal "0 0" "$(stat -c '%u' "$TARGET_DIR" "$TARGET_DIR/sub" | xargs)"
  assert_target_unchanged
}

@test "(core) sshcommand create (leaves files in the home it does not create alone)" {
  install -o root -g root -m 0666 /dev/null "$LINKED_FILE"
  echo "root data" >"$LINKED_FILE"
  runuser -u "$TEST_USER" -- ln "$LINKED_FILE" "/home/${TEST_USER}/linked"
  mkdir "/home/${TEST_USER}/rootdir"
  touch "/home/${TEST_USER}/rootdir/file"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "0 0 0" "$(stat -c '%u' "$LINKED_FILE" "/home/${TEST_USER}/rootdir" "/home/${TEST_USER}/rootdir/file" | xargs)"
  assert_equal "root data" "$(cat "$LINKED_FILE")"
}

@test "(core) sshcommand create (replaces a .sshcommand hard-linked to a root-owned file)" {
  install -o root -g root -m 0666 /dev/null "$LINKED_FILE"
  echo "root data" >"$LINKED_FILE"
  rm -f "/home/${TEST_USER}/.sshcommand"
  runuser -u "$TEST_USER" -- ln "$LINKED_FILE" "/home/${TEST_USER}/.sshcommand"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$TEST_USER 1" "$(stat -c '%U %h' "/home/${TEST_USER}/.sshcommand")"
  assert_equal "ls" "$(cat "/home/${TEST_USER}/.sshcommand")"
  assert_equal "0 1" "$(stat -c '%u %h' "$LINKED_FILE")"
  assert_equal "root data" "$(cat "$LINKED_FILE")"
}

@test "(core) sshcommand create (gives the home directory to the user)" {
  # baseline: main does this too
  chown root "/home/${TEST_USER}"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$TEST_USER" "$(stat -c '%U' "/home/${TEST_USER}")"

  rm -rf "/home/${TEST_USER}"
  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$TEST_USER $TEST_USER $TEST_USER" "$(stat -c '%U' "/home/${TEST_USER}" "/home/${TEST_USER}/.ssh/authorized_keys" "/home/${TEST_USER}/.sshcommand" | xargs)"
}

@test "(core) sshcommand create (refuses a root-owned .ssh the user can read)" {
  local mode
  chown root "/home/${TEST_USER}/.ssh"

  # also when the user can write it
  for mode in 0755 0777; do
    chmod "$mode" "/home/${TEST_USER}/.ssh"
    run bash -c "sshcommand create $TEST_USER ls"
    echo "mode $mode output: $output"
    echo "status: $status"
    assert_failure
    assert_move_aside_line "$(ssh_dir_error)"
    assert_equal "0" "$(stat -c '%u' "/home/${TEST_USER}/.ssh")"
  done

  chown -h "$TEST_USER" "/home/${TEST_USER}/.ssh"
  # a .ssh the user owns but cannot write, or cannot search, is refused too
  for mode in 0500 0600; do
    chmod "$mode" "/home/${TEST_USER}/.ssh"
    run bash -c "sshcommand create $TEST_USER ls"
    echo "mode $mode output: $output"
    echo "status: $status"
    assert_failure
    assert_move_aside_line "$(ssh_dir_error)"
  done

  chmod 0700 "/home/${TEST_USER}/.ssh"
  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
}

@test "(core) sshcommand create (refuses .ssh and authorized_keys of a deleted user)" {
  # a home kept from a deleted user whose uid is now unused
  chown 4242 "/home/${TEST_USER}/.ssh" "/home/${TEST_USER}/.ssh/authorized_keys"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_move_aside_line "$(ssh_dir_error)"

  chown -h "$TEST_USER" "/home/${TEST_USER}/.ssh"
  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_move_aside_line "$(authorized_keys_owner_error)"
  assert_equal "4242" "$(stat -c '%u' "/home/${TEST_USER}/.ssh/authorized_keys")"

  chown -h "$TEST_USER" "/home/${TEST_USER}/.ssh/authorized_keys"
  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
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

  # the command holds no descriptor above 2, also none that fn-run-detached or its supervisor opened;
  # each probe runs in a subshell, since sh ends at a failed redirection of :, and the loop must reach its end
  make_scratch_dir
  # shellcheck disable=SC2016
  printf '%s\n' 'for fd in 3 4 5 6 7 8 9; do' \
    '  if ( : >&"$fd" ) 2>/dev/null; then echo "fd $fd open"; exit 1; fi' \
    'done' \
    'echo checked' >"$SCRATCH_DIR/probe.sh"
  chmod 0755 "$SCRATCH_DIR/probe.sh"
  local fn
  for fn in fn-run-as-user fn-run-as-user-su; do
    run bash -c "source /usr/local/bin/sshcommand && exec 9<$TARGET_DIR/config && $fn $TEST_USER sh $SCRATCH_DIR/probe.sh"
    echo "$fn: status $status, output: $output"
    assert_success "checked"
  done
}

# the PATH and locale fn-run-detached gives every command it runs as the user
USER_PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

@test "(core) fn-run-as-user (starts the command with a minimal environment)" {
  local fn marker
  ROOT_CWD="$(mktemp -d /tmp/sshcommand-root-cwd.XXXXXX)"

  for fn in fn-run-as-user fn-run-as-user-su; do
    # the variables are exported after the script is sourced, so SSHCOMMAND_TRACE does not trace root's shell
    # shellcheck disable=SC2016
    # the values are markers no system sets, so a LANG or TERM that PAM adds is not mistaken for root's
    run bash -c 'cd "$1" && source /usr/local/bin/sshcommand && export SSHCOMMAND_TEST_SECRET=hunter2 LANG=xx_SSHCOMMAND_TEST.UTF-8 BASH_ENV=/nonexistent/bash-env SSHCOMMAND_TRACE=1 TERM=sshcommand-test-term PATH="/nonexistent/root-path:$PATH" && "$2" "$3" env' _ "$ROOT_CWD" "$fn" "$TEST_USER"
    echo "$fn: status $status, output: $output"
    assert_success
    for marker in SSHCOMMAND_TEST_SECRET hunter2 xx_SSHCOMMAND_TEST BASH_ENV SSHCOMMAND_TRACE sshcommand-test-term root-path "$ROOT_CWD"; do
      [[ "$output" != *"$marker"* ]] || flunk "$fn passed $marker from root's environment to the user"
    done
    # a system whose runuser, su or PAM configuration sets PATH or LC_ALL legitimately differs here; the test image and CI set neither
    # assert_line would read a NAME=value line as an arithmetic assignment, so the lines are matched here
    [[ $'\n'"$output"$'\n' == *$'\n'"PATH=$USER_PATH"$'\n'* ]] || flunk "$fn did not give the user the fixed PATH"
    [[ $'\n'"$output"$'\n' == *$'\n'"LC_ALL=C"$'\n'* ]] || flunk "$fn did not give the user LC_ALL=C"
  done
}

@test "(core) fn-run-as-user (passes the exit status through)" {
  local fn
  bats_require_minimum_version 1.5.0
  # baseline: passes before the environment reset too, and guards the status through env -i
  for fn in fn-run-as-user fn-run-as-user-su; do
    run bash -c "source /usr/local/bin/sshcommand && $fn $TEST_USER sh -c 'exit 7'"
    echo "$fn: status $status, output: $output"
    assert_exit_status 7

    run -127 bash -c "source /usr/local/bin/sshcommand && $fn $TEST_USER sshcommand-no-such-program"
    echo "$fn: status $status, output: $output"
    assert_exit_status 127
  done
}

@test "(core) fn-run-as-user (runs the su and runuser that command -v finds)" {
  # guard: the absolute PATH entry passes before the change too; with su run by name, env would look it up in its own PATH and run the system su instead;
  # a relative PATH entry must still find the stubs after fn-run-detached changes to /
  local entry program
  make_scratch_dir
  mkdir "$SCRATCH_DIR/bin"
  for program in su runuser; do
    printf '#!/bin/sh\necho stub %s ran\n' "$program" >"$SCRATCH_DIR/bin/$program"
    chmod 0755 "$SCRATCH_DIR/bin/$program"
  done

  for entry in "$SCRATCH_DIR/bin" bin; do
    run env PATH="$entry:$PATH" bash -c "cd $SCRATCH_DIR && source /usr/local/bin/sshcommand && fn-run-as-user-su $TEST_USER id -un"
    echo "su with PATH entry $entry: status $status, output: $output"
    assert_success
    assert_output "stub su ran"

    run env PATH="$entry:$PATH" bash -c "cd $SCRATCH_DIR && source /usr/local/bin/sshcommand && fn-run-as-user $TEST_USER id -un"
    echo "runuser with PATH entry $entry: status $status, output: $output"
    assert_success
    assert_output "stub runuser ran"
  done
}

# writes a stub keyctl to $SCRATCH_DIR/bin that logs its uid and its first four arguments to $SCRATCH_DIR/keyctl.log, one line per call;
# session - true exits KEYCTL_PROBE and show @s exits KEYCTL_SHOW, both 0 by default, after printing KEYCTL_SHOW_ERROR on stderr, in German unless LC_ALL is C as strerror does, and any other session - PROG prints the keyring it joined on stderr and runs PROG as keyctl does, or fails as a join over the key quota does when KEYCTL_JOIN is fail
install_keyctl_stub() {
  mkdir -p "$SCRATCH_DIR/bin"
  cat >"$SCRATCH_DIR/bin/keyctl" <<'EOF'
#!/bin/sh
line="$(id -u)"
for arg in "$1" "$2" "$3" "$4"; do
  if [ -n "$arg" ]; then
    line="$line $arg"
  fi
done
printf '%s\n' "$line" >>"$KEYCTL_LOG"
if [ "$1 $2 $3" = "session - true" ]; then
  exit "${KEYCTL_PROBE:-0}"
elif [ "$1 $2" = "show @s" ]; then
  if [ -n "${KEYCTL_SHOW_ERROR:-}" ]; then
    if [ "${LC_ALL:-}" = C ]; then
      printf '%s\n' "$KEYCTL_SHOW_ERROR" >&2
    else
      echo "Unable to dump key: Vorgang nicht zulässig" >&2
    fi
  fi
  exit "${KEYCTL_SHOW:-0}"
elif [ "$1 $2" = "session -" ]; then
  if [ "${KEYCTL_JOIN:-}" = fail ]; then
    echo "keyctl_join_session_keyring: Disk quota exceeded" >&2
    exit 1
  fi
  echo "Joined session keyring: 1" >&2
  shift 2
  exec "$@"
fi
exit 1
EOF
  chmod 0755 "$SCRATCH_DIR/bin/keyctl"
  export KEYCTL_LOG="$SCRATCH_DIR/keyctl.log"
}

# runs the sshcommand function $1 as the test user with the command after it, with the stub keyctl first in PATH and a fresh log, and its stderr in $SCRATCH_DIR/stderr
run_with_keyctl_stub() {
  rm -f "$KEYCTL_LOG"
  # shellcheck disable=SC2016
  run env PATH="$SCRATCH_DIR/bin:$PATH" bash -c 'source /usr/local/bin/sshcommand && "$@" 2>"$0"' "$SCRATCH_DIR/stderr" "$1" "$TEST_USER" "${@:2}"
  echo "$1: status $status, output: $output, stderr: $(cat "$SCRATCH_DIR/stderr"), keyctl log: $(cat "$KEYCTL_LOG" 2>/dev/null)"
}

@test "(core) fn-run-as-user (joins a new session keyring as root before the switch where keyctl is installed)" {
  local fn
  make_scratch_dir
  install_keyctl_stub
  for fn in fn-run-as-user fn-run-as-user-su; do
    run_with_keyctl_stub "$fn" sh -c 'id -un; echo err >&2'
    assert_success
    assert_output "$TEST_USER"
    # the errors of the command still reach the caller, and the line keyctl prints for the keyring it joined never does
    assert_equal "err" "$(cat "$SCRATCH_DIR/stderr")"
    assert_equal "0 session - true"$'\n'"0 session - env -i" "$(cat "$KEYCTL_LOG")"
  done
}

@test "(core) fn-run-as-user (runs the command without a new session keyring where the keyring system calls are blocked)" {
  local fn
  make_scratch_dir
  install_keyctl_stub
  export KEYCTL_PROBE=1 KEYCTL_SHOW=1
  # the errors keyctl show @s prints under the default seccomp profile of docker and where the kernel has no keys, on Debian and Alpine
  for KEYCTL_SHOW_ERROR in "Unable to dump key: Operation not permitted" "Unable to dump key: Function not implemented"; do
    export KEYCTL_SHOW_ERROR
    for fn in fn-run-as-user fn-run-as-user-su; do
      run_with_keyctl_stub "$fn" id -un
      assert_success
      assert_output "$TEST_USER"
      assert_equal "" "$(cat "$SCRATCH_DIR/stderr")"
      assert_equal "0 session - true"$'\n'"0 show @s" "$(cat "$KEYCTL_LOG")"
    done
  done
}

@test "(core) fn-run-as-user (refuses to run the command when keyctl cannot join a new session keyring)" {
  local fn
  make_scratch_dir
  install_keyctl_stub
  export KEYCTL_PROBE=1
  # keyctl show @s works, cannot run (126 and 127, also after a line that looks like a blocked system call), or fails with an error other than those of blocked system calls
  local show
  for show in "0:" "0:Unable to dump key: Operation not permitted" "126:" "127:" "127:Unable to dump key: Operation not permitted" "1:Unable to dump key: Key has been revoked"; do
    export KEYCTL_SHOW="${show%%:*}" KEYCTL_SHOW_ERROR="${show#*:}"
    for fn in fn-run-as-user fn-run-as-user-su; do
      run_with_keyctl_stub "$fn" sh -c 'echo ran'
      assert_failure
      assert_output ""
      assert_equal "Unable to run a command as $TEST_USER: keyctl cannot join a new session keyring, for example because the key quota is used up, and without one the command would hold the session keyring of the caller; run keyctl session - true as root to see why" "$(cat "$SCRATCH_DIR/stderr")"
      assert_equal "0 session - true"$'\n'"0 show @s" "$(cat "$KEYCTL_LOG")"
    done
  done
}

@test "(core) fn-run-as-user (reports a join that fails after keyctl showed it could join)" {
  local fn
  make_scratch_dir
  install_keyctl_stub
  export KEYCTL_JOIN=fail
  for fn in fn-run-as-user fn-run-as-user-su; do
    run_with_keyctl_stub "$fn" sh -c 'echo ran'
    assert_failure
    assert_output ""
    assert_equal "The command run as $TEST_USER did not start, or was stopped before it finished (status 1); sshcommand tried to start it through keyctl in a new session keyring and hid its startup errors, so run keyctl session - true as root to see whether one can be joined" "$(cat "$SCRATCH_DIR/stderr")"
    assert_equal "0 session - true"$'\n'"0 session - env -i" "$(cat "$KEYCTL_LOG")"
  done
}

@test "(core) sshcommand acl-add (joins a new session keyring for every command run as the user, also with a closed stderr)" {
  local fingerprint
  make_scratch_dir
  install_keyctl_stub
  rm -f "$KEYCTL_LOG"
  fingerprint="$(ssh-keygen -lf "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub" | awk '{print $2}')"
  # baseline: the fingerprint and the status pass on main too, where a closed stderr is handled in the supervisor; the log is new
  local add_status=0
  env PATH="$SCRATCH_DIR/bin:$PATH" sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub" >"$SCRATCH_DIR/stdout" 2>&- </dev/null || add_status=$?
  echo "status $add_status, stdout: $(cat "$SCRATCH_DIR/stdout"), keyctl log: $(cat "$KEYCTL_LOG" 2>/dev/null)"
  assert_equal 0 "$add_status"
  assert_equal "$fingerprint" "$(cat "$SCRATCH_DIR/stdout")"
  # every command run as the user probes and then joins, as root
  [[ -s "$KEYCTL_LOG" ]] || flunk "acl-add never ran keyctl"
  awk 'NR % 2 == 1 && $0 != "0 session - true" { bad = 1 } NR % 2 == 0 && $0 != "0 session - env -i" { bad = 1 } END { exit bad || NR % 2 }' "$KEYCTL_LOG" || flunk "acl-add ran a command as the user without probing and joining a new session keyring as root first"

  # sshcommand itself may open a file on a closed fd 2 before it runs a command as the user, so the function is also run with fd 2 closed right before it
  rm -f "$KEYCTL_LOG"
  run env PATH="$SCRATCH_DIR/bin:$PATH" bash -c 'source /usr/local/bin/sshcommand && fn-run-as-user "$1" id -un 2>&-' _ "$TEST_USER"
  echo "closed fd 2: status $status, output: $output, keyctl log: $(cat "$KEYCTL_LOG" 2>/dev/null)"
  assert_success
  assert_output "$TEST_USER"
  assert_equal "0 session - true"$'\n'"0 session - env -i" "$(cat "$KEYCTL_LOG")"
}

@test "(core) fn-run-as-user (reports a supervisor that cannot start and keeps its error without keyctl)" {
  local fn
  bats_require_minimum_version 1.5.0
  make_scratch_dir
  for fn in fn-run-as-user fn-run-as-user-su; do
    # keyctl is never found, whether or not the host has keyutils, while runuser and su are looked up as usual
    # shellcheck disable=SC2016
    run -127 bash -c 'source /usr/local/bin/sshcommand && eval "real-$(declare -f fn-command-path)" && fn-command-path() { if [ "$1" = keyctl ]; then return 1; fi; real-fn-command-path "$@"; } && BASH=/nonexistent/sshcommand-bash "$@" 2>"$0"' "$SCRATCH_DIR/stderr" "$fn" "$TEST_USER" sh -c 'echo ran'
    echo "$fn: status $status, output: $output, stderr: $(cat "$SCRATCH_DIR/stderr")"
    assert_equal 127 "$status"
    assert_output ""
    # the error of env reaches the caller as before, then the line for the start that failed
    [[ "$(head -n 1 "$SCRATCH_DIR/stderr")" == *"/nonexistent/sshcommand-bash"* ]] || flunk "$fn hid the error of the supervisor that could not start"
    assert_equal "The command run as $TEST_USER did not start, or was stopped before it finished (status 127)" "$(tail -n 1 "$SCRATCH_DIR/stderr")"
    assert_equal 2 "$(wc -l <"$SCRATCH_DIR/stderr")"
  done
}

# sets USER_READ_PID to a process of the test user that runs head, which reads authorized_keys
find_user_head() {
  local dir uid
  uid="$(id -u "$TEST_USER")"
  for dir in /proc/[0-9]*; do
    if [[ "$(stat -c %u "$dir" 2>/dev/null)" == "$uid" ]] && [[ "$(tr '\0' ' ' <"$dir/cmdline" 2>/dev/null)" == "head "* ]]; then
      USER_READ_PID="${dir#/proc/}"
      return 0
    fi
  done
  return 1
}

@test "(core) sshcommand acl-add (the user cannot read root's environment while a check runs)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" acl_status=0 environ
  USER_READ_PID=""
  make_scratch_dir
  # the user replaces authorized_keys with a FIFO, so the duplicate name check blocks in its single read, by head, until the user writes to it
  runuser -u "$TEST_USER" -- sh -c 'rm -f "$1" && mkfifo "$1"' _ "$authorized_keys"

  SSHCOMMAND_TEST_SECRET=hunter2 PATH="/nonexistent/root-path:$PATH" setsid sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub" >"$SCRATCH_DIR/stdout" 2>"$SCRATCH_DIR/stderr" 3>&- &
  BACKGROUND_PID=$!

  # everything that can block runs before the assertions, with a time limit, and teardown ends what is left
  wait_until find_user_head
  environ="$(runuser -u "$TEST_USER" -- cat "/proc/$USER_READ_PID/environ" | tr '\0' '\n')" || true
  # one line that matches the name check, so acl-add stops with a duplicate name after this single read
  timeout 10 runuser -u "$TEST_USER" -- sh -c 'printf "%s\n" "$2" >"$1"' _ "$authorized_keys" 'command="FINGERPRINT=x NAME=\"user1\" ssh-ed25519 AAAA'
  wait_until process_group_gone "$BACKGROUND_PID"
  wait "$BACKGROUND_PID" || acl_status=$?
  BACKGROUND_PID=""
  rm -f "$authorized_keys"

  echo "head environment: $environ"
  echo "acl-add status $acl_status, stderr: $(cat "$SCRATCH_DIR/stderr")"
  assert_equal 1 "$acl_status"
  assert_equal "Duplicate ssh key name" "$(cat "$SCRATCH_DIR/stderr")"
  [[ "$environ" != *hunter2* ]] || flunk "the user read root's SSHCOMMAND_TEST_SECRET"
  [[ "$environ" != *root-path* ]] || flunk "the user read root's PATH"
  [[ $'\n'"$environ"$'\n' == *$'\n'"PATH=$USER_PATH"$'\n'* ]] || flunk "the environment of the user's head does not hold the fixed PATH"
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
  [[ ! -e $'/home/sshcommand\thome' ]] || flunk "a mangled home path was created"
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

# prints the one path that starts with $1.old., the backup name the move-aside command used
moved_aside_path() {
  local matches=("$1".old.*)
  [[ "${#matches[@]}" -eq 1 ]] && { [[ -e "${matches[0]}" ]] || [[ -L "${matches[0]}" ]]; } || flunk "expected one backup of $1, found: ${matches[*]}"
  printf '%s\n' "${matches[0]}"
}

@test "(core) sshcommand create (the printed command moves a refused .ssh aside)" {
  local kind moved
  setup_target
  usermod -m -d "$PUNCT_HOME" "$TEST_USER"

  for kind in symlink root-0777 file own-file; do
    rm -rf "$PUNCT_HOME/.ssh" "$PUNCT_HOME/.ssh".old.*
    case "$kind" in
      symlink)
        ln -s "$TARGET_DIR" "$PUNCT_HOME/.ssh"
        ;;
      root-0777)
        mkdir "$PUNCT_HOME/.ssh"
        chmod 0777 "$PUNCT_HOME/.ssh"
        ;;
      file)
        echo "not a directory" >"$PUNCT_HOME/.ssh"
        chmod 0644 "$PUNCT_HOME/.ssh"
        ;;
      own-file)
        # a file the user owns, writes and may search is still not a directory
        install -o "$TEST_USER" -m 0755 /dev/null "$PUNCT_HOME/.ssh"
        ;;
    esac

    run bash -c 'sshcommand create "$1" ls' _ "$TEST_USER"
    echo "$kind output: $output"
    echo "status: $status"
    assert_failure
    assert_move_aside_line "$(ssh_dir_error "$PUNCT_HOME")"

    run_move_aside_command
    run bash -c 'sshcommand create "$1" ls' _ "$TEST_USER"
    echo "$kind output after the move: $output"
    echo "status: $status"
    assert_success
    assert_equal "$TEST_USER 755" "$(stat -c '%U %a' "$PUNCT_HOME/.ssh")"
    [[ -d "$PUNCT_HOME/.ssh" ]] && [[ ! -L "$PUNCT_HOME/.ssh" ]] || flunk ".ssh is not a directory"
    moved="$(moved_aside_path "$PUNCT_HOME/.ssh")"
    case "$kind" in
      symlink)
        # the link itself was renamed, and the directory it points at is unchanged
        assert_equal "$TARGET_DIR" "$(readlink "$moved")"
        assert_equal "0 700" "$(stat -c '%u %a' "$TARGET_DIR")"
        assert_target_unchanged
        ;;
      root-0777)
        assert_equal "0 777 directory" "$(stat -c '%u %a %F' "$moved")"
        ;;
      file)
        assert_equal "0 644 regular file" "$(stat -c '%u %a %F' "$moved")"
        assert_equal "not a directory" "$(cat "$moved")"
        ;;
      own-file)
        assert_equal "$TEST_USER 755 regular empty file" "$(stat -c '%U %a %F' "$moved")"
        ;;
    esac
  done
}

@test "(core) sshcommand create (accepts a symlinked .ssh and authorized_keys the user owns)" {
  mkdir -p "$LINKED_DIR"
  chown "$TEST_USER" "$LINKED_DIR"
  rm -rf "/home/${TEST_USER}/.ssh"
  ln -s "$LINKED_DIR" "/home/${TEST_USER}/.ssh"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$LINKED_DIR" "$(readlink "/home/${TEST_USER}/.ssh")"
  assert_equal "$TEST_USER 700" "$(stat -c '%U %a' "$LINKED_DIR/authorized_keys")"

  install -o "$TEST_USER" -m 0600 /dev/null "$LINKED_FILE"
  rm -f "$LINKED_DIR/authorized_keys"
  ln -s "$LINKED_FILE" "$LINKED_DIR/authorized_keys"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_success
  assert_equal "$LINKED_FILE" "$(readlink "$LINKED_DIR/authorized_keys")"
  assert_equal "$TEST_USER 700" "$(stat -c '%U %a' "$LINKED_FILE")"
}

@test "(core) sshcommand create (the printed command moves a refused authorized_keys aside)" {
  local kind moved
  setup_target
  usermod -m -d "$PUNCT_HOME" "$TEST_USER"

  for kind in symlink foreign; do
    rm -f "$PUNCT_HOME/.ssh/authorized_keys" "$PUNCT_HOME/.ssh/authorized_keys".old.*
    case "$kind" in
      symlink)
        ln -s "$TARGET_DIR/authorized_keys" "$PUNCT_HOME/.ssh/authorized_keys"
        ;;
      foreign)
        echo "old keys" >"$PUNCT_HOME/.ssh/authorized_keys"
        chown 4242 "$PUNCT_HOME/.ssh/authorized_keys"
        chmod 0600 "$PUNCT_HOME/.ssh/authorized_keys"
        ;;
    esac

    run bash -c 'sshcommand create "$1" ls' _ "$TEST_USER"
    echo "$kind output: $output"
    echo "status: $status"
    assert_failure
    assert_move_aside_line "$(authorized_keys_owner_error "$PUNCT_HOME")"

    run_move_aside_command
    run bash -c 'sshcommand create "$1" ls' _ "$TEST_USER"
    echo "$kind output after the move: $output"
    echo "status: $status"
    assert_success
    assert_equal "$TEST_USER 700 regular empty file" "$(stat -c '%U %a %F' "$PUNCT_HOME/.ssh/authorized_keys")"
    moved="$(moved_aside_path "$PUNCT_HOME/.ssh/authorized_keys")"
    case "$kind" in
      symlink)
        assert_equal "$TARGET_DIR/authorized_keys" "$(readlink "$moved")"
        assert_target_unchanged
        ;;
      foreign)
        assert_equal "4242 600" "$(stat -c '%u %a' "$moved")"
        assert_equal "old keys" "$(cat "$moved")"
        ;;
    esac
  done
}

@test "(core) sshcommand create (the printed command never replaces an earlier backup)" {
  local command
  chown root "/home/${TEST_USER}/.ssh"
  chmod 0777 "/home/${TEST_USER}/.ssh"

  run bash -c "sshcommand create $TEST_USER ls"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_move_aside_line "$(ssh_dir_error)"

  # an earlier backup already has the name the command prints
  command="$(move_aside_command)"
  eval "set -- $command"
  echo "sentinel" >"${!#}"
  run_move_aside_command
  assert_equal "sentinel" "$(cat "${!#}")"
  assert_equal "0 777 directory" "$(stat -c '%u %a %F' "/home/${TEST_USER}/.ssh")"
  rm -f "${!#}"
}

@test "(core) fn-user-home (removes . components and repeated and trailing slashes)" {
  local expected home
  make_scratch_dir
  mkdir "$SCRATCH_DIR/home"
  touch "$SCRATCH_DIR/home/x" "$SCRATCH_DIR/home/y"

  while IFS="|" read -r -u 5 home expected; do
    # run from a directory that holds files, so a pattern in the home that was expanded would show
    user_home_with_entry "$TEST_USER" "$TEST_USER:x:1000:1000::$home:/bin/sh" "cd $SCRATCH_DIR/home"
    assert_success "$expected"
  done 5<<'EOF'
/home/a/|/home/a
//home//a//|/home/a
/home/./a/.|/home/a
/home/a/./|/home/a
/|/
//|/
/.|/
/././/|/
/home/a..b|/home/a..b
/home/.a|/home/.a
/home/...|/home/...
/home/*|/home/*
/home/*/|/home/*
/home/[xy]|/home/[xy]
/home/a b/|/home/a b
/home/ a b /c/|/home/ a b /c
/home/a/..|/home/a/..
/home/../a/|/home/../a
/..|/..
EOF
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

  # fn-run-as-user runs the commands as the user with an mv that always fails, so the temporary file exists when the rename fails
  run bash -c "source /usr/local/bin/sshcommand && fn-run-as-user() { local user=\"\$1\"; shift; runuser -u \"\$user\" -- env PATH=\"$LINKED_DIR:\$PATH\" \"\$@\"; } && sshcommand-create $TEST_USER /usr/bin/dokku"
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

# makes ROOT_BASE, a directory owned by root with mode 0755 in /var/lib, which is owned by root with mode 0755, so create accepts a home below it
make_root_base() {
  ROOT_BASE="$(mktemp -d /var/lib/sshcommand-test.XXXXXX)"
  chmod 0755 "$ROOT_BASE"
}

# gives / back to the owner in SLASH_OWNER and removes what create made there
restore_slash() {
  chown "$SLASH_OWNER" /
  rm -rf /.ssh /.sshcommand
  SLASH_OWNER=""
}

# sets the home of the test user to $1 and runs create, with the umask $2 if given, for at most a minute
create_with_home() {
  usermod -d "$1" "$TEST_USER"
  run timeout 60 bash -c "${2:+umask $2 && }sshcommand create $TEST_USER ls"
  echo "home $1: status $status, output: $output"
}

# the error for the home $1 below the directory $2, which another user could change
unsafe_path_error() {
  echo "Unable to use $1 as the home directory of ${TEST_USER}: $2 on its path must be owned by root and not writable by group or others, or another user could redirect what create does there as root; fix $2 as root, or set another home directory with usermod -d"
}

# the error for the root-owned home $1 that holds files of root or of other users
shared_files_error() {
  echo "Unable to use $1 as the home directory of ${TEST_USER}: it is owned by root and holds files of root or of other users (a deleted user's uid may have been reused), so it looks like a shared directory; set a dedicated home directory with usermod -d, or if it is meant to be the home of ${TEST_USER}, check what is in it and run as root: chown -h ${TEST_USER} $(printf '%q' "$1")"
}

# the error for the home $1, not owned by the user, that group or others can write
shared_writable_error() {
  echo "Unable to use $1 as the home directory of ${TEST_USER}: it is not owned by ${TEST_USER} and is writable by group or others, so it looks like a shared directory; set a dedicated home directory with usermod -d, or if it is meant to be the home of ${TEST_USER}, run as root: chown -h ${TEST_USER} $(printf '%q' "$1") && chmod go-w $(printf '%q' "$1")"
}

# the error for the home $1 owned by the existing user $2
other_owner_error() {
  echo "Unable to use $1 as the home directory of ${TEST_USER}: it is owned by $2, another user, maybe because a deleted user's uid was reused; set another home directory with usermod -d, or once you have checked what is in it, run as root: chown -h ${TEST_USER} $(printf '%q' "$1")"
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

# prints the error acl-add shows for a name it refuses
invalid_name_error() {
  echo "Invalid key name: it must not contain control characters (such as a newline, carriage return or tab), double quotes, backslashes, dollar signs or backticks"
}

# creates the test key $2, adds it with acl-add under a placeholder name and puts the raw name $1 in its place,
# standing for a line in the current form stored by a version that accepted names acl-add now refuses
add_stored_key() {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" placeholder="stored-name-placeholder-$2" content
  add_named_key "$placeholder" "$2"
  content="$(cat "$authorized_keys")"
  [[ "$content" == *"NAME=\\\"$placeholder\\\" "* ]] || flunk "the line of $2 does not hold its placeholder name"
  printf '%s\n' "${content/"NAME=\\\"$placeholder\\\" "/"NAME=\\\"$1\\\" "}" >"$authorized_keys"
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
  for name in '.*' 'user[' 'a/b' '&' $'bad\xffbyte'; do
    add_named_key "$name" "key_$index"
    index=$((index + 1))
  done
  # names acl-add now refuses, as older versions stored them: in the current form, and in the form before the fail-closed forced command
  add_stored_key '^x$' "key_$index"
  create_test_key key_backslash
  old_template_line 'a\b' "${TEST_KEY_DIR}/key_backslash.pub" >>"/home/${TEST_USER}/.ssh/authorized_keys"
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

@test "(core) sshcommand acl-remove (names after blanks, other options or Command= are removed, and only in the command option)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line
  local id
  for id in comment spaces case options broken other mixed environment unreadable; do
    create_test_key "key_$id"
  done
  create_test_key key_other_template
  add_named_key target key_target
  add_named_key target2 key_target2
  cp "$authorized_keys" "$TEST_KEY_DIR/added_keys"

  # the lines that hold the name are written after the acl-add calls, so only acl-remove sees them;
  # the first four lines hold it in the command option, after spaces, with the keyword in another case, after other options, and at the start of a line whose options it broke, which sshd refuses
  # shellcheck disable=SC2016
  {
    printf '  %s\n' "$(managed_line "$(sha256_of key_spaces)" target key_spaces)"
    line="$(managed_line "$(sha256_of key_case)" target key_case)"
    printf 'Command=%s\n' "${line#command=}"
    printf 'no-pty,%s\n' "$(managed_line "$(sha256_of key_options)" target key_options)"
    printf 'Command="FINGERPRINT=%s NAME=\\"target\\" x"\\ y" %s %s\n' "$(sha256_of key_broken)" "$(key_type key_broken)" "$(key_blob key_broken)"
  } >"$TEST_KEY_DIR/removed"
  # the other lines hold it in a key comment, in the value of another option after the command option, also after Command=, in an environment option, and after other options in a line whose options it broke, which sshd refuses
  # shellcheck disable=SC2016
  {
    printf '%s NAME=\\"target\\" \n' "$(cat "${TEST_KEY_DIR}/key_comment.pub")"
    printf 'no-pty,command="FINGERPRINT=%s",environment="A=b NAME=\\"target\\" x" %s %s\n' "$(sha256_of key_other)" "$(key_type key_other)" "$(key_blob key_other)"
    printf 'Command="FINGERPRINT=%s",environment="A=b NAME=\\"target\\" x" %s %s\n' "$(sha256_of key_mixed)" "$(key_type key_mixed)" "$(key_blob key_mixed)"
    printf 'environment="FINGERPRINT=%s NAME=\\"target\\" x" %s %s\n' "$(sha256_of key_environment)" "$(key_type key_environment)" "$(key_blob key_environment)"
    printf 'no-pty,command="FINGERPRINT=%s NAME=\\"target\\" x"\\ y" %s %s\n' "$(sha256_of key_unreadable)" "$(key_type key_unreadable)" "$(key_blob key_unreadable)"
  } >"$TEST_KEY_DIR/kept"
  {
    cat "$TEST_KEY_DIR/removed" "$TEST_KEY_DIR/kept" "$TEST_KEY_DIR/added_keys"
    printf '%s\r\n' "$(old_template_line other "${TEST_KEY_DIR}/key_other_template.pub")"
    printf '# a last line without a final newline'
  } >"$authorized_keys"
  {
    cat "$TEST_KEY_DIR/kept"
    grep -vF "$(cat "${TEST_KEY_DIR}/key_target.pub")" "$TEST_KEY_DIR/added_keys" || true
    printf '%s\r\n' "$(old_template_line other "${TEST_KEY_DIR}/key_other_template.pub")"
    printf '# a last line without a final newline'
  } >"$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-remove "$TEST_USER" target
  echo "output: $output"
  echo "status: $status"
  assert_success ""
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys does not hold exactly the lines other than those of the target key"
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

  # the fingerprint check (fn-run-as-user USER /bin/sh -c SCRIPT sh FILE regex PATTERN...) fails once with status 1 the way a failed runuser or su does; other calls run normally
  local digest
  digest="$(fingerprint_of "${TEST_KEY_DIR}/key_first.pub")"
  digest="${digest#SHA256:}"
  run bash -c "source /usr/local/bin/sshcommand && eval \"real-run-as-user() \$(declare -f fn-run-as-user | tail -n +2)\" && fn-run-as-user() { if [[ \"\$7\" == regex ]] && [[ \"\$8\" == *'FINGERPRINT=[Ss][Hh][Aa]256:$digest '* ]] && [[ ! -e \"$SCRATCH_DIR/failed\" ]]; then touch \"$SCRATCH_DIR/failed\"; return 1; fi; real-run-as-user \"\$@\"; } && sshcommand-acl-add $TEST_USER user2 ${TEST_KEY_DIR}/key_first.pub"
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
  # the removal passes before and after the legacy form, which is never built for a name starting with \"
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

  # acl-add refuses the name, since it holds backslashes and quotes
  run sshcommand acl-add "$TEST_USER" '\"foo\"' "${TEST_KEY_DIR}/key_other.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "$(invalid_name_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "the refused acl-add changed authorized_keys"
}

# prints the MD5 fingerprint of the test key $1 without its MD5: prefix, as versions using ssh-keygen before OpenSSH 6.8 stored it
md5_hex() {
  local fingerprint
  fingerprint="$(ssh-keygen -l -E md5 -f "${TEST_KEY_DIR}/$1.pub" | awk '{print $2}')"
  echo "${fingerprint#MD5:}"
}

# prints the SHA256 fingerprint of the test key $1
sha256_of() {
  fingerprint_of "${TEST_KEY_DIR}/$1.pub"
}

# prints the base64 key of the test key $1
key_blob() {
  awk '{print $2}' "${TEST_KEY_DIR}/$1.pub"
}

# prints the key type of the test key $1
key_type() {
  awk '{print $1}' "${TEST_KEY_DIR}/$1.pub"
}

# prints, without a newline, an authorized_keys line in the form acl-add writes, storing the fingerprint $1 and the name $2 for the test key $3, with the comment $4 instead of the key file's
managed_line() {
  local fingerprint="$1" name="$2" key="$3" comment="${4-}" type blob
  read -r type blob _ <"${TEST_KEY_DIR}/$key.pub"
  # shellcheck disable=SC2016
  printf 'command="FINGERPRINT=%s NAME=\\"%s\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",%s %s %s' "$fingerprint" "$name" "$TEST_USER" "$DEFAULT_ALLOWED_KEYS" "$type" "$blob"
  if [[ -n "$comment" ]]; then
    printf ' %s' "$comment"
  fi
}

# creates the test key $1 from new keys until its base64 key contains a slash, the sed delimiter
create_test_key_with_slash() {
  local try
  mkdir -p "$TEST_KEY_DIR"
  for try in $(seq 1 64); do
    ssh-keygen -N '' -q -f "$TEST_KEY_DIR/$1.try"
    mv -f "$TEST_KEY_DIR/$1.try" "$TEST_KEY_DIR/$1"
    mv -f "$TEST_KEY_DIR/$1.try.pub" "$TEST_KEY_DIR/$1.pub"
    if [[ "$(key_blob "$1")" == */* ]]; then
      return 0
    fi
  done
  flunk "no key with a slash after $try tries"
}

# runs acl-remove-by-fingerprint with the value $1 and checks that authorized_keys then equals $TEST_KEY_DIR/expected_keys
remove_by_fingerprint_and_expect() {
  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$1"
  echo "acl-remove-by-fingerprint $1: status $status, output: $output"
  assert_success ""
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "after removing $1, authorized_keys is not as expected"
}

# runs the sshcommand function and arguments $2... with the functions of /usr/local/bin/sshcommand, where real-run-as-user and real-fingerprint-scan are the originals and $1 is bash code run first, usually replacing one of them
run_with_stub() {
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && eval "real-run-as-user() $(declare -f fn-run-as-user | tail -n +2)" && if declare -f fn-authorized-keys-fingerprint-scan >/dev/null; then eval "real-fingerprint-scan() $(declare -f fn-authorized-keys-fingerprint-scan | tail -n +2)"; fi && eval "$1" && shift && "$@"' _ "$1" "${@:2}"
  echo "status: $status, output: $output"
}

@test "(core) sshcommand acl-add (refuses a key stored with an MD5 fingerprint)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  printf '%s\n' "$(managed_line "$(md5_hex key_k)" old-name key_k)" >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-add "$TEST_USER" new-name "${TEST_KEY_DIR}/key_k.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "Duplicate ssh public key specified"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-add (the key check reads only the key field)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_a
  create_test_key key_b
  create_test_key key_k
  create_test_key key_t

  # baseline: the key of B only in the comment of another key's line and in a line without options is no duplicate
  {
    printf '%s\n' "$(managed_line "$(sha256_of key_a)" a key_a "note $(key_blob key_b) end")"
    printf '%s %s plain\n' "$(key_type key_b)" "$(key_blob key_b)"
  } >"$authorized_keys"
  run sshcommand acl-add "$TEST_USER" b "${TEST_KEY_DIR}/key_b.pub"
  echo "acl-add b: status $status, output: $output"
  assert_success "$(sha256_of key_b)"

  # a line of K with an MD5 fingerprint and a comment of several words, and one with a name ending in a backslash, are duplicates
  printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k 'deploy key for ci')" >>"$authorized_keys"
  printf '%s\n' "$(managed_line "$(md5_hex key_t)" 'trail\' key_t)" >>"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  local key
  for key in key_k key_t; do
    run sshcommand acl-add "$TEST_USER" "other-$key" "${TEST_KEY_DIR}/$key.pub"
    echo "acl-add $key: status $status, output: $output"
    assert_failure "Duplicate ssh public key specified"
  done
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-add (the fingerprint check ignores key comments)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_sub
  create_test_key key_other
  create_test_key key_victim

  # the steps of #306: a submitter's key whose comment holds NAME=\"ops\" and the fingerprint of the victim's key
  printf '%s %s NAME=\\"ops\\" %s\n' "$(key_type key_sub)" "$(key_blob key_sub)" "$(sha256_of key_victim)" >"$TEST_KEY_DIR/evil.pub"
  run sshcommand acl-add "$TEST_USER" submitter "$TEST_KEY_DIR/evil.pub"
  echo "acl-add submitter: status $status, output: $output"
  assert_success "$(sha256_of key_sub)"

  # baseline: the name in the comment has not blocked the name since #323
  run sshcommand acl-add "$TEST_USER" ops "${TEST_KEY_DIR}/key_other.pub"
  echo "acl-add ops: status $status, output: $output"
  assert_success "$(sha256_of key_other)"

  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run sshcommand acl-add "$TEST_USER" victim "${TEST_KEY_DIR}/key_victim.pub"
  echo "acl-add victim: status $status, output: $output"
  assert_success "$(sha256_of key_victim)"
  assert_appended_key "$TEST_KEY_DIR/expected_keys" victim key_victim
}

@test "(core) sshcommand acl-add (the fingerprint check reads only the command option)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_a
  create_test_key key_b
  create_test_key key_c
  create_test_key key_v

  # the fingerprint of V only in comments: quoted as acl-add stores it, as a whole command option in a line without options, and bare
  {
    printf '%s\n' "$(managed_line "$(sha256_of key_a)" a key_a "\"FINGERPRINT=$(sha256_of key_v) x")"
    printf '%s %s command="FINGERPRINT=%s x"\n' "$(key_type key_b)" "$(key_blob key_b)" "$(sha256_of key_v)"
    printf '%s\n' "$(managed_line "$(sha256_of key_c)" c key_c "$(sha256_of key_v)")"
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-add "$TEST_USER" v "${TEST_KEY_DIR}/key_v.pub"
  echo "acl-add v: status $status, output: $output"
  assert_success "$(sha256_of key_v)"
  assert_appended_key "$TEST_KEY_DIR/expected_keys" v key_v
}

@test "(core) sshcommand acl-add (the fingerprint check finds the stored fingerprint)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  local fingerprint line
  create_test_key key_o
  create_test_key key_v
  fingerprint="$(sha256_of key_v)"

  # the first lines store the fingerprint of V with the key of O, so only the fingerprint check can see them:
  # the acl-add form and options before command= (baselines), a lowercase prefix, and the keyword in another case, which sshd accepts;
  # the last stores V under its MD5 fingerprint with the keyword in another case, so only the key check can see it
  line="$(managed_line "$fingerprint" stored key_o)"
  for line in \
    "$line" \
    "no-pty,$line" \
    "$(managed_line "sha256:${fingerprint#SHA256:}" stored key_o)" \
    "Command=${line#command=}" \
    "no-pty,COMMAND=$(managed_line "$(md5_hex key_v)" stored key_v | cut -d= -f2-)"; do
    printf '%s\n' "$line" >"$authorized_keys"
    run sshcommand acl-add "$TEST_USER" v "${TEST_KEY_DIR}/key_v.pub"
    echo "acl-add v beside [$line]: status $status, output: $output"
    assert_failure "Duplicate ssh public key specified"
    assert_equal "$line" "$(cat "$authorized_keys")"
  done
}

@test "(core) sshcommand acl-add (the fingerprint check finds a key stored under a name with a quote)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  # a line stored by a version that accepted quotes in names, whose unquoted backslash and space end the options field where OpenSSH would not expect it
  add_stored_key 'a"\ b' key_v
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-add "$TEST_USER" other "${TEST_KEY_DIR}/key_v.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "Duplicate ssh public key specified"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-add (a fingerprint in an unknown form stops the fingerprint check)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  mkdir -p "$LINKED_DIR"
  printf '#!/bin/sh\necho "256 SHA512:unknown comment (ED25519)"\n' >"$LINKED_DIR/ssh-keygen"
  chmod 0755 "$LINKED_DIR/ssh-keygen"

  PATH="$LINKED_DIR:$PATH" run sshcommand acl-add "$TEST_USER" k "${TEST_KEY_DIR}/key_k.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure "Unable to check for a duplicate key: ssh-keygen printed the fingerprint SHA512:unknown in an unknown form"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"

  # with the check turned off, the fingerprint is stored as ssh-keygen printed it, as before
  SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false PATH="$LINKED_DIR:$PATH" run sshcommand acl-add "$TEST_USER" k "${TEST_KEY_DIR}/key_k.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success "SHA512:unknown"
  local prefix_lines last_line
  prefix_lines="$(wc -l <"$TEST_KEY_DIR/expected_keys")"
  assert_equal "$((prefix_lines + 1))" "$(wc -l <"$authorized_keys")"
  head -n "$prefix_lines" "$authorized_keys" | cmp "$TEST_KEY_DIR/expected_keys" - || flunk "the lines before the added key changed"
  last_line="$(tail -n 1 "$authorized_keys")"
  [[ "$last_line" == 'command="FINGERPRINT=SHA512:unknown NAME=\"k\" '* ]] || flunk "the added line does not store the printed fingerprint: $last_line"
  [[ "$last_line" == *" $(cat "${TEST_KEY_DIR}/key_k.pub")" ]] || flunk "the added line does not end with the public key of k: $last_line"
}

@test "(core) sshcommand acl-add (failed user switch in the key check stops acl-add)" {
  create_test_key key_k
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"
  make_scratch_dir

  # the key check (fn-run-as-user USER /bin/sh -c SCRIPT sh FILE regex PATTERN...) fails once with status 1 the way a failed runuser or su does
  run_with_stub "fn-run-as-user() { if [[ \"\$7\" == regex ]] && [[ \"\$8\" == *\"$(key_blob key_k)[[:space:]]\" ]] && [[ ! -e \"$SCRATCH_DIR/failed\" ]]; then touch \"$SCRATCH_DIR/failed\"; return 1; fi; real-run-as-user \"\$@\"; }" \
    sshcommand-acl-add "$TEST_USER" k "${TEST_KEY_DIR}/key_k.pub"
  assert_failure "$(authorized_keys_error)"
  [[ -e "$SCRATCH_DIR/failed" ]] || flunk "the key check was not the call that failed"
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-remove-by-fingerprint (MD5 line by SHA256, MD5: and bare hex)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  create_test_key key_o
  printf '%s\n' "$(managed_line "$(sha256_of key_o)" o key_o)" >"$TEST_KEY_DIR/expected_keys"

  local value
  for value in "$(sha256_of key_k)" "MD5:$(md5_hex key_k)" "$(md5_hex key_k)"; do
    {
      printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
      cat "$TEST_KEY_DIR/expected_keys"
    } >"$authorized_keys"
    remove_by_fingerprint_and_expect "$value"
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (removes every line of a re-added key)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  create_test_key key_o
  printf '%s\n' "$(managed_line "$(sha256_of key_o)" o key_o)" >"$TEST_KEY_DIR/expected_keys"

  local value
  for value in "$(sha256_of key_k)" "$(md5_hex key_k)"; do
    {
      printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
      cat "$TEST_KEY_DIR/expected_keys"
    } >"$authorized_keys"
    run bash -c "SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false SSHCOMMAND_CHECK_DUPLICATE_NAME=false sshcommand acl-add $TEST_USER k ${TEST_KEY_DIR}/key_k.pub"
    echo "acl-add: status $status, output: $output"
    assert_success
    tail -n 1 "$authorized_keys" >"$TEST_KEY_DIR/line_k"
    cat "$TEST_KEY_DIR/line_k" >>"$authorized_keys"
    assert_equal 4 "$(wc -l <"$authorized_keys")"
    remove_by_fingerprint_and_expect "$value"
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (input_variants by stored and computed fingerprints)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" fixture=tests/unit/fixtures/authorized_keys/input_variants
  local md5_line_sha256 sha256_line_md5
  cp "$fixture" "$authorized_keys"
  md5_line_sha256="$(sed -n 1p "$fixture" | ssh-keygen -l -f - | awk '{print $2}')"
  sha256_line_md5="$(sed -n 2p "$fixture" | ssh-keygen -l -E md5 -f - | awk '{print $2}')"

  sed -n 2,3p "$fixture" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$md5_line_sha256"
  sed -n 3p "$fixture" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$sha256_line_md5"
  : >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect 9f:7d:fd:8e:48:86:c5:ed:41:82:f7:df:3c:2c:18:9e
}

@test "(core) sshcommand acl-remove-by-fingerprint (stored fingerprints outside the key check match literally)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" stored_x stored_y damaged='AAAAC3NzaC1lZDI1NTE5AAAAIXXX'
  create_test_key key_k
  create_test_key key_o
  create_test_key key_x
  create_test_key key_y
  stored_x="$(sha256_of key_x)"
  stored_y="$(sha256_of key_y)"

  # baseline: main matches these lines by their stored text too
  # lines 1 and 2 hold the same key, which ssh-keygen cannot read, and store different fingerprints; line 3 has a key field that is not base64; line 4 holds the fingerprint outside a command option
  # shellcheck disable=SC2016
  {
    printf 'command="FINGERPRINT=%s NAME=\\"x\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 %s x\n' "$stored_x" "$damaged"
    printf 'command="FINGERPRINT=%s NAME=\\"y\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 %s y\n' "$stored_y" "$damaged"
    printf 'command="FINGERPRINT=%s NAME=\\"bang\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 AAAA!bad bang\n' "$(md5_hex key_o)"
    printf 'environment="FINGERPRINT=%s x" %s %s hand-edited\n' "$(sha256_of key_k)" "$(key_type key_k)" "$(key_blob key_k)"
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/lines"

  sed -n 2,4p "$TEST_KEY_DIR/lines" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$stored_x"
  sed -n '2p;4p' "$TEST_KEY_DIR/lines" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(md5_hex key_o)"
  sed -n 2p "$TEST_KEY_DIR/lines" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (rejects values that are not fingerprints)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" valid b42
  add_named_key k key_k
  add_named_key o key_o
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  valid="$(sha256_of key_k)"
  b42="${valid:7:42}"
  make_scratch_dir

  local value
  for value in '.*' 'SHA256:.*' "x#d;e touch $SCRATCH_DIR/ran #" "$valid#d" "$valid"$'\nx' "$valid=" "SHA256:${b42}B" "SHA256:${b42}a" "SHA256:$b42" "SHA512:${valid:7}" 'MD5:' \
    00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee 'MD5:zz:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff' '00:11:22:33:44:55:66:77:88:99:aa:bb:cc:dd:ee:ff:'; do
    run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$value"
    echo "acl-remove-by-fingerprint $value: status $status, output: $output"
    assert_failure "Invalid fingerprint, expected SHA256: followed by 43 base64 characters, or 16 colon-separated hex pairs with or without the MD5: prefix, as printed by ssh-keygen -l or sshcommand list"
    cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "acl-remove-by-fingerprint $value changed authorized_keys"
    [[ -z "$(find "$SCRATCH_DIR" -mindepth 1)" ]] || flunk "acl-remove-by-fingerprint $value ran a command"
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (keeps every other line byte for byte)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" k_md5
  create_test_key_with_slash key_k
  create_test_key key_o
  create_test_key key_p
  create_test_key key_q
  k_md5="$(md5_hex key_k)"
  # shellcheck disable=SC2016
  {
    printf '# "FINGERPRINT= .*[^$/\\ & kept\n'
    printf '%s\n' "$(cat "${TEST_KEY_DIR}/key_k.pub")"
    printf '%s\r\n' "$(managed_line "$(sha256_of key_o)" o key_o)"
    printf '%s\n' "$(managed_line "$(sha256_of key_p)" p key_p 'a.b*c[d]^e$f\g/h&i')"
  } >"$TEST_KEY_DIR/expected_keys"

  # lines of K: CRLF without a comment under a name ending in a backslash, an acl-add line twice, and last, without a newline, one with PRIVATE KEY in its comment
  cp "$TEST_KEY_DIR/expected_keys" "$authorized_keys"
  {
    printf '%s\r\n' "$(managed_line "$k_md5" 'trail\' key_k)"
    printf '%s\n' "$(managed_line "$(sha256_of key_k)" k key_k)"
    printf '%s\n' "$(managed_line "$(sha256_of key_k)" k key_k)"
    printf '%s' "$(managed_line "$k_md5" k2 key_k 'PRIVATE KEY in comment')"
  } >>"$authorized_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"

  # a last line without a newline that is kept stays without one
  {
    printf '%s\r\n' "$(managed_line "$k_md5" 'trail\' key_k)"
    printf '%s' "$(managed_line "$(sha256_of key_q)" q key_q)"
  } >>"$authorized_keys"
  printf '%s' "$(managed_line "$(sha256_of key_q)" q key_q)" >>"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (the only line of a key with PRIVATE KEY in its comment)" {
  create_test_key key_k
  printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k 'a PRIVATE KEY comment')" >"/home/${TEST_USER}/.ssh/authorized_keys"
  : >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (absent fingerprint fails and keeps the file)" {
  add_named_key k key_k
  create_test_key key_absent
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_absent)"
  echo "output: $output"
  echo "status: $status"
  assert_failure "No key with fingerprint $(sha256_of key_absent) is authorized for $TEST_USER"
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-remove-by-fingerprint (prefix in any case and uppercase hex)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" sha256 md5
  create_test_key key_k
  create_test_key key_l
  sha256="$(sha256_of key_k)"
  md5="$(md5_hex key_l)"
  {
    printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
    printf '%s\n' "$(managed_line "$(sha256_of key_l)" l key_l)"
  } >"$authorized_keys"
  sed -n 2p "$authorized_keys" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "sha256:${sha256#SHA256:}"
  : >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "md5:${md5^^}"
}

@test "(core) sshcommand acl-remove-by-fingerprint (scan failures stop before the rewrite)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_named_key k key_k
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  mkdir -p "$LINKED_DIR/head" "$LINKED_DIR/ssh-keygen"
  # the read of the file, head -c LIMIT -- FILE, copies part of it and then fails
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nfor arg do file="$arg"; done\n/usr/bin/head -c 20 -- "$file"\necho "head: read error" >&2\nexit 1\n' >"$LINKED_DIR/head/head"
  printf '#!/bin/sh\necho "Segmentation fault" >&2\nexit 139\n' >"$LINKED_DIR/ssh-keygen/ssh-keygen"
  chmod 0755 "$LINKED_DIR/head/head" "$LINKED_DIR/ssh-keygen/ssh-keygen"

  # the scan is the call fn-run-as-user USER /bin/sh -c SCRIPT sh FILE ALGORITHM ...: its user switch fails, it ends without e, head fails after part of the file, ssh-keygen crashes
  local stub
  for stub in \
    'fn-run-as-user() { if [[ "$7" == sha256 ]]; then return 1; fi; real-run-as-user "$@"; }' \
    'fn-run-as-user() { if [[ "$7" == sha256 ]]; then echo l; return 0; fi; real-run-as-user "$@"; }' \
    "fn-run-as-user() { if [[ \"\$7\" == sha256 ]]; then shift; PATH=\"$LINKED_DIR/head:\$PATH\" \"\$@\"; return; fi; real-run-as-user \"\$@\"; }" \
    "fn-run-as-user() { if [[ \"\$7\" == sha256 ]]; then shift; PATH=\"$LINKED_DIR/ssh-keygen:\$PATH\" \"\$@\"; return; fi; real-run-as-user \"\$@\"; }"; do
    run_with_stub "$stub" sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
    assert_failure
    assert_line "$(authorized_keys_error)"
    cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed with the stub $stub"
  done

  # an MD5 removal whose ssh-keygen crashes, with lines of the key in both formats, is not read as ssh-keygen refusing MD5
  create_test_key key_m
  {
    printf '%s\n' "$(managed_line "$(md5_hex key_m)" m-md5 key_m)"
    printf '%s\n' "$(managed_line "$(sha256_of key_m)" m-sha256 key_m)"
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run_with_stub "fn-run-as-user() { if [[ \"\$7\" == md5 ]]; then shift; PATH=\"$LINKED_DIR/ssh-keygen:\$PATH\" \"\$@\"; return; fi; real-run-as-user \"\$@\"; }" \
    sshcommand-acl-remove-by-fingerprint "$TEST_USER" "MD5:$(md5_hex key_m)"
  assert_failure
  assert_line "Segmentation fault"
  assert_line "$(authorized_keys_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed after the MD5 probe crashed"

  # baseline: a directory in place of authorized_keys
  rm -f "$authorized_keys"
  mkdir "$authorized_keys"
  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "$(authorized_keys_error)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (a key added again during the rewrite fails)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_named_key k key_k
  authorized_keys_line key_k >"$TEST_KEY_DIR/line_k"

  # the rewrite (fn-run-as-user USER env LC_ALL=C sed ...) is followed by another writer adding the key again
  run_with_stub "fn-run-as-user() { real-run-as-user \"\$@\" || return; if [[ \"\$2\" == env ]] && [[ \"\$4\" == sed ]]; then cat \"$TEST_KEY_DIR/line_k\" >>\"$authorized_keys\"; fi; }" \
    sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  assert_failure "The key with fingerprint $(sha256_of key_k) is still authorized for $TEST_USER: authorized_keys changed during the removal, run the command again"
}

@test "(core) sshcommand acl-remove-by-fingerprint (a comment changed between scan and rewrite)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  create_test_key key_o
  printf '%s\n' "$(managed_line "$(sha256_of key_o)" o key_o)" >"$TEST_KEY_DIR/expected_keys"
  {
    printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k 'old comment')"
    cat "$TEST_KEY_DIR/expected_keys"
  } >"$authorized_keys"

  # the file is written in place after the scan, so it keeps its owner
  run_with_stub "fn-authorized-keys-fingerprint-scan() { real-fingerprint-scan \"\$@\" || return; local content; content=\"\$(sed 's/ old comment\$/ new comment/' \"$authorized_keys\")\"; printf '%s\n' \"\$content\" >\"$authorized_keys\"; }" \
    sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  assert_success ""
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not as expected"
}

@test "(core) sshcommand acl-remove-by-fingerprint (the check after the rewrite needs a readable file)" {
  add_named_key k key_k

  # the .ssh directory becomes inaccessible to the user after the rewrite and chmod, before the check
  run_with_stub "fn-run-as-user() { real-run-as-user \"\$@\" || return; if [[ \"\$2\" == chmod ]]; then chmod 000 \"/home/${TEST_USER}/.ssh\"; fi; }" \
    sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  chmod 0700 "/home/${TEST_USER}/.ssh"
  assert_failure
  assert_line "$(authorized_keys_error)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (stored prefix and hex in another case match literally)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" damaged='AAAAC3NzaC1lZDI1NTE5AAAAIXXX' hex sha256
  create_test_key key_m
  create_test_key key_s
  hex="$(md5_hex key_m)"
  sha256="$(sha256_of key_s)"

  # the keys cannot be read, so only the stored text can match: uppercase hex, an MD5: prefix in mixed case, a lowercase sha256: prefix
  # shellcheck disable=SC2016
  {
    printf 'command="FINGERPRINT=%s NAME=\\"upper\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 %s upper\n' "${hex^^}" "$damaged"
    printf 'command="FINGERPRINT=Md5:%s NAME=\\"mixed\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 %s mixed\n' "$hex" "$damaged"
    printf 'command="FINGERPRINT=sha256:%s NAME=\\"lower\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 %s lower\n' "${sha256#SHA256:}" "$damaged"
    printf 'command="FINGERPRINT=SHA256:%s NAME=\\"payload\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 %s payload\n' "$(printf '%s' "${sha256#SHA256:}" | tr 'A-Za-z' 'a-zA-Z')" "$damaged"
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/lines"

  sed -n 3,4p "$TEST_KEY_DIR/lines" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$hex"
  # the base64 characters of a SHA256 fingerprint keep their case, so the line with the swapped payload stays
  sed -n 4p "$TEST_KEY_DIR/lines" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$sha256"
}

@test "(core) sshcommand acl-remove-by-fingerprint (options other than command are not read for the key)" {
  # baseline: passes on the first version of this change too, and pins that the scan only reads keys of command options
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" env_line
  create_test_key key_k
  env_line="$(printf 'environment="FINGERPRINT=%s x" %s %s hand-edited' "$(md5_hex key_k)" "$(key_type key_k)" "$(key_blob key_k)")"
  {
    printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
    printf '%s\n' "$env_line"
  } >"$authorized_keys"
  printf '%s\n' "$env_line" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (MD5 unavailable in ssh-keygen falls back to stored fingerprints)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  create_test_key key_l
  mkdir -p "$LINKED_DIR"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\ncase " $* " in *" md5 "*) echo "MD5 not allowed in FIPS mode" >&2; exit 255 ;; esac\nexec /usr/bin/ssh-keygen "$@"\n' >"$LINKED_DIR/ssh-keygen"
  chmod 0755 "$LINKED_DIR/ssh-keygen"
  {
    printf '%s\n' "$(managed_line "$(md5_hex key_k)" k-md5 key_k)"
    printf '%s\n' "$(managed_line "$(sha256_of key_k)" k-sha256 key_k)"
    printf '%s\n' "$(managed_line "$(sha256_of key_l)" l key_l)"
  } >"$authorized_keys"
  sed -n 2,3p "$authorized_keys" >"$TEST_KEY_DIR/expected_keys"

  # the scan (fn-run-as-user USER /bin/sh -c SCRIPT sh FILE ALGORITHM ...) runs with an ssh-keygen that refuses MD5
  local stub="fn-run-as-user() { if [[ \"\$7\" == md5 ]]; then shift; PATH=\"$LINKED_DIR:\$PATH\" \"\$@\"; return; fi; real-run-as-user \"\$@\"; }"
  run_with_stub "$stub" sshcommand-acl-remove-by-fingerprint "$TEST_USER" "MD5:$(md5_hex key_k)"
  assert_success "Unable to compute MD5 fingerprints with ssh-keygen, which may not allow MD5 on this system, so only lines that store this fingerprint are removed"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys does not hold exactly the SHA256 line of k and l"

  # with no stored match, nothing is removed and the command fails
  run_with_stub "$stub" sshcommand-acl-remove-by-fingerprint "$TEST_USER" "MD5:$(md5_hex key_l)"
  assert_failure
  assert_line "No key with fingerprint MD5:$(md5_hex key_l) is authorized for $TEST_USER"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-remove-by-fingerprint (a key with a vertical tab or form feed inside stops the removal)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" blob separator
  create_test_key key_k
  blob="$(key_blob key_k)"

  for separator in $'\v' $'\f'; do
    # OpenSSH reads the split key as the key of K
    {
      printf '%s\n' "$(managed_line "$(sha256_of key_k)" k key_k)"
      printf 'command="FINGERPRINT=%s NAME=\\"split\\" x" %s %s%s%s split\n' "$(md5_hex key_k)" "$(key_type key_k)" "${blob:0:20}" "$separator" "${blob:20}"
    } >"$authorized_keys"
    cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
    run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
    echo "output: $output"
    echo "status: $status"
    assert_failure
    assert_line "/home/${TEST_USER}/.ssh/authorized_keys holds a key with a vertical tab, form feed or carriage return inside it, which OpenSSH may read as a valid key; edit that line by hand"
    assert_line "$(authorized_keys_error)"
    cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (a scan stream cut after a stored match fails)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  mkdir -p "$LINKED_DIR/sed"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nhead -n 2 | /bin/sed "$@"\n' >"$LINKED_DIR/sed/sed"
  chmod 0755 "$LINKED_DIR/sed/sed"
  # the first line stores the fingerprint outside a command option, the second is the end record earlier versions of this change used, the third is the MD5 line of the same key
  {
    printf 'environment="FINGERPRINT=%s x" %s %s hand-edited\n' "$(sha256_of key_k)" "$(key_type key_k)" "$(key_blob key_k)"
    printf '#sshcommand-scan-end\n'
    printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/lines"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  # the scan (fn-run-as-user USER /bin/sh -c SCRIPT sh FILE ALGORITHM ...) runs with a sed that only gets the first two lines of its input
  run_with_stub "fn-run-as-user() { if [[ \"\$7\" == sha256 ]]; then shift; PATH=\"$LINKED_DIR/sed:\$PATH\" \"\$@\"; return; fi; real-run-as-user \"\$@\"; }" \
    sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  assert_failure
  assert_line "The scan of /home/${TEST_USER}/.ssh/authorized_keys stopped before the end of the file"
  assert_line "$(authorized_keys_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"

  # a file that already holds this run's end record fails
  {
    cat "$TEST_KEY_DIR/lines"
    printf '#sshcommand-scan-end-00112233445566778899aabbccddeeff\n'
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run_with_stub 'od() { echo " 00 11 22 33 44 55 66 77 88 99 aa bb cc dd ee ff"; }' \
    sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  assert_failure
  assert_line "/home/${TEST_USER}/.ssh/authorized_keys already holds the end record of the scan"
  assert_line "$(authorized_keys_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"

  # the whole stream removes both lines of the key and keeps the comment
  cp "$TEST_KEY_DIR/lines" "$authorized_keys"
  sed -n 2p "$TEST_KEY_DIR/lines" >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (MD5 unavailable still stops at a key with a vertical tab, form feed or carriage return inside)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" blob separator
  create_test_key key_k
  create_test_key key_s
  blob="$(key_blob key_s)"
  mkdir -p "$LINKED_DIR"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\ncase " $* " in *" md5 "*) echo "MD5 not allowed in FIPS mode" >&2; exit 255 ;; esac\nexec /usr/bin/ssh-keygen "$@"\n' >"$LINKED_DIR/ssh-keygen"
  chmod 0755 "$LINKED_DIR/ssh-keygen"

  for separator in $'\v' $'\f' $'\r'; do
    {
      printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
      printf 'command="FINGERPRINT=%s NAME=\\"split\\" x" %s %s%s%s split\n' "$(md5_hex key_s)" "$(key_type key_s)" "${blob:0:20}" "$separator" "${blob:20}"
    } >"$authorized_keys"
    cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
    run_with_stub "fn-run-as-user() { if [[ \"\$7\" == md5 ]]; then shift; PATH=\"$LINKED_DIR:\$PATH\" \"\$@\"; return; fi; real-run-as-user \"\$@\"; }" \
      sshcommand-acl-remove-by-fingerprint "$TEST_USER" "MD5:$(md5_hex key_k)"
    assert_failure
    assert_line "/home/${TEST_USER}/.ssh/authorized_keys holds a key with a vertical tab, form feed or carriage return inside it, which OpenSSH may read as a valid key; edit that line by hand"
    assert_line "$(authorized_keys_error)"
    cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (a key only in a line without a FINGERPRINT= command is not found by its key)" {
  # baseline: passes on earlier versions of this change too, and pins that the scan never reads the key of a line without a FINGERPRINT= command
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  printf 'environment="FINGERPRINT=%s x" %s %s hand-edited\n' "$(md5_hex key_k)" "$(key_type key_k)" "$(key_blob key_k)" >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  echo "output: $output"
  echo "status: $status"
  assert_failure "No key with fingerprint $(sha256_of key_k) is authorized for $TEST_USER"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

# expects acl-remove-by-fingerprint for $1 to fail as no key is authorized, with authorized_keys unchanged
remove_by_fingerprint_not_found() {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/unchanged_keys"
  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$1"
  echo "acl-remove-by-fingerprint $1: status $status, output: $output"
  assert_failure "No key with fingerprint $(fingerprint_as_named "$1") is authorized for $TEST_USER"
  cmp "$TEST_KEY_DIR/unchanged_keys" "$authorized_keys" || flunk "acl-remove-by-fingerprint $1 changed authorized_keys"
}

# prints the fingerprint as acl-remove-by-fingerprint names it: an MD5 value with its MD5: prefix
fingerprint_as_named() {
  if [[ "$1" == SHA256:* ]] || [[ "$1" == MD5:* ]]; then
    echo "$1"
  else
    echo "MD5:$1"
  fi
}

@test "(core) sshcommand acl-remove-by-fingerprint (key comments do not remove other keys)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" alice_md5 alice_sha256
  create_test_key key_alice
  create_test_key key_mallory
  alice_md5="$(md5_hex key_alice)"
  alice_sha256="$(sha256_of key_alice)"
  # the key submitter's comment holds the fingerprint of alice's key in every stored form
  printf '%s\n' "$(managed_line "$(sha256_of key_mallory)" mallory key_mallory "x \"FINGERPRINT=$alice_sha256 y \"FINGERPRINT=$alice_md5 z \"FINGERPRINT=MD5:$alice_md5 w")" >"$TEST_KEY_DIR/expected_keys"

  local stored value
  for stored in "$alice_sha256" "$alice_md5"; do
    for value in "$alice_sha256" "MD5:$alice_md5" "$alice_md5"; do
      {
        printf '%s\n' "$(managed_line "$stored" alice key_alice)"
        cat "$TEST_KEY_DIR/expected_keys"
      } >"$authorized_keys"
      remove_by_fingerprint_and_expect "$value"
    done
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (a fingerprint outside the start of a command or environment option is not found)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" md5 sha256
  create_test_key key_absent
  create_test_key key_m
  md5="$(md5_hex key_absent)"
  sha256="$(sha256_of key_absent)"

  local line value
  for value in "$sha256" "$md5" "MD5:$md5"; do
    # a key comment, a key added without options, a comment line, and the quoted value of another option
    for line in \
      "$(managed_line "$(sha256_of key_m)" m key_m "x \"FINGERPRINT=$value y")" \
      "$(key_type key_m) $(key_blob key_m) command=\"FINGERPRINT=$value x\"" \
      "# command=\"FINGERPRINT=$value x\" $(key_type key_m) $(key_blob key_m)" \
      "environment=\"X=\\\"FINGERPRINT=$value y\\\"\" $(key_type key_m) $(key_blob key_m)"; do
      printf '%s\n' "$line" >"$authorized_keys"
      remove_by_fingerprint_not_found "$value"
    done
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (commented-out lines are not read)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" commented
  create_test_key key_k
  create_test_key key_o

  # sshd skips a line whose first byte after spaces and tabs is #; each line stores a fingerprint of K and holds its readable key
  local prefix stored
  for prefix in '#' ' #' $'\t#'; do
    for stored in "$(sha256_of key_k)" "$(md5_hex key_k)"; do
      printf '%sno-pty,%s\n' "$prefix" "$(managed_line "$stored" k key_k)" >"$authorized_keys"
      remove_by_fingerprint_not_found "$(sha256_of key_k)"
    done
  done

  # a commented-out line is kept beside the removed line of the same key
  commented="$(printf '#no-pty,%s' "$(managed_line "$(sha256_of key_k)" k key_k)")"
  {
    printf '%s\n' "$commented"
    printf '%s\n' "$(managed_line "$(sha256_of key_o)" o key_o sentinel)"
  } >"$TEST_KEY_DIR/expected_keys"
  {
    printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
    cat "$TEST_KEY_DIR/expected_keys"
  } >"$authorized_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"
}

@test "(core) sshcommand acl-add (a commented-out line is not a duplicate)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_k
  printf '#no-pty,%s\n' "$(managed_line "$(sha256_of key_k)" k key_k)" >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run sshcommand acl-add "$TEST_USER" k "${TEST_KEY_DIR}/key_k.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success "$(sha256_of key_k)"
  assert_appended_key "$TEST_KEY_DIR/expected_keys" k key_k
}

@test "(core) sshcommand acl-remove-by-fingerprint (a line added during the rewrite with the fingerprint in its comment is not the key)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_named_key k key_k
  create_test_key key_m
  printf '%s\n' "$(managed_line "$(sha256_of key_m)" m key_m "\"FINGERPRINT=$(sha256_of key_k) x")" >"$TEST_KEY_DIR/expected_keys"

  # the rewrite (fn-run-as-user USER env LC_ALL=C sed ...) is followed by another writer adding a key whose comment holds the fingerprint
  run_with_stub "fn-run-as-user() { real-run-as-user \"\$@\" || return; if [[ \"\$2\" == env ]] && [[ \"\$4\" == sed ]]; then cat \"$TEST_KEY_DIR/expected_keys\" >>\"$authorized_keys\"; fi; }" \
    sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_k)"
  assert_success ""
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not as expected"
}

@test "(core) sshcommand acl-remove-by-fingerprint (stored fingerprints in every forced command form)" {
  # baseline: main removes these lines by their stored text too; each form is removed on its own, with a key ssh-keygen cannot read, so only the stored fingerprint can match
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" damaged='AAAAC3NzaC1lZDI1NTE5AAAAIXXX' current fingerprint md5 name
  create_test_key key_o
  create_test_key key_x
  fingerprint="$(sha256_of key_x)"
  md5="$(md5_hex key_x)"
  printf '%s\n' "$(managed_line "$(sha256_of key_o)" o key_o sentinel)" >"$TEST_KEY_DIR/expected_keys"

  # the forced command acl-add writes now, with the key replaced by one ssh-keygen cannot read
  cp "$TEST_KEY_DIR/expected_keys" "$authorized_keys"
  run sshcommand acl-add "$TEST_USER" x "${TEST_KEY_DIR}/key_x.pub"
  assert_success "$fingerprint"
  current="$(tail -n 1 "$authorized_keys")"
  current="${current/"$(key_blob key_x)"/$damaged}"

  local line
  # shellcheck disable=SC2016
  for line in \
    "$(printf 'command="FINGERPRINT=%s NAME=x `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",%s ssh-ed25519 %s x' "$fingerprint" "$TEST_USER" "$DEFAULT_ALLOWED_KEYS" "$damaged")" \
    "$(printf 'command="FINGERPRINT=%s NAME=\\"x\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",%s ssh-ed25519 %s x' "$fingerprint" "$TEST_USER" "$DEFAULT_ALLOWED_KEYS" "$damaged")" \
    "$(printf 'command="FINGERPRINT=%s NAME=\\"x\\" `set -f; if c=$(cat '"'"'/home/%s/.sshcommand'"'"' 2>/dev/null) && set -- $(printf %%s \\"$c\\") && [ $# -gt 0 ]; then printf %%s \\"$c\\"; else echo false; fi` $SSH_ORIGINAL_COMMAND",%s ssh-ed25519 %s x' "$fingerprint" "$TEST_USER" "$DEFAULT_ALLOWED_KEYS" "$damaged")" \
    "$current" \
    "no-pty,$current" \
    "  $current" \
    "Command=${current#command=}" \
    "No-Pty,from=\"10.0.0.1,10.0.0.2\",CoMmAnD=${current#command=}" \
    "$(printf 'command="FINGERPRINT=MD5:%s NAME=\\"x\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",%s ssh-ed25519 %s x' "$md5" "$TEST_USER" "$DEFAULT_ALLOWED_KEYS" "$damaged")"; do
    {
      printf '%s\n' "$line"
      cat "$TEST_KEY_DIR/expected_keys"
    } >"$authorized_keys"
    name="$fingerprint"
    if [[ "$line" == *"FINGERPRINT=MD5:"* ]]; then
      name="$md5"
    fi
    remove_by_fingerprint_and_expect "$name"
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (a line whose options a quoted name broke)" {
  # baseline: main removes it by its stored text too; only the pattern anchored at the start of the line matches it, since its options cannot be read and so neither can its key
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_stored_key 'a"\ b' key_v
  create_test_key key_o
  printf '%s\n' "$(managed_line "$(sha256_of key_o)" o key_o sentinel)" >"$TEST_KEY_DIR/expected_keys"
  cat "$TEST_KEY_DIR/expected_keys" >>"$authorized_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_v)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (a fingerprint stored at the start of an environment option)" {
  # baseline: main removes these lines by their stored text too
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" env_line
  create_test_key key_k
  create_test_key key_o
  env_line="$(printf 'no-pty,Environment="FINGERPRINT=%s x",from="a b" %s %s hand-edited' "$(sha256_of key_k)" "$(key_type key_k)" "$(key_blob key_k)")"

  # the only line of the key
  printf '%s\n' "$env_line" >"$authorized_keys"
  : >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"

  # the keyword in capitals, whose I has no other case in the C locale
  printf 'ENVIRONMENT="FINGERPRINT=%s x" %s %s hand-edited\n' "$(sha256_of key_k)" "$(key_type key_k)" "$(key_blob key_k)" >"$authorized_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"

  # beside a line acl-add wrote for the same key
  printf '%s\n' "$(managed_line "$(sha256_of key_o)" o key_o sentinel)" >"$TEST_KEY_DIR/expected_keys"
  {
    printf '%s\n' "$env_line"
    printf '%s\n' "$(managed_line "$(md5_hex key_k)" k key_k)"
    cat "$TEST_KEY_DIR/expected_keys"
  } >"$authorized_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_k)"
}

@test "(core) sshcommand acl-remove-by-fingerprint (the check after the rewrite finds every stored form)" {
  # baseline: main finds these lines by their stored text too; each appended line holds a key ssh-keygen cannot read, so only one stored fingerprint pattern matches it
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" damaged='AAAAC3NzaC1lZDI1NTE5AAAAIXXX' fingerprint
  create_test_key key_k
  fingerprint="$(sha256_of key_k)"
  # shellcheck disable=SC2016
  {
    printf 'no-pty,command="FINGERPRINT=%s NAME=\\"x\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND" ssh-ed25519 %s options-first\n' "$fingerprint" "$damaged"
    printf 'command="FINGERPRINT=%s NAME=\\"a"\\ b\\" `cat /dev/null` $SSH_ORIGINAL_COMMAND",no-pty ssh-ed25519 %s broken\n' "$fingerprint" "$damaged"
    printf 'environment="FINGERPRINT=%s x" ssh-ed25519 %s environment\n' "$fingerprint" "$damaged"
  } >"$TEST_KEY_DIR/appended"

  local number
  for number in 1 2 3; do
    sed -n "${number}p" "$TEST_KEY_DIR/appended" >"$TEST_KEY_DIR/line"
    printf '%s\n' "$(managed_line "$fingerprint" k key_k)" >"$authorized_keys"
    # the rewrite (fn-run-as-user USER env LC_ALL=C sed ...) is followed by another writer adding the line
    run_with_stub "fn-run-as-user() { real-run-as-user \"\$@\" || return; if [[ \"\$2\" == env ]] && [[ \"\$4\" == sed ]]; then cat \"$TEST_KEY_DIR/line\" >>\"$authorized_keys\"; fi; }" \
      sshcommand-acl-remove-by-fingerprint "$TEST_USER" "$fingerprint"
    echo "appended line $number: $(cat "$TEST_KEY_DIR/line")"
    assert_failure "The key with fingerprint $fingerprint is still authorized for $TEST_USER: authorized_keys changed during the removal, run the command again"
  done
}

# creates the test key $1 and replaces the comment of its public key with $2
create_test_key_with_comment() {
  local type blob
  create_test_key "$1"
  read -r type blob _ <"${TEST_KEY_DIR}/$1.pub"
  printf '%s %s %s\n' "$type" "$blob" "$2" >"${TEST_KEY_DIR}/$1.pub"
}

# prints the text output line of list for the fingerprint $1, the name $2 and the options $3
list_text_line() {
  printf '%s NAME="%s" SSHCOMMAND_ALLOWED_KEYS="%s"\n' "$1" "$2" "$3"
}

# prints the compact JSON array of list entries given as groups of four arguments: fingerprint, name, options and public key
list_json() {
  jq -cn '[$ARGS.positional as $a | range(0; $a | length; 4) as $i | { "fingerprint": $a[$i], "name": $a[$i + 1], "SSHCOMMAND_ALLOWED_KEYS": $a[$i + 2], "public-key": $a[$i + 3] }]' --args "$@"
}

# runs list with the arguments $2... and SSHCOMMAND_IGNORE_LIST_WARNINGS=$1, keeping its stderr in $TEST_KEY_DIR/stderr
list_with_stderr() {
  # shellcheck disable=SC2016
  run bash -c 'SSHCOMMAND_IGNORE_LIST_WARNINGS="$1" && export SSHCOMMAND_IGNORE_LIST_WARNINGS && shift && sshcommand list "$@" 2>"$0"' "$TEST_KEY_DIR/stderr" "$1" "${@:2}"
  echo "list ${*:2} with SSHCOMMAND_IGNORE_LIST_WARNINGS=$1: status $status, output: $output, stderr: $(cat "$TEST_KEY_DIR/stderr")"
}

# prints the warning list gives for the line $1 it cannot read
list_skip_warning() {
  echo "/home/${TEST_USER}/.ssh/authorized_keys line $1 holds a FINGERPRINT= command that list cannot read, skipping it; remove its key with acl-remove-by-fingerprint or edit the line by hand"
}

# prints the warning list gives for the line $1 that stores a fingerprint in an environment option and has no FINGERPRINT= command
list_environment_warning() {
  echo "/home/${TEST_USER}/.ssh/authorized_keys line $1 stores a fingerprint in an environment option, not in a FINGERPRINT= command, so list does not show it; remove its key with acl-remove-by-fingerprint or edit the line by hand"
}

# prints the list warnings in $TEST_KEY_DIR/stderr other than those of the ssh-keygen check
list_parse_warnings() {
  grep -v ' failed ssh-keygen check' "$TEST_KEY_DIR/stderr" || true
}

@test "(core) sshcommand list (options before command=, leading blanks and the keyword in any case)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line id index quoted='from="10.0.0.1,10.0.0.2",environment="X=y z"' entries=()
  for id in spaces tab case options quoted after; do
    create_test_key "key_$id"
  done
  {
    printf '  %s\n' "$(managed_line "$(sha256_of key_spaces)" spaces key_spaces)"
    printf '\t%s\n' "$(managed_line "$(sha256_of key_tab)" tab key_tab)"
    line="$(managed_line "$(sha256_of key_case)" case key_case)"
    printf 'Command=%s\n' "${line#command=}"
    printf 'no-pty,%s\n' "$(managed_line "$(sha256_of key_options)" options key_options)"
    printf '%s,%s\n' "$quoted" "$(managed_line "$(sha256_of key_quoted)" quoted key_quoted)"
    line="$(managed_line "$(sha256_of key_after)" after key_after)"
    printf 'no-pty,%s\n' "${line/\",$DEFAULT_ALLOWED_KEYS /\" }"
  } >"$authorized_keys"

  entries=(
    "$(sha256_of key_spaces)" spaces "$DEFAULT_ALLOWED_KEYS" "$(key_type key_spaces) $(key_blob key_spaces)"
    "$(sha256_of key_tab)" tab "$DEFAULT_ALLOWED_KEYS" "$(key_type key_tab) $(key_blob key_tab)"
    "$(sha256_of key_case)" case "$DEFAULT_ALLOWED_KEYS" "$(key_type key_case) $(key_blob key_case)"
    "$(sha256_of key_options)" options "no-pty,$DEFAULT_ALLOWED_KEYS" "$(key_type key_options) $(key_blob key_options)"
    "$(sha256_of key_quoted)" quoted "$quoted,$DEFAULT_ALLOWED_KEYS" "$(key_type key_quoted) $(key_blob key_quoted)"
    "$(sha256_of key_after)" after no-pty "$(key_type key_after) $(key_blob key_after)"
  )
  list_with_stderr false "$TEST_USER"
  assert_success "$(
    for ((index = 0; index < ${#entries[@]}; index += 4)); do
      list_text_line "${entries[index]}" "${entries[index + 1]}" "${entries[index + 2]}"
    done
  )"
  assert_equal "" "$(cat "$TEST_KEY_DIR/stderr")"
  assert_equal "$(list_json "${entries[@]}")" "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"

  run sshcommand list "$TEST_USER" options
  assert_success "$(list_text_line "${entries[12]}" options "${entries[14]}")"
  assert_equal "$(list_json "${entries[@]:16:4}")" "$(sshcommand list "$TEST_USER" quoted json)"
}

@test "(core) sshcommand list (a fingerprint in an environment option is reported, not listed)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line id
  for id in good space closed command first last; do
    create_test_key "key_$id"
  done
  {
    printf '%s\n' "$(managed_line "$(sha256_of key_good)" good key_good)"
    printf 'environment="FINGERPRINT=%s x" %s %s\n' "$(sha256_of key_space)" "$(key_type key_space)" "$(key_blob key_space)"
    printf 'environment="FINGERPRINT=%s" %s %s\n' "$(sha256_of key_closed)" "$(key_type key_closed)" "$(key_blob key_closed)"
    printf 'no-pty,environment="FINGERPRINT=%s",command="/bin/true" %s %s\n' "$(sha256_of key_command)" "$(key_type key_command)" "$(key_blob key_command)"
    # with a FINGERPRINT= command too, the line is listed from its command, the environment option before or after it
    printf 'environment="FINGERPRINT=%s x",%s\n' "$(sha256_of key_good)" "$(managed_line "$(sha256_of key_first)" first key_first)"
    line="$(managed_line "$(sha256_of key_last)" last key_last)"
    printf '%s\n' "${line/,$DEFAULT_ALLOWED_KEYS /,$DEFAULT_ALLOWED_KEYS,environment=\"FINGERPRINT=$(sha256_of key_good)\" }"
  } >"$authorized_keys"

  local entries=(
    "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS" "$(key_type key_good) $(key_blob key_good)"
    "$(sha256_of key_first)" first "environment=\"FINGERPRINT=$(sha256_of key_good) x\",$DEFAULT_ALLOWED_KEYS" "$(key_type key_first) $(key_blob key_first)"
    "$(sha256_of key_last)" last "$DEFAULT_ALLOWED_KEYS,environment=\"FINGERPRINT=$(sha256_of key_good)\"" "$(key_type key_last) $(key_blob key_last)"
  )
  local warnings
  warnings="$(for line in 2 3 4; do list_environment_warning "$line"; done)"
  list_with_stderr false "$TEST_USER"
  assert_success "$(
    list_text_line "${entries[0]}" good "${entries[2]}"
    list_text_line "${entries[4]}" first "${entries[6]}"
    list_text_line "${entries[8]}" last "${entries[10]}"
  )"
  assert_equal "$warnings" "$(cat "$TEST_KEY_DIR/stderr")"
  list_with_stderr false "$TEST_USER" "" json
  assert_success
  assert_equal "$(list_json "${entries[@]}")" "$(jq -cM . <<<"$output")"
  assert_equal "$warnings" "$(cat "$TEST_KEY_DIR/stderr")"

  # the warning is true: acl-remove-by-fingerprint removes each of those lines
  for id in space closed command; do
    cp "$authorized_keys" "$TEST_KEY_DIR/before"
    grep -vF "$(key_blob "key_$id")" "$TEST_KEY_DIR/before" >"$TEST_KEY_DIR/expected_keys"
    remove_by_fingerprint_and_expect "$(sha256_of "key_$id")"
  done
}

@test "(core) sshcommand list (fields come only from the command option whatever the other options hold)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" alice_fp options
  create_test_key key_alice
  create_test_key key_mallory
  alice_fp="$(sha256_of key_alice)"
  options="environment=\"FINGERPRINT=$alice_fp NAME=\\\"alice\\\" x\",from=\"a b\""
  # shellcheck disable=SC2016
  printf '%s,%s\n' "$options" "$(managed_line "$(sha256_of key_mallory)" mallory key_mallory "command=\"FINGERPRINT=$alice_fp NAME=\\\"alice\\\" \`cat x\`\"")" >"$authorized_keys"

  run sshcommand list "$TEST_USER"
  echo "output: $output"
  assert_success "$(list_text_line "$(sha256_of key_mallory)" mallory "$options,$DEFAULT_ALLOWED_KEYS")"
  # shellcheck disable=SC2016
  assert_equal \
    "$(list_json "$(sha256_of key_mallory)" mallory "$options,$DEFAULT_ALLOWED_KEYS" "$(key_type key_mallory) $(key_blob key_mallory) command=\"FINGERPRINT=$alice_fp NAME=\\\"alice\\\" \`cat x\`\"")" \
    "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"
  run sshcommand list "$TEST_USER" alice
  assert_failure ""
  assert_equal "[]" "$(sshcommand list "$TEST_USER" alice json)"
}

@test "(core) sshcommand list (unquoted names only at the start of the line, and unreadable lines with the keyword in any case)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line
  save_legacy_line spaces deploy
  save_legacy_line options deploy
  save_legacy_line case deploy
  create_test_key key_broken
  {
    printf '  %s\n' "$(cat "$TEST_KEY_DIR/line_spaces")"
    printf 'no-pty,%s\n' "$(cat "$TEST_KEY_DIR/line_options")"
    line="$(cat "$TEST_KEY_DIR/line_case")"
    printf 'Command=%s\n' "${line#command=}"
    # options a name with a quote broke, which sshd refuses
    printf 'Command="FINGERPRINT=%s NAME=\\"a"\\ b\\" x" %s %s\n' "$(sha256_of key_broken)" "$(key_type key_broken)" "$(key_blob key_broken)"
  } >"$authorized_keys"

  list_with_stderr true "$TEST_USER"
  assert_success ""
  assert_equal "$(for line in 1 2 3 4; do list_skip_warning "$line"; done)" "$(list_parse_warnings)"
}

@test "(core) sshcommand acl-add (the duplicate name check finds names after blanks, other options or Command=)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line id
  for id in stored new comment other mixed; do
    create_test_key "key_$id"
  done
  line="$(managed_line "$(sha256_of key_stored)" target key_stored)"
  # shellcheck disable=SC2016
  for line in \
    "  $line" \
    $'\t'"$line" \
    "Command=${line#command=}" \
    "no-pty,$line" \
    "$(printf 'Command="FINGERPRINT=%s NAME=\\"target\\" x"\\ y" %s %s' "$(sha256_of key_stored)" "$(key_type key_stored)" "$(key_blob key_stored)")"; do
    printf '%s\n' "$line" >"$authorized_keys"
    run sshcommand acl-add "$TEST_USER" target "${TEST_KEY_DIR}/key_new.pub"
    echo "acl-add target beside [$line]: status $status, output: $output"
    assert_failure "Duplicate ssh key name"
    assert_equal "$line" "$(cat "$authorized_keys")"
  done

  # the name in a comment line, a key comment or another option's value after the command option does not block it; the last line, after Command=, is new here, and the others are baselines
  {
    printf '# %s\n' "$(managed_line "$(sha256_of key_stored)" target key_stored)"
    printf '%s NAME=\\"target\\" \n' "$(cat "${TEST_KEY_DIR}/key_comment.pub")"
    printf 'no-pty,command="FINGERPRINT=%s",environment="A=b NAME=\\"target\\" x" %s %s\n' "$(sha256_of key_other)" "$(key_type key_other)" "$(key_blob key_other)"
    printf 'Command="FINGERPRINT=%s",environment="A=b NAME=\\"target\\" x" %s %s\n' "$(sha256_of key_mixed)" "$(key_type key_mixed)" "$(key_blob key_mixed)"
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run sshcommand acl-add "$TEST_USER" target "${TEST_KEY_DIR}/key_new.pub"
  echo "acl-add target: status $status, output: $output"
  assert_success "$(sha256_of key_new)"
  assert_appended_key "$TEST_KEY_DIR/expected_keys" target key_new
}

@test "(core) sshcommand acl-add (the fingerprint check finds a fingerprint in an environment option)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" fingerprint line
  create_test_key key_o
  create_test_key key_v
  fingerprint="$(sha256_of key_v)"
  # the lines store the fingerprint of V with the key of O, so only the fingerprint check can see them: followed by a space, closed by the quote, and beside another command
  for line in \
    "environment=\"FINGERPRINT=$fingerprint x\" $(key_type key_o) $(key_blob key_o)" \
    "environment=\"FINGERPRINT=$fingerprint\" $(key_type key_o) $(key_blob key_o)" \
    "no-pty,Environment=\"FINGERPRINT=$fingerprint\",command=\"/bin/true\" $(key_type key_o) $(key_blob key_o)"; do
    printf '%s\n' "$line" >"$authorized_keys"
    run sshcommand acl-add "$TEST_USER" v "${TEST_KEY_DIR}/key_v.pub"
    echo "acl-add v beside [$line]: status $status, output: $output"
    assert_failure "Duplicate ssh public key specified"
    assert_equal "$line" "$(cat "$authorized_keys")"
  done

  # a longer value that only starts with the fingerprint is another fingerprint
  line="environment=\"FINGERPRINT=${fingerprint}x\" $(key_type key_o) $(key_blob key_o)"
  printf '%s\n' "$line" >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run sshcommand acl-add "$TEST_USER" v "${TEST_KEY_DIR}/key_v.pub"
  echo "acl-add v beside [$line]: status $status, output: $output"
  assert_success "$fingerprint"
  assert_appended_key "$TEST_KEY_DIR/expected_keys" v key_v
}

@test "(core) sshcommand list and acl-remove (every listed name removes its line)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line name
  add_named_key plain key_plain
  create_test_key key_spaces
  create_test_key key_case
  create_test_key key_options
  create_test_key key_escaped
  {
    printf '  %s\n' "$(managed_line "$(sha256_of key_spaces)" spaces key_spaces)"
    line="$(managed_line "$(sha256_of key_case)" case key_case)"
    printf 'Command=%s\n' "${line#command=}"
    printf 'no-pty,%s\n' "$(managed_line "$(sha256_of key_options)" options key_options)"
    # a fingerprint with an escaped quote after other options, which acl-remove does not read as a fingerprint, so list does not show the name
    printf 'no-pty,%s\n' "$(managed_line 'a\"b' escaped key_escaped)"
  } >>"$authorized_keys"

  list_with_stderr false "$TEST_USER" "" json
  assert_success
  assert_equal "$(list_skip_warning 5)" "$(cat "$TEST_KEY_DIR/stderr")"
  assert_equal "plain spaces case options" "$(jq -r '[.[].name] | join(" ")' <<<"$output")"
  for name in plain spaces case options; do
    grep -vF "NAME=\\\"$name\\\" " "$authorized_keys" >"$TEST_KEY_DIR/expected_keys"
    run sshcommand acl-remove "$TEST_USER" "$name"
    echo "acl-remove $name: status $status, output: $output"
    assert_success ""
    cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "acl-remove $name did not remove exactly its line"
  done
  assert_equal "no-pty,$(managed_line 'a\"b' escaped key_escaped)" "$(cat "$authorized_keys")"
}

@test "(core) fn-key-options-pattern (the patterns built on fn-key-options-prefix are unchanged)" {
  # baseline: the hashes of the patterns main printed before fn-key-options-prefix was split out
  assert_equal "cafa9a773cad3e0cbc8ec587a028388922dd41797fdbd81257dfca08b1e58589  -" "$(bash -c 'source /usr/local/bin/sshcommand && fn-key-options-pattern' | sha256sum)"
  assert_equal "92ce27e76e5291be9305e7950c6917a59b4d90889a26026db2ecdcf0127c4972  -" "$(bash -c 'source /usr/local/bin/sshcommand && fn-key-options-pattern "\"FINGERPRINT=" environment' | sha256sum)"
  assert_equal "17f583828f963ef37bca03ebfb21030b2f2a4a3c2312a24525135eda2ef0b6bf  -" "$(bash -c 'source /usr/local/bin/sshcommand && fn-key-options-pattern "\""' | sha256sum)"
}

@test "(core) sshcommand list (key comments do not change the listed fields)" {
  add_named_key alice key_alice
  local alice_fp
  alice_fp="$(sha256_of key_alice)"
  create_test_key_with_comment key_mallory "x\", \"name\": \"alice\", \"fingerprint\": \"$alice_fp"
  create_test_key_with_comment key_bob 'x",restrict,no-pty '
  create_test_key_with_comment key_carol 'a"b'
  create_test_key_with_comment key_dave "c:\\\\dir\\\\\" command=\"FINGERPRINT=$alice_fp NAME=\\\"alice\\\" \`cat /x\` \$SSH_ORIGINAL_COMMAND\",restrict x\\"
  local name
  for name in mallory bob carol dave; do
    run sshcommand acl-add "$TEST_USER" "$name" "${TEST_KEY_DIR}/key_$name.pub"
    echo "acl-add $name: status $status, output: $output"
    assert_success "$(sha256_of "key_$name")"
  done

  run sshcommand list "$TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_success "$(
    list_text_line "$alice_fp" alice "$DEFAULT_ALLOWED_KEYS"
    for name in mallory bob carol dave; do
      list_text_line "$(sha256_of "key_$name")" "$name" "$DEFAULT_ALLOWED_KEYS"
    done
  )"

  local entries=("$alice_fp" alice "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_alice.pub")")
  for name in mallory bob carol dave; do
    entries+=("$(sha256_of "key_$name")" "$name" "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_$name.pub")")
  done
  assert_equal "$(list_json "${entries[@]}")" "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"
  assert_equal "$(list_json "${entries[@]:0:4}")" "$(sshcommand list "$TEST_USER" alice json)"
  assert_equal "$(list_json "${entries[@]:4:4}")" "$(sshcommand list "$TEST_USER" mallory json)"
  # the filter dokku's ssh-keys:list applies to the unfiltered JSON
  assert_equal "$(list_json "${entries[@]:4:4}")" "$(sshcommand list "$TEST_USER" "" json | jq -cM --arg name mallory '[.[] | select(.name == $name)]')"
  assert_equal "$(list_json "${entries[@]:16:4}")" "$(sshcommand list "$TEST_USER" dave json)"
}

@test "(core) sshcommand list (options with quoted commas and spaces)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" options='from="10.0.0.1,10.0.0.2",environment="X=y z",no-pty'
  create_test_key key_opts
  create_test_key key_empty
  create_test_key key_nocomma
  create_test_key key_tab
  run bash -c "SSHCOMMAND_ALLOWED_KEYS='$options' sshcommand acl-add $TEST_USER opts ${TEST_KEY_DIR}/key_opts.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success
  # shellcheck disable=SC2016
  {
    printf 'command="FINGERPRINT=%s NAME=\\"empty\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND", %s\n' "$(sha256_of key_empty)" "$TEST_USER" "$(cat "${TEST_KEY_DIR}/key_empty.pub")"
    printf 'command="FINGERPRINT=%s NAME=\\"nocomma\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND" %s\n' "$(sha256_of key_nocomma)" "$TEST_USER" "$(cat "${TEST_KEY_DIR}/key_nocomma.pub")"
    printf 'command="FINGERPRINT=%s NAME=\\"tab\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",no-pty\t%s\n' "$(sha256_of key_tab)" "$TEST_USER" "$(cat "${TEST_KEY_DIR}/key_tab.pub")"
  } >>"$authorized_keys"

  run sshcommand list "$TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_success "$(
    list_text_line "$(sha256_of key_opts)" opts "$options"
    list_text_line "$(sha256_of key_empty)" empty ""
    list_text_line "$(sha256_of key_nocomma)" nocomma ""
    list_text_line "$(sha256_of key_tab)" tab no-pty
  )"

  assert_equal \
    "$(list_json \
      "$(sha256_of key_opts)" opts "$options" "$(cat "${TEST_KEY_DIR}/key_opts.pub")" \
      "$(sha256_of key_empty)" empty "" "$(cat "${TEST_KEY_DIR}/key_empty.pub")" \
      "$(sha256_of key_nocomma)" nocomma "" "$(cat "${TEST_KEY_DIR}/key_nocomma.pub")" \
      "$(sha256_of key_tab)" tab no-pty "$(cat "${TEST_KEY_DIR}/key_tab.pub")")" \
    "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"
}

@test "(core) sshcommand list (names are shown and filtered exactly)" {
  local names=('back\slash' 'q\"uote' 'ends\' dep deploy Deploy 'de*' '[d]eploy' 'a\" b') name index=0 entries=()
  for name in "${names[@]}"; do
    index=$((index + 1))
    # names with a backslash are stored as older versions stored them, since acl-add now refuses them
    if [[ "$name" == *\\* ]]; then
      add_stored_key "$name" "key_$index"
    else
      add_named_key "$name" "key_$index"
    fi
    entries+=("$(sha256_of "key_$index")" "$name" "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_$index.pub")")
  done

  assert_equal "$(list_json "${entries[@]}")" "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"
  index=0
  for name in "${names[@]}"; do
    run sshcommand list "$TEST_USER" "$name"
    echo "list $name: status $status, output: $output"
    assert_success "$(list_text_line "${entries[index * 4]}" "$name" "$DEFAULT_ALLOWED_KEYS")"
    assert_equal "$(list_json "${entries[@]:index*4:4}")" "$(sshcommand list "$TEST_USER" "$name" json)"
    index=$((index + 1))
  done

  for name in 'back' 'DEPLOY' 'de' 'q\' 'a\'; do
    run sshcommand list "$TEST_USER" "$name"
    echo "list $name: status $status, output: $output"
    assert_failure ""
    assert_equal "[]" "$(sshcommand list "$TEST_USER" "$name" json)"
  done
}

@test "(core) sshcommand list (unquoted names end where acl-remove ends them)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key_with_comment key_legacy 'x `y",z'
  legacy_template_line deploy "${TEST_KEY_DIR}/key_legacy.pub" >"$TEST_KEY_DIR/line_legacy"
  save_legacy_line space 'deploy blue'
  # shellcheck disable=SC2016
  save_legacy_line cat 'deploy `cat /a/.sshcommand` y'
  saved_lines legacy space cat >"$authorized_keys"

  run sshcommand list "$TEST_USER"
  echo "output: $output"
  echo "status: $status"
  # shellcheck disable=SC2016
  assert_success "$(
    list_text_line "$(sha256_of key_legacy)" deploy "$DEFAULT_ALLOWED_KEYS"
    list_text_line "$(sha256_of key_space)" 'deploy blue' "$DEFAULT_ALLOWED_KEYS"
    list_text_line "$(sha256_of key_cat)" 'deploy `cat /a/.sshcommand` y' "$DEFAULT_ALLOWED_KEYS"
  )"
  # shellcheck disable=SC2016
  assert_equal \
    "$(list_json \
      "$(sha256_of key_legacy)" deploy "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_legacy.pub")" \
      "$(sha256_of key_space)" 'deploy blue' "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_space.pub")" \
      "$(sha256_of key_cat)" 'deploy `cat /a/.sshcommand` y' "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_cat.pub")")" \
    "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"

  # every shown name removes exactly its own line
  # shellcheck disable=SC2016
  remove_and_expect 'deploy `cat /a/.sshcommand` y' legacy space
  remove_and_expect 'deploy blue' legacy
  remove_and_expect deploy
}

@test "(core) sshcommand list (lines it cannot read are skipped with a warning)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" good
  add_named_key good key_good
  good="$(list_text_line "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS")"
  create_test_key key_nocommand
  save_legacy_line options deploy no-pty
  save_legacy_line tab deploy
  sed -i "s/$DEFAULT_ALLOWED_KEYS /$DEFAULT_ALLOWED_KEYS\t/" "$TEST_KEY_DIR/line_tab"
  save_legacy_line quote '\"x'
  save_legacy_line extra deploy
  # shellcheck disable=SC2016
  sed -i 's/ \$SSH_ORIGINAL_COMMAND"/ $SSH_ORIGINAL_COMMAND extra"/' "$TEST_KEY_DIR/line_extra"
  # a backtick in the home directory of the forced command, which the legacy pattern of acl-remove does not match
  save_legacy_line home deploy
  # shellcheck disable=SC2016
  sed -i 's|`cat /home/|`cat a` b/home/|' "$TEST_KEY_DIR/line_home"
  {
    printf 'command="FINGERPRINT=%s NAME=\\"x\\" foo",no-pty %s\n' "$(sha256_of key_nocommand)" "$(cat "${TEST_KEY_DIR}/key_nocommand.pub")"
    saved_lines options tab quote extra home
  } >>"$authorized_keys"

  local warnings
  warnings="$(for line in 2 3 4 5 6 7; do list_skip_warning "$line"; done)"
  list_with_stderr false "$TEST_USER"
  assert_success "$good"
  assert_equal "$warnings" "$(cat "$TEST_KEY_DIR/stderr")"
  list_with_stderr false "$TEST_USER" "" json
  assert_success "$(list_json "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_good.pub")" | jq -r 'map("{ \"fingerprint\": \(.fingerprint | tojson), \"name\": \(.name | tojson), \"SSHCOMMAND_ALLOWED_KEYS\": \(.SSHCOMMAND_ALLOWED_KEYS | tojson), \"public-key\": \(.["public-key"] | tojson) }") | "[" + join(",") + "]"')"
  assert_equal "$warnings" "$(cat "$TEST_KEY_DIR/stderr")"
  list_with_stderr false "$TEST_USER" deploy
  assert_failure ""

  # a last line without a key fails the ssh-keygen check as before, and is skipped when that check is ignored, with or without a final newline
  # shellcheck disable=SC2016
  printf 'command="FINGERPRINT=%s NAME=\\"gone\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",no-pty \n' "$(sha256_of key_nocommand)" "$TEST_USER" >>"$authorized_keys"
  list_with_stderr false "$TEST_USER"
  assert_failure ""
  assert_equal "/home/${TEST_USER}/.ssh/authorized_keys line 8 failed ssh-keygen check." "$(cat "$TEST_KEY_DIR/stderr")"
  local newline
  for newline in yes no; do
    if [[ "$newline" == no ]]; then
      truncate -s -1 "$authorized_keys"
    fi
    list_with_stderr true "$TEST_USER"
    assert_success "$good"
    assert_equal "$(list_skip_warning 8)" "$(tail -n 1 "$TEST_KEY_DIR/stderr")"
    list_with_stderr true "$TEST_USER" good json
    assert_success "$(list_json "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_good.pub")")"
    assert_equal "$(list_skip_warning 8)" "$(tail -n 1 "$TEST_KEY_DIR/stderr")"
  done

  # sshd reads a line up to its first NUL byte, so a NUL inside the command value makes a line unreadable while a NUL in the comment only cuts the comment;
  # a carriage return alone after the options of a CRLF line is not a key
  create_test_key key_crlf
  create_test_key key_nulcomment
  authorized_keys_line key_good >"$TEST_KEY_DIR/good_line"
  # shellcheck disable=SC2016
  {
    cat "$TEST_KEY_DIR/good_line"
    printf 'command="FINGERPRINT=%s NAME=\\"nul\000name\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",%s %s\n' "$(sha256_of key_nocommand)" "$TEST_USER" "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_nocommand.pub")"
    printf 'command="FINGERPRINT=%s NAME=\\"crlf\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",no-pty \r\n' "$(sha256_of key_nocommand)" "$TEST_USER"
    printf 'command="FINGERPRINT=%s NAME=\\"crlftab\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",no-pty \t\r\n' "$(sha256_of key_nocommand)" "$TEST_USER"
    # a key after a line with several NUL bytes, so a piece taken for the wrong line shows
    printf 'command="FINGERPRINT=%s NAME=\\"nulcomment\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",no-pty %s cut\000after\000\n' "$(sha256_of key_nulcomment)" "$TEST_USER" "$(cat "${TEST_KEY_DIR}/key_nulcomment.pub")"
    printf 'command="FINGERPRINT=%s NAME=\\"crlfkey\\" `cat /home/%s/.sshcommand` $SSH_ORIGINAL_COMMAND",no-pty %s\r\n' "$(sha256_of key_crlf)" "$TEST_USER" "$(cat "${TEST_KEY_DIR}/key_crlf.pub")"
  } >"$authorized_keys"
  warnings="$(for line in 2 3 4; do list_skip_warning "$line"; done)"
  list_with_stderr true "$TEST_USER"
  assert_success "$(
    echo "$good"
    list_text_line "$(sha256_of key_nulcomment)" nulcomment no-pty
    list_text_line "$(sha256_of key_crlf)" crlfkey no-pty
  )"
  assert_equal "$warnings" "$(tail -n 3 "$TEST_KEY_DIR/stderr")"
  list_with_stderr true "$TEST_USER" "" json
  assert_success
  assert_equal \
    "$(list_json \
      "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_good.pub")" \
      "$(sha256_of key_nulcomment)" nulcomment no-pty "$(cat "${TEST_KEY_DIR}/key_nulcomment.pub") cut" \
      "$(sha256_of key_crlf)" crlfkey no-pty "$(cat "${TEST_KEY_DIR}/key_crlf.pub")"$'\r')" \
    "$(jq -cM . <<<"$output")"
  assert_equal "$warnings" "$(tail -n 3 "$TEST_KEY_DIR/stderr")"
}

@test "(core) sshcommand list (names with invalid UTF-8 are listed)" {
  local bad=$'bad\xffbyte' replacement=$'bad\xef\xbf\xbdbyte'
  add_named_key "$bad" key_bad
  add_named_key "$replacement" key_replacement
  add_named_key plain key_plain

  run sshcommand list "$TEST_USER"
  echo "status: $status"
  assert_success
  list_text_line "$(sha256_of key_bad)" "$bad" "$DEFAULT_ALLOWED_KEYS" >"$TEST_KEY_DIR/expected"
  list_text_line "$(sha256_of key_replacement)" "$replacement" "$DEFAULT_ALLOWED_KEYS" >>"$TEST_KEY_DIR/expected"
  list_text_line "$(sha256_of key_plain)" plain "$DEFAULT_ALLOWED_KEYS" >>"$TEST_KEY_DIR/expected"
  sshcommand list "$TEST_USER" >"$TEST_KEY_DIR/actual"
  cmp "$TEST_KEY_DIR/expected" "$TEST_KEY_DIR/actual" || flunk "the text output does not hold the stored names byte for byte"
  # in a UTF-8 locale too
  LC_ALL=C.UTF-8 sshcommand list "$TEST_USER" >"$TEST_KEY_DIR/actual"
  cmp "$TEST_KEY_DIR/expected" "$TEST_KEY_DIR/actual" || flunk "the text output in a UTF-8 locale does not hold the stored names byte for byte"

  # the text filter compares the stored bytes
  sshcommand list "$TEST_USER" "$bad" >"$TEST_KEY_DIR/actual"
  sed -n 1p "$TEST_KEY_DIR/expected" | cmp - "$TEST_KEY_DIR/actual" || flunk "the text filter on the invalid name is not exact"
  sshcommand list "$TEST_USER" "$replacement" >"$TEST_KEY_DIR/actual"
  sed -n 2p "$TEST_KEY_DIR/expected" | cmp - "$TEST_KEY_DIR/actual" || flunk "the text filter on the U+FFFD name is not exact"

  # JSON shows invalid bytes as U+FFFD, and its filter compares the stored bytes too
  assert_equal \
    "$(list_json \
      "$(sha256_of key_bad)" "$replacement" "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_bad.pub")" \
      "$(sha256_of key_replacement)" "$replacement" "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_replacement.pub")" \
      "$(sha256_of key_plain)" plain "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_plain.pub")")" \
    "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"
  assert_equal "$(sha256_of key_bad)" "$(sshcommand list "$TEST_USER" "$bad" json | jq -r '.[].fingerprint')"
  assert_equal "$(sha256_of key_replacement)" "$(sshcommand list "$TEST_USER" "$replacement" json | jq -r '.[].fingerprint')"
  assert_equal "$(sha256_of key_plain)" "$(sshcommand list "$TEST_USER" plain json | jq -r '.[].fingerprint')"
}

@test "(core) sshcommand list (ordinary lines are printed as before)" {
  # baseline: passes on main too, and pins the bytes of both output formats for lines acl-add writes
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_named_key one key_one
  add_named_key two key_two
  head -n 1 tests/unit/fixtures/authorized_keys/input_variants >>"$authorized_keys"
  sed -n 3p tests/unit/fixtures/authorized_keys/input_variants >>"$authorized_keys"

  run sshcommand list "$TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_success "$(
    list_text_line "$(sha256_of key_one)" one "$DEFAULT_ALLOWED_KEYS"
    list_text_line "$(sha256_of key_two)" two "$DEFAULT_ALLOWED_KEYS"
    sed -n '1p;3p' tests/unit/fixtures/authorized_keys/sshcommand_list_expected_output
  )"

  local name expected="["
  for name in one two; do
    expected+="{ \"fingerprint\": \"$(sha256_of "key_$name")\", \"name\": \"$name\", \"SSHCOMMAND_ALLOWED_KEYS\": \"$DEFAULT_ALLOWED_KEYS\", \"public-key\": \"$(cat "${TEST_KEY_DIR}/key_$name.pub")\" },"
  done
  expected+="$(jq -r '"{ \"fingerprint\": \"\(.[0].fingerprint)\", \"name\": \"\(.[0].name)\", \"SSHCOMMAND_ALLOWED_KEYS\": \"\(.[0].SSHCOMMAND_ALLOWED_KEYS)\", \"public-key\": \"\(.[0]["public-key"])\" },{ \"fingerprint\": \"\(.[2].fingerprint)\", \"name\": \"\(.[2].name)\", \"SSHCOMMAND_ALLOWED_KEYS\": \"\(.[2].SSHCOMMAND_ALLOWED_KEYS)\", \"public-key\": \"\(.[2]["public-key"])\" }]"' tests/unit/fixtures/authorized_keys/sshcommand_list_expected_json_output)"
  assert_equal "$expected" "$(sshcommand list "$TEST_USER" "" json)"
  assert_equal "[{\"fingerprint\":\"$(sha256_of key_two)\",\"name\":\"two\",\"SSHCOMMAND_ALLOWED_KEYS\":\"$DEFAULT_ALLOWED_KEYS\",\"public-key\":\"$(cat "${TEST_KEY_DIR}/key_two.pub")\"}]" "$(sshcommand list "$TEST_USER" two json)"
}

@test "(core) sshcommand list (control bytes other than NUL are kept)" {
  local soh=$'\001' name=$'soh\001name'
  create_test_key_with_comment key_comment "a${soh}b"
  run sshcommand acl-add "$TEST_USER" comment "${TEST_KEY_DIR}/key_comment.pub"
  echo "acl-add comment: status $status, output: $output"
  assert_success "$(sha256_of key_comment)"
  # a name stored by a version that accepted control bytes, since acl-add now refuses them
  add_stored_key "$name" key_name
  add_named_key plain key_plain

  list_with_stderr false "$TEST_USER"
  assert_success
  assert_equal "" "$(cat "$TEST_KEY_DIR/stderr")"
  {
    list_text_line "$(sha256_of key_comment)" comment "$DEFAULT_ALLOWED_KEYS"
    list_text_line "$(sha256_of key_name)" "$name" "$DEFAULT_ALLOWED_KEYS"
    list_text_line "$(sha256_of key_plain)" plain "$DEFAULT_ALLOWED_KEYS"
  } >"$TEST_KEY_DIR/expected"
  sshcommand list "$TEST_USER" >"$TEST_KEY_DIR/actual"
  cmp "$TEST_KEY_DIR/expected" "$TEST_KEY_DIR/actual" || flunk "the text output does not keep the 0x01 bytes"
  sshcommand list "$TEST_USER" "$name" >"$TEST_KEY_DIR/actual"
  sed -n 2p "$TEST_KEY_DIR/expected" | cmp - "$TEST_KEY_DIR/actual" || flunk "the text filter on a name with 0x01 is not exact"
  run sshcommand list "$TEST_USER" comment
  assert_success "$(sed -n 1p "$TEST_KEY_DIR/expected")"

  list_with_stderr false "$TEST_USER" "" json
  assert_success
  assert_equal "" "$(cat "$TEST_KEY_DIR/stderr")"
  [[ "$output" == *'"public-key": "'"$(key_type key_comment) $(key_blob key_comment)"' a\u0001b"'* ]] || flunk "the JSON output does not escape 0x01 in the comment: $output"
  [[ "$output" == *'"name": "soh\u0001name"'* ]] || flunk "the JSON output does not escape 0x01 in the name: $output"
  assert_equal \
    "$(list_json \
      "$(sha256_of key_comment)" comment "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_comment.pub")" \
      "$(sha256_of key_name)" "$name" "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_name.pub")" \
      "$(sha256_of key_plain)" plain "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_plain.pub")")" \
    "$(jq -cM . <<<"$output")"
  assert_equal "$(list_json "$(sha256_of key_comment)" comment "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_comment.pub")")" "$(sshcommand list "$TEST_USER" comment json)"
  assert_equal "$(list_json "$(sha256_of key_name)" "$name" "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_name.pub")")" "$(sshcommand list "$TEST_USER" "$name" json)"
}

@test "(core) sshcommand acl-add (refuses names that could break the line or the forced command)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" name checks locale locales=("")
  add_named_key user1 key_user1
  create_test_key key_new
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  # a newline, carriage return, tab and other control bytes, a quote that ends the command option or plants a FINGERPRINT= option, backslashes, and $ and backticks the login shell expands;
  # the last three hide a backtick or backslash as the second byte of a GBK, Shift_JIS or GB18030 character (0x81) or a Big5 one (0xa4), so they are only refused when bytes are compared
  # shellcheck disable=SC2016
  local names=($'x\nssh-ed25519 AAAA y' $'x\r' $'a\tb' $'a\001b' $'a\177b' 'x"y' "x\",no-pty,command=\"FINGERPRINT=$(sha256_of key_user1) " 'x\y' 'ends\' 'a$(id)' '$HOME' 'a`id`' $'a\x81\x60id\x81\x60' $'x\x81\x5c' $'a\xa4\x60id\xa4\x60')
  # also in a multibyte locale whose characters can end in those bytes, when one is installed
  locale="$(locale -a | grep -i -m 1 -E '\.(gbk|big5|sjis|gb18030)$' || true)"
  if [[ -n "$locale" ]]; then
    locales+=("$locale")
  fi
  echo "locales: ${locales[*]}"
  for locale in "${locales[@]}"; do
    for name in "${names[@]}"; do
      for checks in true false; do
        run env ${locale:+LC_ALL="$locale"} SSHCOMMAND_CHECK_DUPLICATE_NAME="$checks" SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT="$checks" sshcommand acl-add "$TEST_USER" "$name" "${TEST_KEY_DIR}/key_new.pub"
        echo "acl-add [$name] with duplicate checks $checks in the locale [$locale]: status $status, output: $output"
        assert_failure "$(invalid_name_error)"
        cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "the refused acl-add [$name] changed authorized_keys"
      done
    done
  done

  # the key given on stdin is refused the same way
  # shellcheck disable=SC2016
  run bash -c 'sshcommand acl-add "$1" "$2" <"$3"' _ "$TEST_USER" 'a$b' "${TEST_KEY_DIR}/key_new.pub"
  echo "acl-add from stdin: status $status, output: $output"
  assert_failure "$(invalid_name_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "the refused acl-add from stdin changed authorized_keys"
}

@test "(core) sshcommand acl-add (names with other punctuation, spaces and non-ASCII bytes reach the forced command)" {
  # baseline: passes on main too, and fails when acl-add refuses more than it must
  local names=('broken user' "it's" 'a!b' 'user@host' '#1;x&y|z' 'a,b=c' '[x]*?~%^{}<>()' $'jos\xc3\xa9' $'bad\xffbyte') name index shell shells=(bash dash)
  make_scratch_dir
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nprintf "%%s" "$NAME" >"%s/name"\n' "$SCRATCH_DIR" >"$SCRATCH_DIR/show-name"
  chmod 0755 "$SCRATCH_DIR/show-name"
  sshcommand create "$TEST_USER" "$SCRATCH_DIR/show-name"
  index=0
  for name in "${names[@]}"; do
    add_named_key "$name" "key_$index"
    index=$((index + 1))
  done

  # the image CI runs in has no zsh
  if command -v zsh >/dev/null; then
    shells+=(zsh)
  fi
  echo "shells: ${shells[*]}"
  for shell in "${shells[@]}"; do
    for name in "${names[@]}"; do
      rm -f "$SCRATCH_DIR/name"
      login_with_key "$name" "$(command -v "$shell")"
      assert_success ""
      printf '%s' "$name" | cmp - "$SCRATCH_DIR/name" || flunk "with $shell, the program did not get the name [$name] as NAME"
    done
  done
}

# writes a program to SCRATCH_DIR that saves NAME, FINGERPRINT and then each argument in brackets, one per line, to SCRATCH_DIR/args, and makes it, followed by the optional words $1, the command of the user
make_args_program() {
  make_scratch_dir
  # shellcheck disable=SC2016
  printf '#!/bin/sh\n{ printf "%%s\\n" "$NAME" "$FINGERPRINT"; for arg; do printf "[%%s]\\n" "$arg"; done; } >"%s/args"\n' "$SCRATCH_DIR" >"$SCRATCH_DIR/show-args"
  chmod 0755 "$SCRATCH_DIR/show-args"
  sshcommand create "$TEST_USER" "$SCRATCH_DIR/show-args${1:+ $1}"
}

# sets LOGIN_SHELLS to the absolute paths of bash and dash, of busybox ash through a link in SCRATCH_DIR when busybox is installed, and of zsh when it is installed
login_shells() {
  LOGIN_SHELLS=("$(command -v bash)" "$(command -v dash)")
  if command -v busybox >/dev/null; then
    ln -s "$(command -v busybox)" "$SCRATCH_DIR/ash"
    LOGIN_SHELLS+=("$SCRATCH_DIR/ash")
  fi
  # the image CI runs in has neither busybox nor zsh
  if command -v zsh >/dev/null; then
    LOGIN_SHELLS+=("$(command -v zsh)")
  fi
  echo "login shells: ${LOGIN_SHELLS[*]}"
}

# logs in with the key named user1 with the shell $1 and the SSH command $2, with zsh options $3 set in ~/.zshenv, and checks that the program got NAME, FINGERPRINT and the arguments $4
assert_login_args() {
  local shell="$1" ssh_command="$2" zsh_options="$3" expected="$4" home
  home="$(user_home)"
  rm -f "$home/.zshenv" "$SCRATCH_DIR/args"
  if [[ -n "$zsh_options" ]]; then
    printf 'setopt %s\n' "$zsh_options" >"$home/.zshenv"
  fi
  echo "shell: $shell, zsh options: [$zsh_options], SSH command: [$ssh_command]"
  login_with_key user1 "$shell" "" "$ssh_command"
  assert_success ""
  assert_equal "$(printf 'user1\n%s\n%s' "$KEY_FINGERPRINT" "$expected")" "$(cat "$SCRATCH_DIR/args")"
}

@test "(core) sshcommand acl-add (the SSH command reaches the program without pathname expansion)" {
  local home shell zsh_options
  # shellcheck disable=SC2016
  local ssh_command='one "two three" * ?file [ab]file ~ $HOME a\b'
  make_args_program
  home="$(user_home)"
  touch "$home/afile" "$home/bfile"
  KEY_FINGERPRINT="$(sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")"
  login_shells

  for shell in "${LOGIN_SHELLS[@]}"; do
    if [[ "$shell" == */zsh ]]; then
      # zsh splits and globs no unquoted parameter by default, and with GLOB_SUBST it globs the whole command as one word
      for zsh_options in "" GLOB_SUBST; do
        assert_login_args "$shell" "$ssh_command" "$zsh_options" "[$ssh_command]"
        assert_login_args "$shell" "git-receive-pack 'app'" "$zsh_options" "[git-receive-pack 'app']"
      done
      continue
    fi
    # shellcheck disable=SC2016
    assert_login_args "$shell" "$ssh_command" "" "$(printf '[%s]\n' one '"two' 'three"' '*' '?file' '[ab]file' '~' '$HOME' 'a\b')"
    assert_login_args "$shell" "git-receive-pack 'app'" "" "$(printf '[%s]\n' git-receive-pack "'app'")"
  done
}

@test "(core) sshcommand acl-add (words of .sshcommand are not expanded into file names)" {
  local shell zsh_options
  make_args_program '[ab]file'
  touch "$(user_home)/afile"
  KEY_FINGERPRINT="$(sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")"
  login_shells

  for shell in "${LOGIN_SHELLS[@]}"; do
    for zsh_options in "" GLOB_SUBST; do
      if [[ -n "$zsh_options" ]] && [[ "$shell" != */zsh ]]; then
        continue
      fi
      assert_login_args "$shell" "x" "$zsh_options" "$(printf '[%s]\n' '[ab]file' x)"
    done
  done
}

@test "(core) sshcommand list (lines with the forced command before and after pathname expansion was turned off)" {
  # baseline: passes on main too, and fails when the forced command acl-add writes stops matching list, acl-remove, acl-remove-by-fingerprint or the duplicate checks
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" content
  create_test_key plain_key
  add_named_key new-user new_key
  add_named_key earlier-user earlier_key
  # the line of earlier_key gets the forced command acl-add wrote before it turned off pathname expansion in the login shell
  # shellcheck disable=SC2016
  content="$(sed '/earlier-user/s/ `:`; set -o noglob; export FINGERPRINT NAME; `/ `/' "$authorized_keys")"
  printf '%s\n' "$content" >"$authorized_keys"
  grep -F 'NAME=\"earlier-user\" `set -f; if c=$(cat' "$authorized_keys" || flunk "the line of earlier_key is not in the earlier form"
  cat "${TEST_KEY_DIR}/plain_key.pub" >>"$authorized_keys"

  run sshcommand list "$TEST_USER"
  echo "output: $output"
  echo "status: $status"
  assert_success "$(printf '%s NAME="%s" SSHCOMMAND_ALLOWED_KEYS="%s"\n' \
    "$(fingerprint_of "${TEST_KEY_DIR}/new_key.pub")" new-user "$DEFAULT_ALLOWED_KEYS" \
    "$(fingerprint_of "${TEST_KEY_DIR}/earlier_key.pub")" earlier-user "$DEFAULT_ALLOWED_KEYS")"

  local name key
  for name in new-user earlier-user; do
    run sshcommand acl-add "$TEST_USER" "$name" "${TEST_KEY_DIR}/plain_key.pub"
    echo "acl-add $name: status $status, output: $output"
    assert_failure "Duplicate ssh key name"
  done
  for key in new_key earlier_key; do
    run sshcommand acl-add "$TEST_USER" other-name "${TEST_KEY_DIR}/$key.pub"
    echo "acl-add $key: status $status, output: $output"
    assert_failure "Duplicate ssh public key specified"
  done

  run sshcommand acl-remove "$TEST_USER" earlier-user
  echo "output: $output"
  echo "status: $status"
  assert_success
  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(fingerprint_of "${TEST_KEY_DIR}/new_key.pub")"
  echo "output: $output"
  echo "status: $status"
  assert_success
  cmp "${TEST_KEY_DIR}/plain_key.pub" "$authorized_keys" || flunk "authorized_keys does not hold exactly the unrelated key"

  # the other way round: the new line by name and the earlier line by fingerprint
  run sshcommand acl-add "$TEST_USER" new-user "${TEST_KEY_DIR}/new_key.pub"
  assert_success
  run sshcommand acl-add "$TEST_USER" earlier-user "${TEST_KEY_DIR}/earlier_key.pub"
  assert_success
  # shellcheck disable=SC2016
  content="$(sed '/earlier-user/s/ `:`; set -o noglob; export FINGERPRINT NAME; `/ `/' "$authorized_keys")"
  printf '%s\n' "$content" >"$authorized_keys"
  run sshcommand acl-remove "$TEST_USER" new-user
  assert_success
  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(fingerprint_of "${TEST_KEY_DIR}/earlier_key.pub")"
  assert_success
  cmp "${TEST_KEY_DIR}/plain_key.pub" "$authorized_keys" || flunk "authorized_keys does not hold exactly the unrelated key"

  # lines storing the MD5 fingerprint are only found through their key field, which the options grammar reaches past each forced command
  run sshcommand acl-add "$TEST_USER" new-user "${TEST_KEY_DIR}/new_key.pub"
  assert_success
  run sshcommand acl-add "$TEST_USER" earlier-user "${TEST_KEY_DIR}/earlier_key.pub"
  assert_success
  # shellcheck disable=SC2016
  content="$(sed '/earlier-user/s/ `:`; set -o noglob; export FINGERPRINT NAME; `/ `/' "$authorized_keys")"
  for key in new_key earlier_key; do
    content="${content/"FINGERPRINT=$(sha256_of "$key") "/"FINGERPRINT=MD5:$(md5_hex "$key") "}"
  done
  printf '%s\n' "$content" >"$authorized_keys"
  grep -F "FINGERPRINT=MD5:$(md5_hex new_key) NAME=\\\"new-user\\\" " "$authorized_keys" || flunk "the line of new_key does not store its MD5 fingerprint"
  grep -F "FINGERPRINT=MD5:$(md5_hex earlier_key) NAME=\\\"earlier-user\\\" \`set -f;" "$authorized_keys" || flunk "the line of earlier_key does not store its MD5 fingerprint"
  for key in new_key earlier_key; do
    run sshcommand acl-add "$TEST_USER" other-name "${TEST_KEY_DIR}/$key.pub"
    echo "acl-add $key with an MD5 line: status $status, output: $output"
    assert_failure "Duplicate ssh public key specified"
    run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of "$key")"
    echo "acl-remove-by-fingerprint $key with an MD5 line: status $status, output: $output"
    assert_success
  done
  cmp "${TEST_KEY_DIR}/plain_key.pub" "$authorized_keys" || flunk "authorized_keys does not hold exactly the unrelated key"
}

@test "(core) sshcommand acl-remove (keys stored under names acl-add now refuses)" {
  # baseline: passes on main too, and fails when acl-remove, acl-remove-by-fingerprint or list refuse these names
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" name index
  # shellcheck disable=SC2016
  local names=('q\"uote' 'ends\' 'a$(id)' 'a`id`' $'soh\001' 'a"\ b')
  index=0
  for name in "${names[@]}"; do
    add_stored_key "$name" "key_$index"
    index=$((index + 1))
  done
  for index in 0 1 2 3 4 5; do
    authorized_keys_line "key_$index" >"$TEST_KEY_DIR/line_$index"
  done

  # the lines list can read are shown with their names; ssh-keygen cannot read the one whose options the raw quote broke, so list needs its warnings ignored and then skips that line
  list_with_stderr false "$TEST_USER"
  assert_failure ""
  list_with_stderr true "$TEST_USER"
  assert_success "$(
    for index in 0 1 2 3 4; do
      list_text_line "$(sha256_of "key_$index")" "${names[index]}" "$DEFAULT_ALLOWED_KEYS"
    done
  )"
  assert_equal "/home/${TEST_USER}/.ssh/authorized_keys line 6 failed ssh-keygen check, ignoring."$'\n'"$(list_skip_warning 6)" "$(cat "$TEST_KEY_DIR/stderr")"
  for index in 0 1 2 3 4; do
    list_with_stderr true "$TEST_USER" "${names[index]}"
    assert_success "$(list_text_line "$(sha256_of "key_$index")" "${names[index]}" "$DEFAULT_ALLOWED_KEYS")"
  done

  # each name removes exactly its own line
  remove_and_expect 'a"\ b' 0 1 2 3 4
  remove_and_expect 'q\"uote' 1 2 3 4
  remove_and_expect 'ends\' 2 3 4
  # shellcheck disable=SC2016
  remove_and_expect 'a$(id)' 3 4
  # shellcheck disable=SC2016
  remove_and_expect 'a`id`' 4
  remove_and_expect $'soh\001'

  # and by fingerprint
  # shellcheck disable=SC2016
  add_stored_key 'a$(id)' key_fp
  : >"$TEST_KEY_DIR/expected_keys"
  remove_by_fingerprint_and_expect "$(sha256_of key_fp)"
}

# writes adduser, passwd and chpasswd stubs to $SCRATCH_DIR/bin that record their calls in $SCRATCH_DIR/calls; adduser creates the user with useradd (password field !, as busybox adduser -D), passwd only records, and chpasswd runs the real one, fails when $SCRATCH_DIR/chpasswd-fails exists, or only records when $SCRATCH_DIR/chpasswd-records-only exists
make_user_tool_stubs() {
  make_scratch_dir
  mkdir "$SCRATCH_DIR/bin"
  cat >"$SCRATCH_DIR/bin/adduser" <<EOF
#!/usr/bin/env bash
echo "adduser \$*" >>"$SCRATCH_DIR/calls"
exec useradd -m -s /bin/bash "\${!#}"
EOF
  cat >"$SCRATCH_DIR/bin/passwd" <<EOF
#!/usr/bin/env bash
echo "passwd \$*" >>"$SCRATCH_DIR/calls"
EOF
  cat >"$SCRATCH_DIR/bin/chpasswd" <<EOF
#!/usr/bin/env bash
input="\$(cat)"
echo "chpasswd \$*" >>"$SCRATCH_DIR/calls"
printf '%s\n' "\$input" >>"$SCRATCH_DIR/calls"
if [[ -e "$SCRATCH_DIR/chpasswd-fails" ]]; then
  echo "chpasswd: stub failure" >&2
  exit 1
fi
if [[ -e "$SCRATCH_DIR/chpasswd-records-only" ]]; then
  exit 0
fi
printf '%s\n' "\$input" | /usr/sbin/chpasswd "\$@"
EOF
  chmod +x "$SCRATCH_DIR/bin/adduser" "$SCRATCH_DIR/bin/passwd" "$SCRATCH_DIR/bin/chpasswd"
}

# runs sshcommand create for the test user with the stubs of make_user_tool_stubs and the os-release fixture $1
create_with_user_tool_stubs() {
  run env PATH="$SCRATCH_DIR/bin:$PATH" SSHCOMMAND_OSRELEASE="$BATS_TEST_DIRNAME/fixtures/os/$1" sshcommand create "$TEST_USER" ls
  echo "status: $status, output: $output"
  echo "calls: $(cat "$SCRATCH_DIR/calls" 2>/dev/null)"
}

# prints record: followed by the password field of the test user, or nothing when it has no shadow record
shadow_field() {
  getent shadow "$TEST_USER" | cut -d: -f2 | sed 's/^/record:/'
}

# runs the sshcommand function and arguments $1... on alpine with the stubs of make_user_tool_stubs
run_alpine_function() {
  # shellcheck disable=SC2016
  run env PATH="$SCRATCH_DIR/bin:$PATH" SSHCOMMAND_OSRELEASE="$BATS_TEST_DIRNAME/fixtures/os/alpine-32-os-release" bash -c 'source /usr/local/bin/sshcommand && "$@"' _ "$@"
  echo "status: $status, output: $output"
  echo "calls: $(cat "$SCRATCH_DIR/calls" 2>/dev/null)"
}

# backs up /etc/shadow to a new root-owned private directory for teardown and appends the lines $1...; the backup is marked ready only after the copy succeeds
append_shadow_lines() {
  SHADOW_BACKUP_DIR="$(mktemp -d /tmp/sshcommand-shadow.XXXXXX)"
  cp -p /etc/shadow "$SHADOW_BACKUP_DIR/shadow"
  SHADOW_BACKUP="$SHADOW_BACKUP_DIR/shadow"
  printf '%s\n' "$@" >>/etc/shadow
}

@test "(core) sshcommand create (alpine command user gets a password that never matches)" {
  make_user_tool_stubs
  userdel --remove "$TEST_USER"

  create_with_user_tool_stubs alpine-32-os-release
  assert_success
  assert_equal "adduser -D -g  -s /bin/bash ${TEST_USER}"$'\n'"chpasswd -e"$'\n'"${TEST_USER}:*" "$(cat "$SCRATCH_DIR/calls")"
  assert_equal "record:*" "$(shadow_field)"
}

@test "(core) sshcommand create (alpine user stays locked when chpasswd fails)" {
  make_user_tool_stubs
  userdel --remove "$TEST_USER"
  touch "$SCRATCH_DIR/chpasswd-fails"

  create_with_user_tool_stubs alpine-32-os-release
  assert_failure
  assert_equal "Unable to set the password of ${TEST_USER} to * with chpasswd -e (see the error above); ${TEST_USER} stays locked, so sshd without PAM refuses its keys, and running create again does not retry this step. As root, run: echo '${TEST_USER}:*' | chpasswd -e; then run sshcommand create ${TEST_USER} <COMMAND> again" "${lines[${#lines[@]} - 1]}"
  assert_equal "record:!" "$(shadow_field)"
  [[ ! -e "/home/${TEST_USER}/.sshcommand" ]] || flunk ".sshcommand was written"
}

@test "(core) sshcommand create (repairs an empty password of an existing alpine user)" {
  make_user_tool_stubs
  usermod -p '' "$TEST_USER"
  assert_equal "record:" "$(shadow_field)"

  create_with_user_tool_stubs alpine-32-os-release
  assert_success "Set the password of ${TEST_USER} to * (a password that never matches), because its password field was empty, which let anyone at a console log in as ${TEST_USER} with no password; SSH key logins are not affected"
  assert_equal "chpasswd -e"$'\n'"${TEST_USER}:*" "$(cat "$SCRATCH_DIR/calls")"
  assert_equal "record:*" "$(shadow_field)"
}

@test "(core) sshcommand create (failed repair of an empty alpine password stops create)" {
  make_user_tool_stubs
  usermod -p '' "$TEST_USER"
  touch "$SCRATCH_DIR/chpasswd-fails"

  create_with_user_tool_stubs alpine-32-os-release
  assert_failure
  assert_equal "Unable to set the empty password of ${TEST_USER} to * with chpasswd -e (see the error above); until then, anyone at a console can log in as ${TEST_USER} with no password. As root, run: echo '${TEST_USER}:*' | chpasswd -e" "${lines[${#lines[@]} - 1]}"
  assert_equal "record:" "$(shadow_field)"
}

@test "(core) sshcommand create (keeps a password field that is not empty on alpine)" {
  # baseline: passes before the change too; guards the repair against touching fields other than an empty one
  local field
  make_user_tool_stubs
  # shellcheck disable=SC2016
  for field in '!' '*' '$6$saltsalt$hashhashhash' '!$6$saltsalt$hashhashhash'; do
    usermod -p "$field" "$TEST_USER"
    create_with_user_tool_stubs alpine-32-os-release
    assert_success ""
    assert_equal "record:$field" "$(shadow_field)"
    [[ ! -e "$SCRATCH_DIR/calls" ]] || flunk "user tools were called for the field $field"
  done
}

@test "(core) sshcommand create (keeps an empty password field outside alpine)" {
  # baseline: passes before the change too; guards the repair against running on other platforms
  make_user_tool_stubs
  usermod -p '' "$TEST_USER"

  create_with_user_tool_stubs debian-jessie-os-release
  assert_success ""
  assert_equal "record:" "$(shadow_field)"
  [[ ! -e "$SCRATCH_DIR/calls" ]] || flunk "user tools were called"
}

@test "(core) sshcommand create (trace output never shows the password hash)" {
  make_user_tool_stubs
  # shellcheck disable=SC2016
  usermod -p '$6$tracesalt$tracehashvalue' "$TEST_USER"

  run env PATH="$SCRATCH_DIR/bin:$PATH" SSHCOMMAND_TRACE=1 SSHCOMMAND_OSRELEASE="$BATS_TEST_DIRNAME/fixtures/os/alpine-32-os-release" sshcommand create "$TEST_USER" ls
  echo "status: $status"
  assert_success
  [[ "$output" == *fn-repair-empty-password* ]] || flunk "the repair check did not run"
  [[ "$output" != *tracehashvalue* ]] || flunk "the trace shows the password hash"
  # shellcheck disable=SC2016
  assert_equal 'record:$6$tracesalt$tracehashvalue' "$(shadow_field)"
}

@test "(core) fn-repair-empty-password (compares number-like names as strings)" {
  make_user_tool_stubs
  touch "$SCRATCH_DIR/chpasswd-records-only"
  # shellcheck disable=SC2016
  append_shadow_lines '1:' '2:$6$saltsalt$hashhashhash' '2.0:'

  # 1.0 has no record, so the empty field of 1 is not its own
  run_alpine_function fn-repair-empty-password 1.0
  assert_success ""
  [[ ! -e "$SCRATCH_DIR/calls" ]] || flunk "chpasswd was called for 1.0"

  # 2.0 has an empty field, and the hash of 2 is not its own
  run_alpine_function fn-repair-empty-password 2.0
  assert_success
  assert_equal "chpasswd -e"$'\n'"2.0:*" "$(cat "$SCRATCH_DIR/calls")"
}

@test "(core) fn-repair-empty-password (an entry without a password field is not empty)" {
  make_user_tool_stubs
  touch "$SCRATCH_DIR/chpasswd-records-only"
  append_shadow_lines 'sshcommand_nf1'

  run_alpine_function fn-repair-empty-password sshcommand_nf1
  assert_success ""
  [[ ! -e "$SCRATCH_DIR/calls" ]] || flunk "chpasswd was called"
}

@test "(core) fn-set-password-never-matches (refuses a name with a colon or a newline)" {
  local name
  make_user_tool_stubs
  touch "$SCRATCH_DIR/chpasswd-records-only"
  for name in 'a:b' $'a\nb'; do
    run_alpine_function fn-set-password-never-matches "$name"
    assert_failure "Refusing to set the password of a user name that contains a colon or a newline"
    [[ ! -e "$SCRATCH_DIR/calls" ]] || flunk "chpasswd was called"
  done
}

# prints the error list gives when it cannot read authorized_keys as the user
list_read_error() {
  echo "Unable to read /home/${TEST_USER}/.ssh/authorized_keys as ${TEST_USER} (see the error above); make sure it is a regular file that ${TEST_USER} can read"
}

# counts the temporary directories of list
list_temp_dirs() {
  find /tmp -maxdepth 1 -name 'sshcommand-list.*' | wc -l
}

@test "(core) sshcommand list (authorized_keys link the user cannot follow)" {
  local link setting
  for link in authorized_keys ssh_dir; do
    setup_target
    if [[ "$link" == authorized_keys ]]; then
      link_authorized_keys_to_target
    else
      link_ssh_dir_to_target
    fi
    for setting in false true; do
      list_with_stderr "$setting" "$TEST_USER"
      if [[ "$setting" == false ]]; then
        assert_failure ""
      else
        assert_success ""
      fi
      assert_equal "authorized_keys not found for ${TEST_USER}" "$(cat "$TEST_KEY_DIR/stderr")"
    done
    list_with_stderr true "$TEST_USER" "" json
    assert_success ""
    assert_target_unchanged
    rm -rf "/home/${TEST_USER}/.ssh"
    mkdir "/home/${TEST_USER}/.ssh"
    chown "$TEST_USER" "/home/${TEST_USER}/.ssh"
  done
}

@test "(core) sshcommand list (authorized_keys the user cannot read)" {
  local setting state
  add_named_key good key_good
  for state in link mode; do
    if [[ "$state" == link ]]; then
      # a file the user can see but not read, holding a key line and a line that is not a key
      cp "/home/${TEST_USER}/.ssh/authorized_keys" "$LINKED_FILE"
      echo "not a key" >>"$LINKED_FILE"
      chmod 0600 "$LINKED_FILE"
      mv "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/authorized_keys"
      ln -s "$LINKED_FILE" "/home/${TEST_USER}/.ssh/authorized_keys"
    else
      rm -f "/home/${TEST_USER}/.ssh/authorized_keys"
      mv "$TEST_KEY_DIR/authorized_keys" "/home/${TEST_USER}/.ssh/authorized_keys"
      chmod 0000 "/home/${TEST_USER}/.ssh/authorized_keys"
    fi
    for setting in false true; do
      list_with_stderr "$setting" "$TEST_USER"
      assert_failure ""
      assert_equal "/home/${TEST_USER}/.ssh/authorized_keys is not a readable regular file"$'\n'"$(list_read_error)" "$(cat "$TEST_KEY_DIR/stderr")"
    done
    list_with_stderr true "$TEST_USER" "" json
    assert_failure ""
  done
}

@test "(core) sshcommand list (a read as the user that does not answer fails)" {
  add_named_key good key_good
  local answer
  # an empty answer, an unknown first line, a marker in upper case and a missing file reported by a run that failed
  for answer in ":0" "x:0" "M:0" "E:0" "F:0" "m:1"; do
    # shellcheck disable=SC2016
    run bash -c 'source /usr/local/bin/sshcommand && answer="$2" && fn-run-as-user() { if [ -n "${answer%%:*}" ]; then printf "%s\n" "${answer%%:*}"; fi; return "${answer#*:}"; } && sshcommand-list "$1"' _ "$TEST_USER" "$answer"
    echo "answer $answer: status $status, output: $output"
    assert_failure "$(list_read_error)"
  done
}

@test "(core) sshcommand list (empty authorized_keys and a link to /dev/null)" {
  # baseline: passes on main too
  local state setting
  for state in empty devnull; do
    rm -f "/home/${TEST_USER}/.ssh/authorized_keys"
    if [[ "$state" == empty ]]; then
      runuser -u "$TEST_USER" -- touch "/home/${TEST_USER}/.ssh/authorized_keys"
    else
      ln -s /dev/null "/home/${TEST_USER}/.ssh/authorized_keys"
    fi
    list_with_stderr false "$TEST_USER"
    assert_failure ""
    assert_equal "authorized_keys is empty for ${TEST_USER}" "$(cat "$TEST_KEY_DIR/stderr")"
    list_with_stderr true "$TEST_USER" "" json
    assert_success "[]"
    assert_equal "authorized_keys is empty for ${TEST_USER}" "$(cat "$TEST_KEY_DIR/stderr")"
  done
}

@test "(core) sshcommand list (reads at most 16 MiB)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" dirs setting
  add_named_key good key_good
  dirs="$(list_temp_dirs)"
  # a file of exactly the limit, padded with a line of NUL bytes, which sshd and list read as an empty line, is listed
  truncate -s $((16777216 - 1)) "$authorized_keys"
  echo >>"$authorized_keys"
  list_with_stderr false "$TEST_USER"
  assert_success "$(list_text_line "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS")"
  assert_equal "" "$(cat "$TEST_KEY_DIR/stderr")"

  truncate -s $((16777216 + 1)) "$authorized_keys"
  for setting in false true; do
    list_with_stderr "$setting" "$TEST_USER"
    assert_failure ""
    assert_equal "Unable to list the keys of ${TEST_USER}: ${authorized_keys} is larger than 16 MiB (16777216 bytes), the most list reads" "$(cat "$TEST_KEY_DIR/stderr")"
  done
  assert_equal "$dirs" "$(list_temp_dirs)"
}

@test "(core) sshcommand list (a damaged last line is reported without a final newline)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" good newline
  add_named_key good key_good
  good="$(list_text_line "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS")"
  printf 'ssh-ed25519 AAAAdamaged x\n' >>"$authorized_keys"
  for newline in yes no; do
    if [[ "$newline" == no ]]; then
      truncate -s -1 "$authorized_keys"
    fi
    list_with_stderr false "$TEST_USER"
    assert_failure ""
    assert_equal "${authorized_keys} line 2 failed ssh-keygen check." "$(cat "$TEST_KEY_DIR/stderr")"
    list_with_stderr true "$TEST_USER"
    assert_success "$good"
    assert_equal "${authorized_keys} line 2 failed ssh-keygen check, ignoring." "$(cat "$TEST_KEY_DIR/stderr")"
  done
}

@test "(core) fn-verify-file (keeps the caller's traps and removes its temp file)" {
  add_named_key good key_good
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand
    trap "echo caller-int" INT
    trap "echo caller-exit" EXIT
    before="$(trap -p INT)"
    files="$(find /tmp -maxdepth 1 -name "dokku-*-fn-verify-file.*" | wc -l)"
    fn-verify-file "$1"
    echo "verified"
    [ "$(trap -p INT)" = "$before" ] && echo "int kept"
    [ -z "$(trap -p RETURN)" ] && echo "no return trap"
    [ "$(find /tmp -maxdepth 1 -name "dokku-*-fn-verify-file.*" | wc -l)" = "$files" ] && echo "temp file removed"' _ "/home/${TEST_USER}/.ssh/authorized_keys"
  echo "status: $status, output: $output"
  assert_success "$(printf '%s\n' verified "int kept" "no return trap" "temp file removed" caller-exit)"
}

@test "(core) fn-verify-file (a signal stops the check)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_named_key good key_good
  cat "$authorized_keys" "$authorized_keys" "$authorized_keys" >"$TEST_KEY_DIR/three"
  # the stub is a function defined in this shell, so $BASHPID is the shell running the check
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand
    files="$(find /tmp -maxdepth 1 -name "dokku-*-fn-verify-file.*" | wc -l)"
    log="$2"
    ssh-keygen() { echo call >>"$log"; kill -TERM "$BASHPID"; }
    fn-verify-file "$1" 2>/dev/null || echo "status $?"
    [ "$(find /tmp -maxdepth 1 -name "dokku-*-fn-verify-file.*" | wc -l)" = "$files" ] && echo "temp file removed"' _ "$TEST_KEY_DIR/three" "$TEST_KEY_DIR/calls"
  echo "status: $status, output: $output, calls: $(cat "$TEST_KEY_DIR/calls")"
  assert_line "status 143"
  assert_line "temp file removed"
  assert_equal call "$(cat "$TEST_KEY_DIR/calls")"
}

@test "(core) sshcommand list (authorized_keys link to a file the user can read)" {
  # baseline: passes on main too
  add_named_key good key_good
  mkdir "$LINKED_DIR"
  mv "/home/${TEST_USER}/.ssh/authorized_keys" "$LINKED_DIR/authorized_keys"
  chown -R "$TEST_USER" "$LINKED_DIR"
  ln -s "$LINKED_DIR/authorized_keys" "/home/${TEST_USER}/.ssh/authorized_keys"
  list_with_stderr false "$TEST_USER"
  assert_success "$(list_text_line "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS")"
  assert_equal "" "$(cat "$TEST_KEY_DIR/stderr")"
}

@test "(core) sshcommand acl-add (a key file without a final newline)" {
  # baseline: passes on main too; acl-add reads the key as root from the path or stdin the caller gives
  create_test_key key_file
  create_test_key key_stdin
  printf '%s' "$(cat "${TEST_KEY_DIR}/key_file.pub")" >"$TEST_KEY_DIR/key_file.nonl"
  run sshcommand acl-add "$TEST_USER" file "$TEST_KEY_DIR/key_file.nonl"
  echo "status: $status, output: $output"
  assert_success "$(sha256_of key_file)"
  # shellcheck disable=SC2016
  run bash -c 'printf "%s" "$(cat "$1")" | sshcommand acl-add "$2" stdin' _ "${TEST_KEY_DIR}/key_stdin.pub" "$TEST_USER"
  echo "status: $status, output: $output"
  assert_success "$(sha256_of key_stdin)"
  [[ "$(authorized_keys_line key_file)" == *" $(cat "${TEST_KEY_DIR}/key_file.pub")" ]] || flunk "the line of key_file does not end with its key"
  [[ "$(authorized_keys_line key_stdin)" == *" $(cat "${TEST_KEY_DIR}/key_stdin.pub")" ]] || flunk "the line of key_stdin does not end with its key"
  assert_equal 2 "$(wc -l <"/home/${TEST_USER}/.ssh/authorized_keys")"
}

# succeeds while a process of the process group $1 is running, not counting zombies
process_group_running() {
  local fields pgrp stat state
  for stat in /proc/[0-9]*/stat; do
    fields="$(sed 's/.*) //' "$stat" 2>/dev/null)" || continue
    read -r state _ pgrp _ <<<"$fields"
    if [[ "$state" != Z ]] && [[ "$pgrp" == "$1" ]]; then
      return 0
    fi
  done
  return 1
}

process_group_gone() {
  ! process_group_running "$1"
}

# runs the command $@ every tenth of a second until it succeeds, and fails after ten seconds
wait_until() {
  wait_within 10 "$@"
}

# waits at most $1 seconds for the command after it to succeed
wait_within() {
  local i limit="$1"
  shift
  for ((i = 0; i < limit * 10; i++)); do
    "$@" && return 0
    sleep 0.1
  done
  flunk "timed out after $limit seconds waiting for: $*"
}

@test "(core) sshcommand list (a signal during the read leaves no path to write through)" {
  local dir pid
  setup_target
  make_scratch_dir
  # the stub stands for a process of the user that holds back the file until told to go on, after list was killed;
  # teardown removes the scratch directory, which also lets it go on when an assertion fails first
  # shellcheck disable=SC2016
  setsid bash -c 'source /usr/local/bin/sshcommand
    scratch="$1"
    fn-run-as-user() {
      echo "$l_dir" >"$scratch/dir"
      while [ -d "$scratch" ] && [ ! -e "$scratch/release" ]; do sleep 0.1; done
      printf "f\nwritten by the user\n"
    }
    sshcommand-list "$2"' _ "$SCRATCH_DIR" "$TEST_USER" >/dev/null 2>/dev/null 3>&- &
  pid=$!
  wait_until test -s "$SCRATCH_DIR/dir"
  dir="$(cat "$SCRATCH_DIR/dir")"
  kill -TERM "$pid"
  wait "$pid" || true
  [[ ! -e "$dir" ]] || flunk "the trap of list did not remove $dir"
  # the user puts the directory back with links to files it cannot write
  mkdir "$dir"
  ln -s "$TARGET_DIR/config" "$dir/state"
  ln -s "$TARGET_DIR/authorized_keys" "$dir/file"
  ln -s "$TARGET_DIR/config" "$dir/cut"
  touch "$SCRATCH_DIR/release"
  wait_until process_group_gone "$pid"
  rm -rf "$dir"
  assert_target_unchanged
}

@test "(core) sshcommand list (a failed byte count stops list)" {
  add_named_key good key_good
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && wc() { return 1; } && sshcommand-list "$1"' _ "$TEST_USER"
  echo "status: $status, output: $output"
  assert_failure "$(list_read_error)"
}

@test "(core) sshcommand list (the check reads each line up to its first NUL byte)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" newline
  add_named_key good key_good
  create_test_key key_nul
  authorized_keys_line key_good >"$TEST_KEY_DIR/good_line"
  for newline in yes no; do
    cat "$TEST_KEY_DIR/good_line" >"$authorized_keys"
    # a key without a comment followed by a NUL byte and more bytes: sshd stops at the NUL byte, so the bytes after it do not make the key damaged
    printf '%s %s\000junk' "$(key_type key_nul)" "$(key_blob key_nul)" >>"$authorized_keys"
    if [[ "$newline" == yes ]]; then
      echo >>"$authorized_keys"
    fi
    list_with_stderr false "$TEST_USER"
    assert_success "$(list_text_line "$(sha256_of key_good)" good "$DEFAULT_ALLOWED_KEYS")"
    assert_equal "" "$(cat "$TEST_KEY_DIR/stderr")"
  done
}

@test "(core) fn-verify-file (checks a last line without a final newline)" {
  add_named_key good key_good
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/keys"
  printf 'ssh-ed25519 AAAAdamaged x' >>"$TEST_KEY_DIR/keys"
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && fn-verify-file "$1" shown-name' _ "$TEST_KEY_DIR/keys"
  echo "status: $status, output: $output"
  assert_failure "shown-name line 2 failed ssh-keygen check."
}

@test "(core) sshcommand acl-add (an answer of the duplicate check in another case stops acl-add)" {
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && fn-run-as-user() { echo DUP; } && sshcommand-acl-add "$1" user1 "$2"' _ "$TEST_USER" "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "status: $status, output: $output"
  assert_failure "$(authorized_keys_error)"
}

@test "(core) fn-verify-file (a file that cannot be opened is an error)" {
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && if fn-verify-file "$1"; then echo passed; else echo failed; fi' _ "$TEST_KEY_DIR/missing"
  echo "status: $status, output: $output"
  # the last line, after the error of the shell, says how the check ended
  assert_equal failed "${lines[${#lines[@]} - 1]}"
}

# prints the error acl-add shows for an SSHCOMMAND_ALLOWED_KEYS value it refuses under the rule $1: cntrl, grammar or command
invalid_allowed_keys_error() {
  case "$1" in
    cntrl) echo "Invalid SSHCOMMAND_ALLOWED_KEYS: it must not contain control characters (such as a newline, carriage return or tab)" ;;
    grammar) echo "Invalid SSHCOMMAND_ALLOWED_KEYS: it must be authorized_keys options separated by commas, with spaces only inside double quotes, every double quote closed and no backslash at the end" ;;
    command) echo "Invalid SSHCOMMAND_ALLOWED_KEYS: it must not contain a command option, since acl-add sets the forced command itself" ;;
  esac
}

# prints the options acl-add wrote after the forced command in the line of the test key $1, followed by a space and its public key
written_options() {
  local line
  line="$(authorized_keys_line "$1")"
  # shellcheck disable=SC2016
  printf '%s\n' "${line#*'$SSH_ORIGINAL_COMMAND",'}"
}

@test "(core) sshcommand acl-add (refuses SSHCOMMAND_ALLOWED_KEYS that could break the line)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" entry rule value checks locale setting settings=("" LC_ALL=C.UTF-8 LANG=C.UTF-8)
  add_named_key user1 key_user1
  create_test_key key_new
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  # each entry is the rule and the value: control bytes, also inside quotes; a space or tab outside quotes, an unclosed quote or a trailing backslash, which move the end of the options;
  # a backslash hidden as the second byte of a GBK, Shift_JIS or GB18030 character (0x81) or a Big5 one (0xa4), which escapes the closing quote when bytes are compared; a command option in any case
  # shellcheck disable=SC2016
  local entries=(
    cntrl$'\n'"no-pty"$'\n'"$(cat "${TEST_KEY_DIR}/key_user1.pub")"
    cntrl$'\n'$'no-pty\r'
    cntrl$'\n'$'a\tb'
    cntrl$'\n'$'a\001b'
    cntrl$'\n'$'a\177b'
    cntrl$'\n'$'environment="A=b\tc"'
    grammar$'\n'"no-pty $(key_blob key_user1)"
    grammar$'\n''no-pty '
    grammar$'\n''from="a'
    grammar$'\n''from="a\"'
    grammar$'\n''no-pty\'
    grammar$'\n''environment="X='
    grammar$'\n'$'environment="X=\x81\x5c"'
    grammar$'\n'$'environment="X=\xa4\x5c"'
    command$'\n''command="id"'
    command$'\n''no-pty,COMMAND="id"'
    command$'\n''from="a,b",Command="x"'
    command$'\n''a\,command="x"'
    command$'\n''environment="X=a\"",command="id"'
    command$'\n''environment="X=a\\\"b",command="id"'
    grammar$'\n''environment="X=a\\",command="id"'
  )
  # also in a multibyte locale whose characters can end in those bytes, when one is installed
  locale="$(locale -a | grep -i -m 1 -E '\.(gbk|big5|sjis|gb18030)$' || true)"
  if [[ -n "$locale" ]]; then
    settings+=("LC_ALL=$locale")
  fi
  echo "locale settings: ${settings[*]}"
  for setting in "${settings[@]}"; do
    for entry in "${entries[@]}"; do
      rule="${entry%%$'\n'*}"
      value="${entry#*$'\n'}"
      for checks in true false; do
        run env -u LC_ALL ${setting:+"$setting"} SSHCOMMAND_ALLOWED_KEYS="$value" SSHCOMMAND_CHECK_DUPLICATE_NAME="$checks" SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT="$checks" sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
        echo "acl-add with SSHCOMMAND_ALLOWED_KEYS [$value] and duplicate checks $checks with the locale setting [$setting]: status $status, output: $output"
        assert_failure "$(invalid_allowed_keys_error "$rule")"
        cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "the refused acl-add with [$value] changed authorized_keys"
      done
    done
  done

  # the value is checked before the user is looked up
  run env SSHCOMMAND_ALLOWED_KEYS='no-pty ' sshcommand acl-add no-such-user-333 new "${TEST_KEY_DIR}/key_new.pub"
  echo "acl-add for a user that does not exist: status $status, output: $output"
  assert_failure "$(invalid_allowed_keys_error grammar)"
}

@test "(core) sshcommand acl-add (SSHCOMMAND_ALLOWED_KEYS options are written as given)" {
  # baseline: passes on main too, and fails when acl-add refuses more than it must
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" value setting
  # non-ASCII bytes are compared as bytes in every locale: invalid UTF-8, and U+0085, a control character only in a UTF-8 locale
  local values=('from="a,b",no-pty' 'restrict,permitopen="localhost:80",environment="A=b c"' 'environment="X=\"y\""' 'no-pty,' ',no-pty' 'environment="X=a\",command=literal"' 'environment="X=a\\\",command=literal"' 'environment="X=a\\\"b"' $'environment="N=jos\xc3\xa9"' $'environment="N=bad\xffbyte"' $'environment="N=\xc2\x85"')
  create_test_key key_opts
  for setting in "" LC_ALL=C.UTF-8 LANG=C.UTF-8; do
    for value in "${values[@]}"; do
      : >"$authorized_keys"
      run env -u LC_ALL ${setting:+"$setting"} SSHCOMMAND_ALLOWED_KEYS="$value" sshcommand acl-add "$TEST_USER" opts "${TEST_KEY_DIR}/key_opts.pub"
      echo "acl-add with SSHCOMMAND_ALLOWED_KEYS [$value] with the locale setting [$setting]: status $status, output: $output"
      assert_success "$(sha256_of key_opts)"
      assert_equal "$value $(cat "${TEST_KEY_DIR}/key_opts.pub")" "$(written_options key_opts)"
    done
  done

  # an empty value means the default options
  : >"$authorized_keys"
  run env SSHCOMMAND_ALLOWED_KEYS= sshcommand acl-add "$TEST_USER" opts "${TEST_KEY_DIR}/key_opts.pub"
  echo "acl-add with an empty SSHCOMMAND_ALLOWED_KEYS: status $status, output: $output"
  assert_success
  assert_equal "$DEFAULT_ALLOWED_KEYS $(cat "${TEST_KEY_DIR}/key_opts.pub")" "$(written_options key_opts)"
}

@test "(core) sshcommand acl-add (a line with quoted options is read the same by every parser)" {
  # baseline: passes on main too, and fails when a parser reads the options field of a line acl-add writes differently
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" options='from="a,b",environment="A=b c",no-pty' content
  add_named_key plain key_plain
  cp "$authorized_keys" "$TEST_KEY_DIR/plain_keys"
  create_test_key key_q
  create_test_key key_other
  run env SSHCOMMAND_ALLOWED_KEYS="$options" sshcommand acl-add "$TEST_USER" quoted "${TEST_KEY_DIR}/key_q.pub"
  echo "acl-add: status $status, output: $output"
  assert_success

  run sshcommand list "$TEST_USER"
  echo "list: status $status, output: $output"
  assert_success "$(
    list_text_line "$(sha256_of key_plain)" plain "$DEFAULT_ALLOWED_KEYS"
    list_text_line "$(sha256_of key_q)" quoted "$options"
  )"
  assert_equal \
    "$(list_json \
      "$(sha256_of key_plain)" plain "$DEFAULT_ALLOWED_KEYS" "$(cat "${TEST_KEY_DIR}/key_plain.pub")" \
      "$(sha256_of key_q)" quoted "$options" "$(cat "${TEST_KEY_DIR}/key_q.pub")")" \
    "$(sshcommand list "$TEST_USER" "" json | jq -cM .)"

  run sshcommand acl-add "$TEST_USER" other "${TEST_KEY_DIR}/key_q.pub"
  echo "acl-add of the same key: status $status, output: $output"
  assert_failure "Duplicate ssh public key specified"
  run sshcommand acl-add "$TEST_USER" quoted "${TEST_KEY_DIR}/key_other.pub"
  echo "acl-add under the same name: status $status, output: $output"
  assert_failure "Duplicate ssh key name"

  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_q)"
  echo "acl-remove-by-fingerprint: status $status, output: $output"
  assert_success
  cmp "$TEST_KEY_DIR/plain_keys" "$authorized_keys" || flunk "acl-remove-by-fingerprint did not remove exactly the line of key_q"

  run env SSHCOMMAND_ALLOWED_KEYS="$options" sshcommand acl-add "$TEST_USER" quoted "${TEST_KEY_DIR}/key_q.pub"
  assert_success
  run sshcommand acl-remove "$TEST_USER" quoted
  echo "acl-remove: status $status, output: $output"
  assert_success
  cmp "$TEST_KEY_DIR/plain_keys" "$authorized_keys" || flunk "acl-remove did not remove exactly the line of key_q"

  # a line storing the MD5 fingerprint is only found through its key field, which the options grammar reaches past the quoted options
  run env SSHCOMMAND_ALLOWED_KEYS="$options" sshcommand acl-add "$TEST_USER" quoted "${TEST_KEY_DIR}/key_q.pub"
  assert_success
  content="$(cat "$authorized_keys")"
  printf '%s\n' "${content/"FINGERPRINT=$(sha256_of key_q) "/"FINGERPRINT=MD5:$(md5_hex key_q) "}" >"$authorized_keys"
  grep -F "FINGERPRINT=MD5:$(md5_hex key_q) NAME=\\\"quoted\\\" " "$authorized_keys" || flunk "the line of key_q does not store its MD5 fingerprint"
  run sshcommand acl-add "$TEST_USER" other "${TEST_KEY_DIR}/key_q.pub"
  echo "acl-add of the same key with an MD5 line: status $status, output: $output"
  assert_failure "Duplicate ssh public key specified"
  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_q)"
  echo "acl-remove-by-fingerprint with an MD5 line: status $status, output: $output"
  assert_success
  cmp "$TEST_KEY_DIR/plain_keys" "$authorized_keys" || flunk "acl-remove-by-fingerprint did not remove exactly the MD5 line of key_q"
}

@test "(core) sshcommand acl-add (backslash sequences in SSHCOMMAND_ALLOWED_KEYS are written literally with xpg_echo on)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" value='environment="A=x\ty\nz\c"'
  # BASHOPTS in the environment turns the option on in the bash that runs sshcommand
  run env BASHOPTS=xpg_echo bash -c 'shopt -q xpg_echo && echo "a\tb"'
  echo "xpg_echo check: status $status, output: $output"
  assert_success "$(printf 'a\tb')"

  create_test_key_with_comment key_opts 'comment\twith\nbackslashes'
  : >"$authorized_keys"
  run env BASHOPTS=xpg_echo SSHCOMMAND_ALLOWED_KEYS="$value" sshcommand acl-add "$TEST_USER" opts "${TEST_KEY_DIR}/key_opts.pub"
  echo "acl-add with xpg_echo: status $status, output: $output"
  assert_success "$(sha256_of key_opts)"
  assert_equal 1 "$(wc -l <"$authorized_keys")"
  assert_equal "$value $(cat "${TEST_KEY_DIR}/key_opts.pub")" "$(written_options key_opts)"

  run env BASHOPTS=xpg_echo sshcommand list "$TEST_USER"
  echo "list with xpg_echo: status $status, output: $output"
  assert_success "$(list_text_line "$(sha256_of key_opts)" opts "$value")"
}

# the error fn-run-detached prints when a command run as the test user does not finish within $1 seconds, by default 2
timeout_line() {
  echo "Stopped the command run as ${TEST_USER} after ${1:-2} seconds, the limit SSHCOMMAND_AS_USER_TIMEOUT sets: it did not finish, for example because a file it opened is a named pipe"
}

size_error() {
  echo "/home/${TEST_USER}/.ssh/authorized_keys is larger than 16 MiB (16777216 bytes), the most the checks of acl-add and acl-remove-by-fingerprint read; acl-remove still removes keys by name, or edit the file by hand"
}

# replaces authorized_keys with a FIFO, as the test user
fifo_authorized_keys() {
  # shellcheck disable=SC2016
  runuser -u "$TEST_USER" -- sh -c 'rm -f "$1" && mkfifo "$1"' _ "/home/${TEST_USER}/.ssh/authorized_keys"
}

# runs sshcommand with the arguments after $1 in the background, in a session of its own, with SSHCOMMAND_AS_USER_TIMEOUT set to $1, waits at most 10 s for it to end and sets LIMITED_STATUS;
# its output goes to SCRATCH_DIR/stdout and SCRATCH_DIR/stderr, and teardown ends what is left, also when the wait fails
run_limited() {
  local limit="$1"
  shift
  if [[ -z "$SCRATCH_DIR" ]]; then
    make_scratch_dir
  fi
  SSHCOMMAND_AS_USER_TIMEOUT="$limit" setsid sshcommand "$@" >"$SCRATCH_DIR/stdout" 2>"$SCRATCH_DIR/stderr" </dev/null 3>&- &
  BACKGROUND_PID=$!
  # a command may run for the limit and then take a few seconds to stop
  wait_within "$((limit + 10))" process_group_gone "$BACKGROUND_PID"
  LIMITED_STATUS=0
  wait "$BACKGROUND_PID" || LIMITED_STATUS=$?
  echo "sshcommand $*: status $LIMITED_STATUS, stdout: $(cat "$SCRATCH_DIR/stdout"), stderr: $(cat "$SCRATCH_DIR/stderr")"
}

# makes way for a shim at /usr/local/bin/$1, the directory the fixed PATH of commands run as the user searches first, by moving any program already there aside for teardown to put back;
# the caller then writes the shim, which teardown removes
prepare_shim() {
  local program="$1" path="/usr/local/bin/$1" installed
  # a shim this test already made way for is simply written again
  for installed in "${INSTALLED_SHIMS[@]}"; do
    if [[ "$installed" == "$program" ]]; then
      return 0
    fi
  done
  if [[ -z "$SHIM_BACKUP_DIR" ]]; then
    SHIM_BACKUP_DIR="$(mktemp -d /tmp/sshcommand-shims.XXXXXX)"
    chmod 0755 "$SHIM_BACKUP_DIR"
  fi
  if [[ -e "$path" ]] || [[ -L "$path" ]]; then
    # a program is only recorded once it is moved aside, so teardown never removes a program it cannot put back
    mv -T -- "$path" "$SHIM_BACKUP_DIR/$program" || return 1
  fi
  INSTALLED_SHIMS+=("$program")
}

# prints the program a shim for $1 runs: the one prepare_shim moved aside, or the one in the system directories
shim_real() {
  if [[ -e "$SHIM_BACKUP_DIR/$1" ]]; then
    echo "$SHIM_BACKUP_DIR/$1"
  else
    PATH=/usr/sbin:/usr/bin:/sbin:/bin command -v "$1"
  fi
}

# installs one shim as cat and as head that counts the reads of authorized_keys by either program as the test user
# and right before read number $1 replaces authorized_keys with what $2 names: fifo, or zero for a symlink to /dev/zero; so the swap comes at the same read whichever program reads the file
install_swap_shim() {
  local nth="$1" what="$2" program swap
  if [[ -z "$SCRATCH_DIR" ]]; then
    make_scratch_dir
  fi
  case "$what" in
    fifo) swap='mkfifo "$ak"' ;;
    zero) swap='ln -s /dev/zero "$ak"' ;;
  esac
  : >"$SCRATCH_DIR/reads"
  chown "$TEST_USER" "$SCRATCH_DIR/reads"
  for program in cat head; do
    prepare_shim "$program"
    # shellcheck disable=SC2016
    printf '%s\n' '#!/bin/sh' \
      "ak='/home/${TEST_USER}/.ssh/authorized_keys' count='$SCRATCH_DIR/reads' uid='$(id -u "$TEST_USER")'" \
      'last=""' \
      'for arg do last="$arg"; done' \
      'if [ "$(id -u)" = "$uid" ] && [ "$last" = "$ak" ]; then' \
      '  n=0' \
      '  read -r n <"$count" || n=0' \
      '  n=$((n + 1))' \
      '  echo "$n" >"$count"' \
      "  if [ \"\$n\" -eq $nth ]; then rm -f \"\$ak\" && $swap; fi" \
      'fi' \
      "exec '$(shim_real "$program")' \"\$@\"" >"/usr/local/bin/$program"
    chmod 0755 "/usr/local/bin/$program"
  done
}

# installs a mktemp shim that, for the temporary .sshcommand of create, leaves a FIFO at the new name
install_mktemp_shim() {
  local real
  prepare_shim mktemp
  real="$(shim_real mktemp)"
  # shellcheck disable=SC2016
  printf '%s\n' '#!/bin/sh' \
    "target='/home/${TEST_USER}/.sshcommand.XXXXXX' uid='$(id -u "$TEST_USER")' real='$real'" \
    'last=""' \
    'for arg do last="$arg"; done' \
    'if [ "$(id -u)" = "$uid" ] && [ "$last" = "$target" ]; then' \
    '  tmp="$("$real" "$@")" && rm -f "$tmp" && mkfifo "$tmp" && printf "%s\n" "$tmp"' \
    '  exit' \
    'fi' \
    'exec "$real" "$@"' >/usr/local/bin/mktemp
  chmod 0755 /usr/local/bin/mktemp
}

# succeeds when a process of the test user runs
user_process_running() {
  local dir uid
  uid="$(id -u "$TEST_USER")"
  for dir in /proc/[0-9]*; do
    if [[ "$(stat -c %u "$dir" 2>/dev/null)" == "$uid" ]]; then
      return 0
    fi
  done
  return 1
}

# prints the pid and start time of every zombie whose parent is init, one per line
orphaned_zombies() {
  local dir fields ppid start state
  for dir in /proc/[0-9]*; do
    fields="$(sed 's/.*) //' "$dir/stat" 2>/dev/null)" || continue
    read -r state ppid _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ _ start _ <<<"$fields"
    if [[ "$state" == Z ]] && [[ "$ppid" == 1 ]]; then
      echo "${dir#/proc/} $start"
    fi
  done
}

# records the orphaned zombies there are before the operation, which nothing_left_behind does not count
record_zombies() {
  ZOMBIES_BEFORE="$(orphaned_zombies)"
}

# succeeds when no process of the test user, no watcher of fn-run-detached and no orphaned zombie that init has not reaped yet is left, other than the zombies record_zombies found
nothing_left_behind() {
  local dir uid zombie
  while read -r zombie; do
    if [[ -n "$zombie" ]] && ! grep -qxF -- "$zombie" <<<"$ZOMBIES_BEFORE"; then
      return 1
    fi
  done <<<"$(orphaned_zombies)"
  uid="$(id -u "$TEST_USER")"
  for dir in /proc/[0-9]*; do
    if [[ "$(stat -c %u "$dir" 2>/dev/null)" == "$uid" ]]; then
      return 1
    fi
    if [[ "$(tr '\0' ' ' <"$dir/cmdline" 2>/dev/null)" == *"kill -KILL 0"* ]]; then
      return 1
    fi
  done
  return 0
}

@test "(core) fn-run-as-user (a command that does not finish is stopped at the limit)" {
  record_zombies
  local fn
  make_scratch_dir
  runuser -u "$TEST_USER" -- mkfifo "$SCRATCH_DIR/fifo"
  # with runuser the user's processes are in the process group that is killed; util-linux su moves them to a session of their own, which teardown ends
  for fn in fn-run-as-user fn-run-as-user-su; do
    # the FIFO is opened by a grandchild, which keeps the pipes of the output open
    # shellcheck disable=SC2016
    SSHCOMMAND_AS_USER_TIMEOUT=2 setsid bash -c 'source /usr/local/bin/sshcommand && "$1" "$2" sh -c "cat \"\$1\"; echo after" sh "$3"' _ "$fn" "$TEST_USER" "$SCRATCH_DIR/fifo" >"$SCRATCH_DIR/stdout" 2>"$SCRATCH_DIR/stderr" </dev/null 3>&- &
    BACKGROUND_PID=$!
    wait_until process_group_gone "$BACKGROUND_PID"
    LIMITED_STATUS=0
    wait "$BACKGROUND_PID" || LIMITED_STATUS=$?
    echo "$fn: status $LIMITED_STATUS, stdout: $(cat "$SCRATCH_DIR/stdout"), stderr: $(cat "$SCRATCH_DIR/stderr")"
    assert_equal 137 "$LIMITED_STATUS"
    assert_equal "" "$(cat "$SCRATCH_DIR/stdout")"
    assert_equal "$(timeout_line)" "$(cat "$SCRATCH_DIR/stderr")"
    if [[ "$fn" == fn-run-as-user ]]; then
      wait_until nothing_left_behind
    fi
  done
}

# prints the pids of the children of the process $1, one per line
child_pids() {
  local fields ppid stat
  for stat in /proc/[0-9]*/stat; do
    fields="$(sed 's/.*) //' "$stat" 2>/dev/null)" || continue
    read -r _ ppid _ <<<"$fields"
    if [[ "$ppid" == "$1" ]]; then
      stat="${stat#/proc/}"
      echo "${stat%/stat}"
    fi
  done
}

# prints the pid $1 and the pids of all its descendants, one per line
process_tree() {
  local child
  echo "$1"
  for child in $(child_pids "$1"); do
    process_tree "$child"
  done
}

# succeeds when the process $1 is one of the shells of the supervisor of fn-run-detached
supervisor_shell() {
  [[ "$(tr '\0' ' ' <"/proc/$1/cmdline" 2>/dev/null)" == *"kill -KILL 0"* ]]
}

# sets SUPERVISOR_PID to the supervisor of fn-run-detached under BACKGROUND_PID and WATCHER_PID to its only watcher,
# and succeeds once the command wrote $1 to stdout and $2 to stderr and both readers of its output run
find_supervisor_ready() {
  local pid watchers=() readers=0
  SUPERVISOR_PID=""
  WATCHER_PID=""
  for pid in $(process_tree "$BACKGROUND_PID"); do
    if supervisor_shell "$pid" && ! supervisor_shell "$(awk '{print $4}' "/proc/$pid/stat" 2>/dev/null)"; then
      SUPERVISOR_PID="$pid"
    fi
  done
  [[ -n "$SUPERVISOR_PID" ]] || return 1
  for pid in $(child_pids "$SUPERVISOR_PID"); do
    if supervisor_shell "$pid" && [[ "$(readlink "/proc/$pid/fd/1")" == /dev/null ]]; then
      watchers+=("$pid")
    fi
  done
  for pid in $(process_tree "$SUPERVISOR_PID"); do
    if [[ "$(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null)" == "cat " ]]; then
      readers=$((readers + 1))
    fi
  done
  [[ "${#watchers[@]}" -eq 1 ]] && [[ "$readers" -eq 2 ]] || return 1
  WATCHER_PID="${watchers[0]}"
  [[ "$(cat "$SCRATCH_DIR/stdout")" == "$1" ]] && [[ "$(cat "$SCRATCH_DIR/stderr")" == "$2" ]]
}

# prints, for each process of the supervisor SUPERVISOR_PID that holds a descriptor $1 open, its pid, whether it is a supervisor shell and the descriptor
descriptor_holders() {
  local fd pid
  for pid in $(process_tree "$SUPERVISOR_PID"); do
    for fd in "/proc/$pid/fd/"*; do
      if [[ "${fd##*/}" == "$1" ]]; then
        if supervisor_shell "$pid"; then
          echo "$pid shell"
        else
          echo "$pid $(tr '\0' ' ' <"/proc/$pid/cmdline" 2>/dev/null)"
        fi
      fi
    done
  done
}

@test "(core) fn-run-as-user (a notice of the shell that supervises the command never reaches stderr)" {
  local fn holder holders supervisor_stderr
  make_scratch_dir
  # shellcheck disable=SC2016
  printf '%s\n' 'echo out' 'echo err >&2' 'i=0' \
    'while [ ! -e "$1" ]; do' \
    '  i=$((i + 1))' \
    '  if [ "$i" -gt 300 ]; then echo expired; exit 1; fi' \
    '  sleep 0.1' \
    'done' \
    'echo done' >"$SCRATCH_DIR/wait-flag.sh"
  chmod 0755 "$SCRATCH_DIR/wait-flag.sh"
  for fn in fn-run-as-user fn-run-as-user-su; do
    rm -f "$SCRATCH_DIR/flag"
    # shellcheck disable=SC2016
    setsid bash -c 'source /usr/local/bin/sshcommand && "$1" "$2" sh "$3" "$4"' _ "$fn" "$TEST_USER" "$SCRATCH_DIR/wait-flag.sh" "$SCRATCH_DIR/flag" >"$SCRATCH_DIR/stdout" 2>"$SCRATCH_DIR/stderr" </dev/null 3>&- &
    BACKGROUND_PID=$!
    wait_until find_supervisor_ready out err
    echo "$fn: supervisor $SUPERVISOR_PID, watcher $WATCHER_PID"
    # the descriptors are checked after the output, so a notice on stderr is the first failure reported
    supervisor_stderr="$(readlink "/proc/$SUPERVISOR_PID/fd/2")"
    holders="$(descriptor_holders 6)"
    # the watcher ends and the supervisor reaps it before it ends the watcher itself, as when it is reaped between the kill and the wait of the supervisor
    kill -KILL "$WATCHER_PID"
    wait_until test ! -e "/proc/$WATCHER_PID"
    touch "$SCRATCH_DIR/flag"
    wait_until process_group_gone "$BACKGROUND_PID"
    LIMITED_STATUS=0
    wait "$BACKGROUND_PID" || LIMITED_STATUS=$?
    echo "$fn: status $LIMITED_STATUS, stdout: $(cat "$SCRATCH_DIR/stdout"), stderr: $(cat "$SCRATCH_DIR/stderr")"
    assert_equal 0 "$LIMITED_STATUS"
    assert_equal "out"$'\n'"done" "$(cat "$SCRATCH_DIR/stdout")"
    assert_equal "err" "$(cat "$SCRATCH_DIR/stderr")"
    assert_equal /dev/null "$supervisor_stderr"
    # only the shells of the supervisor keep the stderr of the caller on fd 6, and the watcher does not
    while read -r holder; do
      echo "fd 6 held by: $holder"
      [[ -z "$holder" ]] || [[ "$holder" == *" shell" ]] || flunk "a process other than a shell of the supervisor holds fd 6: $holder"
      [[ "$holder" != "$WATCHER_PID "* ]] || flunk "the watcher holds fd 6"
    done <<<"$holders"
  done
}

@test "(core) fn-run-as-user (a reader of the output that fails still reports its error)" {
  local fn
  for fn in fn-run-as-user fn-run-as-user-su; do
    run bash -c "source /usr/local/bin/sshcommand && $fn $TEST_USER echo hello >/dev/full"
    echo "$fn: status $status, output: $output"
    assert_output "cat: write error: No space left on device"
  done
}

@test "(core) fn-run-as-user (passes the output on when the caller closed stderr)" {
  local fn
  for fn in fn-run-as-user fn-run-as-user-su; do
    run bash -c "source /usr/local/bin/sshcommand && $fn $TEST_USER echo hello 2>&-"
    echo "$fn: status $status, output: $output"
    assert_success "hello"
  done
}

@test "(core) sshcommand acl-add (a FIFO at authorized_keys stops the duplicate check at the limit)" {
  record_zombies
  fifo_authorized_keys
  run_limited 2 acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
  wait_until nothing_left_behind
}

@test "(core) sshcommand acl-add (a FIFO at authorized_keys stops the append at the limit)" {
  fifo_authorized_keys
  SSHCOMMAND_CHECK_DUPLICATE_NAME=false SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false run_limited 2 acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand acl-remove (a FIFO at authorized_keys stops the rewrite at the limit)" {
  fifo_authorized_keys
  run_limited 2 acl-remove "$TEST_USER" user1
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand list (authorized_keys swapped for a FIFO after the checks stops at the limit)" {
  add_named_key good key_good
  install_swap_shim 1 fifo
  run_limited 2 list "$TEST_USER"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "" "$(cat "$SCRATCH_DIR/stdout")"
  assert_equal "$(timeout_line)"$'\n'"$(list_read_error)" "$(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand acl-remove-by-fingerprint (authorized_keys swapped for a FIFO after a check stops at the limit)" {
  local nth
  create_test_key key_good
  # read 1 is the scan, read 2 the check after the rewrite
  for nth in 1 2; do
    rm -f "/home/${TEST_USER}/.ssh/authorized_keys"
    run sshcommand acl-add "$TEST_USER" good "${TEST_KEY_DIR}/key_good.pub"
    assert_success
    install_swap_shim "$nth" fifo
    run_limited 2 acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_good)"
    assert_equal 1 "$LIMITED_STATUS"
    assert_equal "$(timeout_line)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
    rm -rf "$SCRATCH_DIR"
    SCRATCH_DIR=""
  done
}

@test "(core) sshcommand create (a FIFO at the temporary .sshcommand stops the write at the limit)" {
  install_mktemp_shim
  run_limited 2 create "$TEST_USER" ls
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"Unable to write /home/${TEST_USER}/.sshcommand as ${TEST_USER} (see the error above); if it is a permission error, make sure ${TEST_USER} has write and search permission on /home/${TEST_USER} (the directory it points at, if it is a symlink), since .sshcommand is replaced by a new file" "$(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand acl-add (a link to a device that never ends fails the duplicate check at once)" {
  local device
  for device in /dev/zero /dev/urandom; do
    rm -f "/home/${TEST_USER}/.ssh/authorized_keys"
    ln -s "$device" "/home/${TEST_USER}/.ssh/authorized_keys"
    run_limited 60 acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
    assert_equal 1 "$LIMITED_STATUS"
    assert_equal "$(size_error)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
  done
}

@test "(core) sshcommand acl-remove-by-fingerprint (authorized_keys swapped for a link to /dev/zero after a check fails at once)" {
  local nth
  create_test_key key_good
  # read 1 is the scan, read 2 the check after the rewrite
  for nth in 1 2; do
    rm -f "/home/${TEST_USER}/.ssh/authorized_keys"
    run sshcommand acl-add "$TEST_USER" good "${TEST_KEY_DIR}/key_good.pub"
    assert_success
    install_swap_shim "$nth" zero
    run_limited 60 acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_good)"
    assert_equal 1 "$LIMITED_STATUS"
    assert_equal "$(size_error)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
    rm -rf "$SCRATCH_DIR"
    SCRATCH_DIR=""
  done
}

# writes authorized_keys as the line of key_good followed by a comment line that pads the file to $1 bytes
pad_authorized_keys() {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line
  line="$(managed_line "$(sha256_of key_good)" good key_good)"
  {
    printf '%s\n#' "$line"
    head -c "$(($1 - ${#line} - 3))" /dev/zero | tr '\0' x
    echo
  } >"$authorized_keys"
  assert_equal "$1" "$(stat -c %s "$authorized_keys")"
}

@test "(core) sshcommand acl-add and acl-remove-by-fingerprint (read at most 16 MiB)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" size
  create_test_key key_good
  create_test_key key_new

  # a file of exactly the limit is read completely
  pad_authorized_keys 16777216
  run_limited 60 acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_equal 0 "$LIMITED_STATUS"
  pad_authorized_keys 16777216
  run_limited 60 acl-add "$TEST_USER" good "${TEST_KEY_DIR}/key_good.pub"
  assert_equal "Duplicate ssh key name" "$(cat "$SCRATCH_DIR/stderr")"
  run_limited 60 acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_good)"
  assert_equal 0 "$LIMITED_STATUS"

  # one byte more, or a sparse file whose NUL bytes the shell drops, is refused without a change
  for size in 16777217 sparse; do
    if [[ "$size" == sparse ]]; then
      pad_authorized_keys 16777216
      truncate -s 64G "$authorized_keys"
    else
      pad_authorized_keys "$size"
    fi
    if [[ "$size" != sparse ]]; then
      cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
    fi
    run_limited 60 acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
    assert_equal 1 "$LIMITED_STATUS"
    assert_equal "$(size_error)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
    run_limited 60 acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_good)"
    assert_equal 1 "$LIMITED_STATUS"
    assert_equal "$(size_error)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
    if [[ "$size" != sparse ]]; then
      cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
    fi
  done
  rm -f "$authorized_keys"
}

@test "(core) sshcommand acl-add (a read that fails part-way stops the duplicate check)" {
  mkdir -p "$LINKED_DIR"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nfor arg do file="$arg"; done\n/usr/bin/head -c 20 -- "$file"\necho "head: read error" >&2\nexit 1\n' >"$LINKED_DIR/head"
  chmod 0755 "$LINKED_DIR/head"
  add_named_key user1 key_first
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"

  # fn-run-as-user runs the commands with a head that copies part of the file and then fails
  run bash -c "source /usr/local/bin/sshcommand && fn-run-as-user() { shift; PATH=\"$LINKED_DIR:\$PATH\" \"\$@\"; } && sshcommand-acl-add $TEST_USER user2 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_failure
  assert_line "head: read error"
  assert_line "$(authorized_keys_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand (refuses an SSHCOMMAND_AS_USER_TIMEOUT that is not a whole number of seconds from 1 to 999999)" {
  local value
  cp "/home/${TEST_USER}/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"
  for value in 0 08 010 -1 1.5 abc 1000000 " 60" "60 " $'60\n' 1e3; do
    run env SSHCOMMAND_AS_USER_TIMEOUT="$value" sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
    echo "value [$value]: status $status, output: $output"
    assert_failure "Invalid SSHCOMMAND_AS_USER_TIMEOUT: it must be a whole number of seconds from 1 to 999999"
    cmp "$TEST_KEY_DIR/expected_keys" "/home/${TEST_USER}/.ssh/authorized_keys" || flunk "authorized_keys changed with [$value]"
  done
  # an empty value means the default, as for the other settings
  for value in "" 60 999999; do
    run env SSHCOMMAND_AS_USER_TIMEOUT="$value" sshcommand acl-add "$TEST_USER" "user-$value" "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
    echo "value [$value]: status $status, output: $output"
    assert_success "$(fingerprint_of "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")"
    run sshcommand acl-remove "$TEST_USER" "user-$value"
    assert_success
  done
}

@test "(core) sshcommand (commands that finish leave no process behind)" {
  record_zombies
  # baseline: passes on main too
  add_named_key good key_good
  wait_until nothing_left_behind
  run sshcommand list "$TEST_USER"
  assert_success
  wait_until nothing_left_behind
  run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_good)"
  assert_success
  wait_until nothing_left_behind
}

@test "(core) sshcommand acl-add (killing sshcommand during a hang ends the capture of its output)" {
  record_zombies
  # on main the capture ends too, as the readers of the output are in sshcommand's process group, but the user's blocked read is left behind, which the last check finds
  make_scratch_dir
  fifo_authorized_keys
  # the capture ends when every process holding its pipe is gone; sshcommand runs in a session of its own, whose id it writes first, and the default limit applies
  # shellcheck disable=SC2016
  setsid bash -c 'out="$(bash -c "echo \$\$ >\"\$1/pid\"; exec setsid sshcommand acl-add \"\$2\" user1 \"\$3\"" _ "$1" "$2" "$3" 2>&1)"; echo done >"$1/done"' _ "$SCRATCH_DIR" "$TEST_USER" "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub" </dev/null >/dev/null 2>&1 3>&- &
  BACKGROUND_PID=$!
  # any process of the user, as main blocks in grep and this version in head
  wait_until user_process_running
  wait_until test -s "$SCRATCH_DIR/pid"
  kill -KILL -- "-$(cat "$SCRATCH_DIR/pid")"
  wait_until test -s "$SCRATCH_DIR/done"
  wait_until nothing_left_behind
}

@test "(core) sshcommand acl-add (a closed stderr does not stop the limit)" {
  record_zombies
  make_scratch_dir
  fifo_authorized_keys
  SSHCOMMAND_AS_USER_TIMEOUT=2 setsid sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub" >"$SCRATCH_DIR/stdout" 2>&- </dev/null 3>&- &
  BACKGROUND_PID=$!
  wait_until process_group_gone "$BACKGROUND_PID"
  LIMITED_STATUS=0
  wait "$BACKGROUND_PID" || LIMITED_STATUS=$?
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "" "$(cat "$SCRATCH_DIR/stdout")"
  wait_until nothing_left_behind
}

@test "(core) sshcommand acl-add (job control in root's environment keeps the status and the limit)" {
  record_zombies
  # baseline: the status passes on main too; SHELLOPTS in the environment turns on job control in the bash that runs sshcommand, which bash turns off again in the subshell of fn-run-detached
  run env SHELLOPTS=monitor bash -c 'source /usr/local/bin/sshcommand && fn-run-as-user "$1" sh -c "echo out; exit 3"' _ "$TEST_USER"
  echo "status $status, output: $output"
  assert_equal 3 "$status"
  assert_output "out"

  make_scratch_dir
  fifo_authorized_keys
  env SHELLOPTS=monitor SSHCOMMAND_AS_USER_TIMEOUT=2 setsid sshcommand acl-add "$TEST_USER" user1 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub" >"$SCRATCH_DIR/stdout" 2>"$SCRATCH_DIR/stderr" </dev/null 3>&- &
  BACKGROUND_PID=$!
  wait_until process_group_gone "$BACKGROUND_PID"
  LIMITED_STATUS=0
  wait "$BACKGROUND_PID" || LIMITED_STATUS=$?
  echo "status $LIMITED_STATUS, stderr: $(cat "$SCRATCH_DIR/stderr")"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
  wait_until nothing_left_behind
}

# runs the sshcommand function $1 with the arguments after it, sourced with runuser hidden so commands run as the user through su, in the background with a limit of 2 s; waits like run_limited
run_limited_su() {
  if [[ -z "$SCRATCH_DIR" ]]; then
    make_scratch_dir
  fi
  # shellcheck disable=SC2016
  SSHCOMMAND_AS_USER_TIMEOUT=2 setsid bash -c 'source /usr/local/bin/sshcommand && fn-find-runuser() { return 1; } && "$@"' _ "$@" >"$SCRATCH_DIR/stdout" 2>"$SCRATCH_DIR/stderr" </dev/null 3>&- &
  BACKGROUND_PID=$!
  wait_until process_group_gone "$BACKGROUND_PID"
  LIMITED_STATUS=0
  wait "$BACKGROUND_PID" || LIMITED_STATUS=$?
  echo "$1: status $LIMITED_STATUS, stderr: $(cut -c1-300 "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand create and acl-add (input that a command stopped on the su path never read does not hold root)" {
  local big
  # more than a pipe holds, so root's writer blocks until its reader goes away; util-linux su keeps the user's processes alive after the limit
  big="$(head -c 100000 /dev/zero | tr '\0' x)"

  install_mktemp_shim
  run_limited_su sshcommand-create "$TEST_USER" "echo $big"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"Unable to write /home/${TEST_USER}/.sshcommand as ${TEST_USER} (see the error above); if it is a permission error, make sure ${TEST_USER} has write and search permission on /home/${TEST_USER} (the directory it points at, if it is a symlink), since .sshcommand is replaced by a new file" "$(cat "$SCRATCH_DIR/stderr")"

  # a key line with a long comment, appended by tee, which blocks opening the FIFO without reading its input
  printf '%s %s\n' "$(cut -d ' ' -f 1,2 "${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub")" "$big" >"$TEST_KEY_DIR/long_comment.pub"
  fifo_authorized_keys
  SSHCOMMAND_CHECK_DUPLICATE_NAME=false SSHCOMMAND_CHECK_DUPLICATE_FINGERPRINT=false run_limited_su sshcommand-acl-add "$TEST_USER" user1 "$TEST_KEY_DIR/long_comment.pub"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"$(authorized_keys_error)" "$(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) fn-read-bounded-script (a temporary file that cannot be opened is removed and the shell goes on)" {
  make_scratch_dir
  mkdir -p "$LINKED_DIR"
  # mktemp leaves a symlink into a missing directory, so opening the temporary file fails
  # shellcheck disable=SC2016
  printf '#!/bin/sh\nln -s "$TMPDIR/missing/file" "$TMPDIR/tmp.test" && echo "$TMPDIR/tmp.test"\n' >"$LINKED_DIR/mktemp"
  chmod 0755 "$LINKED_DIR/mktemp"
  # the script starts on a new line, as the command substitution drops the last newline of the function
  local script=$'\n''read_bounded "$1"; echo "status $?"'
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && PATH="$4:$PATH" TMPDIR="$1" sh -c "$(fn-read-bounded-script)$2" sh "$3"' _ "$SCRATCH_DIR" "$script" /etc/hostname "$LINKED_DIR"
  echo "status $status, output: $output, left: $(ls -A "$SCRATCH_DIR")"
  assert_line "status 1"
  assert_equal "" "$(ls -A "$SCRATCH_DIR")"
}

@test "(core) fn-read-bounded-script (nothing is copied when the temporary name cannot be removed)" {
  local file
  add_named_key good key_good
  make_scratch_dir
  mkdir -p "$LINKED_DIR"
  printf '#!/bin/sh\nexit 1\n' >"$LINKED_DIR/rm"
  chmod 0755 "$LINKED_DIR/rm"
  local script=$'\n''read_bounded "$1"; echo "status $?"'
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && PATH="$4:$PATH" TMPDIR="$1" sh -c "$(fn-read-bounded-script)$2" sh "$3"' _ "$SCRATCH_DIR" "$script" "/home/${TEST_USER}/.ssh/authorized_keys" "$LINKED_DIR"
  echo "status $status, output: $output, left: $(ls -A "$SCRATCH_DIR")"
  assert_output "status 1"
  for file in "$SCRATCH_DIR"/*; do
    assert_equal 0 "$(stat -c %s "$file")"
  done
}

# runs sshcommand like run_limited with the limit $1, started by perl with TERM ignored, as a service that ignores TERM would start it; an ignored signal stays ignored in every process it starts
run_term_ignored() {
  local limit="$1"
  shift
  if [[ -z "$SCRATCH_DIR" ]]; then
    make_scratch_dir
  fi
  # shellcheck disable=SC2016
  SSHCOMMAND_AS_USER_TIMEOUT="$limit" setsid perl -e '$SIG{TERM} = "IGNORE"; exec @ARGV or die "exec: $!\n"' sshcommand "$@" >"$SCRATCH_DIR/stdout" 2>"$SCRATCH_DIR/stderr" </dev/null 3>&- &
  BACKGROUND_PID=$!
  wait_until process_group_gone "$BACKGROUND_PID"
  LIMITED_STATUS=0
  wait "$BACKGROUND_PID" || LIMITED_STATUS=$?
  echo "sshcommand $*: status $LIMITED_STATUS, stdout: $(cat "$SCRATCH_DIR/stdout"), stderr: $(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand acl-add and list (commands finish when sshcommand starts with TERM ignored)" {
  record_zombies
  create_test_key key_new
  # the limit is 30 s and run_term_ignored waits at most 10 s, so a command that only ends at the limit fails the wait
  run_term_ignored 30 acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_equal 0 "$LIMITED_STATUS"
  assert_equal "$(fingerprint_of "${TEST_KEY_DIR}/key_new.pub")" "$(cat "$SCRATCH_DIR/stdout")"
  run_term_ignored 30 list "$TEST_USER"
  assert_equal 0 "$LIMITED_STATUS"
  assert_equal "$(list_text_line "$(sha256_of key_new)" new "$DEFAULT_ALLOWED_KEYS")" "$(cat "$SCRATCH_DIR/stdout")"
  wait_until nothing_left_behind
}

# installs a cat shim that, run by root without arguments into a removed file as fn-run-detached copies the input, copies the first 10 bytes and fails, as on a full disk;
# an empty input, as for the steps that get none, is copied as usual
install_partial_copy_shim() {
  prepare_shim cat
  # shellcheck disable=SC2016
  printf '%s\n' '#!/bin/sh' \
    "real='$(shim_real cat)'" \
    'if [ "$(id -u)" = 0 ] && [ "$#" -eq 0 ]; then' \
    '  case "$(readlink "/proc/$$/fd/1")" in' \
    '    *" (deleted)")' \
    '      data="$(head -c 10)"' \
    '      if [ -n "$data" ]; then' \
    '        printf "%s" "$data"' \
    '        echo "cat: write error: No space left on device" >&2' \
    '        exit 1' \
    '      fi' \
    '      ;;' \
    '  esac' \
    'fi' \
    'exec "$real" "$@"' >/usr/local/bin/cat
  chmod 0755 /usr/local/bin/cat
}

# installs a mktemp shim that fails when root asks for the temporary file for the input of a command, as in a /tmp root cannot write to
install_failing_input_mktemp_shim() {
  prepare_shim mktemp
  # shellcheck disable=SC2016
  printf '%s\n' '#!/bin/sh' \
    "real='$(shim_real mktemp)'" \
    'if [ "$(id -u)" = 0 ] && [ "$*" = /tmp/sshcommand-input.XXXXXX ]; then' \
    '  echo "mktemp: failed to create file via template /tmp/sshcommand-input.XXXXXX: Permission denied" >&2' \
    '  exit 1' \
    'fi' \
    'exec "$real" "$@"' >/usr/local/bin/mktemp
  chmod 0755 /usr/local/bin/mktemp
}

@test "(core) sshcommand create and acl-add (input root cannot store in full changes no file of the user)" {
  local home="/home/${TEST_USER}" line mode
  add_named_key good key_good
  create_test_key key_new
  cp "$home/.ssh/authorized_keys" "$TEST_KEY_DIR/expected_keys"
  cp "$home/.sshcommand" "$TEST_KEY_DIR/expected_command"
  ls -A "$home" >"$TEST_KEY_DIR/expected_home"
  # a copy that stops part-way, as on a full disk, then a temporary file root cannot create; the shims stay until teardown, and the second fails before the first runs
  for mode in full unwritable; do
    if [[ "$mode" == full ]]; then
      install_partial_copy_shim
      line="Unable to run a command as ${TEST_USER}: unable to store its input in a temporary file"
    else
      install_failing_input_mktemp_shim
      line="Unable to run a command as ${TEST_USER}: unable to create a temporary file for its input"
    fi
    run sshcommand create "$TEST_USER" "echo changed"
    echo "create, $mode: status $status, output: $output"
    assert_failure
    assert_line "$line"
    run sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
    echo "acl-add, $mode: status $status, output: $output"
    assert_failure
    assert_line "$line"
    cmp "$TEST_KEY_DIR/expected_command" "$home/.sshcommand" || flunk ".sshcommand changed, $mode"
    cmp "$TEST_KEY_DIR/expected_keys" "$home/.ssh/authorized_keys" || flunk "authorized_keys changed, $mode"
    assert_equal "$(cat "$TEST_KEY_DIR/expected_home")" "$(ls -A "$home")"
  done
}

@test "(core) fn-run-as-user (a process of the user that ignores TERM is not left in the process group)" {
  record_zombies
  # the background process keeps none of the pipes of the output, so the command ends at once and leaves it behind in the group
  # shellcheck disable=SC2016
  run bash -c 'source /usr/local/bin/sshcommand && fn-run-as-user "$1" sh -c "(trap \"\" TERM; exec sleep 30) </dev/null >/dev/null 2>&1 & echo done"' _ "$TEST_USER"
  echo "status $status, output: $output"
  assert_success "done"
  wait_until nothing_left_behind
}

@test "(core) sshcommand acl-add and list (noclobber from SHELLOPTS in root's environment changes nothing)" {
  create_test_key key_new
  run env SHELLOPTS=noclobber sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  echo "acl-add: status $status, output: $output"
  assert_success "$(fingerprint_of "${TEST_KEY_DIR}/key_new.pub")"
  run env SHELLOPTS=noclobber sshcommand list "$TEST_USER"
  echo "list: status $status, output: $output"
  assert_success "$(list_text_line "$(sha256_of key_new)" new "$DEFAULT_ALLOWED_KEYS")"
}

# prints, with a newline, an authorized_keys line for the test key $3 under the name $2 with the forced command of the form $1: A, before 0.2.0, with the name unquoted; B, 0.2.0 to 0.20.2; C, #321; D, what acl-add writes now;
# $4 replaces the home directory in the forced command, and $5 the default options, or - for none
forced_line() {
  local form="$1" name="$2" key="$3" home="${4:-/home/${TEST_USER}}" options="${5:-$DEFAULT_ALLOWED_KEYS}" forced name_field
  case "$form" in
    A | B)
      # shellcheck disable=SC2016
      forced='`cat '"$home"'/.sshcommand`'
      ;;
    C)
      # shellcheck disable=SC2016
      forced='`set -f; if c=$(cat '"'$home/.sshcommand'"' 2>/dev/null) && set -- $(printf %s \"$c\") && [ $# -gt 0 ]; then printf %s \"$c\"; else echo false; fi`'
      ;;
    D)
      # shellcheck disable=SC2016
      forced="$(bash -c 'source /usr/local/bin/sshcommand && fn-forced-command "$1"' _ "$home")"
      ;;
  esac
  name_field="NAME=\\\"$name\\\""
  if [[ "$form" == A ]]; then
    name_field="NAME=$name"
  fi
  if [[ "$options" == - ]]; then
    options=""
  else
    options=",$options"
  fi
  # shellcheck disable=SC2016
  printf 'command="FINGERPRINT=%s %s %s $SSH_ORIGINAL_COMMAND"%s %s\n' "$(sha256_of "$key")" "$name_field" "$forced" "$options" "$(cat "${TEST_KEY_DIR}/$key.pub")"
}

# prints the summary acl-migrate prints for $1 migrated lines, with $2 as the home
migrated_summary() {
  echo "Migrated $1 lines of ${2:-/home/${TEST_USER}}/.ssh/authorized_keys to the forced command acl-add writes"
}

# prints the warning acl-migrate prints for the code $1 and the lines $2, such as "line 3" or "lines 3, 5", with $3 as the current home
migrate_warning() {
  local home="${3:-/home/${TEST_USER}}" text
  case "$1" in
    h) text="the forced command acl-add writes, with a home directory other than $home, the current one; left as it is, add the key again to use the current home" ;;
    M) text="migrated to the forced command acl-add writes, keeping the home directory stored in the line, which is not $home, the current one, so the key still runs the .sshcommand it ran before; add the key again to use the current home" ;;
    p) text="a forced command of an older version whose home directory is not $home, the current one, and not an absolute path of only letters, digits and ._/@:+,-; left as it is, check it, then remove the key and add it again" ;;
    r) text="a forced command with a name acl-add now refuses, holding a control character, double quote, backslash, dollar sign or backtick; left as it is, remove the key and add it again under another name" ;;
    u) text="the forced command of versions before 0.2.0 with an unquoted name holding a byte other than letters, digits and ._@:%+,/-, which the login shell may have read differently; left as it is, remove the key and add it again" ;;
    x) text="a FINGERPRINT= command acl-migrate does not recognise, such as one edited by hand; left as it is, check it, then remove the key and add it again" ;;
    o) text="a FINGERPRINT= command after other options or spaces, or with command= in another case; left as it is, check it, then remove the key and add it again" ;;
    v) text="a fingerprint in an environment option of a line whose command= option is not a FINGERPRINT= command, which list does not show; left as it is, check it, then remove the key with acl-remove-by-fingerprint or edit the line by hand" ;;
    k) text="no command= option, so a key there is not restricted to the command in ~/.sshcommand; remove the line, or remove it and add the key with acl-add" ;;
  esac
  echo "$home/.ssh/authorized_keys $2: $text"
}

migrate_error() {
  echo "Unable to migrate ${1:-/home/${TEST_USER}}/.ssh/authorized_keys as ${TEST_USER} (see the error above); it is either unchanged or completely migrated, run the command again to see which"
}

run_migrate() {
  run sshcommand acl-migrate "$TEST_USER"
  echo "acl-migrate: status $status, output: $output"
}

# prints the inode, modification time and mode of authorized_keys
authorized_keys_stat() {
  stat -c '%i %Y %a' "/home/${TEST_USER}/.ssh/authorized_keys"
}

@test "(core) sshcommand acl-migrate (each older forced command becomes the one acl-add writes)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" form
  add_named_key current key_current
  for form in A B C; do
    create_test_key "key_$form"
    forced_line "$form" "user-$form" "key_$form" >>"$authorized_keys"
  done

  run_migrate
  assert_success "$(migrated_summary 3)"

  # the expected lines are the ones acl-add writes for the same names and keys
  authorized_keys_line key_current >"$TEST_KEY_DIR/expected_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/migrated_keys"
  for form in A B C; do
    run sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of "key_$form")"
    assert_success
    run sshcommand acl-add "$TEST_USER" "user-$form" "${TEST_KEY_DIR}/key_$form.pub"
    assert_success
    authorized_keys_line "key_$form" >>"$TEST_KEY_DIR/expected_keys"
  done
  cmp "$TEST_KEY_DIR/expected_keys" "$TEST_KEY_DIR/migrated_keys" || flunk "the migrated lines are not the lines acl-add writes"
}

@test "(core) sshcommand acl-migrate (keeps every other byte of the file)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_a
  create_test_key key_b
  create_test_key key_crlf
  create_test_key key_c
  create_test_key key_custom
  {
    printf '# a comment with command="FINGERPRINT=x\n\n'
    printf 'command="echo hi",no-pty %s\n' "$(cat "${TEST_KEY_DIR}/key_custom.pub")"
    forced_line B name-b key_b "" 'no-pty,environment="X=a, b"' | sed 's/$/ extra comment/'
    forced_line B name-crlf key_crlf | sed 's/$/\r/'
    printf '\r\n  \t\n'
    forced_line A name-a key_a "" -
    forced_line C name-c key_c | tr -d '\n'
  } >"$authorized_keys"
  {
    printf '# a comment with command="FINGERPRINT=x\n\n'
    printf 'command="echo hi",no-pty %s\n' "$(cat "${TEST_KEY_DIR}/key_custom.pub")"
    forced_line D name-b key_b "" 'no-pty,environment="X=a, b"' | sed 's/$/ extra comment/'
    forced_line D name-crlf key_crlf | sed 's/$/\r/'
    printf '\r\n  \t\n'
    forced_line D name-a key_a "" -
    forced_line D name-c key_c | tr -d '\n'
  } >"$TEST_KEY_DIR/expected_keys"
  chmod 0640 "$authorized_keys"

  run_migrate
  assert_success "$(migrated_summary 4)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
  assert_equal "$TEST_USER 640" "$(stat -c '%U %a' "$authorized_keys")"
}

@test "(core) sshcommand acl-migrate (a second run and a file in the current form change nothing)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" before
  add_named_key current key_current
  create_test_key key_b
  create_test_key key_other
  forced_line D other key_other /old/home >>"$authorized_keys"
  before="$(authorized_keys_stat)"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  sleep 1.1
  run_migrate
  assert_success "$(migrate_warning h "line 2")"$'\n'"$(migrated_summary 0)"
  assert_equal "$before" "$(authorized_keys_stat)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"

  forced_line B name-b key_b >>"$authorized_keys"
  run_migrate
  assert_success "$(migrate_warning h "line 2")"$'\n'"$(migrated_summary 1)"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  before="$(authorized_keys_stat)"
  sleep 1.1
  run_migrate
  assert_success "$(migrate_warning h "line 2")"$'\n'"$(migrated_summary 0)"
  assert_equal "$before" "$(authorized_keys_stat)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-migrate (migrated keys run the stored program without pathname expansion and fail closed)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" form shell
  make_args_program
  touch "/home/${TEST_USER}/globbed"
  : >"$authorized_keys"
  for form in A B C; do
    create_test_key "key_$form"
    forced_line "$form" "user-$form" "key_$form" >>"$authorized_keys"
  done

  # baseline: the line of 0.20.2 lets the login shell expand * and runs the SSH command when .sshcommand is blank
  rm -f "$SCRATCH_DIR/args"
  login_with_key user-B bash "" 'one *'
  assert_equal "$(printf 'user-B\n%s\n[one]\n[globbed]' "$(sha256_of key_B)")" "$(cat "$SCRATCH_DIR/args")"

  run_migrate
  assert_success "$(migrated_summary 3)"
  for form in A B C; do
    for shell in bash sh; do
      rm -f "$SCRATCH_DIR/args"
      login_with_key "user-$form" "$shell" "" 'one *'
      assert_success ""
      assert_equal "$(printf 'user-%s\n%s\n[one]\n[*]' "$form" "$(sha256_of "key_$form")")" "$(cat "$SCRATCH_DIR/args")"
    done
  done
  printf '  \n' >"/home/${TEST_USER}/.sshcommand"
  for form in A B C; do
    for shell in bash sh; do
      login_with_key "user-$form" "$shell"
      assert_exit_status 1
      assert_output ""
    done
  done
}

@test "(core) sshcommand acl-migrate (stored home directories)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" id
  for id in slash dot old other punct relative current-d old-d; do
    create_test_key "key_$id"
  done
  {
    forced_line B slash key_slash "/home/${TEST_USER}/"
    forced_line A dot key_dot "//home/./${TEST_USER}/."
    forced_line B old key_old /old/home
    forced_line C other key_other /srv/other-home
    forced_line B punct key_punct '/tmp/a b;&(x)*'
    forced_line A relative key_relative old/home
    forced_line D current-d key_current-d "/home//${TEST_USER}/"
    forced_line D old-d key_old-d /old/home
  } >"$authorized_keys"
  {
    forced_line D slash key_slash
    forced_line D dot key_dot
    forced_line D old key_old /old/home
    forced_line D other key_other /srv/other-home
    forced_line B punct key_punct '/tmp/a b;&(x)*'
    forced_line A relative key_relative old/home
    forced_line D current-d key_current-d "/home//${TEST_USER}/"
    forced_line D old-d key_old-d /old/home
  } >"$TEST_KEY_DIR/expected_keys"

  run_migrate
  assert_success "$(migrate_warning h "line 8")"$'\n'"$(migrate_warning M "lines 3, 4")"$'\n'"$(migrate_warning p "lines 5, 6")"$'\n'"$(migrated_summary 4)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"

  # a current home with spaces and shell characters is written single-quoted, and its stored form counts as the current one
  usermod -m -d "$PUNCT_HOME" "$TEST_USER"
  authorized_keys="$PUNCT_HOME/.ssh/authorized_keys"
  forced_line B punct key_punct "$PUNCT_HOME/" >"$authorized_keys"
  run_migrate
  assert_success "$(migrated_summary 1 "$PUNCT_HOME")"
  forced_line D punct key_punct "$PUNCT_HOME" >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
  grep -qF "cat '$PUNCT_HOME/.sshcommand'" "$authorized_keys" || flunk "the home is not single-quoted"
}

@test "(core) sshcommand acl-migrate (names acl-add refuses are reported and kept)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" id
  for id in tab dollar backtick quote good; do
    create_test_key "key_$id"
  done
  {
    forced_line B $'a\tb' key_tab
    forced_line C 'a$HOME' key_dollar
    forced_line D 'a`id`' key_backtick
    forced_line B 'a\"b' key_quote
    forced_line B good key_good
  } >"$authorized_keys"
  {
    head -n 4 "$authorized_keys"
    forced_line D good key_good
  } >"$TEST_KEY_DIR/expected_keys"

  run_migrate
  assert_success "$(migrate_warning r "lines 1, 2, 3, 4")"$'\n'"$(migrated_summary 1)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

@test "(core) sshcommand acl-migrate (unquoted names are migrated only when the login shell read them literally)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" id
  for id in plain punct equals tilde glob utf8 space; do
    create_test_key "key_$id"
  done
  {
    forced_line A deploy key_plain
    forced_line A 'a.b@c:d%e+f,g/h-i_J9' key_punct
    forced_line A 'a=b' key_equals
    forced_line A 'a~b' key_tilde
    forced_line A 'x*' key_glob
    forced_line A $'caf\xc3\xa9' key_utf8
  } >"$authorized_keys"
  {
    forced_line D deploy key_plain
    forced_line D 'a.b@c:d%e+f,g/h-i_J9' key_punct
    sed -n '3,6p' "$authorized_keys"
  } >"$TEST_KEY_DIR/expected_keys"

  run_migrate
  assert_success "$(migrate_warning u "lines 3, 4, 5, 6")"$'\n'"$(migrated_summary 2)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

@test "(core) sshcommand acl-migrate (reports lines it does not recognise and key lines without a command option)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" id
  for id in bare restrict after spaces edited fp broken closed space command; do
    create_test_key "key_$id"
  done
  {
    cat "${TEST_KEY_DIR}/key_bare.pub"
    printf 'restrict,pty %s\n' "$(cat "${TEST_KEY_DIR}/key_restrict.pub")"
    forced_line B after key_after | sed 's/^/no-pty,/'
    forced_line B spaces key_spaces | sed 's/^/  /'
    printf 'command="FINGERPRINT=%s NAME=\\"edited\\" /bin/sh" %s\n' "$(sha256_of key_edited)" "$(cat "${TEST_KEY_DIR}/key_edited.pub")"
    forced_line B fp key_fp | sed 's/FINGERPRINT=SHA256:/FINGERPRINT=SHA256:\$/'
    printf '  # %s\n' "$(cat "${TEST_KEY_DIR}/key_bare.pub")"
    printf '\r\n'
    printf 'command="/bin/true" %s\n' "$(cat "${TEST_KEY_DIR}/key_bare.pub")"
    printf 'environment="A=1",command="/bin/true" %s\n' "$(cat "${TEST_KEY_DIR}/key_bare.pub")"
    # options a name with a quote broke after Command=, a fingerprint in an environment option without a command option, and beside another command, followed by a space or closed by the quote
    printf 'Command="FINGERPRINT=%s NAME=\\"a"\\ b\\" x" %s\n' "$(sha256_of key_broken)" "$(cat "${TEST_KEY_DIR}/key_broken.pub")"
    printf 'environment="FINGERPRINT=%s" %s\n' "$(sha256_of key_closed)" "$(cat "${TEST_KEY_DIR}/key_closed.pub")"
    printf 'environment="FINGERPRINT=%s x",command="/bin/true" %s\n' "$(sha256_of key_space)" "$(cat "${TEST_KEY_DIR}/key_space.pub")"
    printf 'no-pty,environment="FINGERPRINT=%s",command="/bin/true" %s\n' "$(sha256_of key_command)" "$(cat "${TEST_KEY_DIR}/key_command.pub")"
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"

  run_migrate
  assert_success "$(migrate_warning x "lines 5, 6, 11")"$'\n'"$(migrate_warning o "lines 3, 4")"$'\n'"$(migrate_warning v "lines 13, 14")"$'\n'"$(migrate_warning k "lines 1, 2, 12")"$'\n'"$(migrated_summary 0)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-migrate (reports at most 100 line numbers for each kind)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" numbers
  yes a | head -n 250 >"$authorized_keys"
  numbers="$(seq -s ', ' 1 100)"
  run_migrate
  assert_success "$(migrate_warning k "lines $numbers ... and 150 more")"$'\n'"$(migrated_summary 0)"

  # about 8 million short lines still give a short report, well within the time limit
  yes a | head -c 16777216 >"$authorized_keys"
  run_limited 120 acl-migrate "$TEST_USER"
  assert_equal 0 "$LIMITED_STATUS"
  assert_equal "$(migrate_warning k "lines $numbers ... and 8388508 more")" "$(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand acl-migrate (a NUL byte stops it without a change)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_b
  {
    forced_line B name-b key_b
    printf '# a\0b\n'
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run_migrate
  assert_failure "$authorized_keys holds a NUL byte, which acl-migrate does not read; edit the file by hand"$'\n'"$(migrate_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-migrate (reads and writes at most 16 MiB)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" line
  create_test_key key_b
  line="$(forced_line B name-b key_b)"
  # about 14 MB of old lines grow past 16 MiB once migrated
  yes "$line" | head -c "$((14000000 / (${#line} + 1) * (${#line} + 1)))" >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run_limited 120 acl-migrate "$TEST_USER"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "The migrated $authorized_keys would be larger than 16 MiB (16777216 bytes), the most list and the checks of acl-add read; remove keys you no longer need first"$'\n'"$(migrate_error)" "$(cat "$SCRATCH_DIR/stderr")"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
  [[ -z "$(find "/home/${TEST_USER}/.ssh" -name 'authorized_keys.*')" ]] || flunk "a temporary file was left behind"

  {
    printf '%s\n' "$line"
    head -c 16777216 /dev/zero | tr '\0' x
  } >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run_limited 120 acl-migrate "$TEST_USER"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$authorized_keys is larger than 16 MiB (16777216 bytes), the most acl-migrate reads; remove keys you no longer need, or edit the file by hand"$'\n'"$(migrate_error)" "$(cat "$SCRATCH_DIR/stderr")"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand acl-migrate (missing, unreadable and refused files and homes)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  rm -f "$authorized_keys"
  run_migrate
  assert_success "$(migrated_summary 0)"
  [[ ! -e "$authorized_keys" ]] || flunk "acl-migrate created authorized_keys"

  mkdir "$authorized_keys"
  run_migrate
  assert_failure "$authorized_keys is not a readable regular file"$'\n'"$(migrate_error)"
  rmdir "$authorized_keys"

  # a symlink that points nowhere is not a missing file
  ln -s "/home/${TEST_USER}/.ssh/no-such-file" "$authorized_keys"
  run_migrate
  assert_failure "$authorized_keys is not a readable regular file"$'\n'"$(migrate_error)"
  [[ -L "$authorized_keys" ]] && [[ ! -e "$authorized_keys" ]] || flunk "acl-migrate changed the symlink"
  rm -f "$authorized_keys"

  run sshcommand acl-migrate sshcommand-no-such-user
  assert_failure '"sshcommand-no-such-user" is not a user on this system'
  run sshcommand acl-migrate
  assert_failure
  [[ "$output" == "Usage: sshcommand acl-migrate <USER>"* ]] || flunk "no usage line"

  usermod -d "/home/${TEST_USER}/../${TEST_USER}" "$TEST_USER"
  run_migrate
  assert_failure "$(dotdot_home_error "/home/${TEST_USER}/../${TEST_USER}")"
  usermod -d "/home/${TEST_USER}" "$TEST_USER"

  usermod -m -d "$QUOTE_HOME" "$TEST_USER"
  run_migrate
  assert_failure "Unable to migrate keys: the home directory $QUOTE_HOME contains a quote, backslash, backtick or newline"
}

@test "(core) sshcommand acl-migrate (authorized_keys swapped for a FIFO after the check stops it at the limit)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  # a FIFO found by the check is refused at once
  fifo_authorized_keys
  run_migrate
  assert_failure "$authorized_keys is not a readable regular file"$'\n'"$(migrate_error)"
  rm -f "$authorized_keys"
  add_named_key good key_good
  install_swap_shim 1 fifo
  run_limited 2 acl-migrate "$TEST_USER"
  assert_equal 1 "$LIMITED_STATUS"
  assert_equal "$(timeout_line)"$'\n'"$(migrate_error)" "$(cat "$SCRATCH_DIR/stderr")"
}

@test "(core) sshcommand help (lists acl-migrate)" {
  run sshcommand help
  assert_line "$(printf '  %-25s %-30s %s' acl-migrate '<USER> ' 'Rewrites the forced commands of keys added by older versions to the one acl-add writes')"
}

# prints the lock file of the test user
lock_file() {
  echo "/run/sshcommand/$(id -u "$TEST_USER").lock"
}

lock_held() {
  ! flock -n "$(lock_file)" true
}

lock_error() {
  echo "Unable to change the keys of ${TEST_USER}: another sshcommand command held the lock $(lock_file) for 1 seconds, the limit SSHCOMMAND_AS_USER_TIMEOUT sets; try again"
}

# installs a shim for $1 that pauses the first call run as the test user whose arguments hold the word $2 while SCRATCH_DIR/armed exists: it makes SCRATCH_DIR/paused and waits at most 20 s for SCRATCH_DIR/release;
# the shim for sed runs sed --in-place itself, reading the file before the pause and renaming the new copy after it, so the pause falls where sed --in-place has read the file and not yet replaced it
install_pause_shim() {
  local program="$1" word="$2" real shim="/usr/local/bin/$1"
  if [[ -z "$SCRATCH_DIR" ]]; then
    make_scratch_dir
  fi
  prepare_shim "$program"
  real="$(shim_real "$program")"
  # shellcheck disable=SC2016
  printf '#!/bin/sh\ndir=%q\nreal=%q\nword=%q\n' "$SCRATCH_DIR" "$real" "$word" >"$shim"
  # shellcheck disable=SC2016
  cat >>"$shim" <<'EOF'
pause() {
  if [ "$(id -u)" != 0 ] && [ -e "$dir/armed" ] && mkdir "$dir/paused" 2>/dev/null; then
    i=0
    while [ ! -e "$dir/release" ] && [ "$i" -lt 200 ]; do
      sleep 0.1
      i=$((i + 1))
    done
  fi
}
match=""
for arg; do
  if [ "$arg" = "$word" ]; then
    match=1
  fi
done
if [ -z "$match" ]; then
  exec "$real" "$@"
fi
if [ "${real##*/}" = sed ]; then
  for arg; do
    shift
    if [ "$arg" != --in-place ]; then
      set -- "$@" "$arg"
    fi
    file="$arg"
  done
  tmp="$(mktemp "$file.XXXXXX")" || exit 1
  "$real" "$@" >"$tmp" || exit 1
  pause
  exec /bin/mv -f "$tmp" "$file"
fi
pause
exec "$real" "$@"
EOF
  chmod 0755 "$shim"
}

# starts sshcommand with the arguments in a session of its own in the background, with its output in SCRATCH_DIR/<$1>.out and .err, and sets STARTED_PID; teardown ends it
start_sshcommand() {
  local id="$1"
  shift
  setsid sshcommand "$@" >"$SCRATCH_DIR/$id.out" 2>"$SCRATCH_DIR/$id.err" </dev/null &
  STARTED_PID=$!
  EXTRA_PIDS+=("$STARTED_PID")
}

# waits at most ten seconds for the sshcommand started as STARTED_PID $1 to end, and sets STARTED_STATUS
finish_sshcommand() {
  wait_until process_group_gone "$1"
  STARTED_STATUS=0
  wait "$1" || STARTED_STATUS=$?
}

# holds the lock of the test user from a process in a session of its own, which teardown ends
hold_lock() {
  mkdir -p -m 0700 /run/sshcommand
  setsid flock "$(lock_file)" sleep 60 </dev/null >/dev/null 2>&1 &
  BACKGROUND_PID=$!
  wait_until lock_held
}

@test "(core) sshcommand acl-add, acl-remove, acl-remove-by-fingerprint and acl-migrate (wait for the lock at most the limit)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_named_key present key_present
  create_test_key key_new
  create_test_key key_b
  forced_line B name-b key_b >>"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  hold_lock

  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_failure "$(lock_error)"
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-remove "$TEST_USER" present
  assert_failure "$(lock_error)"
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_present)"
  assert_failure "$(lock_error)"
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-migrate "$TEST_USER"
  assert_failure "$(lock_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed while the lock was held"
  # list only reads, and takes no lock
  run sshcommand list "$TEST_USER" present
  assert_success

  kill_background_processes
  BACKGROUND_PID=""
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-migrate "$TEST_USER"
  assert_success "$(migrated_summary 1)"
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_success
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-remove "$TEST_USER" new
  assert_success
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_present)"
  assert_success
  forced_line D name-b key_b >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

@test "(core) sshcommand acl-migrate (an add or removal during the migration is not lost)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" migrate_pid other_pid
  create_test_key key_b
  create_test_key key_gone
  create_test_key key_new
  {
    forced_line B name-b key_b
    forced_line B gone key_gone
  } >"$authorized_keys"
  install_pause_shim mv -f
  touch "$SCRATCH_DIR/armed"

  start_sshcommand migrate acl-migrate "$TEST_USER"
  migrate_pid="$STARTED_PID"
  wait_until test -d "$SCRATCH_DIR/paused"
  start_sshcommand add acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  other_pid="$STARTED_PID"
  start_sshcommand remove acl-remove "$TEST_USER" gone
  # without the lock, both finish here, before the rename of the migration
  sleep 3
  touch "$SCRATCH_DIR/release"
  finish_sshcommand "$migrate_pid"
  assert_equal 0 "$STARTED_STATUS"
  finish_sshcommand "$other_pid"
  assert_equal 0 "$STARTED_STATUS"
  finish_sshcommand "$STARTED_PID"
  assert_equal 0 "$STARTED_STATUS"

  {
    forced_line D name-b key_b
    authorized_keys_line key_new
  } >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

@test "(core) sshcommand acl-add (two adds of the same name at once store only one)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" first_pid first_status
  create_test_key key_one
  create_test_key key_two
  install_pause_shim tee -a
  touch "$SCRATCH_DIR/armed"

  start_sshcommand one acl-add "$TEST_USER" same "${TEST_KEY_DIR}/key_one.pub"
  first_pid="$STARTED_PID"
  wait_until test -d "$SCRATCH_DIR/paused"
  start_sshcommand two acl-add "$TEST_USER" same "${TEST_KEY_DIR}/key_two.pub"
  sleep 3
  touch "$SCRATCH_DIR/release"
  finish_sshcommand "$first_pid"
  first_status="$STARTED_STATUS"
  finish_sshcommand "$STARTED_PID"
  assert_equal "0 1" "$first_status $STARTED_STATUS"
  assert_equal "Duplicate ssh key name" "$(cat "$SCRATCH_DIR/two.err")"
  authorized_keys_line key_one >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

@test "(core) sshcommand acl-remove and acl-remove-by-fingerprint (two removals at once both stay removed)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" first_pid first_status
  add_named_key one key_one
  add_named_key two key_two
  add_named_key keep key_keep
  install_pause_shim sed --in-place
  touch "$SCRATCH_DIR/armed"

  start_sshcommand one acl-remove "$TEST_USER" one
  first_pid="$STARTED_PID"
  wait_until test -d "$SCRATCH_DIR/paused"
  start_sshcommand two acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_two)"
  sleep 3
  touch "$SCRATCH_DIR/release"
  finish_sshcommand "$first_pid"
  assert_equal 0 "$STARTED_STATUS"
  finish_sshcommand "$STARTED_PID"
  assert_equal 0 "$STARTED_STATUS"
  authorized_keys_line key_keep >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

@test "(core) sshcommand acl-remove-by-fingerprint (two removals of the same key at once: exactly one finds it)" {
  local first_pid first_status
  add_named_key one key_one
  add_named_key keep key_keep
  install_pause_shim sed --in-place
  touch "$SCRATCH_DIR/armed"

  start_sshcommand one acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_one)"
  first_pid="$STARTED_PID"
  wait_until test -d "$SCRATCH_DIR/paused"
  start_sshcommand two acl-remove-by-fingerprint "$TEST_USER" "$(sha256_of key_one)"
  sleep 3
  touch "$SCRATCH_DIR/release"
  finish_sshcommand "$first_pid"
  first_status="$STARTED_STATUS"
  finish_sshcommand "$STARTED_PID"
  assert_equal "0 1" "$first_status $STARTED_STATUS"
  assert_equal "No key with fingerprint $(sha256_of key_one) is authorized for ${TEST_USER}" "$(cat "$SCRATCH_DIR/two.err")"
}

@test "(core) sshcommand acl-remove (killing sshcommand alone keeps the lock until the step run as the user ends)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  add_named_key one key_one
  add_named_key keep key_keep
  install_pause_shim sed --in-place
  touch "$SCRATCH_DIR/armed"

  start_sshcommand one acl-remove "$TEST_USER" one
  wait_until test -d "$SCRATCH_DIR/paused"
  # only the main process is killed, as by the OOM killer; the step run as the user goes on
  kill -KILL "$STARTED_PID"
  wait "$STARTED_PID" 2>/dev/null || true
  lock_held || flunk "the lock was freed while the step run as the user was still running"
  touch "$SCRATCH_DIR/release"
  wait_until lock_free
  authorized_keys_line key_keep >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

lock_free() {
  flock -n "$(lock_file)" true
}

lock_dir_error() {
  echo "Unable to change the keys of ${TEST_USER}: /run/sshcommand must be a directory, not a symlink, owned by root and with no permission for group or others"
}

lock_file_error() {
  echo "Unable to change the keys of ${TEST_USER}: the lock file $(lock_file) must be owned by root and have no permission for group or others; remove it, and sshcommand creates it again"
}

@test "(core) sshcommand acl-add (the lock directory and the lock file must be root's own and closed to others)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" kind
  create_test_key key_new
  make_scratch_dir
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  for kind in symlink owner 0770 0711 0755 0705 0750 file; do
    rm -rf /run/sshcommand
    case "$kind" in
      symlink) ln -s "$SCRATCH_DIR" /run/sshcommand ;;
      owner)
        mkdir -m 0700 /run/sshcommand
        chown "$TEST_USER" /run/sshcommand
        ;;
      0*) mkdir -m "$kind" /run/sshcommand ;;
      file) touch /run/sshcommand ;;
    esac
    run sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
    echo "lock directory $kind: status $status, output: $output"
    assert_failure "$(lock_dir_error)"
    # no user may open a lock file: flock takes an exclusive lock through a descriptor opened only for reading
    if [[ "$kind" == 0* ]] && runuser -u "$TEST_USER" -- flock -n "$(lock_file)" true 2>/dev/null; then
      flunk "$TEST_USER can take the lock $(lock_file) in a lock directory $kind"
    fi
  done
  # a lock file a user may open, or that is not root's, is refused
  for kind in 0644 0640 0604 owner; do
    rm -rf /run/sshcommand
    mkdir -m 0700 /run/sshcommand
    touch "$(lock_file)"
    case "$kind" in
      owner)
        chmod 0600 "$(lock_file)"
        chown "$TEST_USER" "$(lock_file)"
        ;;
      *) chmod "$kind" "$(lock_file)" ;;
    esac
    run sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
    echo "lock file $kind: status $status, output: $output"
    assert_failure "$(lock_file_error)"
  done
  rm -rf /run/sshcommand
  mkdir -m 0700 /run/sshcommand
  # anything at the lock path but a regular file is refused before it is opened: a FIFO would make the open wait with no limit, and a symlink would be followed
  for kind in directory fifo symlink dangling; do
    rm -rf /run/sshcommand
    mkdir -m 0700 /run/sshcommand
    case "$kind" in
      directory) mkdir "$(lock_file)" ;;
      fifo) mkfifo -m 0600 "$(lock_file)" ;;
      symlink)
        touch /run/sshcommand/target
        chmod 0600 /run/sshcommand/target
        ln -s target "$(lock_file)"
        ;;
      dangling) ln -s no-such-target "$(lock_file)" ;;
    esac
    run timeout 10 sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
    echo "lock file $kind: status $status, output: $output"
    assert_failure "$(lock_file_error)"
  done
  [[ ! -e /run/sshcommand/no-such-target ]] || flunk "the lock was created through a symlink"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"

  # a new lock file gives group and others no permission, whatever the umask
  rm -rf /run/sshcommand
  run bash -c 'umask 022 && exec sshcommand acl-add "$@"' _ "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_success
  assert_equal "0 700" "$(stat -c '%u %a' /run/sshcommand)"
  assert_equal "0 600" "$(stat -c '%u %a' "$(lock_file)")"
}

@test "(core) sshcommand acl-add (another user holding a lock file left from a searchable lock directory stops no command)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys"
  create_test_key key_new
  add_named_key present key_present
  # a lock file made while the directory could be searched, opened by the user only for reading and locked
  rm -rf /run/sshcommand
  mkdir -m 0755 /run/sshcommand
  touch "$(lock_file)"
  chmod 0644 "$(lock_file)"
  setsid runuser -u "$TEST_USER" -- flock -s "$(lock_file)" sleep 60 </dev/null >/dev/null 2>&1 &
  BACKGROUND_PID=$!
  wait_until lock_held
  chmod 0700 /run/sshcommand

  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-remove "$TEST_USER" present
  assert_failure "$(lock_file_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"

  # once the file is removed, the lock the user holds is on a file no command opens
  rm -f "$(lock_file)"
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-remove "$TEST_USER" present
  assert_success
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_success
  forced_line D new key_new >"$TEST_KEY_DIR/expected_keys"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys is not exactly the expected file"
}

# installs a shim for mkdir that, for /run/sshcommand, fails as on a read-only /run when $1 is fail, or makes it first and then fails as when another command made it first when $1 is race
install_lock_mkdir_shim() {
  local real
  prepare_shim mkdir
  real="$(shim_real mkdir)"
  printf '#!/bin/sh\nreal=%q\nmode=%q\n' "$real" "$1" >/usr/local/bin/mkdir
  # shellcheck disable=SC2016
  cat >>/usr/local/bin/mkdir <<'SHIM'
for last; do :; done
if [ "$last" != /run/sshcommand ]; then
  exec "$real" "$@"
fi
if [ "$mode" = race ]; then
  "$real" "$@"
  echo "mkdir: cannot create directory '/run/sshcommand': File exists" >&2
else
  echo "mkdir: cannot create directory '/run/sshcommand': Read-only file system" >&2
fi
exit 1
SHIM
  chmod 0755 /usr/local/bin/mkdir
}

@test "(core) sshcommand acl-add (a lock directory that cannot be made, or that another command makes first)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" id pids=()
  create_test_key key_new
  install_lock_mkdir_shim fail
  run sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_failure "Unable to change the keys of ${TEST_USER}: /run/sshcommand is missing and cannot be created (mkdir: cannot create directory '/run/sshcommand': Read-only file system); sshcommand keeps its locks there, so /run must be writable by root"

  install_lock_mkdir_shim race
  run sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_success
  assert_equal "0 700" "$(stat -c '%u %a' /run/sshcommand)"

  # several commands that all find no lock directory at once
  rm -f /usr/local/bin/mkdir
  rm -rf /run/sshcommand
  make_scratch_dir
  for id in 1 2 3 4 5; do
    create_test_key "key_$id"
  done
  for id in 1 2 3 4 5; do
    start_sshcommand "$id" acl-add "$TEST_USER" "name-$id" "${TEST_KEY_DIR}/key_$id.pub"
    pids+=("$STARTED_PID")
  done
  for id in 0 1 2 3 4; do
    finish_sshcommand "${pids[$id]}"
    echo "add $((id + 1)): status $STARTED_STATUS, stderr: $(cat "$SCRATCH_DIR/$((id + 1)).err")"
    assert_equal 0 "$STARTED_STATUS"
  done
  for id in 1 2 3 4 5; do
    grep -qF "NAME=\\\"name-$id\\\" " "$authorized_keys" || flunk "the key of name-$id is missing"
  done
  assert_equal 6 "$(wc -l <"$authorized_keys")"
}

@test "(core) sshcommand acl-add (flock missing, and the error of flock)" {
  create_test_key key_new
  FLOCK_BACKUP_DIR="$(mktemp -d /tmp/sshcommand-flock.XXXXXX)"
  mv -T -- /usr/bin/flock "$FLOCK_BACKUP_DIR/flock"
  run sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_failure "Unable to change the keys of ${TEST_USER}: flock is not installed; sshcommand needs it, from util-linux or busybox, to keep two commands from changing authorized_keys at the same time"
  mv -T -- "$FLOCK_BACKUP_DIR/flock" /usr/bin/flock
  rm -rf "$FLOCK_BACKUP_DIR"
  FLOCK_BACKUP_DIR=""

  prepare_shim flock
  printf '#!/bin/sh\necho "flock: 9: Bad file descriptor" >&2\nexit 1\n' >/usr/local/bin/flock
  chmod 0755 /usr/local/bin/flock
  run env SSHCOMMAND_AS_USER_TIMEOUT=1 sshcommand acl-add "$TEST_USER" new "${TEST_KEY_DIR}/key_new.pub"
  assert_failure "$(lock_error) (flock: flock: 9: Bad file descriptor)"
}

# runs acl-migrate with its step run as the user replaced by one that answers $1, stopped after 10 s
run_migrate_answer() {
  # shellcheck disable=SC2016
  run timeout 10 bash -c 'source /usr/local/bin/sshcommand && fn-run-as-user() { printf "%s" "$answer"; } && sshcommand-acl-migrate "$1"' _ "$TEST_USER"
  echo "answer $(printf '%q' "$answer"): status $status, output: $output"
}

@test "(core) sshcommand acl-migrate (a malformed answer is an error, and never keeps it running)" {
  local answer authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" i numbers=""
  create_test_key key_b
  forced_line B name-b key_b >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  for ((i = 1; i <= 99; i++)); do
    numbers+=" $i"
  done
  export answer
  for answer in E $'k 1 1\nE' $'K 1 1\ne' $'k 1 1\nk 1 2\ne' $'k 1 1 2\ne' $'k 2 1\ne' $'k 01 1\ne' $'k 1 08\ne' $'k 1 0\ne' $'k 0\ne' $'k 1\ne' \
    $'k 1234567890 1\ne' "k 101$numbers"$'\ne' "k 100$numbers 100 101"$'\ne' $'k 1 1e' $'k 1 1\n\ne'; do
    run_migrate_answer
    assert_failure "$(migrate_error)"
  done
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"

  # well-formed answers are read as before
  answer="e"
  run_migrate_answer
  assert_success "$(migrated_summary 0)"
  answer=$'m 2 1 3\nk 101'"$numbers 100"$'\ne'
  run_migrate_answer
  assert_success "$(migrate_warning k "lines $(seq -s ', ' 1 100) ... and 1 more")"$'\n'"$(migrated_summary 2)"
}

@test "(core) sshcommand acl-migrate (root reads at most 64 KiB of the answer)" {
  local real
  add_named_key good key_good
  make_scratch_dir
  # head run by root records its arguments and does its work
  prepare_shim head
  real="$(shim_real head)"
  printf '#!/bin/sh\nif [ "$(id -u)" = 0 ]; then printf "%%s\\n" "$*" >>%q; fi\nexec %q "$@"\n' "$SCRATCH_DIR/head-args" "$real" >/usr/local/bin/head
  chmod 0755 /usr/local/bin/head
  run_migrate
  assert_success "$(migrated_summary 0)"
  grep -qxF -- "-c 65536" "$SCRATCH_DIR/head-args" || flunk "root did not read the answer through head -c 65536; head was run by root with: $(cat "$SCRATCH_DIR/head-args" 2>/dev/null)"
}

@test "(core) sshcommand acl-migrate (an answer longer than root reads is an error)" {
  local authorized_keys="/home/${TEST_USER}/.ssh/authorized_keys" real
  create_test_key key_b
  forced_line B name-b key_b >"$authorized_keys"
  cp "$authorized_keys" "$TEST_KEY_DIR/expected_keys"
  # awk run as the test user answers with 66,000 bytes of well-formed records, more than the 65,536 root keeps
  prepare_shim awk
  real="$(shim_real awk)"
  printf '#!/bin/sh\nif [ "$(id -u)" = 0 ]; then exec %q "$@"; fi\ni=0\nwhile [ "$i" -lt 11000 ]; do echo "k 1 1"; i=$((i + 1)); done\n' "$real" >/usr/local/bin/awk
  chmod 0755 /usr/local/bin/awk
  run_migrate
  assert_failure "$(migrate_error)"
  cmp "$TEST_KEY_DIR/expected_keys" "$authorized_keys" || flunk "authorized_keys changed"
}

@test "(core) sshcommand create (refuses a home of /)" {
  local owner_before owner_after
  if [[ -e /.ssh ]] || [[ -L /.ssh ]] || [[ -e /.sshcommand ]] || [[ -L /.sshcommand ]]; then
    flunk "/.ssh or /.sshcommand exists before the test"
  fi
  owner_before="$(stat -c '%u:%g' /)"
  SLASH_OWNER="$owner_before"
  create_with_home /
  # / is given back and what create made there removed before anything is asserted
  owner_after="$(stat -c '%u:%g' /)"
  restore_slash
  assert_failure "Unable to use / as the home directory of ${TEST_USER}: create gives the home directory to the user; set a dedicated home directory with usermod -d"
  assert_equal "$owner_before" "$owner_after"
}

@test "(core) sshcommand create (refuses a home below a directory another user can change)" {
  local dir mode
  make_root_base
  # sticky or not, group or others
  for mode in 1777 0777 0775 0757; do
    dir="$ROOT_BASE/m$mode"
    mkdir "$dir"
    chmod "$mode" "$dir"
    create_with_home "$dir/home"
    assert_failure "$(unsafe_path_error "$dir/home" "$dir")"
    [[ ! -e "$dir/home" ]] || flunk "$dir/home was created"
  done

  dir="$ROOT_BASE/owned"
  mkdir "$dir"
  chown "$TEST_USER" "$dir"
  create_with_home "$dir/home"
  assert_failure "$(unsafe_path_error "$dir/home" "$dir")"
  [[ ! -e "$dir/home" ]] || flunk "$dir/home was created"

  create_with_home "$TMP_HOME"
  assert_failure "$(unsafe_path_error "$TMP_HOME" /tmp)"
  [[ ! -e "$TMP_HOME" ]] || flunk "$TMP_HOME was created"

  # every directory on the path counts, not only the parent
  mkdir -p "$ROOT_BASE/gp/p"
  chown "$TEST_USER" "$ROOT_BASE/gp"
  create_with_home "$ROOT_BASE/gp/p/home"
  assert_failure "$(unsafe_path_error "$ROOT_BASE/gp/p/home" "$ROOT_BASE/gp")"
  [[ ! -e "$ROOT_BASE/gp/p/home" ]] || flunk "the home was created"
}

@test "(core) sshcommand create (checks the directories symlinks on the path of the home lead through)" {
  local entry home dir
  make_root_base
  mkdir -p "$ROOT_BASE/w/inner" "$ROOT_BASE/sub"
  chown "$TEST_USER" "$ROOT_BASE/w"
  ln -s w "$ROOT_BASE/rel"
  ln -s ../w "$ROOT_BASE/sub/up"
  ln -s w/inner "$ROOT_BASE/deep"
  ln -s /tmp "$ROOT_BASE/abs"
  for entry in "$ROOT_BASE/rel/home:$ROOT_BASE/w" "$ROOT_BASE/sub/up/home:$ROOT_BASE/w" "$ROOT_BASE/deep/home:$ROOT_BASE/w" "$ROOT_BASE/abs/${TMP_HOME##*/}:/tmp"; do
    home="${entry%:*}"
    dir="${entry##*:}"
    create_with_home "$home"
    assert_failure "$(unsafe_path_error "$home" "$dir")"
    [[ ! -e "$home" ]] || flunk "$home was created"
  done
}

@test "(core) sshcommand create (follows at most 40 symlinks on the path of the home)" {
  local i
  make_root_base
  # main fails here too, only with mkdir's error instead of this one
  ln -s loop "$ROOT_BASE/loop"
  create_with_home "$ROOT_BASE/loop/home"
  assert_failure "Unable to use $ROOT_BASE/loop/home as the home directory of ${TEST_USER}: its path passes through more than 40 symlinks"

  mkdir "$ROOT_BASE/real"
  chmod 0755 "$ROOT_BASE/real"
  ln -s real "$ROOT_BASE/l41"
  for ((i = 40; i >= 1; i--)); do
    ln -s "l$((i + 1))" "$ROOT_BASE/l$i"
  done
  create_with_home "$ROOT_BASE/l1/home"
  assert_failure "Unable to use $ROOT_BASE/l1/home as the home directory of ${TEST_USER}: its path passes through more than 40 symlinks"
  [[ ! -e "$ROOT_BASE/real/home" ]] || flunk "the home was created"

  # baseline: main does this too; 40 symlinks, as many as the kernel follows
  create_with_home "$ROOT_BASE/l2/home"
  assert_success
  assert_equal "$TEST_USER $TEST_USER" "$(stat -c '%U' "$ROOT_BASE/real/home" "$ROOT_BASE/real/home/.ssh/authorized_keys" | xargs)"
}

@test "(core) sshcommand create (refuses a home that is not a directory)" {
  make_root_base
  install -o root -g root -m 0644 /dev/null "$ROOT_BASE/file"
  create_with_home "$ROOT_BASE/file"
  assert_failure "Unable to use $ROOT_BASE/file as the home directory of ${TEST_USER}: it is not a directory; set a dedicated home directory with usermod -d"
  assert_equal "0 644" "$(stat -c '%u %a' "$ROOT_BASE/file")"
}

@test "(core) sshcommand create (refuses a privilege separation directory of sshd)" {
  local dir
  for dir in /var/empty /run/sshd /usr/share/empty.sshd; do
    if [[ ! -e "$dir" ]]; then
      mkdir -m 0555 "$dir"
      MADE_DIRS+=("$dir")
    fi
    [[ "$(stat -c %u "$dir")" == 0 ]] || flunk "$dir is not owned by root"
    create_with_home "$dir"
    assert_failure "Unable to use $dir as the home directory of ${TEST_USER}: it is $dir, which sshd needs owned by root; set a dedicated home directory with usermod -d"
    assert_equal 0 "$(stat -c %u "$dir")"
  done
}

@test "(core) sshcommand create (refuses a home that looks like a shared directory)" {
  local home
  make_root_base
  home="$ROOT_BASE/shared"
  mkdir "$home"
  chmod 0755 "$home"

  touch "$home/rootfile"
  create_with_home "$home"
  assert_failure "$(shared_files_error "$home")"
  assert_equal 0 "$(stat -c %u "$home")"
  rm "$home/rootfile"

  # a file of another existing user, such as one that got the uid of a deleted user
  install -o nobody -m 0644 /dev/null "$home/otherfile"
  create_with_home "$home"
  assert_failure "$(shared_files_error "$home")"
  assert_equal 0 "$(stat -c %u "$home")"
  rm "$home/otherfile"

  chmod 1777 "$home"
  create_with_home "$home"
  assert_failure "$(shared_writable_error "$home")"
  assert_equal "0 1777" "$(stat -c '%u %a' "$home")"

  # also when the owner is a uid left from a deleted user
  chown 4242 "$home"
  create_with_home "$home"
  assert_failure "$(shared_writable_error "$home")"
  assert_equal "4242 1777" "$(stat -c '%u %a' "$home")"

  chmod 0755 "$home"
  chown nobody "$home"
  create_with_home "$home"
  assert_failure "$(other_owner_error "$home" nobody)"
  assert_equal nobody "$(stat -c %U "$home")"

  # the printed command makes the next create accept it
  chown -h "$TEST_USER" "$home"
  create_with_home "$home"
  assert_success
}

@test "(core) sshcommand create (checks the path before the home itself)" {
  make_root_base
  mkdir -m 0777 "$ROOT_BASE/open"
  chmod 0777 "$ROOT_BASE/open"
  mkdir "$ROOT_BASE/open/home"
  chown nobody "$ROOT_BASE/open/home"
  create_with_home "$ROOT_BASE/open/home"
  assert_failure "$(unsafe_path_error "$ROOT_BASE/open/home" "$ROOT_BASE/open")"
  [[ "$output" != *chown* ]] || flunk "a chown command was printed for a home another user can swap"
  assert_equal nobody "$(stat -c %U "$ROOT_BASE/open/home")"
}

@test "(core) sshcommand create (makes missing directories without write permission for group or others)" {
  make_root_base
  create_with_home "$ROOT_BASE/a/b/home" 000
  assert_success
  assert_equal "root 755 root 755 $TEST_USER 755" "$(stat -c '%U %a' "$ROOT_BASE/a" "$ROOT_BASE/a/b" "$ROOT_BASE/a/b/home" | xargs)"

  # the stricter umask of root is kept for the home, and the parents stay reachable
  rm -rf "$ROOT_BASE/a"
  create_with_home "$ROOT_BASE/a/b/home" 077
  assert_success
  assert_equal "root 755 root 755 $TEST_USER 700" "$(stat -c '%U %a' "$ROOT_BASE/a" "$ROOT_BASE/a/b" "$ROOT_BASE/a/b/home" | xargs)"
}

@test "(core) sshcommand create (accepts homes kept from a deleted user and a new filesystem)" {
  local home
  # baseline: main does this too
  make_root_base
  home="$ROOT_BASE/kept"
  mkdir -m 0755 "$home" "$home/lost+found"
  install -o 4242 -m 0644 /dev/null "$home/old-app-data"
  create_with_home "$home"
  assert_success
  assert_equal "$TEST_USER" "$(stat -c %U "$home")"
  assert_equal "4242 0" "$(stat -c %u "$home/old-app-data" "$home/lost+found" | xargs)"

  # owned by a uid with no passwd entry, as after a dokku purge, with root's files in it
  home="$ROOT_BASE/purged"
  mkdir -m 0755 "$home"
  touch "$home/rootfile"
  chown 4242 "$home"
  create_with_home "$home"
  assert_success
  assert_equal "$TEST_USER" "$(stat -c %U "$home")"
}

@test "(core) sshcommand create (accepts a home below a symlink to a directory only root can change)" {
  # baseline: main does this too
  make_root_base
  mkdir -m 0755 "$ROOT_BASE/data" "$ROOT_BASE/data/home" "$ROOT_BASE/sub"
  ln -s ../data/home "$ROOT_BASE/sub/home"
  create_with_home "$ROOT_BASE/sub/home/${TEST_USER}"
  assert_success
  assert_equal "$TEST_USER $TEST_USER" "$(stat -c %U "$ROOT_BASE/data/home/${TEST_USER}" "$ROOT_BASE/data/home/${TEST_USER}/.sshcommand" | xargs)"

  run bash -c "sshcommand acl-add $TEST_USER user1 ${TEST_KEY_DIR}/${TEST_KEY_NAME}.pub"
  echo "output: $output"
  echo "status: $status"
  assert_success
  grep -qF 'NAME=\"user1\"' "$ROOT_BASE/data/home/${TEST_USER}/.ssh/authorized_keys" || flunk "the key was not added"
}
