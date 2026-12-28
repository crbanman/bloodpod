#!/usr/bin/env bash
set -euo pipefail

# Keep the verification path independent of both dfu-util and attached hardware.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/dfu-util" <<'STUB'
#!/usr/bin/env bash
if [[ $* == '--list --device 05ac:ff00' ]]; then
    printf '%s\n' "$LISTING"
    exit 0
fi
echo "$*" >> "$CALLS"
printf '%s\n' "$OUTPUT"
exit "$STATUS"
STUB
chmod +x "$tmp/dfu-util"
export PATH="$tmp:$PATH" CALLS="$tmp/transfers"
target='Found DFU: [05ac:ff00] ver=0001, devnum=3, cfg=1, intf=0, path="1-3", alt=0, name="payload", serial="test"'
export STATUS=0 OUTPUT='' LISTING
for LISTING in '' "${target/payload/flash}" "${target/alt=0/alt=1}" "$target"$'\n'"$target"; do
    if bash tools/deploy.sh > /dev/null 2>&1; then exit 1; fi
done
test ! -e "$CALLS"

LISTING=$target
bash tools/deploy.sh > /dev/null
expected=$'-d 05ac:ff00 -p 1-3 -a payload -D build/bloodpod.itb\n-d 05ac:ff00 -p 1-3 -e'
test "$(cat "$CALLS")" = "$expected"
expect_failure() {
    local result=0
    bash tools/deploy.sh > /dev/null 2>&1 || result=$?
    test "$result" = "$STATUS"
}
STATUS=1 expect_failure
STATUS=251 expect_failure

# The private path must reach the same checked target, even with spaces.
: > "$CALLS"
STATUS=0 OUTPUT='' bash tools/deploy.sh "$tmp/private touch.itb" > /dev/null
expected=$(printf '%s\n%s' "-d 05ac:ff00 -p 1-3 -a payload -D $tmp/private touch.itb" '-d 05ac:ff00 -p 1-3 -e')
test "$(cat "$CALLS")" = "$expected"
