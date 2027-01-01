"""Exercise the nightly backup check against a fake gcloud."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'check-backup.sh'
FAKE_GCLOUD = '''#!/usr/bin/env python3
import os,pathlib,sys
root=pathlib.Path(os.environ['TEST_ROOT'])
with (root/'calls').open('a') as f:f.write(' '.join(sys.argv[1:])+'\\n')
sys.stdout.write((root/'out').read_text());sys.stderr.write((root/'err').read_text())
sys.exit(int((root/'code').read_text()))
'''


class BackupCheckTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        gcloud = self.root / 'gcloud'
        gcloud.write_text(FAKE_GCLOUD)
        gcloud.chmod(0o755)

    def run_check(self, now='2027-01-01T12:00:00Z', out='355195\n', err='', code=0):
        for name, value in (('out', out), ('err', err), ('code', str(code)), ('calls', '')):
            (self.root / name).write_text(value)
        env = {**os.environ, 'TEST_ROOT': str(self.root), 'BACKUP_CHECK_NOW': now,
               'PATH': f"{self.root}:{os.environ['PATH']}"}
        result = subprocess.run(['bash', str(SCRIPT)], env=env, text=True, capture_output=True, timeout=10)
        self.assertNotIn('private-diagnostic', result.stdout + result.stderr)
        return result, (self.root / 'calls').read_text()

    def test_todays_dump_passes(self):
        result, calls = self.run_check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('gs://tsvet01-pulse-backups-eu/postgres/pulse-2027-01-01.sql.gz', calls)

    def test_expects_yesterdays_dump_until_the_nightly_job_has_had_time(self):
        for now, day in (('2027-01-01T04:59:59Z', '2026-12-31'), ('2027-01-01T05:00:00Z', '2027-01-01')):
            with self.subTest(now=now):
                _, calls = self.run_check(now=now)
                self.assertIn(f'pulse-{day}.sql.gz', calls)

    def test_missing_dump_fails_and_names_the_day(self):
        result, _ = self.run_check(out='', err='not found: 404. private-diagnostic', code=1)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('::error::', result.stderr)
        self.assertIn('2027-01-01', result.stderr)

    def test_small_or_unreadable_size_fails(self):
        for out in ('20\n', '99999\n', '', 'private-diagnostic\n'):
            with self.subTest(out=out):
                result, _ = self.run_check(out=out)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn('::error::', result.stderr)

    def test_smallest_accepted_size(self):
        result, _ = self.run_check(out='100000\n')
        self.assertEqual(result.returncode, 0, result.stderr)
