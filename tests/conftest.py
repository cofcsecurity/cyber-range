"""Shared helpers for the range's offline checks (no AWS, no running range).

Run them with:  pip install -r tests/requirements.txt && pytest tests/
"""
import importlib.util
import os
import sys

import pytest

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def load(path, name):
    """Import a file as a fresh module, so module-level settings read the environment of this test."""
    sys.modules.pop(name, None)
    spec = importlib.util.spec_from_file_location(name, os.path.join(REPO, path))
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


@pytest.fixture
def repo():
    return REPO
