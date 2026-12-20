#!/usr/bin/env python3
"""Card-note write/link core for luhmann-card-notes.

Config is parsed by card_notes.sh (shared .mario-skills/.env convention) and
passed in through CARD_* environment variables. This file only deals with the
vault files: create one atomic .md card and add bidirectional wikilinks.
"""

import argparse
import json
import os
import re
import shutil
import sys
import tempfile
from datetime import datetime
from pathlib import Path

FORBIDDEN_TITLE_CHARS = re.compile(r'[\\/:*?"<>|#^\[\]{}]')
SECTION_HEADING = "## 相关链接"


def out(payload):
    sys.stdout.write(json.dumps(payload, ensure_ascii=False) + "\n")


def fail(error, message=None, **extra):
    payload = {"ok": False, "error": error}
    if message:
        payload["message"] = message
    payload.update(extra)
    out(payload)
    return 1


def env_config():
    vault = os.environ.get("CARD_VAULT_DIR", "").strip()
    notes_abs = os.environ.get("CARD_NOTES_DIR_ABS", "").strip()
    notes_rel = os.environ.get("CARD_NOTES_REL_DIR", "").strip()
    search_folder = os.environ.get("CARD_SEARCH_FOLDER", "").strip()
    state_dir = os.environ.get("CARD_STATE_DIR", "").strip()
    if not vault or not notes_abs or not state_dir:
        fail(
            "config_missing",
            "CARD_VAULT_DIR / CARD_NOTES_DIR_ABS / CARD_STATE_DIR not passed by card_notes.sh",
        )
        sys.exit(2)
    return {
        "vault": Path(vault),
        "vault_res": Path(vault).resolve(),
        "notes": Path(notes_abs),
        "notes_res": Path(notes_abs).resolve(),
        "notes_rel": notes_rel,
        "search_folder": search_folder,
        "state": Path(state_dir),
    }


def sanitize_filename_title(title):
    """Turn a one-sentence gist into a filesystem- and wikilink-safe name."""
    title = re.sub(r"[\r\n\t]+", " ", title)
    title = "".join(ch for ch in title if ord(ch) >= 32)
    title = FORBIDDEN_TITLE_CHARS.sub(" ", title)
    title = re.sub(r"\s+", " ", title).strip(" .")
    if title.lower().endswith(".md"):
        title = title[:-3].strip(" .")
    if len(title) > 80:
        title = title[:80].rstrip(" .")
    return title


def relative_or_abs(path, vault_res):
    try:
        return path.resolve().relative_to(vault_res).as_posix()
    except ValueError:
        return str(path.resolve())


def atomic_write(path, text):
    path = Path(path)
    fd, tmp_name = tempfile.mkstemp(prefix=".card-", suffix=".tmp", dir=str(path.parent))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
        if path.exists():
            try:
                os.chmod(tmp_name, path.stat().st_mode & 0o777)
            except OSError:
                pass
        os.replace(tmp_name, str(path))
    except Exception:
        try:
            os.unlink(tmp_name)
        except OSError:
            pass
        raise


def cmd_write(args, cfg):
    title_raw = (args.title or "").strip()
    if not title_raw:
        return fail("title_required", "pass --title '<一句话主旨>'")

    content = sys.stdin.read().replace("\r\n", "\n").replace("\r", "\n").strip()
    if not content:
        return fail("content_empty", "pipe the note content on stdin")

    title = sanitize_filename_title(title_raw)
    if not title:
        return fail("title_empty_after_sanitize", "the title has no usable characters", raw_title=title_raw)

    notes_dir = cfg["notes"]
    filename = f"{title}.md"
    target = notes_dir / filename
    created = datetime.now().astimezone().isoformat(timespec="seconds")
    tags = ["卢曼卡片", "卡片笔记"]

    if target.exists():
        return fail(
            "note_exists",
            "a note with this filename already exists; choose a more specific one-sentence gist or edit it manually",
            title=title,
            path=relative_or_abs(target, cfg["vault_res"]),
            abs_path=str(target.resolve()),
        )

    body = (
        "---\n"
        f"title: {json.dumps(title, ensure_ascii=False)}\n"
        f"created: {created}\n"
        "tags:\n"
        + "".join(f"  - {tag}\n" for tag in tags)
        + "---\n\n"
        f"# {title}\n\n"
        f"{content}\n\n"
        f"{SECTION_HEADING}\n\n"
    )

    rel_path = relative_or_abs(target, cfg["vault_res"])
    if args.dry_run:
        out(
            {
                "ok": True,
                "action": "dry_run",
                "would_write": rel_path,
                "abs_path": str(target.resolve()),
                "title": title,
                "created": created,
                "tags": tags,
                "content_chars": len(content),
                "search_folder": cfg["search_folder"],
                "notes_dir": str(notes_dir),
            }
        )
        return 0

    try:
        notes_dir.mkdir(parents=True, exist_ok=True)
        if target.exists():
            return fail(
                "note_exists",
                "a note with this filename already exists",
                title=title,
                path=rel_path,
                abs_path=str(target.resolve()),
            )
        atomic_write(target, body)
    except OSError as exc:
        return fail("write_failed", str(exc), path=rel_path)

    out(
        {
            "ok": True,
            "action": "created",
            "title": title,
            "path": rel_path,
            "abs_path": str(target.resolve()),
            "filename": filename,
            "created": created,
            "tags": tags,
            "search_folder": cfg["search_folder"],
            "notes_dir": str(notes_dir),
            "vault_dir": str(cfg["vault"]),
            "related_section": SECTION_HEADING,
            "next": "search_related",
        }
    )
    return 0


