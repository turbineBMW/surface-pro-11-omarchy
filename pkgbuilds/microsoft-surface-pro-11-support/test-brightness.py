"""Exercise the installed helper logic against a synthetic connector and clock."""
import asyncio
import os
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch

Output = runpy.run_path(str(Path(__file__).with_name("surface-pro-11-brightness-sync")))["Output"]
module = Output.sync.__globals__


class Brightness(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        (self.root / "i2c-4").mkdir()
        (self.root / "ddc").symlink_to(self.root / "i2c-4")
        for key, value in dict(status="connected", enabled="enabled", dpms="On",
                               brightness=50, max_brightness=100).items():
            self.put(key, value)
        self.output = Output(self.root, self.root)
        self.elapsed = 0
        self.writes = []
        self.hook = lambda: None

        async def sleep(seconds):
            self.elapsed += seconds
            self.hook()

        async def write(bus, value):
            self.writes.append((bus, value))
            return True

        self.enterContext(patch.object(asyncio, "sleep", sleep))
        self.enterContext(patch.dict(module, write=write))
        self.enterContext(patch.dict(os.environ, BRIGHTNESS_SYNC_MIN="0", BRIGHTNESS_SYNC_MAX="100"))

    def put(self, key, value):
        (self.root / key).write_text(str(value))

    async def update(self):
        self.output.changed()
        await self.output.task

    async def test_startup_latest_value_and_normal_adjustment(self):
        def change():
            if 5 < self.elapsed < 6:
                self.put("brightness", 70)
                self.output.changed()
        self.hook = change
        await self.update()
        self.assertAlmostEqual(self.elapsed, 12.15)
        self.assertEqual(self.writes, [("4", 70)])
        await self.update()
        self.put("brightness", 20)
        await self.update()
        self.assertAlmostEqual(self.elapsed, 12.45)
        self.assertEqual(self.writes, [("4", 70), ("4", 20)])

    async def test_disconnect_during_delay_and_reconnect(self):
        self.hook = lambda: self.put("status", "disconnected") if self.elapsed > 6 else None
        await self.update()
        self.assertEqual(self.writes, [])
        self.hook = lambda: None
        self.put("status", "connected")
        self.elapsed = 0
        await self.update()
        self.assertAlmostEqual(self.elapsed, 12.15)
        self.assertEqual(self.writes, [("4", 50)])

    async def test_disabled_and_asleep(self):
        for key, value in (("enabled", "disabled"), ("dpms", "Off")):
            self.put(key, value)
            await self.update()
            self.put(key, {"enabled": "enabled", "dpms": "On"}[key])
        self.assertEqual(self.writes, [])

    async def test_late_enable(self):
        self.put("enabled", "disabled")
        self.hook = lambda: self.put("enabled", "enabled") if self.elapsed > 2 else None
        await self.update()
        self.assertAlmostEqual(self.elapsed, 14.15)
        self.assertEqual(self.writes, [("4", 50)])

    async def test_hotplug_cancels_pending_task(self):
        self.output.changed()
        pending = self.output.task
        self.output.reset()
        with self.assertRaises(asyncio.CancelledError):
            await pending
        self.assertEqual(self.writes, [])


unittest.main()
