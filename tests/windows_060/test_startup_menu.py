"""The popup never calls the Windows registry broker on the window thread."""
import json
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

import pig_pet as win


class MenuTests(unittest.TestCase):
    def setUp(self):
        temp=tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root=Path(temp.name)
        self.posted=threading.Event()
        post=patch.object(win.user32,'PostMessageW',side_effect=lambda *a:self.posted.set())
        post.start()
        self.addCleanup(post.stop)

    def menu(self,enabled):
        (self.root/'autostart-status.json').write_text(json.dumps(dict(enabled=enabled)),encoding='utf8')
        return win.StartupMenu(self.root,self.root)

    def test_slow_read_is_off_thread_and_coalesced(self):
        m=self.menu(True)
        self.assertEqual(m.item(),('关闭开机自启动',False))
        m.checked-=20
        arrived,release=threading.Event(),threading.Event()
        def read():
            arrived.set()
            release.wait(3)
            return False
        with patch.object(win,'is_autostart_enabled',side_effect=read) as check:
            try:
                m.refresh(123)
                self.assertTrue(arrived.wait(2))
                self.assertFalse(self.posted.is_set())
                for _ in range(15):
                    m.refresh(123)
                    self.assertEqual(m.item()[1],False)
                self.assertEqual(check.call_count,1)
            finally:
                release.set()
            self.assertTrue(self.posted.wait(2))
            m.receive(123)
            self.assertEqual(m.item(),('开启开机自启动',True))
            m.refresh(123)
            self.assertEqual(check.call_count,1)

    def test_write_matches_visible_command_even_with_late_read(self):
        m=self.menu(True)
        m.checked-=20
        entered,release=threading.Event(),threading.Event()
        def read():
            entered.set()
            release.wait(3)
            return True
        with patch.object(win,'is_autostart_enabled',side_effect=read),patch.object(win,'set_autostart') as write:
            try:
                m.refresh(123)
                self.assertTrue(entered.wait(2))
                m.select(123,m.item()[1])
                m.select(123,False)
                self.assertTrue(self.posted.wait(2))
                self.assertEqual(m.busy,'write')
                m.receive(123)
                write.assert_called_once_with(False,self.root)
                self.posted.clear()
            finally:release.set()
            self.assertTrue(self.posted.wait(2))
            m.receive(123)
            self.assertEqual(m.item()[1],True)

    def test_unknown_retries_without_writing_and_error_is_reported(self):
        m=win.StartupMenu(self.root,self.root)
        with patch.object(win,'is_autostart_enabled',side_effect=OSError('test')), \
                patch.object(win,'set_autostart') as write,patch.object(win.user32,'MessageBoxW') as alert:
            self.assertIn('未确认',m.item()[0])
            m.select(123,m.item()[1])
            self.assertTrue(self.posted.wait(2))
            alert.assert_not_called()
            m.receive(123)
            alert.assert_called_once()
            write.assert_not_called()
            self.assertIsNone(m.item()[1])

    def test_failed_change_is_never_reported_as_success(self):
        m=self.menu(False)
        with patch.object(win,'set_autostart',side_effect=OSError('denied')),patch.object(win.user32,'MessageBoxW') as alert:
            m.select(123,True)
            self.assertTrue(self.posted.wait(2))
            m.receive(123)
            self.assertIn('未确认',m.item()[0])
            self.assertIn('denied',alert.call_args.args[1])
            self.assertIsNone(m.busy)
