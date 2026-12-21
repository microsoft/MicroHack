from __future__ import annotations

import sys
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

SRC = Path(__file__).resolve().parents[1] / "src"
sys.path.insert(0, str(SRC))
sys.path.insert(0, str(SRC / "scripts"))

import seed_corpus  # noqa: E402


SHAREPOINT_SETTINGS = SimpleNamespace(
    search_endpoint="https://clmsearch.search.windows.net",
    search_index="clm-corpus",
    sharepoint_site_url="https://contoso.sharepoint.com/sites/clm",
    sharepoint_app_id="app-id",
    sharepoint_app_secret="secret",
    sharepoint_tenant_id="tenant-id",
)


class SeedCorpusLocalFlagTests(unittest.TestCase):
    def _run(self, *, force_local: bool, settings=SHAREPOINT_SETTINGS):
        with patch.object(seed_corpus, "settings", settings), \
                patch.object(seed_corpus, "create_index"), \
                patch.object(seed_corpus, "create_sharepoint_indexer") as sharepoint_indexer, \
                patch.object(seed_corpus, "seed_local_pdfs") as local_pdfs, \
                patch("clm_common.foundry_iq.ensure_foundry_iq"):
            seed_corpus.build_search_index(force_local=force_local)
        return sharepoint_indexer, local_pdfs

    def test_local_flag_ignores_configured_sharepoint(self):
        sharepoint_indexer, local_pdfs = self._run(force_local=True)

        sharepoint_indexer.assert_not_called()
        local_pdfs.assert_called_once()

    def test_default_still_uses_sharepoint_when_configured(self):
        sharepoint_indexer, local_pdfs = self._run(force_local=False)

        sharepoint_indexer.assert_called_once()
        local_pdfs.assert_not_called()

    def test_default_falls_back_to_local_pdfs_when_sharepoint_is_blank(self):
        blank = SimpleNamespace(**{**vars(SHAREPOINT_SETTINGS), "sharepoint_site_url": ""})

        sharepoint_indexer, local_pdfs = self._run(force_local=False, settings=blank)

        sharepoint_indexer.assert_not_called()
        local_pdfs.assert_called_once()

    def test_main_passes_the_local_flag_through(self):
        with patch.object(seed_corpus, "build_search_index") as build, \
                patch.object(sys, "argv", ["seed_corpus.py", "--local"]):
            seed_corpus.main()

        build.assert_called_once_with(force_local=True)

    def test_main_defaults_to_the_original_behaviour(self):
        with patch.object(seed_corpus, "build_search_index") as build, \
                patch.object(sys, "argv", ["seed_corpus.py"]):
            seed_corpus.main()

        build.assert_called_once_with(force_local=False)


if __name__ == "__main__":
    unittest.main()
