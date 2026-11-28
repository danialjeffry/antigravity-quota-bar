#!/usr/bin/env python3
"""Fetches and parses live Antigravity quota directly via the official `agy` CLI `/quota` command."""

from __future__ import annotations

import fcntl
import json
import os
import pty
import re
import select
import signal
import struct
import subprocess
import sys
import termios
import time
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

ANSI_CSI_RE = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
ANSI_OSC_RE = re.compile(r"\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)")
ANSI_OTHER_RE = re.compile(r"\x1b[@-_]")
PCT_BAR_RE = re.compile(r"\[[█▓▒░#\-\s]+\]\s*([0-9]+(?:\.[0-9]+)?)%")
EMAIL_RE = re.compile(r"Account:\s*([^\s]+@[^\s]+)")
TIER_RE = re.compile(r"\((Google AI [A-Za-z0-9 +\-]+|Free[^\)]*|Enterprise[^\)]*)\)")
VERSION_RE = re.compile(r"Antigravity CLI\s+([0-9]+\.[0-9]+\.[0-9]+)")


def strip_ansi(text: str) -> str:
    text = ANSI_OSC_RE.sub("", text)

    def _repl_cuf(match: re.Match[str]) -> str:
        raw = match.group(0)
        if raw.endswith("C"):
            num = raw[2:-1]
            n = int(num) if num.isdigit() else 1
            return " " * min(n, 20)
        if raw.endswith(("H", "f", "B", "E")):
            return "\n"
        return ""

    text = ANSI_CSI_RE.sub(_repl_cuf, text)
    text = ANSI_OTHER_RE.sub("", text)
    return text


def capture_agy_quota(timeout_sec: float = 15.0) -> str:
    candidates = [
        Path.home() / ".local" / "bin" / "agy",
        Path("/usr/local/bin/agy"),
        Path("/opt/homebrew/bin/agy"),
    ]
    agy_bin = next((str(p) for p in candidates if p.exists()), "agy")

    master_fd, slave_fd = pty.openpty()
    winsize = struct.pack("HHHH", 100, 160, 0, 0)
    fcntl.ioctl(slave_fd, termios.TIOCSWINSZ, winsize)

    env = os.environ.copy()
    env["TERM"] = "xterm-256color"
    env["NO_COLOR"] = "1"
    env["PATH"] = f"{Path.home() / '.local' / 'bin'}:/opt/homebrew/bin:/usr/local/bin:{env.get('PATH', '')}"

    proc = subprocess.Popen(
        [agy_bin],
        stdin=slave_fd,
        stdout=slave_fd,
        stderr=slave_fd,
        cwd=str(Path.home()),
        env=env,
        start_new_session=True,
        close_fds=True,
    )
    os.close(slave_fd)

    chunks: list[str] = []
    sent_quota = False
    sent_pgdn = False
    sent_exit = False
    quota_sent_at = 0.0
    start = time.monotonic()

    try:
        while time.monotonic() - start < timeout_sec:
            rlist, _, _ = select.select([master_fd], [], [], 0.12)
            if rlist:
                try:
                    data = os.read(master_fd, 16384)
                    if not data:
                        break
                    chunks.append(data.decode("utf-8", errors="replace"))
                except OSError:
                    break

            joined = "".join(chunks)
            elapsed = time.monotonic() - start

            if not sent_quota and elapsed >= 1.8 and ("shortcuts" in joined or ">" in joined or elapsed >= 2.8):
                os.write(master_fd, b"/quota")
                time.sleep(0.12)
                os.write(master_fd, b"\r")
                sent_quota = True
                quota_sent_at = time.monotonic()

            # Wait until Models & Quota panel finishes rendering
            if sent_quota and not sent_pgdn:
                since_q = time.monotonic() - quota_sent_at
                if ("Models & Quota" in joined and "Limit Remaining" in joined and since_q >= 1.2) or since_q >= 4.0:
                    os.write(master_fd, b"\x1b[6~")  # PgDn once in case there are extra groups below
                    sent_pgdn = True

            if sent_pgdn and not sent_exit and (time.monotonic() - quota_sent_at) >= 2.0:
                os.write(master_fd, b"\x1b")  # Esc to close modal
                time.sleep(0.10)
                os.write(master_fd, b"\x04\x04")  # Ctrl+D twice to exit cleanly
                sent_exit = True

            if sent_exit and (time.monotonic() - quota_sent_at) >= 2.5:
                break
    finally:
        try:
            if proc.poll() is None:
                os.killpg(os.getpgid(proc.pid), signal.SIGTERM)
                try:
                    proc.wait(timeout=0.8)
                except subprocess.TimeoutExpired:
                    os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
        except Exception:
            pass
        try:
            os.close(master_fd)
        except OSError:
            pass

    return strip_ansi("".join(chunks))


def _is_group_header(line: str) -> bool:
    # e.g. "GEMINI MODELS", "CLAUDE AND GPT MODELS", "THIRD PARTY MODELS"
    if len(line) < 5 or len(line) > 50:
        return False
    if any(ch in line for ch in ("│", "└", "─", "[", "]", "%", ":", ">", "/")):
        return False
    cleaned = line.replace("&", "").replace("-", "").replace(" ", "")
    return cleaned.isalpha() and line == line.upper() and "LIMIT" not in line


