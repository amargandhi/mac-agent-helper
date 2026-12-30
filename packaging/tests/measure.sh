#!/bin/zsh
# The measuring scripts with a pretend Mac: whatever goes wrong there, nothing in its login folder is cleared. They are not in every copy of this project.
set -euo pipefail
cd "${0:A:h:h:h}"
[[ -d tools/measure ]] || exit 0
root=$(mktemp -d "${TMPDIR:-/tmp}/measure-test.XXXXXXXX"); root=${root:A}
trap 'rm -rf "$root"' EXIT
export FAR=$root/far
mkdir -p "$root/bin" "$FAR/out"
print mine > "$FAR/out/keep"
bad() { print -u2 "measure: $1"; exit 1; }
# Every command runs in the login folder of the pretend Mac. SAYS: what that Mac prints before the answer.
cat > "$root/bin/ssh" <<'S'
#!/bin/zsh -f
while [[ $1 == -o ]]; do shift 2; done
[[ $1 == test-mac && $# == 2 ]] || exit 64
if [[ $2 == mktemp* && -n ${SAYS:-} ]]; then print -r -- "$SAYS"; print /private/tmp/ahmtool.abcdefgh; exit 0; fi
cd "$FAR" && HOME=$FAR exec /bin/zsh -fc "$2"
S
print '#!/bin/zsh -f\nexit 0' > "$root/bin/rsync"
print '#!/bin/zsh -f\nexit 1' > "$root/bin/python3"
chmod +x "$root"/bin/*
export PATH=$root/bin:/usr/bin:/bin:/usr/sbin:/sbin
[[ $(whence -p ssh) == "$root/bin/ssh" ]] || bad 'the stand-in for ssh is not the one that would run'
whole() { [[ $(<"$FAR/out/keep") == mine ]] 2>/dev/null || bad "$1 cleared a folder that is not its own"; }

# Its folder cannot be made, as on a full drive, or cannot be entered.
print x > "$FAR/AgentHelperBuild"
for what in start stop; do if tools/measure/soak.sh $what test-mac build >/dev/null 2>&1; then bad "soak.sh $what went on without its folder"; fi; whole soak.sh; done
rm "$FAR/AgentHelperBuild"; mkdir -p "$FAR/AgentHelperBuild/soak"; chmod 0 "$FAR/AgentHelperBuild"
if tools/measure/soak.sh start test-mac build >/dev/null 2>&1; then bad 'soak.sh went on without its folder'; fi; chmod 700 "$FAR/AgentHelperBuild"; whole soak.sh
# A greeting before the answer is not the name of a folder.
for script in "measure.sh test-mac build idle" "break.sh test-mac build" "two-macs.sh test-mac build test-mac"; do
    if SAYS=out tools/measure/${=script} >/dev/null 2>&1; then bad "$script took a greeting for a folder"; fi; whole "${script%% *}"
done
print 'Measuring checks passed.'
