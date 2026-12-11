"""Test the rescan_suspicious_items command"""

from unittest import mock

from django.core.management import call_command

import pytest

from core import factories, models
from core.management.commands import rescan_suspicious_items

pytestmark = pytest.mark.django_db

SUSPICIOUS = models.ItemUploadStateChoices.SUSPICIOUS


def _file(state, info):
    """Create a file item in the given upload state, with its malware detection info."""
    return factories.ItemFactory(
        type=models.ItemTypeChoices.FILE,
        update_upload_state=state,
        malware_detection_info=info,
    )


def _no_verdict_items():
    """Two items left suspicious without a verdict: unreachable scanner, scan error."""
    return [
        _file(SUSPICIOUS, {"error": "Max retries reached", "error_code": 9100}),
        _file(SUSPICIOUS, {"error": "Scan failed", "error_code": 5000}),
    ]


def _other_items():
    """Items that must never be analysed again by the command."""
    return [
        # An infected file, and one that could not be fully scanned: real verdicts.
        _file(SUSPICIOUS, {"error": "Eicar-Signature", "file_hash": "abc"}),
        _file(SUSPICIOUS, {"error": "Heuristics.Limits.Exceeded.MaxFileSize", "error_code": 1}),
        # Too large: analysing it again cannot succeed.
        _file(models.ItemUploadStateChoices.FILE_TOO_LARGE_TO_ANALYZE, {}),
        # Ready again, or never suspicious.
        _file(models.ItemUploadStateChoices.READY, {"error_code": 9100}),
        _file(models.ItemUploadStateChoices.ANALYZING, {}),
        # A folder carries no file.
        factories.ItemFactory(
            type=models.ItemTypeChoices.FOLDER,
            upload_state=SUSPICIOUS,
            malware_detection_info={"error_code": 9100},
        ),
    ]


def test_rescan_suspicious_items_submits_the_items_without_a_verdict():
    """Only the suspicious files whose analysis gave no verdict are submitted again."""
    to_rescan = _no_verdict_items()
    _other_items()

    with mock.patch.object(
        rescan_suspicious_items.malware_detection, "analyse_file"
    ) as analyse_file:
        call_command("rescan_suspicious_items")

    assert sorted(analyse_file.call_args_list, key=str) == sorted(
        [mock.call(item.file_key, item_id=item.id) for item in to_rescan], key=str
    )
    for item in to_rescan:
        item.refresh_from_db()
        assert item.upload_state == SUSPICIOUS


def test_rescan_suspicious_items_dry_run():
    """A dry run lists the items and submits nothing."""
    to_rescan = _no_verdict_items()
    _other_items()
    out = mock.MagicMock()

    with mock.patch.object(
        rescan_suspicious_items.malware_detection, "analyse_file"
    ) as analyse_file:
        call_command("rescan_suspicious_items", "--dry-run", stdout=out)

    analyse_file.assert_not_called()
    written = "".join(call.args[0] for call in out.write.call_args_list)
    for item in to_rescan:
        assert f"Would analyse again {item.file_key}" in written
    assert "2 item(s) to analyse again, 0 with a missing file." in written


def test_rescan_suspicious_items_missing_file():
    """An item whose file is gone is reported and the others are still submitted."""
    gone, present = _no_verdict_items()
    out = mock.MagicMock()

    def analyse(file_path, **_kwargs):
        if file_path == gone.file_key:
            raise FileNotFoundError(file_path)

    with mock.patch.object(
        rescan_suspicious_items.malware_detection, "analyse_file", side_effect=analyse
    ) as analyse_file:
        call_command("rescan_suspicious_items", stdout=out)

    assert analyse_file.call_count == 2
    written = "".join(call.args[0] for call in out.write.call_args_list)
    assert f"File missing: {gone.file_key}" in written
    assert "1 item(s) submitted again, 1 with a missing file." in written
    assert present.file_key in written


def test_rescan_suspicious_items_none():
    """Nothing to submit: the command says so."""
    _other_items()
    out = mock.MagicMock()

    with mock.patch.object(
        rescan_suspicious_items.malware_detection, "analyse_file"
    ) as analyse_file:
        call_command("rescan_suspicious_items", stdout=out)

    analyse_file.assert_not_called()
    written = "".join(call.args[0] for call in out.write.call_args_list)
    assert "0 item(s) submitted again, 0 with a missing file." in written


def test_rescan_suspicious_items_makes_a_clean_item_ready():
    """With the backend of the tests, which reports every file safe, the item turns ready."""
    item, _ = _no_verdict_items()
    infected = _file(SUSPICIOUS, {"error": "Eicar-Signature"})

    call_command("rescan_suspicious_items")

    item.refresh_from_db()
    infected.refresh_from_db()
    assert item.upload_state == models.ItemUploadStateChoices.READY
    assert infected.upload_state == SUSPICIOUS
