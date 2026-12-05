import stat
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

from recompress_ipa import recompress_ipa


class RecompressIPATests(unittest.TestCase):
    def test_preserves_payload_metadata_and_symlinks(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "app.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                archive.comment = b"archive comment"
                for name, mode, data in [
                    ("Payload/App.app/", stat.S_IFDIR | 0o755, b""),
                    ("Payload/App.app/App", stat.S_IFREG | 0o755, b"binary" * 100000),
                    ("Payload/App.app/link", stat.S_IFLNK | 0o777, b"App"),
                ]:
                    info = zipfile.ZipInfo(name, (2025, 1, 2, 3, 4, 6))
                    info.create_system = 3
                    info.external_attr = mode << 16
                    info.comment = b"entry comment"
                    archive.writestr(info, data)
            with zipfile.ZipFile(path) as archive:
                expected = [(i.filename, i.date_time, i.external_attr, i.comment, archive.read(i)) for i in archive.infolist()]
            before, after = recompress_ipa(path)
            self.assertLess(after, before)
            with zipfile.ZipFile(path) as archive:
                actual = [(i.filename, i.date_time, i.external_attr, i.comment, archive.read(i)) for i in archive.infolist()]
                self.assertEqual(actual, expected)
                self.assertEqual(archive.comment, b"archive comment")
                self.assertEqual(archive.getinfo("Payload/App.app/link").compress_type, zipfile.ZIP_STORED)
                self.assertIsNone(archive.testzip())

    def test_reads_existing_deflated_entries(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "app.ipa"
            data = b"payload" * 100000
            with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=0) as archive:
                archive.writestr("data", data)
            before, after = recompress_ipa(path)
            self.assertLess(after, before)
            with zipfile.ZipFile(path) as archive:
                self.assertEqual(archive.read("data"), data)

    def test_does_not_replace_smaller_original(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "app.ipa"
            with zipfile.ZipFile(path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
                archive.writestr("data", b"a" * 100000)
            original = path.read_bytes()
            recompress_ipa(path)
            self.assertEqual(path.read_bytes(), original)

    def test_failed_copy_keeps_original_and_cleans_temporary(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "app.ipa"
            with zipfile.ZipFile(path, "w") as archive:
                archive.writestr("data", b"payload")
            original = path.read_bytes()
            with patch("recompress_ipa.shutil.copyfileobj", side_effect=OSError("disk full")):
                with self.assertRaises(OSError):
                    recompress_ipa(path)
            self.assertEqual(path.read_bytes(), original)
            self.assertEqual(list(Path(directory).iterdir()), [path])


if __name__ == "__main__":
    unittest.main()
