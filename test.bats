#!/usr/bin/env bats
# shellcheck disable=SC2154 # BATS_* variables are set by bats
# shellcheck disable=SC2250 # bats idiom: bare $status, $output, $PA
bats_require_minimum_version 1.5.0

setup() {
  export PA_DIR="$BATS_TEST_TMPDIR/pa"
  export PA_NOGIT=1
  PA="$BATS_TEST_DIRNAME/pa"
  "$PA" list >/dev/null 2>&1
}

# --- Flags ---

@test "no args prints usage" {
  run "$PA"
  [[ $status -eq 0 ]]
  [[ $output == *"a simple password manager"* ]]
}

@test "--help prints usage" {
  run "$PA" --help
  [[ $status -eq 0 ]]
  [[ $output == *"a simple password manager"* ]]
}

@test "-h prints usage" {
  run "$PA" -h
  [[ $status -eq 0 ]]
  [[ $output == *"a simple password manager"* ]]
}

@test "--version prints version" {
  run "$PA" --version
  [[ $status -eq 0 ]]
  [[ $output == "pa 0.1.0" ]]
}

# --- Store initialization ---

@test "list initializes identity and recipient files" {
  [[ -s "$PA_DIR/identities" ]]
  [[ -s "$PA_DIR/recipients" ]]
  [[ -d "$PA_DIR/passwords" ]]
}

@test "read-only commands don't git init an existing store" {
  printf y | "$PA" add entry 2>/dev/null
  # shellcheck disable=SC2031 # each @test runs in its own subshell
  unset PA_NOGIT
  "$PA" show entry >/dev/null
  "$PA" list >/dev/null
  [[ ! -e "$PA_DIR/passwords/.git" ]]
}

@test "names have control characters stripped and keep UTF-8" {
  printf secret | "$PA" insert $'ca\tf\x7f\x01\xc3\xa9' 2>/dev/null
  [[ -f "$PA_DIR/passwords/café.age" ]]
  run "$PA" show $'caf\x1b\xc3\xa9'
  [[ $output == secret ]]
}

@test "hotp code works on a store created without git" {
  command -v oathtool >/dev/null || skip "oathtool not installed"
  printf 'otpauth://hotp/h?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&counter=0\n' |
    "$PA" oi h 2>/dev/null
  # shellcheck disable=SC2031 # each @test runs in its own subshell
  unset PA_NOGIT
  run --separate-stderr "$PA" oc h
  [[ $status -eq 0 ]]
  [[ $output == 287082 ]]
  [[ ! -e "$PA_DIR/passwords/.git" ]]
}

# --- Add and Show ---

@test "add creates encrypted entry" {
  printf y | "$PA" add test 2>/dev/null
  [[ -f "$PA_DIR/passwords/test.age" ]]
}

@test "add creates nested entry with category" {
  printf y | "$PA" add nested/password 2>/dev/null
  [[ -f "$PA_DIR/passwords/nested/password.age" ]]
}

@test "add prints status to stderr" {
  local stderr
  stderr=$(printf y | "$PA" add myentry 2>&1 1>/dev/null)
  [[ $stderr == *"saved 'myentry' to the store."* ]]
}

@test "show retrieves stored password" {
  printf y | "$PA" add roundtrip 2>/dev/null
  run "$PA" show roundtrip
  [[ $status -eq 0 ]]
  [[ -n $output ]]
}

@test "insert stores password from stdin" {
  printf 's3cr3t' | "$PA" insert piped 2>/dev/null
  run "$PA" show piped
  [[ $status -eq 0 ]]
  [[ $output == "s3cr3t" ]]
}

@test "insert stores multiline input" {
  printf 'pw\nuser: me\n' | "$PA" i multi 2>/dev/null
  run "$PA" show multi
  [[ $output == $'pw\nuser: me' ]]
}

