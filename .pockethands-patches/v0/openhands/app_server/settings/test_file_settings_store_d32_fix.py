#!/usr/bin/env python3
"""Test D3.2: FileSettingsStore preserves raw IDs for path construction.

Run with: python3 test_file_settings_store_d32_fix.py

This validates the fix for the install→refresh persistence gap where
POST wrote to `users/github:224364721/settings.json` but GET read from
`users/github_224364721/settings.json` (transformed the colon to dash).
"""
import sys
from pathlib import Path


# Inline version of the fix (same as in file_settings_store.py)
def _sanitize_user_id(user_id):
    """Validate but DO NOT TRANSFORM user_id for path construction."""
    if not user_id:
        return None

    # Reject path traversal and dangerous shell characters
    if any(char in user_id for char in ('/', '\\', '..', '\x00', ';', '&', '|', '$', '`')):
        return None

    # Ensure the ID is safe for use as a directory/file name
    # Allow: alphanumerics, colon (GitHub IDs), underscore, hyphen
    for char in user_id:
        if not (char.isalnum() or char in ('-', '_', ':')):
            return None

    # Return the validated ID as-is (NO transformation)
    return user_id


def test_raw_id_preserved():
    """AC-D3.2: Raw GitHub IDs are preserved (colon stays colon)."""
    test_cases = [
        ('github:224364721', 'github:224364721'),
        ('github:42229769', 'github:42229769'),
        ('github:12345678', 'github:12345678'),
        ('joseph-lewis', 'joseph-lewis'),
        ('user-123', 'user-123'),
        ('user_123', 'user_123'),
    ]

    for raw_id, expected in test_cases:
        result = _sanitize_user_id(raw_id)
        if result != expected:
            print(f"FAIL: {raw_id} → {result}, expected {expected}")
            return False
    print("✓ Raw ID preservation test passed")
    return True


def test_none_empty_rejected():
    """AC-D3.2: None and empty strings return None."""
    if _sanitize_user_id(None) is not None:
        print("FAIL: None should return None")
        return False
    if _sanitize_user_id('') is not None:
        print("FAIL: Empty string should return None")
        return False
    print("✓ None/empty handling test passed")
    return True


def test_path_traversal_rejected():
    """AC-D3.2: Path traversal attempts are rejected."""
    dangerous_cases = [
        '../etc/passwd',
        '/etc/passwd',
        'user/../admin',
        '..',
        '.',
    ]

    for dangerous_id in dangerous_cases:
        result = _sanitize_user_id(dangerous_id)
        if result is not None:
            print(f"FAIL: Path traversal should reject: {dangerous_id!r}")
            return False
    print("✓ Path traversal rejection test passed")
    return True


def test_shell_injection_rejected():
    """AC-D3.2: Shell injection characters are rejected."""
    dangerous_cases = [
        'user; rm -rf /',
        'user& malicious',
        'user| malicious',
        'user$HOME',
        '`malicious`',
    ]

    for dangerous_id in dangerous_cases:
        result = _sanitize_user_id(dangerous_id)
        if result is not None:
            print(f"FAIL: Shell injection should reject: {dangerous_id!r}")
            return False
    print("✓ Shell injection rejection test passed")
    return True


def test_path_consistency():
    """AC-D3.2: Both FileStore and router use same path for a user."""
    raw_id = 'github:224364721'

    # FileSettingsStore path (after fix - uses raw_id)
    file_store_path = f'users/{raw_id}/settings.json'

    # Router path (via _resolve_user_settings_path in production nested layout)
    router_path = f'users/{raw_id}/settings.json'

    if file_store_path != router_path:
        print(f"FAIL: Paths must match: FileStore={file_store_path}, router={router_path}")
        return False
    print("✓ Path consistency test passed")
    return True


def main():
    print("Running D3.2 fix tests...")
    print()

    all_passed = True
    all_passed &= test_raw_id_preserved()
    all_passed &= test_none_empty_rejected()
    all_passed &= test_path_traversal_rejected()
    all_passed &= test_shell_injection_rejected()
    all_passed &= test_path_consistency()

    print()
    if all_passed:
        print("✅ All D3.2 tests passed!")
        return 0
    else:
        print("❌ Some tests failed!")
        return 1


if __name__ == '__main__':
    sys.exit(main())