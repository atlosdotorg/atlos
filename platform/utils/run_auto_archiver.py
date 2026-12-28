"""Starts Bellingcat's auto-archiver.

It imports all of its enrichers, including one for timestamping that we don't use. That one needs
`certvalidator`, whose dependency `oscrypto` can't be imported with OpenSSL 3.0.10 and later: it expects a
single-digit patch version. There is no release with a fix, so we leave `certvalidator` out."""

import sys
from unittest.mock import MagicMock

sys.modules["certvalidator"] = MagicMock()

from auto_archiver.__main__ import main  # noqa: E402

if __name__ == "__main__":
    main()