@test "insert rejects empty stdin" {
  run "$PA" insert empty </dev/null
  [[ $status -ne 0 ]]
  [[ $output == *"password can't be empty"* ]]
  [[ ! -f "$PA_DIR/passwords/empty.age" ]]
}

@test "insert fails fast when stdin is a terminal" {
  command -v script >/dev/null || skip "script not installed"
  run script -qec "'$PA' insert ttyentry" /dev/null </dev/null
  [[ $status -ne 0 ]]
  [[ $output == *"reads the password from stdin"* ]]
  [[ ! -f "$PA_DIR/passwords/ttyentry.age" ]]
}

@test "insert rejects existing entry" {
  printf a | "$PA" insert dup 2>/dev/null
  run "$PA" insert dup <<<b
  [[ $status -ne 0 ]]
  [[ $output == *"already exists"* ]]
}

# --- Wrapped identities ---

wrap_identity() {
  local inner
  inner=$(age-keygen 2>/dev/null)
  age -e -R "$PA_DIR/recipients" -o "$PA_DIR/identities.age" <<<"$inner"
  age-keygen -y <<<"$inner" >"$PA_DIR/recipients"
}

@test "show decrypts with the identity wrapped in identities.age" {
  wrap_identity
  printf secret | "$PA" insert wrapped 2>/dev/null
  run "$PA" show wrapped
  [[ $status -eq 0 ]]
  [[ $output == secret ]]
}

@test "outer identity alone can't read entries once wrapped" {
  wrap_identity
  printf secret | "$PA" insert wrapped 2>/dev/null
  run age -d -i "$PA_DIR/identities" "$PA_DIR/passwords/wrapped.age"
  [[ $status -ne 0 ]]
}

@test "show fails when identities.age can't be unwrapped" {
  wrap_identity
  printf secret | "$PA" insert wrapped 2>/dev/null
  age-keygen 2>/dev/null >"$PA_DIR/identities"
  run "$PA" show wrapped
  [[ $status -ne 0 ]]
}

require_pq_age() {
  age-keygen -pq=false >/dev/null 2>&1 || skip "age without post-quantum keys"
}

@test "unwrapping a classic-wrapped identities.age prints no pq warning" {
  require_pq_age
  age-keygen -pq=false 2>/dev/null >"$PA_DIR/identities"
  age-keygen -y "$PA_DIR/identities" >"$PA_DIR/recipients"
  wrap_identity
  printf secret | "$PA" insert wrapped 2>/dev/null
  run --separate-stderr "$PA" show wrapped
  [[ $status -eq 0 ]]
  [[ $output == secret ]]
  [[ $stderr != *pq-warning* ]]
}

@test "a classic entry still prints the pq warning when wrapped" {
  require_pq_age
  local inner
  inner=$(age-keygen -pq=false 2>/dev/null)
  age -e -R "$PA_DIR/recipients" -o "$PA_DIR/identities.age" <<<"$inner"
  age-keygen -y <<<"$inner" >"$PA_DIR/recipients"
  printf secret | "$PA" insert classic 2>/dev/null
  run --separate-stderr "$PA" show classic
  [[ $status -eq 0 ]]
  [[ $stderr == *pq-warning* ]]
}

# --- YubiKey identities ---

