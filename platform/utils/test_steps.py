"""Run with `poetry run python -m unittest`."""

import subprocess
import time
import unittest

import psutil

from steps import adopt_orphans, run_step

adopt_orphans()


def report_and_hang(report):
    report("partial")
    # The shell exits, and leaves an orphan that holds on to our output
    subprocess.run(["sh", "-c", "sleep 60 &"])
    time.sleep(60)


def report_and_raise(report):
    report("partial")
    raise RuntimeError("expected")


def swallow_everything(report):
    while True:
        try:
            time.sleep(60)
        except BaseException:
            pass


class RunStepTest(unittest.TestCase):
    def assert_nothing_left(self):
        self.assertEqual(psutil.Process().children(recursive=True), [])

    def test_returns_the_last_report(self):
        def step(report, value):
            report(1)
            report(value)

        self.assertEqual(run_step("test", 10, step, 2), 2)

    def test_time_limit_keeps_reports_and_kills_orphans(self):
        started = time.monotonic()
        self.assertEqual(run_step("test", 1, report_and_hang), "partial")
        self.assertLess(time.monotonic() - started, 5)
        self.assert_nothing_left()

    def test_exceptions_keep_reports(self):
        self.assertEqual(run_step("test", 10, report_and_raise), "partial")

    def test_steps_cannot_ignore_the_time_limit(self):
        self.assertIsNone(run_step("test", 1, swallow_everything))
        self.assert_nothing_left()


if __name__ == "__main__":
    unittest.main()
