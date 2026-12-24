#!/usr/bin/env python3
"""Static configuration, security invariant, and repository structure validator."""

from __future__ import annotations

import json
import re
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
APP_DIR = ROOT / "haos_chromium_kiosk"
ROOTFS = APP_DIR / "rootfs"

ERRORS: list[str] = []


def err(msg: str) -> None:
    ERRORS.append(msg)


def load_yaml_simple(path: Path) -> dict:
    """Load YAML using PyYAML when installed, or a minimal fallback parser."""
    text = path.read_text(encoding="utf-8")
    try:
        import yaml  # type: ignore

        data = yaml.safe_load(text)
        if not isinstance(data, dict):
            err(f"{path}: top-level YAML must be a mapping")
            return {}
        return data
    except ImportError:
        pass

    # Minimal indentation-aware YAML subset parser for offline environments without PyYAML
    root: dict = {}
    stack: list[tuple[int, dict | list]] = [(-1, root)]
    lines = text.splitlines()
    for idx, raw in enumerate(lines, start=1):
        stripped = raw.strip()
        if not stripped or stripped.startswith("#"):
            continue
        indent = len(raw) - len(raw.lstrip(" "))
        while len(stack) > 1 and indent <= stack[-1][0]:
            stack.pop()
        container = stack[-1][1]

        if stripped.startswith("- "):
            val = _parse_scalar(stripped[2:].strip())
            if isinstance(container, list):
                container.append(val)
            else:
                err(f"{path}:{idx}: unexpected list item")
            continue

        if ":" not in stripped:
            err(f"{path}:{idx}: expected key: value")
            continue
        key, rest = stripped.split(":", 1)
        key = key.strip()
        rest = rest.strip()
        if rest == "":
            # Peek next non-empty, non-comment line to decide list vs dict
            next_is_list = False
            for nxt in lines[idx:]:
                ns = nxt.strip()
                if not ns or ns.startswith("#"):
                    continue
                next_is_list = ns.startswith("- ")
                break
            child: dict | list = [] if next_is_list else {}
            if isinstance(container, dict):
                container[key] = child
                stack.append((indent, child))
        else:
            if isinstance(container, dict):
                container[key] = _parse_scalar(rest)
    return root


def _parse_scalar(val: str):
    if (val.startswith('"') and val.endswith('"')) or (val.startswith("'") and val.endswith("'")):
        return val[1:-1]
    if val == "true":
        return True
    if val == "false":
        return False
    if re.fullmatch(r"-?\d+", val):
        return int(val)
    return val


def check_repository_yaml() -> None:
    repo_file = ROOT / "repository.yaml"
    if not repo_file.is_file():
        err("Missing repository.yaml at repository root")
        return
    data = load_yaml_simple(repo_file)
    for key in ("name", "url", "maintainer"):
        if not data.get(key):
            err(f"repository.yaml missing required key: {key}")
    if "OWNER" in str(data.get("url", "")):
        err("repository.yaml still contains OWNER placeholder")