def parse_quota_screen(raw_text: str) -> dict[str, Any]:
    lines = [ln.strip() for ln in raw_text.splitlines() if ln.strip()]

    account = None
    tier = None
    cli_version = None

    for ln in lines:
        if account is None:
            m_acc = EMAIL_RE.search(ln)
            if m_acc:
                account = m_acc.group(1)
        if tier is None:
            m_tier = TIER_RE.search(ln)
            if m_tier:
                tier = m_tier.group(1)
        if cli_version is None:
            m_ver = VERSION_RE.search(ln)
            if m_ver:
                cli_version = m_ver.group(1)

    # Locate the "Models & Quota" section (take the first occurrence and deduplicate groups/limits across PgDn redraws)
    start_idx = 0
    for idx, ln in enumerate(lines):
        if "Models & Quota" in ln:
            start_idx = idx
            break

    groups_by_id: dict[str, dict[str, Any]] = {}
    group_order: list[str] = []
    current_group_id: str | None = None
    pending_limit_label: str | None = None

    for idx in range(start_idx, len(lines)):
        ln = lines[idx]

        if _is_group_header(ln):
            current_group_id = ln
            if current_group_id not in groups_by_id:
                is_third_party = any(tok in ln for tok in ("CLAUDE", "GPT", "THIRD", "ANTHROPIC", "OPENAI"))
                groups_by_id[current_group_id] = {
                    "id": current_group_id.lower().replace(" ", "_"),
                    "name": ln.title().replace("Gpt", "GPT").replace("And", "&"),
                    "raw_header": ln,
                    "is_third_party": is_third_party,
                    "models_summary": "",
                    "limits": {},
                }
                group_order.append(current_group_id)
            pending_limit_label = None
            continue

        if current_group_id is None:
            continue

        grp = groups_by_id[current_group_id]

        if ln.startswith("Models within this group:"):
            summary = ln.split(":", 1)[1].strip()
            # Clean trailing truncated ", O" if terminal wrapped/clipped
            summary = re.sub(r",\s*[A-Za-z]{1,2}$", "...", summary)
            if len(summary) > len(grp["models_summary"]):
                grp["models_summary"] = summary
            continue

        if ln.endswith("Limit Remaining") or ln in ("Daily Limit Remaining", "Weekly Limit Remaining", "Five Hour Limit Remaining"):
            pending_limit_label = ln.replace(" Remaining", "").strip()
            continue

        if pending_limit_label is not None:
            m_pct = PCT_BAR_RE.search(ln)
            if m_pct:
                rem_pct = float(m_pct.group(1))
                refresh_note = ""
                if idx + 1 < len(lines):
                    nxt = lines[idx + 1]
                    if nxt.startswith("Refreshes in") or nxt.startswith("Quota available") or nxt.startswith("Resets"):
                        refresh_note = nxt

                lower_lbl = pending_limit_label.lower()
                if "weekly" in lower_lbl:
                    window_key = "weekly"
                    short_name = "Weekly"
                elif "five" in lower_lbl or "5" in lower_lbl:
                    window_key = "five_hour"
                    short_name = "5-Hour"
                elif "daily" in lower_lbl or "day" in lower_lbl:
                    window_key = "daily"
                    short_name = "Daily"
                else:
                    window_key = lower_lbl.replace(" ", "_")
                    short_name = pending_limit_label

                grp["limits"][window_key] = {
                    "key": window_key,
                    "label": short_name,
                    "full_label": pending_limit_label,
                    "remaining_pct": rem_pct,
                    "used_pct": round(max(0.0, 100.0 - rem_pct), 2),
                    "refresh_note": refresh_note,
                }
                pending_limit_label = None

    ordered_groups: list[dict[str, Any]] = []
    for gid in group_order:
        g = groups_by_id[gid]
        # Order limits: 5-Hour / Daily first, then Weekly
        limit_priority = {"five_hour": 0, "daily": 1, "weekly": 2}
        sorted_limits = sorted(
            g["limits"].values(),
            key=lambda x: limit_priority.get(x["key"], 99),
        )
        if sorted_limits:
            ordered_groups.append(
                {
                    "id": g["id"],
                    "name": g["name"],
                    "is_third_party": g["is_third_party"],
                    "models_summary": g["models_summary"],
                    "limits": sorted_limits,
                }
            )

    return {
        "ok": len(ordered_groups) > 0,
        "synced_at": datetime.now(timezone.utc).astimezone().isoformat(timespec="seconds"),
        "account": account or "",
        "tier": tier or "",
        "cli_version": cli_version or "",
        "groups": ordered_groups,
        "error": None if ordered_groups else "Could not parse Models & Quota panel from agy output",
    }


def main() -> None:
    if "--test-stdin" in sys.argv:
        sample = sys.stdin.read()
        print(json.dumps(parse_quota_screen(sample), indent=2))
        return

    raw = capture_agy_quota()
    parsed = parse_quota_screen(raw)
    print(json.dumps(parsed, indent=2))


if __name__ == "__main__":
    main()