stub_yubikeys() {
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  printf '%s\n' "$@" >"$BATS_TEST_TMPDIR/connected"
  cat >"$bin/age-plugin-yubikey" <<'EOF'
#!/usr/bin/env bash
cat "$BATS_TEST_TMPDIR/connected"
EOF
  cat >"$bin/age" <<'EOF'
#!/usr/bin/env bash
while (($#)); do
  [[ $1 == -i ]] && cat "$2" >"$BATS_TEST_TMPDIR/used-identities"
  shift
done
EOF
  chmod +x "$bin/age" "$bin/age-plugin-yubikey"
  PATH="$bin:$PATH"
  printf '%s\n' AGE-PLUGIN-YUBIKEY-1AAA AGE-PLUGIN-YUBIKEY-1BBB >>"$PA_DIR/identities"
  : >"$PA_DIR/passwords/entry.age"
}

@test "decrypt uses only the connected YubiKey identity" {
  stub_yubikeys AGE-PLUGIN-YUBIKEY-1BBB
  run "$PA" show entry
  [[ $status -eq 0 ]]
  run cat "$BATS_TEST_TMPDIR/used-identities"
  [[ $output == *AGE-SECRET-KEY-* ]]
  [[ $output == *AGE-PLUGIN-YUBIKEY-1BBB* ]]
  [[ $output != *AGE-PLUGIN-YUBIKEY-1AAA* ]]
}

@test "decrypt ignores connected YubiKey identities not in the identities file" {
  stub_yubikeys AGE-PLUGIN-YUBIKEY-1BBB AGE-PLUGIN-YUBIKEY-1CCC
  run "$PA" show entry
  run cat "$BATS_TEST_TMPDIR/used-identities"
  [[ $output != *AGE-PLUGIN-YUBIKEY-1CCC* ]]
}

@test "decrypt uses every identity when no listed YubiKey is connected" {
  stub_yubikeys
  run "$PA" show entry
  [[ $status -eq 0 ]]
  run cat "$BATS_TEST_TMPDIR/used-identities"
  [[ $output == *AGE-PLUGIN-YUBIKEY-1AAA* ]]
  [[ $output == *AGE-PLUGIN-YUBIKEY-1BBB* ]]
}

# --- List ---

@test "list shows all entries sorted" {
  printf y | "$PA" add beta 2>/dev/null
  printf y | "$PA" add alpha 2>/dev/null
  run "$PA" list
  [[ ${lines[0]} == "alpha" ]]
  [[ ${lines[1]} == "beta" ]]
}

@test "list filters by category" {
  printf y | "$PA" add cat/entry1 2>/dev/null
  printf y | "$PA" add other 2>/dev/null
  run "$PA" list cat
  [[ $output == *"cat/entry1"* ]]
  [[ $output != *"other"* ]]
}

# --- Delete ---

@test "del removes entry" {
  printf y | "$PA" add todelete 2>/dev/null
  [[ -f "$PA_DIR/passwords/todelete.age" ]]
  printf y | "$PA" del todelete 2>/dev/null
  [[ ! -f "$PA_DIR/passwords/todelete.age" ]]
}

# --- Move ---

@test "move renames entry" {
  printf y | "$PA" add oldname 2>/dev/null
  "$PA" move oldname newname
  [[ ! -f "$PA_DIR/passwords/oldname.age" ]]
  [[ -f "$PA_DIR/passwords/newname.age" ]]
}

@test "move preserves password content" {
  printf y | "$PA" add moveme 2>/dev/null
  local before
  before=$("$PA" show moveme)
  "$PA" move moveme moved
  run "$PA" show moved
  [[ $output == "$before" ]]
}

# --- Rand ---

@test "rand generates password of default length" {
  run --separate-stderr "$PA" rand
  [[ $status -eq 0 ]]
  [[ ${#output} -eq 50 ]]
}

@test "rand respects custom length" {
  run --separate-stderr "$PA" rand 20
  [[ $status -eq 0 ]]
  [[ ${#output} -eq 20 ]]
}

@test "rand rejects invalid PA_LENGTH" {
  for len in 0 -1 abc; do
    PA_LENGTH=$len run --separate-stderr "$PA" rand
    [[ $status -ne 0 ]]
    [[ -z $output ]]
    [[ $stderr == *"invalid length"* ]]
  done
}

@test "rand rejects invalid explicit length" {
  for len in 0 -1 abc; do
    run --separate-stderr "$PA" rand "$len"
    [[ $status -ne 0 ]]
    [[ -z $output ]]
    [[ $stderr == *"invalid length"* ]]
  done
}

@test "add with generated password rejects invalid PA_LENGTH" {
  for len in 0 -1 abc; do
    PA_LENGTH=$len run --separate-stderr "$PA" add "gen$len" <<<y
    [[ $status -ne 0 ]]
    [[ $stderr == *"invalid length"* ]]
    [[ ! -e "$PA_DIR/passwords/gen$len.age" ]]
  done
}

# --- Validation errors ---

@test "add rejects duplicate entry" {
  printf y | "$PA" add existing 2>/dev/null
  run --separate-stderr "$PA" add existing
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"already exists"* ]]
}

@test "show rejects nonexistent entry" {
  run --separate-stderr "$PA" show nonexistent
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"doesn't exist"* ]]
}

@test "del rejects nonexistent entry" {
  run --separate-stderr "$PA" del nonexistent
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"doesn't exist"* ]]
}

@test "move rejects nonexistent source" {
  run --separate-stderr "$PA" move nonexistent newname
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"doesn't exist"* ]]
}