def check_app_config() -> None:
    cfg_file = APP_DIR / "config.yaml"
    if not cfg_file.is_file():
        err("Missing haos_chromium_kiosk/config.yaml")
        return
    cfg = load_yaml_simple(cfg_file)

    required_keys = ("name", "version", "slug", "description", "arch", "startup", "boot", "options", "schema")
    for key in required_keys:
        if key not in cfg:
            err(f"config.yaml missing required key: {key}")

    if "amd64" not in (cfg.get("arch") or []):
        err("config.yaml must include 'amd64' in arch")

    if cfg.get("init") is not False:
        err("config.yaml must set 'init: false' for Home Assistant S6-Overlay base images")

    # Ensure no leftover OWNER/owner placeholders
    if "OWNER" in str(cfg.get("url", "")) or "/owner/" in str(cfg.get("image", "")):
        err("config.yaml still contains OWNER/owner placeholder")

    if cfg.get("image") != "ghcr.io/sirr-ah/haos-chromium-kiosk-{arch}":
        err(f"config.yaml image mismatch: expected ghcr.io/sirr-ah/haos-chromium-kiosk-{{arch}}, got {cfg.get('image')}")

    # Security invariants (validated against Supervisor Capabilities enum)
    if cfg.get("full_access") is True:
        err("SECURITY: config.yaml must not enable full_access: true")
    if cfg.get("host_network") is True:
        err("SECURITY: config.yaml must not enable host_network: true")
    if cfg.get("apparmor") is not True:
        err("SECURITY: config.yaml must keep apparmor: true")

    allowed_caps = {"SYS_ADMIN"}
    priv = cfg.get("privileged") or []
    if not isinstance(priv, list):
        err("SECURITY: config.yaml 'privileged' must be a list of minimal Linux capabilities")
    else:
        extra_caps = set(priv) - allowed_caps
        if extra_caps:
            err(f"SECURITY: unexpected or invalid Supervisor capabilities in privileged: {sorted(extra_caps)}")

    devices = cfg.get("devices") or []
    if "/dev/input" in devices:
        err("config.yaml devices must list concrete /dev/input/event* nodes, not /dev/input directory")
    if "/dev/input/event0" not in devices:
        err("config.yaml devices must include /dev/input/event0 for keyboard/trackpad input")

    options = cfg.get("options") or {}
    schema = cfg.get("schema") or {}
    if set(options.keys()) != set(schema.keys()):
        err(f"config.yaml options/schema mismatch: {set(options.keys()) ^ set(schema.keys())}")

    # Ensure no plaintext credential options exist
    for opt in options:
        if any(tok in opt.lower() for tok in ("password", "passwd", "secret", "token", "username")):
            err(f"SECURITY: credential-like option '{opt}' must not be stored in config.yaml")

    # Check translations match every option
    tr_file = APP_DIR / "translations" / "en.yaml"
    if not tr_file.is_file():
        err("Missing haos_chromium_kiosk/translations/en.yaml")
    else:
        tr = load_yaml_simple(tr_file)
        tr_cfg = tr.get("configuration") or {}
        missing_tr = set(options.keys()) - set(tr_cfg.keys())
        if missing_tr:
            err(f"translations/en.yaml missing descriptions for options: {sorted(missing_tr)}")


def check_dockerfile() -> None:
    df_file = APP_DIR / "Dockerfile"
    if not df_file.is_file():
        err("Missing haos_chromium_kiosk/Dockerfile")
        return
    text = df_file.read_text(encoding="utf-8")

    # Must pin explicit default BUILD_FROM (Supervisor 2026.4+ compatibility)
    m = re.search(r"^ARG\s+BUILD_FROM=(\S+)", text, flags=re.MULTILINE)
    if not m:
        err("Dockerfile must define an explicit default value for ARG BUILD_FROM=...")
    else:
        base_img = m.group(1)
        if base_img.endswith(":latest") or ":" not in base_img:
            err(f"Dockerfile BUILD_FROM must use a version-pinned tag, got: {base_img}")

    if not re.search(r"^FROM\s+\$\{?BUILD_FROM\}?", text, flags=re.MULTILINE):
        err("Dockerfile must use FROM ${BUILD_FROM}")

    if "useradd" not in text or "kiosk" not in text:
        err("SECURITY: Dockerfile must create an unprivileged 'kiosk' user")

    if "OWNER" in text:
        err("Dockerfile still contains OWNER placeholder")

    if re.search(r"(curl|wget).*\|\s*(sh|bash)", text):
        err("SECURITY: Dockerfile must not pipe remote downloads into a shell")


