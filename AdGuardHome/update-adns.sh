#!/usr/bin/env bash
#
# Build AdGuard Home's aDNS.txt from Loyalsoldier/v2ray-rules-dat.
# The first two upstreams are fixed local DNS proxy endpoints. Every domain
# collected from the domestic/direct lists is sent to Alibaba DNS-over-QUIC.
#
set -Eeuo pipefail

BASE_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$(mktemp -d /tmp/adns-update.XXXXXX)"
OUT="$BASE_DIR/aDNS.txt"
SMARTDNS_OUT="$BASE_DIR/../SmartDNS/domain-set/china-domains.txt"
CN_UPSTREAM="quic://dns.alidns.com"

cleanup() {
    rm -rf "$SRC_DIR"
}
trap cleanup EXIT

fetch_list() {
    local name="$1"
    local raw="https://raw.githubusercontent.com/Loyalsoldier/v2ray-rules-dat/release/$name"
    local cdn="https://cdn.jsdelivr.net/gh/Loyalsoldier/v2ray-rules-dat@release/$name"
    local tmp="$SRC_DIR/$name.tmp"

    echo "Downloading $name ..."
    if ! curl -fL --connect-timeout 15 --max-time 180 --retry 2 --retry-delay 2 -o "$tmp" "$raw"; then
        echo "raw.githubusercontent.com failed; trying jsDelivr ..." >&2
        rm -f "$tmp"
        curl -fL --connect-timeout 15 --max-time 180 --retry 2 --retry-delay 2 -o "$tmp" "$cdn"
    fi

    if [[ ! -s "$tmp" ]]; then
        echo "ERROR: empty download: $name" >&2
        return 1
    fi

    mv "$tmp" "$SRC_DIR/$name"
}

# Domestic/direct sources maintained by Loyalsoldier.
# Proxy-list and GFWList are intentionally not included: aDNS.txt is built
# here as a domestic-domain exception list, not as an exhaustive foreign list.
for f in \
    direct-list.txt \
    china-list.txt \
    direct-tld-list.txt \
    apple-cn.txt \
    google-cn.txt
do
    fetch_list "$f"
done

python3 - "$BASE_DIR" "$SRC_DIR" "$OUT" "$SMARTDNS_OUT" "$CN_UPSTREAM" <<'PY'
import os
import re
import sys
import tempfile
from pathlib import Path

base_dir, src_dir, out_path, smartdns_out_path, cn_upstream = sys.argv[1:]
base = Path(base_dir)
src = Path(src_dir)
out = Path(out_path)
smartdns_out = Path(smartdns_out_path)

# DNS labels are ASCII; internationalized domains must be in Punycode form.
label_re = re.compile(r"^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$")


def normalize_domain(raw_line):
    s = raw_line.strip().lower()
    if not s or s.startswith(("#", ";", "!")):
        return None

    # The Apple/Google source files use "full:domain" entries.
    if s.startswith("full:"):
        s = s[5:].strip()
    elif s.startswith("domain:"):
        s = s[7:].strip()
    elif s.startswith("||") and s.endswith("^"):
        s = s[2:-1]
    elif s.startswith("server=/"):
        # dnsmasq format: server=/example.com/127.0.0.1
        body = s[8:]
        if "/" not in body:
            return None
        s = body.split("/", 1)[0]
    elif s.startswith("*."):
        s = s[2:]

    s = s.strip().strip(".")
    if not s or len(s) > 253 or "/" in s or "*" in s or "://" in s:
        return None

    labels = s.split(".")
    if not all(label_re.fullmatch(label) for label in labels):
        return None
    return s


def load_domains(paths):
    values = set()
    for path in paths:
        if not path.is_file():
            continue
        with path.open("r", encoding="utf-8-sig", errors="ignore") as stream:
            for raw_line in stream:
                domain = normalize_domain(raw_line)
                if domain:
                    values.add(domain)
    return values


# Merge broad direct domains, China domains, direct TLDs, Apple CN and Google CN.
# Optional local additions/exclusions are preserved across automated updates.
direct_files = [
    src / "direct-list.txt",
    src / "china-list.txt",
    src / "direct-tld-list.txt",
    src / "apple-cn.txt",
    src / "google-cn.txt",
    base / "rules" / "direct-extra.txt",
]
direct = load_domains(direct_files)
direct -= load_domains([base / "rules" / "direct-exclude.txt"])

# A failed or unexpectedly incomplete upstream download must never replace the
# last known-good aDNS.txt. This threshold is deliberately conservative.
if len(direct) < 10000:
    raise SystemExit(
        f"ERROR: domestic domain list unexpectedly small ({len(direct)}); "
        "refusing to replace aDNS.txt"
    )

# Generate both outputs from the exact same sorted, deduplicated domain set.
# aDNS.txt starts with the two fixed local upstreams; SmartDNS gets a plain
# one-domain-per-line list suitable for domain-set/china-domains.txt.
sorted_domains = sorted(direct)
adguard_lines = [
    "127.0.0.1:6053",
    "[::1]:6053",
]
adguard_lines.extend(f"[/{domain}/]{cn_upstream}" for domain in sorted_domains)
adguard_content = "\n".join(adguard_lines) + "\n"
smartdns_content = "\n".join(sorted_domains) + "\n"

# Stage both files completely before replacing either destination. Each
# os.replace is atomic on its filesystem, preventing partially written files.
outputs = {
    out: adguard_content,
    smartdns_out: smartdns_content,
}
staged = {}
try:
    for path, file_content in outputs.items():
        path.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp_name = tempfile.mkstemp(
            prefix=path.name + ".",
            suffix=".tmp",
            dir=str(path.parent),
        )
        staged[path] = tmp_name
        with os.fdopen(fd, "w", encoding="ascii", newline="\n") as stream:
            stream.write(file_content)

    for path, tmp_name in staged.items():
        os.replace(tmp_name, path)
except Exception:
    for tmp_name in staged.values():
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
    raise

print("Build completed:")
print(f"  Domestic domains: {len(sorted_domains):,}")
print(f"  AdGuard Home:     {out}")
print(f"  SmartDNS:         {smartdns_out}")
print("  Fixed upstreams:  127.0.0.1:6053, [::1]:6053")
print(f"  Domestic DNS:     {cn_upstream}")
PY

printf '\nSHA256 and line counts:\n'
sha256sum "$OUT" "$SMARTDNS_OUT"
wc -l "$OUT" "$SMARTDNS_OUT"