def resolve_note(arg, cfg):
    raw = (arg or "").strip()
    if not raw:
        return None
    raw = os.path.expanduser(raw)
    raw_path = Path(raw)
    candidates = []
    if raw_path.is_absolute():
        candidates.append(raw_path)
    else:
        candidates.append(cfg["notes"] / raw_path)
        candidates.append(cfg["vault"] / raw_path)
        if not raw.endswith(".md"):
            candidates.append(cfg["notes"] / (raw + ".md"))
            candidates.append(cfg["vault"] / (raw + ".md"))

    for candidate in candidates:
        if candidate.is_file():
            return candidate.resolve()

    # Last resort: bare filename inside notes dir, with or without .md.
    if "/" not in raw:
        base = raw if raw.endswith(".md") else raw + ".md"
        candidate = cfg["notes"] / base
        if candidate.is_file():
            return candidate.resolve()
    return None


def normalize_wikilink_target(inner, vault_res):
    target = inner.split("|", 1)[0]
    target = target.split("#", 1)[0].strip()
    target = target.replace("\\", "/")
    while target.startswith("./"):
        target = target[2:]
    target = target.lstrip("/")
    if target.lower().endswith(".md"):
        target = target[:-3]
    return target


def wikilink_variants(note_path, vault_res):
    variants = {note_path.stem.casefold()}
    try:
        rel = note_path.resolve().relative_to(vault_res).as_posix()
        if rel.lower().endswith(".md"):
            rel = rel[:-3]
        variants.add(rel.casefold())
    except ValueError:
        pass
    return variants


def has_link_to(text, target_variants):
    for match in re.finditer(r"\[\[([^\]]+)\]\]", text):
        inner = normalize_wikilink_target(match.group(1), None)
        if inner.casefold() in target_variants:
            return True
    return False


def wikilink_target_for(note_path, vault_res):
    """Vault-relative wikilink target when possible, else the basename."""
    try:
        rel = note_path.resolve().relative_to(vault_res).as_posix()
        if rel.lower().endswith(".md"):
            rel = rel[:-3]
        return rel
    except ValueError:
        return note_path.stem


def add_link_to_section(content, link_target):
    link_line = f"- [[{link_target}]]"
    lines = content.split("\n")

    heading_idx = None
    for idx, line in enumerate(lines):
        if line.strip() == SECTION_HEADING:
            heading_idx = idx
            break

    if heading_idx is None:
        base = content.rstrip()
        new_text = f"{base}\n\n{SECTION_HEADING}\n\n{link_line}\n"
        return new_text

    end_idx = len(lines)
    for idx in range(heading_idx + 1, len(lines)):
        if re.match(r"^#{1,2}\s+", lines[idx]):
            end_idx = idx
            break

    before = lines[: heading_idx + 1]
    section = lines[heading_idx + 1 : end_idx]
    while section and not section[-1].strip():
        section.pop()
    if not section:
        section = ["", link_line]
    else:
        section = section + [link_line]
    tail = lines[end_idx:]
    if tail:
        section.append("")
    new_lines = before + section + tail
    new_text = "\n".join(new_lines)
    if not new_text.endswith("\n"):
        new_text += "\n"
    return new_text


def backup_file(path, cfg, stamp):
    try:
        rel = path.resolve().relative_to(cfg["vault_res"])
    except ValueError:
        rel = Path(path.name)
    dest = cfg["state"] / "backups" / stamp / rel
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(str(path), str(dest))
    return str(dest)