@test "add rejects missing name" {
  run --separate-stderr "$PA" add
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"missing [name]"* ]]
}

@test "add rejects path traversal" {
  run --separate-stderr "$PA" add ../escape
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"out of bounds"* ]]
}

@test "add rejects absolute path" {
  run --separate-stderr "$PA" add /absolute
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"start or end"* ]]
}

@test "list rejects nonexistent category" {
  run --separate-stderr "$PA" list nonexistent
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"doesn't exist"* ]]
}

# --- Git integration ---

# --- Meta ---

@test "meta creates name/meta entry" {
  EDITOR=true "$PA" meta myservice 2>/dev/null
  [[ -f "$PA_DIR/passwords/myservice/meta.age" ]]
}

@test "me shortcut creates name/meta entry" {
  EDITOR=true "$PA" me svc 2>/dev/null
  [[ -f "$PA_DIR/passwords/svc/meta.age" ]]
}

@test "meta first line is na" {
  EDITOR=true "$PA" meta check 2>/dev/null
  run "$PA" show check/meta
  [[ ${lines[0]} == "na" ]]
}

@test "meta prints status to stderr" {
  local stderr
  stderr=$(EDITOR=true "$PA" meta statuscheck 2>&1 1>/dev/null)
  [[ $stderr == *"saved meta 'statuscheck/meta' to the store."* ]]
}

@test "meta rejects missing name" {
  run --separate-stderr "$PA" meta
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"missing [name]"* ]]
}

@test "meta rejects duplicate" {
  EDITOR=true "$PA" meta duptest 2>/dev/null
  run --separate-stderr "$PA" meta duptest
  [[ $status -ne 0 ]]
  [[ ${stderr_lines[0]} == *"already exists"* ]]
}

@test "edit honors EDITOR with arguments" {
  local editor="$BATS_TEST_TMPDIR/editor"
  # shellcheck disable=SC2016 # literal script body for the fake editor
  printf '#!/bin/sh\nprintf %%s "$2" >"$1"\nprintf edited >"$2"\n' >"$editor"
  chmod +x "$editor"
  EDITOR="$editor $BATS_TEST_TMPDIR/tmppath" "$PA" edit spaced 2>/dev/null
  run "$PA" show spaced
  [[ $output == "edited" ]]
  [[ ! -e $(<"$BATS_TEST_TMPDIR/tmppath") ]]
}

@test "edit removes temp file when EDITOR fails" {
  local editor="$BATS_TEST_TMPDIR/editor"
  # shellcheck disable=SC2016 # literal script body for the fake editor
  printf '#!/bin/sh\nprintf %%s "$2" >"$1"\nexit 1\n' >"$editor"
  chmod +x "$editor"
  run --separate-stderr env EDITOR="$editor $BATS_TEST_TMPDIR/tmppath" "$PA" edit failing
  [[ $status -ne 0 ]]
  [[ $stderr == *"EDITOR exited non-zero"* ]]
  [[ ! -e $(<"$BATS_TEST_TMPDIR/tmppath") ]]
}

