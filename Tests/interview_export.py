#!/usr/bin/env python3
import importlib.util
import json
from pathlib import Path
import tempfile
import unittest

ROOT=Path(__file__).resolve().parents[1]
spec=importlib.util.spec_from_file_location('prep_export',ROOT/'scripts/export-interview-prep.py')
export=importlib.util.module_from_spec(spec);spec.loader.exec_module(export)

class ExportTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):cls.bundle=export.build_bundle(export.SITE)

    def test_complete_library_and_native_bounds(self):
        b=self.bundle
        self.assertEqual((b['schema'],b['pack']),(1,'interview'))
        self.assertEqual((b['inventory']['stories'],b['inventory']['followups'],b['inventory']['questions']),(15,45,48))
        self.assertEqual((b['inventory']['resumeBullets'],b['inventory']['technicalModules'],b['inventory']['reasoningCases'],b['inventory']['drills']),(16,13,5,9))
        self.assertLessEqual(len(b['documents']),32)
        self.assertLessEqual(sum(len(d['text'].encode()) for d in b['documents']),2097152)
        self.assertEqual(len(set(d['name'] for d in b['documents'])),len(b['documents']))
        for d in b['documents']:
            self.assertEqual(d['sha256'],export.sha(d['text']))
            self.assertLessEqual(len(d['text'].encode()),131072)
            self.assertTrue(all(len(x)<=4096 for x in d['text'].splitlines()))

    def test_story_and_followups_stay_together(self):
        docs={d['name']:d['text'] for d in self.bundle['documents']}
        for name,text in docs.items():
            if name.startswith('story-'):
                self.assertIn('## Main answer',text)
                self.assertIn('## Go deeper',text)
                self.assertEqual(text.count('## Follow-up:'),3)
        self.assertIn('connection_created',docs['story-intual.md'])
        self.assertIn('asynchronous',docs['story-intual.md'])
        self.assertIn('origin/posthog_integration',docs['architecture-intual.md'])
        self.assertIn('[the actual decision and its context]',docs['story-failure.md'])

    def test_optional_notes_are_explicit_and_do_not_change_source(self):
        original=(export.SITE/'dist/story-data.js').read_bytes()
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'notes.json'
            p.write_text(json.dumps({'schema':1,'state':{'notes':{'behavior-failure':'My personal wording','story-detail-failure-0':'a user-provided decision','unknown-secret-key':'ignored'},'checks':{},'ratings':{}}}))
            b=export.build_bundle(export.SITE,p)
        docs={d['name']:d['text'] for d in b['documents']}
        self.assertTrue(b['inventory']['personalNotesIncluded'])
        self.assertEqual(b['inventory']['ignoredBackupNotes'],1)
        self.assertEqual(len(docs),32)
        self.assertIn('My personal wording',docs['story-failure.md'])
        self.assertIn('My mistake was a user-provided decision',docs['story-failure.md'])
        self.assertNotIn('unknown-secret-key',docs['personal-notes.md'])
        self.assertEqual((export.SITE/'dist/story-data.js').read_bytes(),original)

    def test_invalid_backup_rejected(self):
        with tempfile.TemporaryDirectory() as td:
            p=Path(td)/'bad.json'
            for value in [{'schema':2,'state':{}},{'schema':1,'state':{'notes':[]}},{'schema':1,'state':{'notes':{'behavior-intro':['bad']}}}]:
                p.write_text(json.dumps(value))
                with self.assertRaises(ValueError):export.build_bundle(export.SITE,p)

    def test_literal_parser_never_evaluates_code(self):
        for value in ['process.exit()','{x: require("fs")}','`value ${process.exit()}`','[1,call()]']:
            with self.assertRaises(ValueError):export.LiteralReader(value).value()
        self.assertEqual(export.LiteralReader("{safe: ['a', 'b\\n'], flag: true}").value(),{'safe':['a','b\n'],'flag':True})

    def test_content_version_is_repeatable(self):
        self.assertEqual(self.bundle['version'],export.build_bundle(export.SITE)['version'])

if __name__=='__main__':unittest.main()