def cmd_link(args, cfg):
    from_path = resolve_note(args.from_note, cfg)
    to_path = resolve_note(args.to_note, cfg)
    missing = []
    if from_path is None:
        missing.append({"role": "from", "value": args.from_note})
    if to_path is None:
        missing.append({"role": "to", "value": args.to_note})
    if missing:
        return fail(
            "note_not_found",
            "could not resolve the note path; pass the vault-relative path from the write receipt / search result",
            missing=missing,
        )

    if from_path == to_path:
        return fail("same_note", "cannot link a note to itself")

    for role, path in (("from", from_path), ("to", to_path)):
        try:
            path.relative_to(cfg["notes_res"])
        except ValueError:
            return fail(
                "scope_error",
                f"{role} note is outside the configured notes directory",
                role=role,
                path=str(path),
                notes_dir=str(cfg["notes_res"]),
            )

    from_text = from_path.read_text(encoding="utf-8")
    to_text = to_path.read_text(encoding="utf-8")

    to_variants = wikilink_variants(to_path, cfg["vault_res"])
    from_variants = wikilink_variants(from_path, cfg["vault_res"])
    from_has_to = has_link_to(from_text, to_variants)
    to_has_from = has_link_to(to_text, from_variants)

    from_target = wikilink_target_for(from_path, cfg["vault_res"])
    to_target = wikilink_target_for(to_path, cfg["vault_res"])

    updates = []
    if not from_has_to:
        updates.append((from_path, add_link_to_section(from_text, to_target)))
    if not to_has_from:
        updates.append((to_path, add_link_to_section(to_text, from_target)))

    from_rel = relative_or_abs(from_path, cfg["vault_res"])
    to_rel = relative_or_abs(to_path, cfg["vault_res"])

    if not updates:
        out(
            {
                "ok": True,
                "action": "already_linked",
                "from": from_rel,
                "to": to_rel,
                "from_link": f"[[{to_target}]]",
                "to_link": f"[[{from_target}]]",
                "updated": [],
            }
        )
        return 0

    if args.dry_run:
        out(
            {
                "ok": True,
                "action": "dry_run",
                "would_update": [relative_or_abs(path, cfg["vault_res"]) for path, _ in updates],
                "from": from_rel,
                "to": to_rel,
                "from_link": f"[[{to_target}]]",
                "to_link": f"[[{from_target}]]",
            }
        )
        return 0

    stamp = datetime.now().strftime("%Y%m%d%H%M%S")
    backups = []
    try:
        for path, _ in updates:
            backups.append(backup_file(path, cfg, stamp))
    except OSError as exc:
        return fail("backup_failed", str(exc), hint="nothing was modified")

    applied = []
    try:
        for path, new_text in updates:
            atomic_write(path, new_text)
            applied.append(path)
    except OSError as exc:
        # Best-effort rollback so a bidirectional link is never left one-sided.
        for (orig_path, _), backup in zip(updates, backups):
            if orig_path in applied and os.path.exists(backup):
                try:
                    shutil.copy2(backup, str(orig_path))
                except OSError:
                    pass
        return fail(
            "link_failed",
            str(exc),
            rolled_back=True,
            backups=backups,
        )

    out(
        {
            "ok": True,
            "action": "linked",
            "from": from_rel,
            "to": to_rel,
            "from_link": f"[[{to_target}]]",
            "to_link": f"[[{from_target}]]",
            "updated": [relative_or_abs(path, cfg["vault_res"]) for path, _ in updates],
            "backups": backups,
            "bidirectional": True,
        }
    )
    return 0


def build_parser():
    parser = argparse.ArgumentParser(prog="card_notes.py")
    sub = parser.add_subparsers(dest="cmd", required=True)

    write_p = sub.add_parser("write", help="create one card note from stdin")
    write_p.add_argument("--title", required=True, help="one-sentence gist used as filename")
    write_p.add_argument("--dry-run", action="store_true")
    write_p.set_defaults(func=cmd_write)

    link_p = sub.add_parser("link", help="add bidirectional wikilinks between two notes")
    link_p.add_argument("--from", dest="from_note", required=True)
    link_p.add_argument("--to", dest="to_note", required=True)
    link_p.add_argument("--dry-run", action="store_true")
    link_p.set_defaults(func=cmd_link)

    return parser


def main():
    parser = build_parser()
    args = parser.parse_args()
    cfg = env_config()
    return args.func(args, cfg)


if __name__ == "__main__":
    sys.exit(main())