@test "meta creates nested entry" {
  EDITOR=true "$PA" meta wallet/exodus 2>/dev/null
  [[ -f "$PA_DIR/passwords/wallet/exodus/meta.age" ]]
}

# --- Dispatch ---

@test "rejects partial commands" {
  run "$PA" ad testentry
  [[ $status -eq 0 ]]
  [[ $output == *"a simple password manager"* ]]
}

@test "git tracking records commits when enabled" {
  # shellcheck disable=SC2030 # each @test runs in its own subshell
  export PA_DIR="$BATS_TEST_TMPDIR/pa-git"
  unset PA_NOGIT
  "$PA" list >/dev/null 2>&1
  [[ -d "$PA_DIR/passwords/.git" ]]
  printf y | "$PA" add gitentry 2>/dev/null
  run git -C "$PA_DIR/passwords" log --oneline
  [[ $output == *"add 'gitentry'"* ]]
}

# --- OTP ---

@test "otp rejects non-numeric HOTP counter without evaluating it" {
  command -v oathtool >/dev/null || skip "oathtool not installed"
  local marker="$BATS_TEST_TMPDIR/pwned"
  # shellcheck disable=SC2016 # literal payload must not expand here
  printf 'otpauth://hotp/x?secret=JBSWY3DPEHPK3PXP&counter=a[$(touch %s)]\n' "$marker" |
    "$PA" oi evil 2>/dev/null || :
  run --separate-stderr "$PA" oc evil
  [[ $status -ne 0 ]]
  [[ ! -e $marker ]]
}

@test "otp code keeps the secret off oathtool's command line" {
  local real bin="$BATS_TEST_TMPDIR/bin" secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ
  real=$(command -v oathtool) || skip "oathtool not installed"
  mkdir -p "$bin"
  # shellcheck disable=SC2016 # literal script body for the stub
  printf '#!/usr/bin/env bash\nfor a; do [[ $a == *%s* ]] && exit 99; done\nexec %q "$@"\n' \
    "$secret" "$real" >"$bin/oathtool"
  chmod +x "$bin/oathtool"
  printf 'otpauth://hotp/h?secret=%s&counter=0\n' "$secret" | "$PA" oi h 2>/dev/null
  printf 'otpauth://totp/t?secret=%s\n' "$secret" | "$PA" oi t 2>/dev/null
  PATH="$bin:$PATH" run --separate-stderr "$PA" oc h
  [[ $status -eq 0 ]]
  [[ $output == 287082 ]]
  PATH="$bin:$PATH" run --separate-stderr "$PA" oc t
  [[ $status -eq 0 ]]
  [[ $output =~ ^[0-9]{6}$ ]]
}

@test "otp insert saves a piped URI" {
  command -v oathtool >/dev/null || skip "oathtool not installed"
  printf 'otpauth://totp/x?secret=JBSWY3DPEHPK3PXP\n' | "$PA" oi piped 2>/dev/null
  run "$PA" show piped
  [[ $output == "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP" ]]
}

@test "otp insert creates a new category" {
  command -v oathtool >/dev/null || skip "oathtool not installed"
  printf 'otpauth://totp/x?secret=JBSWY3DPEHPK3PXP\n' | "$PA" oi work/gh 2>/dev/null
  run "$PA" show work/gh
  [[ $output == "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP" ]]
}

@test "otp insert fails when encryption fails" {
  command -v oathtool >/dev/null || skip "oathtool not installed"
  rm "$BATS_TEST_TMPDIR/pa/recipients"
  run -1 "$PA" oi broken <<<'otpauth://totp/x?secret=JBSWY3DPEHPK3PXP'
  [[ $output != *"saved otp"* ]]
}

