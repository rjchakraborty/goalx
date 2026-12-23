#!/usr/bin/env python3
"""Give Flutter's entry scripts stable URLs derived from their contents."""

import hashlib
import json
from pathlib import Path
import re
import shutil
import sys


def static_bundle(build: Path, name: str) -> tuple[Path, Path, str]:
    source = build / name
    files = sorted(source.rglob('*'))
    if not source.is_dir() or not files or any(path.is_symlink() for path in files):
        raise ValueError(f'Expected a nonempty regular {name} directory')
    digest = hashlib.sha256()
    for path in files:
        if path.is_file():
            digest.update(path.relative_to(source).as_posix().encode() + b'\0')
            digest.update(hashlib.sha256(path.read_bytes()).digest())
    root = f'_static/{digest.hexdigest()}/'
    target = build / root / name
    if target.exists():
        expected = {path.relative_to(source): path.read_bytes()
                    for path in files if path.is_file()}
        actual = {path.relative_to(target): path.read_bytes()
                  for path in target.rglob('*') if path.is_file()}
        if expected != actual:
            raise ValueError(f'Existing versioned {name} bundle differs')
    return source, target, root


def prepare_web_release(build: Path) -> None:
    main = build / 'main.dart.js'
    bootstrap = build / 'flutter_bootstrap.js'
    index = build / 'index.html'
    main_hash = hashlib.sha256(main.read_bytes()).hexdigest()
    original_bootstrap = bootstrap.read_text(encoding='utf-8')
    bootstrap_text, count = re.subn(
        r'("mainJsPath"\s*:\s*")main\.dart\.js(?:\?v=[a-f0-9]{64})?(")',
        lambda match: f'{match[1]}main.dart.js?v={main_hash}{match[2]}',
        original_bootstrap,
    )
    if count != 1:
        raise ValueError('Expected exactly one Flutter JavaScript entrypoint')
    bundles = [static_bundle(build, name) for name in ('assets', 'canvaskit')]
    config = {'assetBase': bundles[0][2],
              'canvasKitBaseUrl': bundles[1][2] + 'canvaskit/'}
    bootstrap_text, count = re.subn(
        r'(/\* goalx-static-config \*/\s*)\{[^{}]*\}',
        lambda match: match[1] + json.dumps(config), bootstrap_text,
    )
    if count != 1:
        raise ValueError('Expected exactly one static resource configuration')
    bootstrap_hash = hashlib.sha256(bootstrap_text.encode('utf-8')).hexdigest()
    original_index = index.read_text(encoding='utf-8')
    index_text, count = re.subn(
        r'''(\bsrc=["'])flutter_bootstrap\.js(?:\?v=[a-f0-9]{64})?(["'])''',
        lambda match: f'{match[1]}flutter_bootstrap.js?v={bootstrap_hash}{match[2]}',
        original_index,
    )
    if count != 1:
        raise ValueError('Expected exactly one Flutter bootstrap script')
    index_text, count = re.subn(
        r'''(<link\b(?=[^>]*\brel\s*=\s*["']preload["'])(?=[^>]*\bas\s*=\s*["']script["'])[^>]*\bhref\s*=\s*["'])main\.dart\.js(?:\?v=[a-f0-9]{64})?(["'])''',
        lambda match: f'{match[1]}main.dart.js?v={main_hash}{match[2]}',
        index_text,
    )
    if count != 1:
        raise ValueError('Expected exactly one Flutter JavaScript preload')
    # Validate every declaration before updating either generated file.
    # Retain original paths for older entrypoints already open during a release.
    for source, target, _ in bundles:
        if not target.exists():
            shutil.copytree(source, target)
    if bootstrap_text != original_bootstrap:
        bootstrap.write_text(bootstrap_text, encoding='utf-8')
    if index_text != original_index:
        index.write_text(index_text, encoding='utf-8')


if __name__ == '__main__':
    prepare_web_release(Path(sys.argv[1]))
