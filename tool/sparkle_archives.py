"""Validate the single-app ZIP layout used by pack_macos before invoking ditto."""
from pathlib import Path
import plistlib
import stat
import unicodedata
import zipfile


def _parts(name):
    parts = name.split('/')
    if len(parts) > 128:
        raise ValueError("Excessive ZIP path depth")
    if any(part in ('', '.', '..') or any(c in part for c in ':\\\0') for part in parts):
        raise ValueError("Invalid relative bundle path")
    return parts


def check_archive(path):
    """Accept a ditto archive with one bundle and relative framework links."""
    with zipfile.ZipFile(path) as archive:
        nodes = {}
        roots = set()
        for entry in archive.infolist():
            if entry.orig_filename != entry.filename or entry.flag_bits & 1:
                raise ValueError("Invalid ZIP name or encrypted entry")
            name = entry.filename.removesuffix('/')
            parts = _parts(name)
            key = tuple(unicodedata.normalize('NFD', p).casefold() for p in parts)
            if key in nodes:
                raise ValueError("Duplicate ZIP entry")
            mode = stat.S_IFMT(entry.external_attr >> 16)
            if entry.is_dir():
                if mode not in (0, stat.S_IFDIR) or entry.file_size:
                    raise ValueError("Invalid ZIP directory")
                mode = stat.S_IFDIR
            elif mode == stat.S_IFLNK:
                # Flutter and Sparkle frameworks use links such as
                # Versions/Current/Resources and Current -> A.
                if parts[0] == '__MACOSX' or entry.file_size > 4096:
                    raise ValueError("Invalid framework link")
                _parts(archive.read(entry).decode('utf-8'))
            elif mode not in (0, stat.S_IFREG):
                raise ValueError("Unexpected ZIP entry type")
            nodes[key] = mode
            if parts[0] != '__MACOSX':
                roots.add(parts[0])
        if len(roots) != 1 or not next(iter(roots)).endswith('.app'):
            raise ValueError("Expected one application per ZIP")
        for key in nodes:
            for depth in range(1, len(key)):
                if nodes.get(key[:depth], stat.S_IFDIR) != stat.S_IFDIR:
                    raise ValueError("ZIP entry nested under a non-directory")
        root, = roots
        info = f'{root}/Contents/Info.plist'
        if info not in archive.namelist() or stat.S_ISLNK(archive.getinfo(info).external_attr >> 16):
            raise ValueError("Missing application metadata")
        return root


def bundle_identity(app: Path, version: str, signed: bool, identifiers):
    """Match appcast build labels to the actual executable and Info.plist."""
    settings = plistlib.loads((app / 'Contents/Info.plist').read_bytes())
    if settings.get('CFBundleVersion') != version:
        raise ValueError("Appcast build does not match the archived build")
    executable, = _parts(settings['CFBundleExecutable'])
    binary = app / 'Contents/MacOS' / executable
    if binary.is_symlink() or not binary.is_file() or not binary.stat().st_mode & stat.S_IXUSR:
        raise ValueError("Missing or non-executable application binary")
    identity = settings['CFBundleIdentifier'], settings['SUPublicEDKey']
    if not all(isinstance(value, str) and value.strip() for value in identity):
        raise ValueError("Missing application identifier or Sparkle key")
    if settings.get('SURequireSignedFeed') and not signed:
        raise ValueError("Application requires a signed appcast")
    if settings.get('SURequireFeedBundleIdentifier') and identity[0] not in identifiers:
        raise ValueError("Appcast does not include the application identifier")
    return identity