@test "otp insert hides the URI typed at a terminal" {
  command -v oathtool >/dev/null || skip "oathtool not installed"
  command -v script >/dev/null || skip "script not installed"
  # shellcheck disable=SC2312 # delay lets read -s disable echo before input arrives
  run script -E always -qec "'$PA' oi ttyotp" /dev/null < <(
    sleep 0.5 && printf 'otpauth://totp/x?secret=JBSWY3DPEHPK3PXP\n'
  )
  [[ $status -eq 0 ]]
  [[ $output != *JBSWY3DPEHPK3PXP* ]]
  run "$PA" show ttyotp
  [[ $output == "otpauth://totp/x?secret=JBSWY3DPEHPK3PXP" ]]
}

# --- contrib/pa-pass ---

@test "pa-pass migrates a pass store" {
  local store="$BATS_TEST_TMPDIR/pass" bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$store/web" "$bin"
  printf 'secret1\n' >"$store/top.gpg"
  printf 'secret2\n' >"$store/web/my site.gpg"
  ln -s "$PA" "$bin/pa"
  cat >"$bin/gpg2" <<'EOF'
#!/usr/bin/env bash
cat "$2"
EOF
  chmod +x "$bin/gpg2"

  PATH="$bin:$PATH" PASSWORD_STORE_DIR="$store" \
    run "$BATS_TEST_DIRNAME/contrib/pa-pass"
  [[ $status -eq 0 ]]
  [[ $output == *"saved 'web/my site' to the store."* ]]
  run "$PA" show top
  [[ $output == secret1 ]]
  run "$PA" show "web/my site"
  [[ $output == secret2 ]]
}

@test "pa-pass fails on a missing pass store" {
  PASSWORD_STORE_DIR="$BATS_TEST_TMPDIR/nope" \
    run "$BATS_TEST_DIRNAME/contrib/pa-pass"
  [[ $status -eq 1 ]]
  [[ $output == *"doesn't exist"* ]]
}

@test "pa-pass fails and leaves no entry when decryption fails" {
  local store="$BATS_TEST_TMPDIR/pass" bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$store" "$bin"
  printf 'secret\n' >"$store/broken.gpg"
  ln -s "$PA" "$bin/pa"
  printf '#!/usr/bin/env bash\nexit 2\n' >"$bin/gpg2"
  chmod +x "$bin/gpg2"

  PATH="$bin:$PATH" PASSWORD_STORE_DIR="$store" \
    run "$BATS_TEST_DIRNAME/contrib/pa-pass"
  [[ $status -eq 1 ]]
  [[ $output == *"couldn't migrate 'broken'"* ]]
  # shellcheck disable=SC2031 # each @test runs in its own subshell
  [[ ! -e "$PA_DIR/passwords/broken.age" ]]
}

# --- Completions ---

complete_pa() {
  local bin="$BATS_TEST_TMPDIR/bin"
  mkdir -p "$bin"
  ln -sf "$PA" "$bin/pa"
  PATH="$bin:$PATH"
  # shellcheck source=completions/pa.bash
  source "$BATS_TEST_DIRNAME/completions/pa.bash"
  COMP_WORDS=("$@")
  COMP_CWORD=$(($# - 1))
  COMPREPLY=()
  _pa
}

@test "completion lists commands" {
  complete_pa pa a
  [[ ${COMPREPLY[*]} == add ]]
}

@test "completion lists entries for show" {
  printf y | "$PA" add web/site 2>/dev/null
  printf y | "$PA" add top 2>/dev/null
  complete_pa pa show w
  [[ ${COMPREPLY[*]} == web/site ]]
}

@test "completion lists categories for meta" {
  printf y | "$PA" add web/a 2>/dev/null
  printf y | "$PA" add web/b 2>/dev/null
  complete_pa pa meta ''
  [[ ${COMPREPLY[*]} == web/ ]]
}

@test "completion lists otp entries for otp code" {
  printf y | "$PA" add bank 2>/dev/null
  printf y | "$PA" add bank-otp 2>/dev/null
  complete_pa pa otp code b
  [[ ${COMPREPLY[*]} == bank-otp ]]
}

@test "completion lists nothing past the last argument" {
  complete_pa pa show x y || :
  [[ ${#COMPREPLY[@]} -eq 0 ]]
}
