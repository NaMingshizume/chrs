"""Project-scoped executable acceptance. Local evidence, never signed attestation."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import subprocess
import time
import uuid

SCHEMA = "0.6"
IDENTIFIER = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}\Z")
EXCLUDED = {".chrs", ".git"}


def digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False).encode()).hexdigest()


def read(path):
    return json.loads(Path(path).read_text(encoding="utf-8-sig"))


def write(path, value):
    path.parent.mkdir(parents=True, exist_ok=True)
    # Reports already have a unique run directory and a single writer. Avoid a
    # longer sibling name: deeply nested Windows projects can hit MAX_PATH.
    temp = path.with_suffix(".tmp")
    temp.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    os.replace(temp, path)


def file_hash(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def scoped(root, relative, *, internal=False):
    if not isinstance(relative, str) or not relative.strip() or ":" in relative or "\\" in relative:
        raise ValueError("Use nonempty project-relative paths with forward slashes")
    rel = Path(relative)
    if rel.is_absolute() or ".." in rel.parts:
        raise ValueError("Path must remain inside the authorized project")
    if not internal and any(p.casefold() in EXCLUDED for p in rel.parts):
        raise ValueError("Task inputs cannot include .chrs or .git")
    candidate = root / rel
    if not candidate.resolve().is_relative_to(root):
        raise ValueError("Resolved path escapes the authorized project")
    for item in [candidate, *candidate.parents]:
        if item == root:
            break
        junction = (item.exists() and os.name == "nt" and
                    bool(item.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT) and
                    bool(item.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_DIRECTORY))
        if item.is_symlink() or junction:
            raise ValueError("Symlinks/junctions are not supported acceptance inputs")
    return candidate


def contract(root, value, required_paths=()):
    if not isinstance(value, dict) or value.get("schema_version") != SCHEMA:
        raise ValueError("Unsupported acceptance contract schema")
    paths = value.get("tracked_paths")
    if not isinstance(paths, list) or not paths or len(set(paths)) != len(paths):
        raise ValueError("Contract needs unique tracked_paths covering artifacts and test inputs")
    tracked = [scoped(root, p) for p in paths]
    for required in required_paths:
        if required == "none":
            continue
        target = scoped(root, required.replace("\\", "/").rstrip("/"))
        if not any(target == path or target.is_relative_to(path) for path in tracked):
            raise ValueError("Contract does not track declared write scope: " + required)
    checks = value.get("checks")
    if not isinstance(checks, list) or not checks or len(checks) > 20:
        raise ValueError("Contract needs 1..20 executable checks")
    ids = []
    for check in checks:
        if not isinstance(check, dict) or not IDENTIFIER.fullmatch(str(check.get("id", ""))):
            raise ValueError("Invalid check id")
        argv = check.get("argv")
        if not isinstance(argv, list) or not argv or not all(isinstance(a, str) and a and "\0" not in a for a in argv):
            raise ValueError("Each check needs a nonempty argv array; no shell interpolation")
        if os.name == "nt" and Path(argv[0]).suffix.casefold() in {".bat", ".cmd"}:
            raise ValueError("Use an executable or explicitly authorized shell, not an implicit batch wrapper")
        cwd = scoped(root, check.get("cwd", "."))
        if not cwd.is_dir():
            raise ValueError("Check cwd does not exist")
        timeout = check.get("timeout_seconds", 60)
        if type(timeout) is not int or not 1 <= timeout <= 300:
            raise ValueError("Check timeout must be 1..300 seconds")
        if not isinstance(check.get("purpose"), str) or not check["purpose"].strip():
            raise ValueError("Each check needs a purpose explaining the behavior being checked")
        ids.append(check["id"])
    if len(ids) != len(set(ids)):
        raise ValueError("Duplicate check id")
    criteria = value.get("criteria")
    if not isinstance(criteria, list) or not criteria:
        raise ValueError("Contract needs acceptance criteria mapped to checks")
    criterion_ids = []
    covered = set()
    for criterion in criteria:
        if not isinstance(criterion, dict) or not IDENTIFIER.fullmatch(str(criterion.get("id", ""))):
            raise ValueError("Invalid criterion id")
        if not isinstance(criterion.get("description"), str) or not criterion["description"].strip():
            raise ValueError("Missing criterion description")
        mapped = criterion.get("check_ids")
        if not isinstance(mapped, list) or not mapped or any(i not in ids for i in mapped):
            raise ValueError("Every criterion must map to existing executable checks")
        covered.update(mapped)
        criterion_ids.append(criterion["id"])
    if len(criterion_ids) != len(set(criterion_ids)) or covered != set(ids):
        raise ValueError("Criteria must be unique and account for every check")
    return value


def snapshot(root, value):
    files = {}
    missing = []
    for relative in value["tracked_paths"]:
        path = scoped(root, relative)
        if not path.exists():
            missing.append(relative)
            continue
        pending = [path]
        while pending:
            item = pending.pop()
            rel = item.relative_to(root).as_posix()
            if any(p.casefold() in EXCLUDED for p in item.relative_to(root).parts):
                continue
            scoped(root, rel or ".")
            if item.is_dir():
                # Directory entries detect empty directory additions/removals too.
                files[rel + "/"] = "directory"
                pending.extend(item.iterdir())
            elif item.is_file():
                files[rel] = file_hash(item)
            else:
                raise ValueError("Unsupported input: " + rel)
    return {"files": dict(sorted(files.items())), "missing": sorted(missing)}


def stop(proc):
    if os.name == "nt":
        subprocess.run(["taskkill", "/PID", str(proc.pid), "/T", "/F"], capture_output=True)
    else:
        import signal
        try:
            os.killpg(proc.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
    if proc.poll() is None:
        proc.kill()
    proc.wait()


def run(root, value, task_id, attempt):
    if not IDENTIFIER.fullmatch(task_id) or type(attempt) is not int or not 1 <= attempt <= 3:
        raise ValueError("Invalid task id or attempt")
    contract(root, value)
    before = snapshot(root, value)
    directory = scoped(root, ".chrs/checks/" + task_id + "/" + str(attempt) + "/" + uuid.uuid4().hex, internal=True)
    directory.mkdir(parents=True)
    rows = []
    for check in value["checks"]:
        started = time.monotonic()
        row = {"id": check["id"], "argv": check["argv"], "cwd": check.get("cwd", "."),
               "exit_code": None, "timed_out": False, "error": None}
        stdout, stderr = directory / (check["id"] + ".stdout.log"), directory / (check["id"] + ".stderr.log")
        with stdout.open("wb") as out, stderr.open("wb") as err:
            try:
                proc = subprocess.Popen(check["argv"], cwd=scoped(root, row["cwd"]), shell=False,
                                        stdin=subprocess.DEVNULL, stdout=out, stderr=err,
                                        start_new_session=os.name != "nt")
                try:
                    row["exit_code"] = proc.wait(timeout=check.get("timeout_seconds", 60))
                except subprocess.TimeoutExpired:
                    row["timed_out"] = True
                    stop(proc)
                    row["exit_code"] = proc.returncode
            except OSError as error:
                row["error"] = str(error)
        row["duration_ms"] = round((time.monotonic() - started) * 1000)
        for label, path in [("stdout", stdout), ("stderr", stderr)]:
            row[label] = {"path": path.relative_to(root).as_posix(), "sha256": file_hash(path)}
        rows.append(row)
    after = snapshot(root, value)
    success = before == after and all(r["exit_code"] == 0 and not r["timed_out"] and r["error"] is None for r in rows)
    report = {"schema_version": SCHEMA, "root": str(root), "task_id": task_id, "attempt": attempt,
              "contract_digest": digest(value), "checked_utc": datetime.now(timezone.utc).isoformat(),
              "before": before, "after": after, "checks": rows, "status": "PASS" if success else "FAIL",
              "evidence_kind": "local_execution_not_signed", "model_calls": 0}
    path = directory / "report.json"
    write(path, report)
    return {"status": report["status"], "report_path": str(path), "checks": len(rows), "model_calls": 0}


def validate_report(root, value, task_id, attempt, report_path):
    contract(root, value)
    path = Path(report_path).resolve()
    if not path.is_relative_to(root):
        raise ValueError("Report must be in the authorized project")
    scoped(root, path.relative_to(root).as_posix(), internal=True)
    report = read(path)
    if (report.get("schema_version") != SCHEMA or report.get("root") != str(root) or
            report.get("task_id") != task_id or report.get("attempt") != attempt or
            report.get("contract_digest") != digest(value) or report.get("status") != "PASS"):
        raise ValueError("Report failed, or does not match this contract/task/attempt/root")
    rows = report.get("checks", [])
    if [r.get("id") for r in rows] != [c["id"] for c in value["checks"]]:
        raise ValueError("Missing, duplicated or reordered check results")
    if report.get("before") != report.get("after") or report.get("after") != snapshot(root, value):
        raise ValueError("Evidence is stale: artifacts/test inputs changed or checks modified tracked inputs")
    for check, row in zip(value["checks"], rows):
        if (row.get("argv") != check["argv"] or row.get("cwd") != check.get("cwd", ".") or
                type(row.get("exit_code")) is not int or row["exit_code"] != 0 or
                row.get("timed_out") is not False or row.get("error") is not None):
            raise ValueError("A required check failed or has invalid execution metadata")
        for label in ("stdout", "stderr"):
            item = row[label]
            log = scoped(root, item["path"], internal=True)
            if log.parent.resolve() != path.parent or file_hash(log) != item["sha256"]:
                raise ValueError("Raw execution log is missing or changed")
    return {"status": "PASS", "report_path": str(path), "report_sha256": file_hash(path),
            "contract_digest": digest(value), "checked_utc": report["checked_utc"],
            "evidence_kind": "local_execution_not_signed"}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["contract", "run", "validate"])
    parser.add_argument("--root", required=True)
    parser.add_argument("--contract", required=True)
    parser.add_argument("--required-path", action="append", default=[])
    parser.add_argument("--task-id")
    parser.add_argument("--attempt", type=int, default=1)
    parser.add_argument("--report")
    args = parser.parse_args()
    try:
        root = Path(args.root).resolve(strict=True)
        # Never create task evidence inside any plugin installation/cache.
        storage = Path.home() / ".codex/plugins"
        package = Path(__file__).resolve().parents[3]
        if root.is_relative_to(storage.resolve()) or root.is_relative_to(package):
            raise ValueError("Select an authorized project outside plugin storage")
        value = contract(root, read(args.contract), args.required_path)
        if args.action == "contract":
            result = value
        elif args.action == "run":
            result = run(root, value, args.task_id or "", args.attempt)
        else:
            result = validate_report(root, value, args.task_id, args.attempt, args.report)
        # PowerShell and Python can disagree on the Windows console code page.
        # ASCII JSON preserves Unicode paths when the caller parses the result.
        print(json.dumps(result))
        return int(result.get("status") == "FAIL")
    except Exception as error:
        print(json.dumps({"status": "ERROR", "error": str(error)}))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