def check_policy_and_scripts() -> None:
    policy_file = ROOTFS / "etc" / "chromium" / "policies" / "managed" / "kiosk-policy.json"
    if not policy_file.is_file():
        err("Missing managed Chromium policy JSON")
    else:
        try:
            policy = json.loads(policy_file.read_text(encoding="utf-8"))
            if policy.get("SyncDisabled") is not True:
                err("Chromium policy must set SyncDisabled: true")
            if policy.get("MetricsReportingEnabled") is not False:
                err("Chromium policy must set MetricsReportingEnabled: false")
            if policy.get("DeveloperToolsAvailability") != 2:
                err("Chromium policy must disable DevTools (DeveloperToolsAvailability: 2)")
        except json.JSONDecodeError as exc:
            err(f"Invalid JSON in {policy_file}: {exc}")

    # Forbidden insecure patterns across all runtime files
    forbidden = [
        (r"--no-sandbox", "Chromium sandbox must never be disabled"),
        (r"--disable-setuid-sandbox", "Chromium sandbox must never be disabled"),
        (r"--ignore-certificate-errors", "TLS certificate validation must never be disabled"),
        (r"--remote-debugging-port", "Chromium debugging port must never be exposed"),
        (r"\bcurl\b[^\n]*(\s-k\b|--insecure)", "curl TLS verification must never be disabled"),
    ]

    for path in ROOTFS.rglob("*"):
        if not path.is_file():
            continue
        raw = path.read_bytes()
        if b"\r\n" in raw:
            err(f"CRLF line endings found in {path.relative_to(ROOT)} (must be LF)")
        text = raw.decode("utf-8", errors="replace")
        # Ignore pure comment lines so explanatory security notes do not false-positive
        code_lines = "\n".join(
            line for line in text.splitlines() if not line.lstrip().startswith("#")
        )
        for pattern, reason in forbidden:
            if re.search(pattern, code_lines):
                err(f"SECURITY: {path.relative_to(ROOT)} violates rule ({reason})")


def check_s6_services() -> None:
    s6_root = ROOTFS / "etc" / "s6-overlay" / "s6-rc.d"
    expected_services = ("init-kiosk", "xorg", "display-manager", "chromium-kiosk")
    for svc in expected_services:
        if not (s6_root / "user" / "contents.d" / svc).is_file():
            err(f"S6 service '{svc}' missing from user/contents.d")
        type_file = s6_root / svc / "type"
        if not type_file.is_file():
            err(f"S6 service '{svc}' missing type file")
            continue
        svc_type = type_file.read_text(encoding="utf-8").strip()
        if svc_type == "oneshot":
            if not (s6_root / svc / "up").is_file():
                err(f"S6 oneshot '{svc}' missing up file")
        elif svc_type == "longrun":
            if not (s6_root / svc / "run").is_file():
                err(f"S6 longrun '{svc}' missing run file")
            if not (s6_root / svc / "finish").is_file():
                err(f"S6 longrun '{svc}' missing finish file")
        else:
            err(f"S6 service '{svc}' has invalid type '{svc_type}'")


def check_aux_files() -> None:
    rc_xml = ROOTFS / "etc" / "xdg" / "openbox" / "rc.xml"
    if not rc_xml.is_file():
        err("Missing Openbox rc.xml")
    else:
        try:
            ET.parse(rc_xml)
        except ET.ParseError as exc:
            err(f"Invalid XML in {rc_xml}: {exc}")

    reconn = ROOTFS / "usr" / "local" / "share" / "kiosk" / "reconnecting.html"
    if not reconn.is_file():
        err("Missing reconnecting.html")
    else:
        html = reconn.read_text(encoding="utf-8")
        if re.search(r"https?://", html):
            err("reconnecting.html must be 100% self-contained with no external HTTP(S) assets")

    runtime_test = ROOT / "tests" / "test_runtime.sh"
    if runtime_test.is_file() and b"\r\n" in runtime_test.read_bytes():
        err("CRLF line endings found in tests/test_runtime.sh (must be LF)")

    for wf in (ROOT / ".github" / "workflows").glob("*.yml"):
        if b"\r\n" in wf.read_bytes():
            err(f"CRLF line endings found in {wf.relative_to(ROOT)}")
        try:
            import yaml  # type: ignore

            wf_data = yaml.safe_load(wf.read_text(encoding="utf-8"))
            if not isinstance(wf_data, dict) or "jobs" not in wf_data:
                err(f"Invalid GitHub Actions workflow: {wf.relative_to(ROOT)}")
        except ImportError:
            pass


def main() -> int:
    check_repository_yaml()
    check_app_config()
    check_dockerfile()
    check_policy_and_scripts()
    check_s6_services()
    check_aux_files()

    if ERRORS:
        print("Validation FAILED:")
        for e in ERRORS:
            print(f"  - {e}")
        return 1

    print("Validation PASSED: repository metadata, config schema, Dockerfile, S6 services, and security invariants are valid.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
