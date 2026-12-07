"""Real local checks and controller state fixtures. No model runs are simulated or claimed."""
import copy
import importlib.util
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

RUNTIME = Path(__file__).resolve().parents[1]
spec = importlib.util.spec_from_file_location("acceptance", RUNTIME / "acceptance.py")
a = importlib.util.module_from_spec(spec)
spec.loader.exec_module(a)
RUNS = Path(tempfile.gettempdir()) / "chrs-acceptance-tests"


class AcceptanceTests(unittest.TestCase):
    def setUp(self):
        RUNS.mkdir(parents=True, exist_ok=True)
        self.root = Path(tempfile.mkdtemp(prefix="acceptance-验收-", dir=RUNS)).resolve()
        (self.root / "app.py").write_text("VALUE=2\n", encoding="utf-8")
        self.value = {"schema_version": "0.6", "tracked_paths": ["app.py"],
                      "criteria": [{"id": "correct", "description": "Value must equal two", "check_ids": ["behavior"]}],
                      "checks": [{"id": "behavior", "purpose": "Check actual fixture behavior", "argv": [sys.executable, "-B", "-c", "exec(open('app.py').read()); assert VALUE == 2"], "timeout_seconds": 5}]}

    def run_check(self, value=None):
        return a.run(self.root, value or self.value, "fix", 1)

    def validated(self, result, value=None, task="fix", attempt=1):
        return a.validate_report(self.root, value or self.value, task, attempt, result["report_path"])

    def ps(self, action, ok=True, **kwargs):
        argv = ["pwsh", "-NoProfile", "-File", str(RUNTIME / "chrs.ps1"), action, "-Root", str(self.root), "-PythonExecutable", sys.executable]
        for key, value in kwargs.items():
            argv.extend(["-" + key, str(value)])
        p = subprocess.run(argv, capture_output=True, encoding="utf-8", errors="replace")
        if ok:
            self.assertEqual(p.returncode, 0, p.stdout + p.stderr)
        else:
            self.assertNotEqual(p.returncode, 0, p.stdout)
        return p.stdout + p.stderr

    def prepare(self):
        self.ps("init")
        self.contract_path = self.root / ".chrs/acceptance/fix.json"
        a.write(self.contract_path, self.value)

    def propose(self, with_contract=True):
        kwargs = dict(BatchId="fix", Task="Controller state fixture; no helper dispatched", Scope="app.py only", UserScope="test fixture", FilesToWrite="app.py", AgentCount=1, AgentTasks="fixture work", ExtraCost="none", PermissionRequirements="local tools", ExpectedOutputs="correct app.py", Verification="behavior check", Budget="fixture only", Tools="read/write", IndependentTask="isolated fixture", TaskInputs="app.py", Deliverables="correct app.py", AcceptanceCriteria="value equals two", Benefit="controller regression fixture")
        if with_contract:
            kwargs["AcceptanceContractPath"] = self.contract_path
        return kwargs

    def review(self, result=None, **kwargs):
        params = dict(BatchId="fix", Disposition="PASS", Verification="actual check report", IndependentEvidence="local command logs; no independent model", ReviewNotes="fixture root reviewed original criterion", Reviewer="root fixture")
        if result:
            params["CheckReportPath"] = result["report_path"]
        params.update(kwargs)
        return params

    def test_real_failure_then_fix(self):
        (self.root / "app.py").write_text("VALUE=1\n")
        failed = self.run_check()
        self.assertEqual(failed["status"], "FAIL")
        with self.assertRaises(ValueError):
            self.validated(failed)
        (self.root / "app.py").write_text("VALUE=2\n")
        self.assertEqual(self.validated(self.run_check())["status"], "PASS")

    def test_printing_pass_with_nonzero_exit_fails(self):
        self.value["checks"][0]["argv"] = [sys.executable, "-c", "print('PASS'); raise SystemExit(7)"]
        result = self.run_check()
        self.assertEqual(result["status"], "FAIL")
        with self.assertRaises(ValueError):
            self.validated(result)

    def test_timeout_is_failure(self):
        self.value["checks"][0].update(argv=[sys.executable, "-c", "import time;time.sleep(10)"], timeout_seconds=1)
        result = self.run_check()
        self.assertEqual(result["status"], "FAIL")
        self.assertTrue(a.read(result["report_path"])["checks"][0]["timed_out"])

    def test_missing_command_is_failure(self):
        self.value["checks"][0]["argv"] = [str(self.root / "missing.exe")]
        self.assertEqual(self.run_check()["status"], "FAIL")

    def test_changed_artifact_is_stale(self):
        result = self.run_check()
        (self.root / "app.py").write_text("VALUE=3\n")
        with self.assertRaises(ValueError):
            self.validated(result)

    def test_tracked_test_change_is_stale(self):
        (self.root / "tests").mkdir()
        (self.root / "tests/check.py").write_text("assert True\n")
        self.value["tracked_paths"].append("tests")
        result = self.run_check()
        (self.root / "tests/check.py").write_text("assert False\n")
        with self.assertRaises(ValueError):
            self.validated(result)

    def test_new_or_deleted_file_is_stale(self):
        self.value["tracked_paths"].append("new.py")
        result = self.run_check()
        (self.root / "new.py").write_text("new input")
        with self.assertRaises(ValueError):
            self.validated(result)
        result = self.run_check()
        (self.root / "new.py").unlink()
        with self.assertRaises(ValueError):
            self.validated(result)

    def test_check_modifying_source_fails(self):
        self.value["checks"][0]["argv"] = [sys.executable, "-c", "open('app.py','w').write('VALUE=3')"]
        self.assertEqual(self.run_check()["status"], "FAIL")

    def test_edited_or_missing_raw_log_rejected(self):
        for remove in (False, True):
            result = self.run_check()
            row = a.read(result["report_path"])["checks"][0]
            log = self.root / row["stdout"]["path"]
            if remove:
                log.unlink()
            else:
                log.write_text("fabricated pass")
            with self.assertRaises((ValueError, FileNotFoundError)):
                self.validated(result)

    def test_wrong_task_attempt_contract_or_root_rejected(self):
        result = self.run_check()
        for task, attempt in (("other", 1), ("fix", 2)):
            with self.assertRaises(ValueError):
                self.validated(result, task=task, attempt=attempt)
        changed = copy.deepcopy(self.value)
        changed["criteria"][0]["description"] = "different intent"
        with self.assertRaises(ValueError):
            self.validated(result, value=changed)
        with self.assertRaises(ValueError):
            a.validate_report(self.root.parent, self.value, "fix", 1, result["report_path"])

    def test_status_string_cannot_hide_failed_exit(self):
        result = self.run_check()
        report = a.read(result["report_path"])
        report["checks"][0]["exit_code"] = 9
        a.write(Path(result["report_path"]), report)
        with self.assertRaises(ValueError):
            self.validated(result)

    def test_missing_check_result_rejected(self):
        result = self.run_check()
        report = a.read(result["report_path"])
        report["checks"] = []
        a.write(Path(result["report_path"]), report)
        with self.assertRaises(ValueError):
            self.validated(result)

    def test_invalid_or_uncovered_contract_rejected(self):
        for key, bad in (("checks", []), ("criteria", []), ("tracked_paths", ["../outside"]), ("tracked_paths", [".chrs"])):
            value = copy.deepcopy(self.value)
            value[key] = bad
            with self.assertRaises(ValueError):
                a.contract(self.root, value)
        with self.assertRaises(ValueError):
            a.contract(self.root, self.value, ["untracked.py"])
        value = copy.deepcopy(self.value)
        value["criteria"][0]["check_ids"] = ["unknown"]
        with self.assertRaises(ValueError):
            a.contract(self.root, value)

    def test_directory_scope_and_creation(self):
        (self.root / "src").mkdir()
        self.value["tracked_paths"] = ["src", "app.py"]
        a.contract(self.root, self.value, ["src/new.py"])
        result = self.run_check()
        (self.root / "src/new.py").write_text("new")
        with self.assertRaises(ValueError):
            self.validated(result)

    def test_controller_write_proposal_requires_contract(self):
        self.prepare()
        self.ps("propose", ok=False, **self.propose(False))
        self.assertFalse((self.root / ".chrs/pending/fix.json").exists())

    def test_report_atomic_write_does_not_extend_windows_path(self):
        directory = self.root / ("deep-" + "x" * max(1, 238 - len(str(self.root))))
        directory.mkdir()
        path = directory / "report.json"
        a.write(path, {"observed": "deep Windows project"})
        self.assertEqual(a.read(path)["observed"], "deep Windows project")

    def test_controller_real_verify_and_pass(self):
        self.prepare()
        self.ps("propose", **self.propose())
        self.ps("begin", BatchId="fix")
        self.ps("review", ok=False, **self.review())
        result = json.loads(self.ps("verify", BatchId="fix"))
        self.ps("review", **self.review(result))
        record = a.read(self.root / ".chrs/pending/fix.json")
        self.assertEqual(record["status"], "PASS")
        self.assertEqual(record["review_history"][-1]["acceptance_level"], "executed_checks_root_review")
        self.assertTrue(record["review_history"][-1]["acceptance_evidence"]["report_sha256"])

    def test_controller_rejects_stale_report_without_state_mutation(self):
        self.prepare()
        self.ps("propose", **self.propose())
        self.ps("begin", BatchId="fix")
        result = json.loads(self.ps("verify", BatchId="fix"))
        (self.root / "app.py").write_text("VALUE=4\n")
        path = self.root / ".chrs/pending/fix.json"
        before = path.read_bytes()
        self.ps("review", ok=False, **self.review(result))
        self.assertEqual(path.read_bytes(), before)

    def test_contract_mutation_invalidates_proposal_digest(self):
        self.prepare()
        self.ps("propose", **self.propose())
        path = self.root / ".chrs/pending/fix.json"
        proposal = a.read(path)
        proposal["acceptance_contract"]["criteria"][0]["description"] = "weakened intent"
        a.write(path, proposal)
        self.ps("begin", ok=False, BatchId="fix")

    def test_rework_requires_new_attempt_evidence(self):
        self.prepare()
        self.ps("propose", **self.propose())
        self.ps("begin", BatchId="fix")
        old = json.loads(self.ps("verify", BatchId="fix"))
        self.ps("review", BatchId="fix", Disposition="REWORK", ReviewNotes="fixture defect", Reviewer="root fixture")
        self.ps("begin", BatchId="fix")
        self.ps("review", ok=False, **self.review(old))
        new = json.loads(self.ps("verify", BatchId="fix"))
        self.ps("review", **self.review(new))

    def test_root_takeover_uses_same_gate(self):
        self.prepare()
        self.ps("propose", **self.propose())
        self.ps("begin", BatchId="fix")
        self.ps("review", BatchId="fix", Disposition="ESCALATE", ReviewNotes="fixture root takeover", Reviewer="root fixture")
        self.ps("review", ok=False, **self.review())
        result = json.loads(self.ps("verify", BatchId="fix"))
        self.ps("review", **self.review(result))

    def test_direct_writing_pass_uses_same_gate(self):
        self.prepare()
        params = dict(BatchId="fix", Task="direct fixture", Scope="app.py", FilesToWrite="app.py", Verification="actual local check", Disposition="PASS", ReviewNotes="root inspected", Reviewer="root fixture")
        self.ps("record-direct", ok=False, **params)
        result = self.run_check()
        self.ps("record-direct", **params, AcceptanceContractPath=self.contract_path, CheckReportPath=result["report_path"])
        record = a.read(self.root / ".chrs/direct/fix.json")
        self.assertFalse(record["independent_review"])
        self.assertEqual(record["agent_count"], 0)
        self.assertEqual(record["acceptance_level"], "executed_checks_root_review")


if __name__ == "__main__":
    if "--runs" in sys.argv:
        i = sys.argv.index("--runs")
        RUNS = Path(sys.argv[i + 1]).resolve()
        del sys.argv[i:i + 2]
    else:
        RUNS = Path(tempfile.gettempdir()) / "chrs-acceptance-tests"
    RUNS.mkdir(parents=True, exist_ok=True)
    suite = unittest.defaultTestLoader.loadTestsFromTestCase(AcceptanceTests)
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    a.write(RUNS.parent / "acceptance-test-results.json", {
        "status": "PASS" if result.wasSuccessful() else "FAIL", "cases": result.testsRun,
        "failures": len(result.failures), "errors": len(result.errors), "model_calls": 0,
        "note": "Real command execution and synthetic controller state fixtures; no model calls."})
    raise SystemExit(not result.wasSuccessful())
